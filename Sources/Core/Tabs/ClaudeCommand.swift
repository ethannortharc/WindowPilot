import Foundation

// MARK: - ClaudeCommand

/// One question to the user's own `claude` command, with their existing login.
///
/// It runs with no tools, no MCP servers, none of the user's settings, hooks or
/// project instructions, in an empty directory, and keeps no transcript: it can
/// answer with text and do nothing else.
public final class ClaudeCommand {

    public enum Failure: Error, Equatable {
        case notInstalled
        case cancelled
        case timedOut
        case failed(String)

        public var message: String {
            switch self {
            case .notInstalled: return "Claude Code isn't installed on this Mac."
            case .cancelled: return "Cancelled."
            case .timedOut: return "Claude took too long to answer."
            case .failed(let detail): return detail.isEmpty ? "Claude couldn't answer." : "Claude couldn't answer: \(detail)"
            }
        }
    }

    private let lock = NSLock()
    private var process: Process?
    private var isCancelled = false
    private var didTimeOut = false

    public init() {}

    /// The installed command, if any. Apps started from the Dock do not get the
    /// shell's PATH, so the usual install locations are checked directly.
    public static func locate(
        home: String = NSHomeDirectory(),
        isExecutable: (String) -> Bool = FileManager.default.isExecutableFile(atPath:)
    ) -> String? {
        ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
            .first(where: isExecutable)
    }

    static func arguments(model: String, systemPrompt: String) -> [String] {
        [
            "-p", "--model", model, "--effort", "low",
            "--tools", "", "--restricted", "--strict-mcp-config", "--setting-sources", "",
            "--disable-slash-commands", "--no-session-persistence",
            "--system-prompt", systemPrompt, "--output-format", "json",
        ]
    }

    /// Ask and wait for the answer. Blocking: call off the main thread, once
    /// per instance.
    public func ask(_ prompt: String, systemPrompt: String, model: String, timeout: TimeInterval = 60) throws -> String {
        guard let executable = Self.locate() else { throw Failure.notInstalled }
        return try run(executable, prompt, systemPrompt: systemPrompt, model: model, timeout: timeout)
    }

    func run(_ executable: String, _ prompt: String, systemPrompt: String, model: String, timeout: TimeInterval) throws -> String {

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("windowpilot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = Self.arguments(model: model, systemPrompt: systemPrompt)
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("CLAUDE") }
        environment["PATH"] = [
            (executable as NSString).deletingLastPathComponent, "/opt/homebrew/bin", "/usr/local/bin",
            "/usr/bin", "/bin", "/usr/sbin", "/sbin",
        ].joined(separator: ":")
        process.environment = environment

        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice

        lock.lock()
        if isCancelled { lock.unlock(); throw Failure.cancelled }
        do { try process.run() } catch { lock.unlock(); throw Failure.failed(error.localizedDescription) }
        self.process = process
        lock.unlock()

        let watchdog = DispatchWorkItem { [self] in
            lock.lock()
            didTimeOut = true
            lock.unlock()
            Self.stop(process)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)

        // A tab list outgrows the pipe's buffer: write from another thread so a
        // process that is slow to read cannot deadlock against our read below.
        // One that has quit must fail the write, not kill this app (SIGPIPE).
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global().async {
            try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
            try? input.fileHandleForWriting.close()
        }
        let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        watchdog.cancel()

        lock.lock()
        let cancelled = isCancelled, timedOut = didTimeOut
        self.process = nil
        lock.unlock()
        if cancelled { throw Failure.cancelled }
        if timedOut { throw Failure.timedOut }
        return try Self.answer(from: data)
    }

    public func cancel() {
        lock.lock()
        defer { lock.unlock() }
        isCancelled = true
        process.map(Self.stop)
    }

    /// Ask it to quit; insist if it has not after a moment.
    private static func stop(_ process: Process) {
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    static func answer(from data: Data) throws -> String {
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.failed("")
        }
        let result = reply["result"] as? String ?? ""
        if reply["is_error"] as? Bool == true { throw Failure.failed(String(result.prefix(160))) }
        guard !result.isEmpty else { throw Failure.failed("") }
        return result
    }
}
