import Foundation

/// Why a fetch happens. Providers may skip work for automatic polls (rate-limit backoff, a denied
/// Keychain prompt) but should always try again when the user asks.
public enum FetchTrigger: Sendable, Equatable {
    case automatic
    case user
}

/// A source of usage data for one AI tool.
///
/// All data sources are unofficial and may break, so each provider lives in its own adapter.
/// Credentials are only read locally and sent to the provider's own endpoint — never stored or sent elsewhere.
public protocol Provider: Sendable {
    var id: ProviderID { get }
    func fetch(_ trigger: FetchTrigger) async throws -> UsageSnapshot
}

public enum ProviderError: Error, Equatable, Sendable, LocalizedError {
    case unsupportedCodexServer
    case notImplemented
    /// No credentials found; `hint` tells the user how to sign in.
    case notAuthenticated(hint: String)
    /// The user denied (or has not yet allowed) Keychain access.
    case keychainDenied
    /// The stored token has expired and only the tool itself may refresh it.
    case tokenExpired(hint: String)
    case rateLimited(until: Date?)
    /// The tool's app must be running for its usage to be read.
    case notRunning(String)
    case http(status: Int)
    case unexpectedResponse(String)

    /// Short title of the problem; `recoverySuggestion` says what to do about it.
    public var errorDescription: String? {
        switch self {
        case .unsupportedCodexServer: "Unsupported Codex server"
        case .notImplemented: "Not implemented yet"
        case .notAuthenticated: "Not signed in"
        case .keychainDenied: "Keychain access needed"
        case .tokenExpired: "Sign-in expired"
        case .rateLimited(let until):
            if let until {
                "Rate limited, retrying in \(TimeRemainingFormatter.string(until: until))"
            } else {
                "Rate limited, retrying later"
            }
        case .notRunning(let app): "\(app) is not running"
        case .http(let status): "HTTP \(status)"
        case .unexpectedResponse(let detail): "Unexpected response: \(detail)"
        }
    }

    public var recoverySuggestion: String? {
        switch self {
        case .notAuthenticated(let hint), .tokenExpired(let hint): hint
        case .keychainDenied: "Click Refresh and choose “Always Allow”."
        case .notRunning(let app): "Open \(app). Its limits update while it runs."
        case .unsupportedCodexServer: "Leftoken only supports official ChatGPT servers. Check chatgpt_base_url in config.toml."
        case .notImplemented, .rateLimited, .http, .unexpectedResponse: nil
        }
    }
}

/// Minimal HTTP abstraction so adapters can be tested without the network.
public protocol HTTPTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Stop at the first redirect, before a second request can leave the app.
final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct URLSessionTransport: HTTPTransport {
    private let session: URLSession
    private let delegate: RejectRedirects?

    public init(session: URLSession = URLSessionTransport.makeEphemeralSession(), allowRedirects: Bool = true) {
        delegate = allowRedirects ? nil : RejectRedirects()
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: delegate)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderError.unexpectedResponse("not an HTTP response")
        }
        return (data, http)
    }

    /// No cookies, no disk cache: responses may contain account details.
    public static func makeEphemeralSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        return URLSession(configuration: configuration)
    }
}

enum AppInfo {
    /// Honest User-Agent; we do not impersonate the tools we read from.
    static let userAgent = "Leftoken/0.1 (+https://github.com/3tonua/leftoken)"
}
