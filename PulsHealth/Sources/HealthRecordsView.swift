import SwiftUI
import PulsHealthSync

struct HealthRecordsView: View {
    @Environment(AppModel.self) private var model
    @State private var isEnabled = ClinicalRecords.isEnabled
    @State private var report = ClinicalRecords.lastReport
    @State private var isSyncing = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Toggle("Sync Health Records", isOn: $isEnabled)
                    .disabled(isSyncing)
                if isEnabled {
                    Button { sync() } label: {
                        HStack {
                            Text("Sync Now")
                            Spacer()
                            if isSyncing { ProgressView() }
                        }
                    }
                    .disabled(isSyncing)
                    Button("Review Health Access") { requestAccess() }
                        .disabled(isSyncing)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            } footer: {
                Text("Lab results, notes, conditions, medications and other records from providers such as Kaiser Permanente go to your connected database in full.")
            }
            if let report {
                Section {
                    ForEach(report.types) { type in
                        LabeledContent(type.name, value: type.records.formatted())
                    }
                } header: {
                    Text("Read from Health")
                } footer: {
                    Text("\(report.changed) new or changed, \(report.finishedAt, format: .relative(presentation: .named)). A type without access also shows 0.")
                }
            }
        }
        .navigationTitle("Health Records")
        .onChange(of: isEnabled) { _, enabled in
            ClinicalRecords.isEnabled = enabled
            if enabled { requestAccess() }
        }
    }

    private func requestAccess() {
        run {
            try await model.engine.requestClinicalRecordsAccess()
            report = try await model.engine.syncClinicalRecords()
        }
    }

    private func sync() {
        run { report = try await model.engine.syncClinicalRecords() }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        isSyncing = true
        errorMessage = nil
        Task {
            defer { isSyncing = false }
            do { try await work() } catch { errorMessage = error.localizedDescription }
        }
    }
}
