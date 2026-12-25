import Foundation
import Testing
@testable import LeftokenCore

private let week = """
{"config":{"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY",
"start":"2026-12-25T11:47:49.052+00:00","end":"2027-01-01T11:47:49.052+00:00"},
"isUnifiedBillingUser":true,"billingPeriodStart":"2026-12-25T11:47:49.052+00:00",
"billingPeriodEnd":"2027-01-01T11:47:49.052+00:00","prepaidBalance":{"val":0}}}
"""
private let now = Date(timeIntervalSince1970: 1_798_329_600)

@Suite struct GrokProviderTests {
    @Test func freshWeek() throws {
        let snapshot = try GrokProvider.snapshot(Data(week.utf8), now: now)
        #expect(snapshot.provider == .grok)
        #expect(snapshot.shortWindow == nil)
        #expect(snapshot.numberWindow(.short)?.remainingPercent == 100)
        #expect(!snapshot.numberSwitchedToWeekly(.short))
        let ring = RingLayout(snapshot: snapshot, now: now)
        #expect(ring.segments.count == 1)
        #expect(ring.segments.first?.paceFraction != nil)
        #expect(snapshot.weeklyWindow?.resetsAt == (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            .parse("2027-01-01T11:47:49.052Z")))
    }

    @Test func reportedUsage() throws {
        for percent in [0.0, 12.3, 100.0] {
            let data = week.replacingOccurrences(of: "\"prepaidBalance\"", with: "\"creditUsagePercent\":\(percent),\"prepaidBalance\"")
            let snapshot = try GrokProvider.snapshot(Data(data.utf8), now: now)
            #expect(snapshot.weeklyWindow?.remainingPercent == 100 - percent)
        }
    }

    @Test func invalidReadings() {
        let invalid = ["true", "null", "-1", "101", "\"0\""].map {
            week.replacingOccurrences(of: "\"prepaidBalance\"", with: "\"creditUsagePercent\":\($0),\"prepaidBalance\"")
        }
        for text in invalid + ["{}", week.replacingOccurrences(of: "WEEKLY", with: "MONTHLY"),
                              week.replacingOccurrences(of: "billingPeriodStart", with: "unknown"),
                              week.replacingOccurrences(of: "prepaidBalance", with: "productUsage")] {
            #expect(throws: ProviderError.self) { try GrokProvider.snapshot(Data(text.utf8), now: now) }
        }
        #expect(throws: ProviderError.self) { try GrokProvider.snapshot(Data(week.utf8), now: now + 604800) }
    }

    @Test func selection() {
        #expect(ProviderSelection(stored: nil).ids == [.claude, .codex, .antigravity])
        #expect(ProviderSelection(stored: ["grok"]).ids == [.grok])
        #expect(ProviderSelection(stored: ProviderID.allCases.map(\.rawValue)).ids.count == 3)
    }

    private actor Transport: HTTPTransport {
        var requests: [URLRequest] = []
        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            return (Data(), HTTPURLResponse(url: request.url!, statusCode: requests.count == 1 ? 429 : 401,
                                            httpVersion: nil, headerFields: ["Retry-After": "60"])!)
        }
    }

    @Test func authAndBackoff() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let transport = Transport()
        let provider = GrokProvider(file: file, transport: transport)
        func login(_ user: String, year: Int) throws {
            let json = """
            {"https://auth.x.ai::test":{"key":"test","user_id":"\(user)","principal_type":"User",
            "oidc_issuer":"https://auth.x.ai","auth_mode":"oidc","expires_at":"\(year)-01-01T00:00:00Z"}}
            """
            try Data(json.utf8).write(to: file)
        }
        try login("first", year: 2000)
        await #expect(throws: ProviderError.tokenExpired(hint: GrokProvider.signInHint)) { try await provider.fetch(.user) }
        #expect(await transport.requests.isEmpty)
        let revision = provider.credentialRevision
        try login("second", year: 2099)
        for _ in 0..<2 {
            do {
                _ = try await provider.fetch(.automatic)
                Issue.record("Expected rate limit")
            } catch ProviderError.rateLimited { }
        }
        #expect(revision != provider.credentialRevision)
        #expect(await transport.requests.count == 1)
        await #expect(throws: ProviderError.tokenExpired(hint: GrokProvider.signInHint)) { try await provider.fetch(.user) }
        let requests = await transport.requests
        #expect(requests.count == 2)
        #expect(requests.first?.url?.absoluteString == "https://cli-chat-proxy.grok.com/v1/billing?format=credits")
        #expect(requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer test")
        #expect(requests.first?.value(forHTTPHeaderField: "x-xai-token-auth") == "xai-grok-cli")
    }
}
