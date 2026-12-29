import CryptoKit
import Foundation
import HealthKit

struct ClinicalAttachmentPayload: Encodable, Sendable {
    var uuid: UUID
    var name: String
    var contentType: String
    var data: Data

    static func readAll(of record: HKClinicalRecord, from healthStore: HKHealthStore) async throws -> [Self] {
        let store = HKAttachmentStore(healthStore: healthStore)
        var result: [Self] = []
        for attachment in try await store.attachments(for: record) {
            let reader = store.dataReader(for: attachment)
            result.append(Self(
                uuid: attachment.identifier, name: attachment.name,
                contentType: attachment.contentType.preferredMIMEType ?? attachment.contentType.identifier,
                data: try await reader.data))
        }
        return result
    }
}

struct ClinicalRecordPayload: Encodable, Sendable {
    var attachments: [ClinicalAttachmentPayload] = []
    var uuid: UUID
    var type: String
    var displayName: String
    var start: Int64?
    var sourceName: String
    var resourceType: String?
    var fhirID: String?
    var fhirVersion: String?
    var sourceURL: String?
    var fhir: Data?

    init(_ record: HKClinicalRecord) {
        uuid = record.uuid
        type = record.clinicalType.identifier
        displayName = record.displayName
        let seconds = record.startDate.timeIntervalSince1970
        start = abs(seconds) < 10_000_000_000 ? Int64(seconds * 1_000) : nil
        sourceName = record.sourceRevision.source.name
        guard let resource = record.fhirResource else { return }
        resourceType = resource.resourceType.rawValue
        fhirID = resource.identifier
        fhirVersion = resource.fhirVersion.stringRepresentation
        sourceURL = resource.sourceURL?.absoluteString
        fhir = resource.data
    }

    var isMentalHealth: Bool {
        struct Note: Decodable {
            struct Kind: Decodable { var text: String? }
            var type: Kind?
        }
        let kind = fhir.flatMap { try? JSONDecoder().decode(Note.self, from: $0) }?.type?.text ?? ""
        return [kind, displayName].contains { title in
            title.hasPrefix("MH ") || ["mental", "psych", "behavioral"].contains { title.localizedCaseInsensitiveContains($0) }
        }
    }
}

public struct ClinicalRecordsReport: Codable, Sendable, Equatable {
    public struct TypeCount: Codable, Sendable, Equatable, Identifiable {
        public var name: String
        public var records: Int
        public var id: String { name }
    }
    public var finishedAt: Date
    public var types: [TypeCount]
    public var changed: Int
    public var attachments: Int?
    public var failedAttachments: Int?
}

public enum ClinicalRecords {
    private static let enabledKey = "clinicalRecords.enabled"
    private static let reportKey = "clinicalRecords.report"
    private static let mentalHealthKey = "clinicalRecords.mentalHealthNotes"
    private static let needsSyncKey = "clinicalRecords.needsSync"
    static let digestsKey = "clinicalRecords.digests"

    static let types: [(name: String, identifier: HKClinicalTypeIdentifier)] = [
        ("Lab Results", .labResultRecord), ("Clinical Notes", .clinicalNoteRecord),
        ("Conditions", .conditionRecord), ("Medications", .medicationRecord),
        ("Procedures", .procedureRecord), ("Clinical Vitals", .vitalSignRecord),
        ("Immunizations", .immunizationRecord), ("Allergies", .allergyRecord),
        ("Coverage", .coverageRecord),
    ]

    public static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var needsSync: Bool {
        get { UserDefaults.standard.bool(forKey: needsSyncKey) }
        set { UserDefaults.standard.set(newValue, forKey: needsSyncKey) }
    }

    static func isClinical(_ identifier: String) -> Bool {
        types.contains { $0.identifier.rawValue == identifier }
    }

    public static var includesMentalHealthNotes: Bool {
        get { UserDefaults.standard.bool(forKey: mentalHealthKey) }
        set { UserDefaults.standard.set(newValue, forKey: mentalHealthKey) }
    }

