import Foundation

/// Runs a provider's CLI with a hard timeout. Shared by the Grok and Claude providers.
public enum CLIRunner {
    struct TimedOut: Error {}

    public static let isExecutable: @Sendable (URL) -> Bool = { FileManager.default.isExecutableFile(atPath: $0.path) }

    /// First candidate that passes `fileExists` (by default: is an executable file).
    public static func locate(_ candidates: [URL], fileExists: (URL) -> Bool = isExecutable) -> URL? {
        candidates.first(where: fileExists)
    }

    /// Runs the binary, reads stdout to EOF (no pipe-buffer deadlock), and terminates it after `timeout`.
    /// The child inherits this process's environment with HOME set, plus `environment` on top.
    public static func run(
        _ executable: URL, _ args: [String], timeout: TimeInterval,
        environment: [String: String] = [:], currentDirectory: URL? = nil
    ) async throws -> (status: Int32, stdout: Data) {
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path
        env.merge(environment) { _, new in new }
        process.environment = env
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let gate = Gate()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(status: Int32, stdout: Data), Error>) in
            do { try process.run() } catch { cont.resume(throwing: error); return }
            // Whoever wins the gate resumes the continuation, so it fires exactly once even if EOF never comes.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                guard gate.claim() else { return }
                cont.resume(throwing: TimedOut())
                process.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
            DispatchQueue.global().async {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if gate.claim() { cont.resume(returning: (process.terminationStatus, data)) }
            }
        }
    }
}

private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool { lock.lock(); defer { lock.unlock() }; if claimed { return false }; claimed = true; return true }
}
