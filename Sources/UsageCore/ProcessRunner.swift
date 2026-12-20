import Foundation

public enum ProcessRunnerError: Error, Equatable {
    case launchFailed(String)
    case timedOut
}

/// Runs a CLI, optionally feeding stdin, and collects stdout until `isComplete` says the
/// output is sufficient, the process exits, or the timeout passes. stderr is discarded.
public enum ProcessRunner {
    public static func run(executable: URL, arguments: [String], stdin: Data? = nil, timeout: TimeInterval,
                           isComplete: (@Sendable (Data) -> Bool)? = nil) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let outPipe = Pipe(), inPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = inPipe

        let lock = NSLock()
        var buffer = Data()
        var completedEarly = false
        let done = DispatchSemaphore(value: 0)

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            lock.lock()
            defer { lock.unlock() }
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                done.signal()
                return
            }
            buffer.append(chunk)
            if !completedEarly, let isComplete, isComplete(buffer) {
                completedEarly = true
                done.signal()
            }
        }

        do { try process.run() } catch { throw ProcessRunnerError.launchFailed(error.localizedDescription) }
        if let stdin { try? inPipe.fileHandleForWriting.write(contentsOf: stdin) }
        if isComplete == nil { try? inPipe.fileHandleForWriting.close() }

        let waited = done.wait(timeout: .now() + timeout)
        outPipe.fileHandleForReading.readabilityHandler = nil
        try? inPipe.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }

        lock.lock()
        defer { lock.unlock() }
        if waited == .timedOut { throw ProcessRunnerError.timedOut }
        return buffer
    }

    /// Finds an official CLI by name. GUI apps get a minimal PATH, so common install dirs are checked too.
    public static func locate(_ name: String, overrideEnv: String) -> URL? {
        let env = ProcessInfo.processInfo.environment
        var candidates: [String] = []
        if let override = env[overrideEnv], !override.isEmpty { candidates.append(override) }
        let home = NSHomeDirectory()
        let dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.local/bin", "\(home)/bin"]
        candidates += dirs.map { "\($0)/\(name)" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }
}
