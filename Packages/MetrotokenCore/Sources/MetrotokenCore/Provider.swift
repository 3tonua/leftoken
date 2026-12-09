import Foundation

/// A source of usage data for one AI tool.
///
/// All data sources are unofficial and may break, so each provider lives in its own adapter.
/// Credentials are only read locally and sent to the provider's own endpoint — never stored or sent elsewhere.
public protocol Provider: Sendable {
    var id: ProviderID { get }
    func fetch() async throws -> UsageSnapshot
}

public enum ProviderError: Error, Equatable, Sendable, LocalizedError {
    case notImplemented
    case notAuthenticated
    case notRunning
    case http(status: Int)
    case unexpectedResponse(String)

    public var errorDescription: String? {
        switch self {
        case .notImplemented: "Not implemented yet"
        case .notAuthenticated: "Not signed in"
        case .notRunning: "App is not running"
        case .http(let status): "HTTP \(status)"
        case .unexpectedResponse(let detail): "Unexpected response: \(detail)"
        }
    }
}
