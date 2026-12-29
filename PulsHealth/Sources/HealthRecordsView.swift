import SwiftUI
import PulsHealthSync

struct HealthRecordsView: View {
    @Environment(AppModel.self) private var model
    @State private var isEnabled = ClinicalRecords.isEnabled
    @State private var includesMentalHealth = ClinicalRecords.includesMentalHealthNotes
    @State private var report = ClinicalRecords.lastReport
    @State private var isSyncing = false
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                Button { syncEverything() } label: {
                    HStack {
                        Text("Sync Everything")
                        Spacer()
                        if isSyncing { ProgressView() }
                    }
                }
                .disabled(isSyncing)
            } footer: {
                Text("Turns on every Health data type, all health records including mental health notes, and refills the activity rings from the start date.")
            }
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
            if isEnabled {
                Section {
                    Toggle("Include Mental Health Notes", isOn: $includesMentalHealth)
                        .disabled(isSyncing)
                } footer: {
                    Text("Off: notes titled as mental health send only their title and date, not their text. Turning this off does not delete text already sent.")
                }
            }
            if let report {
                Section {
                    ForEach(report.types) { type in
                        LabeledContent(type.name, value: type.records.formatted())
                    }
                    LabeledContent("Note Files", value: (report.attachments ?? 0).formatted())
                    if let failed = report.failedAttachments, failed > 0 {
                        LabeledContent("Notes with unreadable files", value: failed.formatted())
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("Read from Health")
                } footer: {
                    Text("\(report.changed) new or changed, \(report.finishedAt, format: .relative(presentation: .named)). A type without access also shows 0.")
                }
            }
        }
        .navigationTitle("Health Records")
        .onChange(of: includesMentalHealth) { _, included in
            guard included != ClinicalRecords.includesMentalHealthNotes else { return }
            ClinicalRecords.includesMentalHealthNotes = included
            sync()
        }
        .onChange(of: isEnabled) { _, enabled in
            guard enabled != ClinicalRecords.isEnabled else { return }
            ClinicalRecords.isEnabled = enabled
            if enabled { requestAccess() }
        }
    }

    private func syncEverything() {
        run {
            defer {
                isEnabled = ClinicalRecords.isEnabled
                includesMentalHealth = ClinicalRecords.includesMentalHealthNotes
            }
            report = try await model.syncEverything()
            await model.engine.startObserving()
        }
    }

    private func requestAccess() {
        run {
            try await model.engine.requestClinicalRecordsAccess()
            report = try await model.engine.syncClinicalRecords()
            await model.engine.startObserving()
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
