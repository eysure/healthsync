import Foundation
import Testing
@testable import PulsHealthSync

@Suite struct WebhookTests {
    private let steps = "HKQuantityTypeIdentifierStepCount"
    private let sleep = "HKCategoryTypeIdentifierSleepAnalysis"
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func rule(types: Set<String> = [], minimum: Int = 1, cooldown: Int = 60) -> WebhookRule {
        WebhookRule(
            name: "pi", url: URL(string: "https://example.net/hook")!,
            types: types, minimumSamples: minimum, cooldownMinutes: cooldown)
    }

    private func payload(_ delivery: WebhookDelivery?) throws -> WebhookPayload {
        try JSONDecoder().decode(WebhookPayload.self, from: #require(delivery).body)
    }

    @Test func anyTypeCountsRawTypesOnly() {
        let any = rule()
        #expect(any.counts(steps))
        #expect(!any.counts("HKActivitySummaryTypeIdentifier"))
        #expect(!any.counts("agg:\(steps)"))
        #expect(!any.counts("profile"))
        #expect(rule(types: ["HKActivitySummaryTypeIdentifier"]).counts("HKActivitySummaryTypeIdentifier"))
        #expect(!rule(types: [sleep]).counts(steps))
    }

    @Test func nothingNewSendsNothing() throws {
        var progress = WebhookProgress()
        progress.note(type: steps, samples: 0, deletions: 0, for: rule())
        #expect(try progress.nextDelivery(for: rule(), trigger: "observer", now: start) == nil)
    }

    @Test func dataBelowTheMinimumAccumulates() throws {
        let rule = rule(minimum: 10)
        var progress = WebhookProgress()
        progress.note(type: steps, samples: 6, deletions: 0, for: rule)
        #expect(try progress.nextDelivery(for: rule, trigger: "observer", now: start) == nil)
        progress.note(type: sleep, samples: 4, deletions: 1, for: rule)
        let sent = try payload(progress.nextDelivery(for: rule, trigger: "observer", now: start))
        #expect(sent.samples == 10)
        #expect(sent.deletions == 1)
        #expect(sent.types.map(\.type) == [sleep, steps])
    }

    @Test func dataInsideTheCooldownGoesOutAfterIt() throws {
        let rule = rule(cooldown: 60)
        var progress = WebhookProgress()
        progress.note(type: steps, samples: 1, deletions: 0, for: rule)
        let first = try #require(try progress.nextDelivery(for: rule, trigger: "observer", now: start))
        progress.finish(first, error: nil, now: start)
        progress.note(type: steps, samples: 2, deletions: 0, for: rule)
        #expect(try progress.nextDelivery(for: rule, trigger: "observer", now: start.addingTimeInterval(3_599)) == nil)
        let second = try progress.nextDelivery(for: rule, trigger: "observer", now: start.addingTimeInterval(3_600))
        #expect(try payload(second).samples == 2)
    }

    @Test func aFailedDeliveryIsRetriedUnchangedBeforeNewData() throws {
        let rule = rule(cooldown: 0)
        var progress = WebhookProgress()
        progress.note(type: steps, samples: 1, deletions: 0, for: rule)
        let first = try #require(try progress.nextDelivery(for: rule, trigger: "observer", now: start))
        progress.finish(first, error: "offline", now: start)
        progress.note(type: steps, samples: 5, deletions: 0, for: rule)
        #expect(try progress.nextDelivery(for: rule, trigger: "manual", now: start) == first)
        progress.finish(first, error: nil, now: start)
        #expect(progress.lastError == nil)
        #expect(try payload(progress.nextDelivery(for: rule, trigger: "manual", now: start)).samples == 5)
    }

    @Test func linksPrefillOnlyFromTheWebhookHost() throws {
        let link = try #require(WebhookLink.parse(URL(
            string: "puls://webhook?url=https%3A%2F%2Fh.example%2Fpi%2Fhook&token=a%2Bb&name=pi")!))
        #expect(link.url == "https://h.example/pi/hook")
        #expect(link.token == "a+b")
        #expect(link.name == "pi")
        #expect(WebhookLink.parse(URL(string: "puls://pair?url=https%3A%2F%2Fh.example")!) == nil)
        #expect(WebhookLink.parse(URL(string: "puls://webhook?token=x")!) == nil)
    }
}
