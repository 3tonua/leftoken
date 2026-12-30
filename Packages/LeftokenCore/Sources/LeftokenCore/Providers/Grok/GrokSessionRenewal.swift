import Foundation
import MachO

/// Share one CLI invocation across polls and provider replacements.
actor GrokSessionRenewal {
    static let shared = GrokSessionRenewal { await runModels() }

    private let run: @Sendable () async -> Void
    private var pending: Task<Void, Never>?
    private var nextAttempt = ContinuousClock.now

    init(run: @escaping @Sendable () async -> Void) {
        self.run = run
    }

    func attempt() async {
        if let pending { return await pending.value }
        guard ContinuousClock.now >= nextAttempt else { return }
        nextAttempt = .now + .seconds(600)
        let task = Task { await run() }
        pending = task
        await task.value
        pending = nil
    }

    private static let nativeCPU: cpu_type_t = {
        #if arch(arm64)
        return CPU_TYPE_ARM64
        #else
        // An x86_64 build of Leftoken may itself be running under Rosetta.
        var arm64: Int32 = 0
        var size = MemoryLayout.size(ofValue: arm64)
        let result = sysctlbyname("hw.optional.arm64", &arm64, &size, nil, 0)
        return result == 0 && arm64 == 1 ? CPU_TYPE_ARM64 : CPU_TYPE_X86_64
        #endif
    }()

    /// Inspect each candidate without launching it. A stale Intel symlink can precede a native install.
    static func nativeExecutable(in candidates: [URL], cpu: cpu_type_t = nativeCPU) -> URL? {
        for candidate in candidates {
            let url = candidate.resolvingSymlinksInPath()
            guard FileManager.default.isExecutableFile(atPath: url.path),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                  let architectures = CFBundleCopyExecutableArchitecturesForURL(url as CFURL) as? [cpu_type_t],
                  architectures.contains(cpu) else { continue }
            return url
        }
        return nil
    }

    private static func runModels() async {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [home.appendingPathComponent(".grok/bin/grok"),
                          home.appendingPathComponent(".local/bin/grok"),
                          URL(fileURLWithPath: "/opt/homebrew/bin/grok"),
                          URL(fileURLWithPath: "/usr/local/bin/grok")]
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                if let url = nativeExecutable(in: candidates) {
                    runModels(at: url)
                }
                continuation.resume()
            }
        }
    }

    private static func runModels(at url: URL) {
        let process = Process()
        process.executableURL = url
        process.arguments = ["models"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return }
        if finished.wait(timeout: .now() + 45) == .timedOut, process.isRunning {
            process.terminate()
        }
    }
}
