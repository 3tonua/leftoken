import Darwin
import Foundation

/// A running Antigravity language server we can talk to on 127.0.0.1.
struct AntigravityServer: Sendable, Equatable {
    var pid: pid_t
    var csrfToken: String
    var ports: [Int]

    /// Newer launchers pass the token in the environment instead of argv.
    static let csrfEnvironmentName = "ANTIGRAVITY_SERVER_CSRF_TOKEN"

    /// Finds the language server started by the Antigravity app (current user only).
    /// Throws `.notRunning` if there is none.
    static func locate() throws -> AntigravityServer {
        var foundWithoutToken = false
        for pid in DarwinProcesses.allPIDs() {
            guard let path = DarwinProcesses.executablePath(pid), isCandidate(executablePath: path),
                  DarwinProcesses.isOwnedByCurrentUser(pid),
                  let args = DarwinProcesses.procArgs(pid),
                  isAntigravityLanguageServer(executablePath: path, arguments: args.arguments)
            else { continue }
            guard let token = csrfToken(args) else {
                foundWithoutToken = true
                continue
            }
            let ports = DarwinProcesses.listeningTCPPorts(pid)
            guard !ports.isEmpty else { continue }
            return AntigravityServer(pid: pid, csrfToken: token, ports: ports)
        }
        if foundWithoutToken {
            throw ProviderError.unexpectedResponse("Antigravity's server token was not found")
        }
        throw ProviderError.notRunning(AntigravityProvider.appName)
    }

    /// Cheap filter on the executable path before reading a process's arguments.
    static func isCandidate(executablePath: String) -> Bool {
        let name = (executablePath as NSString).lastPathComponent.lowercased()
        return name.hasPrefix("language_server") || name.hasPrefix("language-server")
    }

    /// `…/Antigravity.app/Contents/Resources/bin/language_server --app_data_dir antigravity …`
    /// (older builds: `language_server_macos_arm`, sometimes under an extensions folder).
    static func isAntigravityLanguageServer(executablePath: String, arguments: [String]) -> Bool {
        let path = executablePath.lowercased()
        if path.contains("antigravity") { return true }
        let joined = arguments.joined(separator: " ").lowercased()
        return joined.contains("--app_data_dir antigravity") || joined.contains("--app_data_dir=antigravity")
            || joined.contains("--override_ide_name antigravity")
    }

    static func csrfToken(_ args: DarwinProcesses.ProcArgs) -> String? {
        if let token = flagValue("--csrf_token", in: args.arguments), !token.isEmpty { return token }
        if let token = args.environment[csrfEnvironmentName]?.trimmingCharacters(in: .whitespaces), !token.isEmpty {
            return token
        }
        return nil
    }

    /// Value of `--flag value` or `--flag=value`.
    static func flagValue(_ flag: String, in arguments: [String]) -> String? {
        for (index, argument) in arguments.enumerated() {
            if argument == flag, index + 1 < arguments.count { return arguments[index + 1] }
            if argument.hasPrefix(flag + "=") { return String(argument.dropFirst(flag.count + 1)) }
        }
        return nil
    }
}

/// Loopback only, without proxies or redirects. Older servers use self-signed HTTPS.
/// The certificate is accepted only for 127.0.0.1, never for any other host.
final class LocalhostTransport: HTTPTransport {
    private let transport: URLSessionTransport

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.connectionProxyDictionary = [:]
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 10
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: LocalhostTrust(), delegateQueue: nil)
        transport = URLSessionTransport(session: session, allowRedirects: false)
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, url.host == "127.0.0.1", url.scheme == "https" || url.scheme == "http" else {
            throw ProviderError.unexpectedResponse("refusing non-local request")
        }
        return try await transport.data(for: request)
    }
}

private final class LocalhostTrust: NSObject, URLSessionDelegate {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.host == "127.0.0.1", let trust = space.serverTrust
        else { return (.performDefaultHandling, nil) }
        return (.useCredential, URLCredential(trust: trust))
    }
}
