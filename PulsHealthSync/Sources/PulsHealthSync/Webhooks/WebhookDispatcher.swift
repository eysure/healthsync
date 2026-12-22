import Foundation

public struct WebhookStatus: Identifiable, Sendable, Equatable {
    public let rule: WebhookRule
    public let progress: WebhookProgress
    public var id: UUID { rule.id }
}

public actor WebhookDispatcher {
    private struct Entry: Codable {
        var rule: WebhookRule
        var progress = WebhookProgress()
    }

    public enum Failure: Error, LocalizedError {
        case http(Int)
        case storageUnreadable

        public var errorDescription: String? {
            switch self {
            case .http(401), .http(403): "The receiver refused the secret."
            case .http(let status): "The receiver answered HTTP \(status)."
            case .storageUnreadable: "Webhooks could not be read. Unlock your device and reopen the app."
            }
        }
    }

    private var entries: [Entry] = []
    private var sending: Set<UUID> = []
    private let isReadOnly: Bool
    private let fileURL: URL
    private let secrets: any TokenStore
    private let session: URLSession

    public init(directory: URL? = nil, secrets: (any TokenStore)? = nil) {
        let directory = directory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PulsHealthSync", isDirectory: true)
        ProtectedStateFile.prepareDirectory(directory)
        fileURL = directory.appendingPathComponent("webhooks.json")
        self.secrets = secrets ?? KeychainTokenStore(account: "webhook")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 10
        session = URLSession(configuration: configuration, delegate: RefuseRedirects(), delegateQueue: nil)
        switch ProtectedStateFile.read(fileURL) {
        case .missing:
            isReadOnly = false
        case .unreadable:
            isReadOnly = true
        case .data(let data):
            let decoded = try? JSONDecoder.puls.decode([Entry].self, from: data)
            entries = decoded ?? []
            isReadOnly = decoded == nil
        }
    }

    public func statuses() -> [WebhookStatus] {
        entries.map { WebhookStatus(rule: $0.rule, progress: $0.progress) }
    }

    public func secret(for id: UUID) throws -> String? {
        try secrets.token(for: id)
    }

    public func save(_ rule: WebhookRule, secret: String) throws {
        guard !isReadOnly else { throw Failure.storageUnreadable }
        try secrets.setToken(secret.isEmpty ? nil : secret, for: rule.id)
        if let index = entries.firstIndex(where: { $0.rule.id == rule.id }) {
            if entries[index].rule.types != rule.types { entries[index].progress.pending = [:] }
            entries[index].rule = rule
        } else {
            entries.append(Entry(rule: rule))
        }
        try persist()
    }

    public func remove(_ id: UUID) throws {
        guard !isReadOnly else { throw Failure.storageUnreadable }
        try secrets.setToken(nil, for: id)
        entries.removeAll { $0.rule.id == id }
        try persist()
    }

    public func sendTest(_ rule: WebhookRule, secret: String) async throws {
        let delivery = try WebhookDelivery(
            event: "healthsync.test", rule: rule, trigger: "manual", types: [], now: Date())
        try await post(delivery, to: rule.url, secret: secret)
    }

    func note(type: String, samples: Int, deletions: Int) {
        let before = entries.map(\.progress)
        for index in entries.indices {
            entries[index].progress.note(
                type: type, samples: samples, deletions: deletions, for: entries[index].rule)
        }
        if entries.map(\.progress) != before { try? persist() }
    }

    func deliver(trigger: WakeTrigger) async -> [(rule: String, error: String?)] {
        await withTaskGroup(of: (rule: String, error: String?)?.self) { group in
            for id in entries.map(\.rule.id) {
                group.addTask { await self.deliver(id, trigger: trigger) }
            }
            var results: [(rule: String, error: String?)] = []
            for await result in group { if let result { results.append(result) } }
            return results
        }
    }

    private func deliver(_ id: UUID, trigger: WakeTrigger) async -> (rule: String, error: String?)? {
        guard !sending.contains(id), let index = entries.firstIndex(where: { $0.rule.id == id }) else { return nil }
        let rule = entries[index].rule
        guard let delivery = try? entries[index].progress.nextDelivery(
            for: rule, trigger: trigger.rawValue, now: Date()) else { return nil }
        try? persist()
        sending.insert(id)
        defer { sending.remove(id) }
        var failure: String?
        do {
            try await post(delivery, to: rule.url, secret: secrets.token(for: id) ?? "")
        } catch {
            failure = error.localizedDescription
        }
        if let index = entries.firstIndex(where: { $0.rule.id == id }) {
            entries[index].progress.finish(delivery, error: failure, now: Date())
            try? persist()
        }
        return (rule.name, failure)
    }

    private func post(_ delivery: WebhookDelivery, to url: URL, secret: String) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = delivery.body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(delivery.eventID, forHTTPHeaderField: "X-Event-Id")
        if !secret.isEmpty { request.setValue("Bearer \(secret)", forHTTPHeaderField: "Authorization") }
        let (_, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Failure.http(status) }
    }

    private func persist() throws {
        guard !isReadOnly else { return }
        try ProtectedStateFile.write(JSONEncoder.puls.encode(entries), to: fileURL)
    }
}

private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
