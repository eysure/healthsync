import SwiftUI
import PulsHealthSync

struct WebhooksView: View {
    @Environment(AppModel.self) private var model
    @State private var statuses: [WebhookStatus] = []
    @State private var editing: WebhookDraft?
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section {
                ForEach(statuses) { status in
                    Button { edit(status.rule) } label: { WebhookRow(status: status) }
                        .buttonStyle(.plain)
                }
                .onDelete(perform: delete)
                Button("Add Webhook", systemImage: "plus") { editing = WebhookDraft() }
            } footer: {
                Text("Sent after a successful sync that uploaded new data. Contains type names and counts, never health values. Failed deliveries are retried on the next sync.")
            }
            if let errorMessage { Section { Text(errorMessage).foregroundStyle(.red) } }
        }
        .navigationTitle("Webhooks")
        .task { await reload() }
        .refreshable { await reload() }
        .sheet(item: $editing, onDismiss: { Task { await reload() } }) { WebhookEditor(draft: $0) }
    }

    private func reload() async {
        statuses = await model.engine.webhooks?.statuses() ?? []
    }

    private func edit(_ rule: WebhookRule) {
        Task {
            do {
                editing = WebhookDraft(rule: rule, secret: try await model.engine.webhooks?.secret(for: rule.id) ?? "")
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func delete(at offsets: IndexSet) {
        let ids = offsets.map { statuses[$0].id }
        Task {
            do {
                for id in ids { try await model.engine.webhooks?.remove(id) }
                errorMessage = nil
            } catch {
                errorMessage = error.localizedDescription
            }
            await reload()
        }
    }
}

private struct WebhookRow: View {
    let status: WebhookStatus

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(status.rule.name)
                Spacer()
                if !status.rule.isEnabled { Text("Off").foregroundStyle(.secondary) }
            }
            Text(status.rule.url.host() ?? "").font(.caption).foregroundStyle(.secondary)
            if let error = status.progress.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            } else if let date = status.progress.lastDeliveredAt {
                Text("Delivered \(date, format: .relative(presentation: .named))")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if status.progress.pendingSamples > 0 {
                Text("\(status.progress.pendingSamples) samples waiting")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
    }
}

struct WebhookDraft: Identifiable {
    var id = UUID()
    var name = ""
    var isEnabled = true
    var url = ""
    var secret = ""
    var types: Set<String> = []
    var minimumSamples = 1
    var cooldownMinutes = 60

    init() {}

    init(link: WebhookLink) {
        name = link.name
        url = link.url
        secret = link.token
    }

    init(rule: WebhookRule, secret: String) {
        id = rule.id
        name = rule.name
        isEnabled = rule.isEnabled
        url = rule.url.absoluteString
        self.secret = secret
        types = rule.types
        minimumSamples = rule.minimumSamples
        cooldownMinutes = rule.cooldownMinutes
    }

    func rule() throws -> WebhookRule {
        let url = try ServerURLValidation.validate(url).get()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return WebhookRule(
            id: id, name: name.isEmpty ? url.host() ?? "Webhook" : name, isEnabled: isEnabled, url: url,
            types: types, minimumSamples: max(1, minimumSamples), cooldownMinutes: cooldownMinutes)
    }

    var trimmedSecret: String { secret.trimmingCharacters(in: .whitespacesAndNewlines) }
}

struct WebhookEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var draft: WebhookDraft
    @State private var isTesting = false
    @State private var testPassed = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.name)
                    TextField("https://…", text: $draft.url, axis: .vertical)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Secret (Bearer token)", text: $draft.secret)
                    Toggle("Enabled", isOn: $draft.isEnabled)
                }
                Section {
                    NavigationLink {
                        WebhookTypesView(selection: $draft.types)
                    } label: {
                        LabeledContent("Data types", value: draft.types.isEmpty ? "Any" : "\(draft.types.count)")
                    }
                    LabeledContent("Minimum new samples") {
                        TextField("1", value: $draft.minimumSamples, format: .number)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Picker("At most once every", selection: $draft.cooldownMinutes) {
                        Text("Every sync").tag(0)
                        Text("15 minutes").tag(15)
                        Text("1 hour").tag(60)
                        Text("6 hours").tag(360)
                        Text("24 hours").tag(1_440)
                    }
                } header: {
                    Text("Send when")
                } footer: {
                    Text("Data below the minimum or inside the interval is added to the next webhook.")
                }
                Section {
                    Button { test() } label: {
                        HStack {
                            Text("Send Test")
                            Spacer()
                            if isTesting { ProgressView() }
                            if testPassed { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                        }
                    }
                    .disabled(isTesting)
                    if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Webhook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
        }
    }

    private func test() {
        isTesting = true
        testPassed = false
        errorMessage = nil
        Task {
            defer { isTesting = false }
            do {
                try await model.engine.webhooks?.sendTest(draft.rule(), secret: draft.trimmedSecret)
                testPassed = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func save() {
        Task {
            do {
                try await model.engine.webhooks?.save(draft.rule(), secret: draft.trimmedSecret)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct WebhookTypesView: View {
    @Binding var selection: Set<String>

    var body: some View {
        List {
            Section {
                Button("Any type") { selection = [] }.disabled(selection.isEmpty)
            } footer: {
                Text("Any type leaves out Activity Rings, which are rewritten on most syncs.")
            }
            ForEach(HealthTypeDescriptor.Group.allCases, id: \.self) { group in
                let types = HealthTypeCatalog.all.filter { $0.group == group }
                if !types.isEmpty {
                    Section(group.rawValue) {
                        ForEach(types) { type in
                            Toggle(type.displayName, isOn: binding(for: type.identifier))
                        }
                    }
                }
            }
        }
        .navigationTitle("Data types")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func binding(for identifier: String) -> Binding<Bool> {
        Binding(
            get: { selection.contains(identifier) },
            set: { isOn in
                if isOn { selection.insert(identifier) } else { selection.remove(identifier) }
            })
    }
}