    public internal(set) static var lastReport: ClinicalRecordsReport? {
        get {
            UserDefaults.standard.data(forKey: reportKey)
                .flatMap { try? JSONDecoder().decode(ClinicalRecordsReport.self, from: $0) }
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: reportKey) }
    }

    static func chunks(_ records: [ClinicalRecordPayload], maxBytes: Int = 4_000_000) -> [[ClinicalRecordPayload]] {
        var result: [[ClinicalRecordPayload]] = []
        var size = 0
        for record in records {
            let bytes = record.attachments.reduce((record.fhir?.count ?? 0) + 500) { $0 + $1.data.count }
            if result.isEmpty || size + bytes > maxBytes {
                result.append([])
                size = 0
            }
            result[result.count - 1].append(record)
            size += bytes
        }
        return result
    }

    static func digest(of records: [ClinicalRecordPayload], destination: String) -> String {
        var hash = SHA256()
        hash.update(data: Data(destination.utf8))
        for record in records.sorted(by: { $0.uuid.uuidString < $1.uuid.uuidString }) {
            hash.update(data: Data(record.uuid.uuidString.utf8))
            hash.update(data: record.fhir ?? Data())
            for attachment in record.attachments.sorted(by: { $0.uuid.uuidString < $1.uuid.uuidString }) {
                hash.update(data: Data(attachment.uuid.uuidString.utf8))
                hash.update(data: attachment.data)
            }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

extension HealthSyncEngine {
    public func requestClinicalRecordsAccess() async throws {
        guard HKHealthStore.isHealthDataAvailable(), healthStore.supportsHealthRecords() else {
            throw SyncError.healthDataUnavailable
        }
        let types = Set<HKObjectType>(ClinicalRecords.types.map { HKClinicalType($0.identifier) })
        try await healthStore.requestAuthorization(toShare: [], read: types)
    }

    func syncClinicalRecordsIfNeeded() async {
        guard ClinicalRecords.isEnabled, ClinicalRecords.needsSync, !Task.isCancelled else { return }
        ClinicalRecords.needsSync = false
        do {
            try await syncClinicalRecords()
        } catch {
            ClinicalRecords.needsSync = true
            await eventLog.log(.warn, "Health records failed, retrying on the next sync: \(error.localizedDescription)")
        }
    }

    @discardableResult
    public func syncClinicalRecords() async throws -> ClinicalRecordsReport {
        guard let configurationUse = beginConfigurationUse() else { throw SyncError.configurationBusy }
        defer { activeSyncs.remove(configurationUse) }
        await ensureTransport()
        guard let apiClient else { throw TransportError.notConfigured }
        let destination = "\(apiClient.baseURL.absoluteString)|\(apiClient.userID)"
        var digests = UserDefaults.standard.dictionary(forKey: ClinicalRecords.digestsKey) as? [String: String] ?? [:]
        var report = ClinicalRecordsReport(finishedAt: Date(), types: [], changed: 0, attachments: 0, failedAttachments: 0)
        let includesMentalHealth = ClinicalRecords.includesMentalHealthNotes

        for type in ClinicalRecords.types {
            let query = HKSampleQueryDescriptor(
                predicates: [.sample(type: HKClinicalType(type.identifier))], sortDescriptors: [])
            var records: [ClinicalRecordPayload] = []
            var failed = 0
            for record in try await query.result(for: healthStore).compactMap({ $0 as? HKClinicalRecord }) {
                var payload = ClinicalRecordPayload(record)
                if type.identifier == .clinicalNoteRecord, includesMentalHealth || !payload.isMentalHealth {
                    do {
                        payload.attachments = try await ClinicalAttachmentPayload.readAll(of: record, from: healthStore)
                    } catch {
                        failed += 1
                        await eventLog.log(.warn, "Health records: a note's files could not be read: \(error.localizedDescription)")
                    }
                }
                records.append(payload)
            }
            report.attachments = (report.attachments ?? 0) + records.reduce(0) { $0 + $1.attachments.count }
            report.failedAttachments = (report.failedAttachments ?? 0) + failed
            report.types.append(.init(name: type.name, records: records.count))
            let digest = ClinicalRecords.digest(of: records, destination: destination)
            guard !records.isEmpty, digests[type.identifier.rawValue] != digest else { continue }
            for chunk in ClinicalRecords.chunks(records) {
                report.changed += try await apiClient.uploadClinicalRecords(chunk)
            }
            guard failed == 0 else { continue }
            digests[type.identifier.rawValue] = digest
            UserDefaults.standard.set(digests, forKey: ClinicalRecords.digestsKey)
        }
        report.finishedAt = Date()
        ClinicalRecords.lastReport = report
        let total = report.types.reduce(0) { $0 + $1.records }
        await eventLog.log(.info, "Health records: \(total) read, \(report.changed) new or changed, \(report.attachments ?? 0) note files")
        return report
    }
}

extension ServerAPIClient {
    func uploadClinicalRecords(_ records: [ClinicalRecordPayload]) async throws -> Int {
        struct Body: Encodable { var records: [ClinicalRecordPayload] }
        struct Reply: Decodable { var changed: Int }
        var request = makeRequest(path: "v1/clinical-records", query: [:])
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Body(records: records))
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw TransportError.fromResponse(status: status, body: data) }
        return try JSONDecoder().decode(Reply.self, from: data).changed
    }
}
