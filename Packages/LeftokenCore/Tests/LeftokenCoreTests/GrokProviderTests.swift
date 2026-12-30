import Foundation
import MachO
import os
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

extension GrokProviderTests {
    @Test func renewalSelectsNativeCLIWithoutLaunchingCandidates() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }

        // Header-only Mach-O fixtures work on both Intel and Apple silicon test hosts.
        func executable(_ name: String, cpu: cpu_type_t) throws -> URL {
            var header = mach_header_64()
            header.magic = MH_MAGIC_64
            header.cputype = cpu
            header.cpusubtype = cpu == CPU_TYPE_ARM64 ? CPU_SUBTYPE_ARM64_ALL : CPU_SUBTYPE_X86_64_ALL
            header.filetype = UInt32(MH_EXECUTE)
            let file = directory.appendingPathComponent(name)
            try withUnsafeBytes(of: header) { try Data($0).write(to: file) }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            return file
        }
        let intel = try executable("intel", cpu: CPU_TYPE_X86_64)
        let arm = try executable("arm", cpu: CPU_TYPE_ARM64)
        let link = directory.appendingPathComponent("grok")
        try fm.createSymbolicLink(at: link, withDestinationURL: intel)
        let script = directory.appendingPathComponent("wrapper")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: script)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let candidates = [script, link, arm]
        #expect(GrokSessionRenewal.nativeExecutable(in: candidates, cpu: CPU_TYPE_ARM64) == arm)
        #expect(GrokSessionRenewal.nativeExecutable(in: candidates, cpu: CPU_TYPE_X86_64) == intel)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: arm.path)
        #expect(GrokSessionRenewal.nativeExecutable(in: candidates, cpu: CPU_TYPE_ARM64) == nil)
        try fm.removeItem(at: intel)
        #expect(GrokSessionRenewal.nativeExecutable(in: [link]) == nil)
        let systemTool = URL(fileURLWithPath: "/usr/bin/true")
        #expect(GrokSessionRenewal.nativeExecutable(in: [systemTool]) == systemTool.resolvingSymlinksInPath())
    }

    private actor Billing: HTTPTransport {
        var headers: [String] = []
        func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
            headers.append(header)
            let start = Date.now.addingTimeInterval(-3600)
            let body = """
            {"config":{"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY",
            "start":"\(start.ISO8601Format())","end":"\(start.addingTimeInterval(604800).ISO8601Format())"},
            "creditUsagePercent":28}}
            """
            let status = header == "Bearer renewed" ? 200 : 401
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status,
                                                     httpVersion: nil, headerFields: nil)!)
        }
    }

    private static func writeLogin(_ file: URL, token: String, year: Int) throws {
        let json = """
        {"https://auth.x.ai::test":{"key":"\(token)","user_id":"test","principal_type":"User",
        "oidc_issuer":"https://auth.x.ai","auth_mode":"oidc","expires_at":"\(year)-01-01T00:00:00Z"}}
        """
        try Data(json.utf8).write(to: file, options: .atomic)
    }

    @Test(arguments: [2000, 2099])
    func renewExpiredOrRejectedLogin(year: Int) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Self.writeLogin(file, token: "old", year: year)
        let billing = Billing()
        let renewal = GrokSessionRenewal { try? Self.writeLogin(file, token: "renewed", year: 2099) }
        let provider = GrokProvider(file: file, transport: billing, renewal: renewal)
        let snapshot = try await provider.fetch(.automatic)
        #expect(snapshot.weeklyWindow?.remainingPercent == 72)
        let expected = year == 2000 ? ["Bearer renewed"] : ["Bearer old", "Bearer renewed"]
        #expect(await billing.headers == expected)
    }

    @Test func failedRenewalIsThrottled() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let renewal = GrokSessionRenewal { calls.withLock { $0 += 1 } }
        let billing = Billing()
        let provider = GrokProvider(file: file, transport: billing, renewal: renewal)
        await #expect(throws: ProviderError.notAuthenticated(hint: GrokProvider.signInHint)) {
            try await provider.fetch(.automatic)
        }
        #expect(calls.withLock { $0 } == 0)
        try Self.writeLogin(file, token: "old", year: 2000)
        for _ in 0..<2 {
            await #expect(throws: ProviderError.tokenExpired(hint: GrokProvider.signInHint)) {
                try await provider.fetch(.automatic)
            }
        }
        #expect(calls.withLock { $0 } == 1)
        #expect(await billing.headers.isEmpty)
    }
}
