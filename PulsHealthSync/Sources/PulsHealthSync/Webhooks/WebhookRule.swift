import Foundation

public struct WebhookRule: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var isEnabled: Bool
    public var url: URL
    /// Empty means every raw type; activity rings are rewritten on most wakes, so they count only when listed.
    public var types: Set<String>
    public var minimumSamples: Int
    public var cooldownMinutes: Int

    public init(
        id: UUID = UUID(), name: String, isEnabled: Bool = true, url: URL,
        types: Set<String> = [], minimumSamples: Int = 1, cooldownMinutes: Int = 60
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.url = url
        self.types = types
        self.minimumSamples = minimumSamples
        self.cooldownMinutes = cooldownMinutes
    }

    func counts(_ type: String) -> Bool {
        types.isEmpty
            ? type.hasPrefix("HK") && type != "HKActivitySummaryTypeIdentifier"
            : types.contains(type)
    }
}

public struct WebhookPayload: Codable, Sendable, Equatable {
    public struct Rule: Codable, Sendable, Equatable {
        public var id: UUID
        public var name: String
    }
    public struct TypeCount: Codable, Sendable, Equatable {
        public var type: String
        public var samples: Int
        public var deletions: Int
    }

    public var event: String
    public var eventId: String
    public var rule: Rule
    public var trigger: String
    public var sentAt: String
    public var samples: Int
    public var deletions: Int
    public var types: [TypeCount]
}

struct WebhookDelivery: Codable, Sendable, Equatable {
    var eventID: String
    var body: Data

    init(event: String, rule: WebhookRule, trigger: String, types: [WebhookPayload.TypeCount], now: Date) throws {
        eventID = UUID().uuidString
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        body = try encoder.encode(WebhookPayload(
            event: event, eventId: eventID, rule: .init(id: rule.id, name: rule.name), trigger: trigger,
            sentAt: ISO8601DateFormatter().string(from: now),
            samples: types.reduce(0) { $0 + $1.samples }, deletions: types.reduce(0) { $0 + $1.deletions },
            types: types))
    }
}

public struct WebhookProgress: Codable, Sendable, Equatable {
    struct Count: Codable, Sendable, Equatable {
        var samples = 0
        var deletions = 0
    }

    var pending: [String: Count] = [:]
    /// A failed delivery keeps its body and event id, so a retry the receiver already has is a duplicate it can drop.
    var outbox: WebhookDelivery?
    public internal(set) var lastDeliveredAt: Date?
    public internal(set) var lastError: String?

    public init() {}

    public var pendingSamples: Int { pending.values.reduce(0) { $0 + $1.samples } }
    public var awaitsRetry: Bool { outbox != nil }

    mutating func note(type: String, samples: Int, deletions: Int, for rule: WebhookRule) {
        guard rule.isEnabled, rule.counts(type), samples + deletions > 0 else { return }
        pending[type, default: Count()].samples += samples
        pending[type, default: Count()].deletions += deletions
    }

    mutating func nextDelivery(for rule: WebhookRule, trigger: String, now: Date) throws -> WebhookDelivery? {
        guard rule.isEnabled else { return nil }
        if let outbox { return outbox }
        guard !pending.isEmpty, pendingSamples >= rule.minimumSamples else { return nil }
        if let lastDeliveredAt, now < lastDeliveredAt.addingTimeInterval(Double(rule.cooldownMinutes) * 60) {
            return nil
        }
        let types = pending.sorted { $0.key < $1.key }.map {
            WebhookPayload.TypeCount(type: $0.key, samples: $0.value.samples, deletions: $0.value.deletions)
        }
        let delivery = try WebhookDelivery(
            event: "healthsync.sync.completed", rule: rule, trigger: trigger, types: types, now: now)
        outbox = delivery
        pending = [:]
        return delivery
    }

    mutating func finish(_ delivery: WebhookDelivery, error: String?, now: Date) {
        guard outbox?.eventID == delivery.eventID else { return }
        lastError = error
        guard error == nil else { return }
        outbox = nil
        lastDeliveredAt = now
    }
}

/// `puls://webhook?url=…&token=…&name=…`; any app or page can open one, so it may only prefill the editor.
public struct WebhookLink: Sendable, Equatable, Identifiable {
    public let id = UUID()
    public let url: String
    public let token: String
    public let name: String

    public static func parse(_ link: URL) -> WebhookLink? {
        guard link.scheme?.lowercased() == "puls", link.host?.lowercased() == "webhook",
              let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        func value(_ name: String) -> String { items.first { $0.name == name }?.value ?? "" }
        guard !value("url").isEmpty else { return nil }
        return WebhookLink(url: value("url"), token: value("token"), name: value("name"))
    }
}
