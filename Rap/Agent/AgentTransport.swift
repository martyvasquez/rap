import Foundation

/// Newline-delimited JSON to and from an agent process. Callbacks arrive on
/// the main actor. Tests replace it with a scripted one.
protocol AgentTransport: AnyObject {
    var onLine: ((Data) -> Void)? { get set }
    var onExit: ((_ status: Int32, _ stderr: String) -> Void)? { get set }
    var isRunning: Bool { get }
    func start() throws
    /// Sends one line. Throws when it can't be delivered: the agent has
    /// stopped, or no longer reads its input.
    func write(_ line: Data) throws
    func closeInput()
    func signal(_ sig: Int32)
}

/// The real thing: a child process with stdin, stdout and stderr pipes.
final class ProcessTransport: AgentTransport {
    var onLine: ((Data) -> Void)?
    var onExit: ((Int32, String) -> Void)?

    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private var buffer = Data()
    private var stderrTail: [String] = []
    private var recorder: FileHandle?

    init(executable: String, arguments: [String], environment: [String: String], cwd: String) {
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: FileManager.default.fileExists(atPath: cwd) ? cwd : NSHomeDirectory())
        process.standardInput = input
        // A write after the agent closed its input fails (EPIPE) instead of
        // raising SIGPIPE, which would end Rap.
        input.fileHandleForWriting.ignoreBrokenPipe()
        process.standardOutput = output
        process.standardError = errors
        #if DEBUG
        // Record what Claude Code writes, for replay tests:
        // defaults write com.martyvasquez.rap.debug RapRecordDir /path/to/dir
        if let dir = UserDefaults.standard.string(forKey: "RapRecordDir") {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("session-\(Int(Date().timeIntervalSince1970)).jsonl")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            recorder = try? FileHandle(forWritingTo: url)
        }
        #endif
    }

    var isRunning: Bool { process.isRunning }

    /// For tests: a closed reader gives an error, not SIGPIPE.
    var inputIgnoresBrokenPipe: Bool { input.fileHandleForWriting.ignoresBrokenPipe }

    func start() throws {
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receive(data) } }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receiveStderr(data) } }
        }
        process.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            // After the last output has been delivered.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.didExit(status) } }
        }
        try process.run()
    }

    func write(_ line: Data) throws {
        guard process.isRunning else { throw TransportError.notRunning }
        do {
            try input.fileHandleForWriting.write(contentsOf: line + Data([0x0A]))
        } catch {
            throw TransportError.inputClosed
        }
    }

    func closeInput() { try? input.fileHandleForWriting.close() }

    func signal(_ sig: Int32) {
        if process.isRunning { kill(process.processIdentifier, sig) }
    }

    /// A line ends at "\n" only (JSON allows U+2028 inside a string).
    private func receive(_ data: Data) {
        try? recorder?.write(contentsOf: data)
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<nl]
            buffer.removeSubrange(buffer.startIndex...nl)
            if !line.isEmpty { onLine?(Data(line)) }
        }
    }

    private func receiveStderr(_ data: Data) {
        stderrTail.append(contentsOf: String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
        if stderrTail.count > 40 { stderrTail.removeFirst(stderrTail.count - 40) }
    }

    private func didExit(_ status: Int32) {
        try? recorder?.close()
        recorder = nil
        onExit?(status, stderrTail.joined(separator: "\n"))
    }
}

/// Why a line couldn't be sent to an agent.
enum TransportError: LocalizedError {
    case notRunning
    case inputClosed

    var errorDescription: String? {
        switch self {
        case .notRunning: "it has stopped"
        case .inputClosed: "it no longer reads what Rap sends"
        }
    }
}

extension FileHandle {
    /// Writes to this handle fail with EPIPE once the reader is gone,
    /// rather than raising SIGPIPE (which ends the process by default).
    nonisolated func ignoreBrokenPipe() {
        _ = fcntl(fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    /// Whether `ignoreBrokenPipe()` is in effect.
    nonisolated var ignoresBrokenPipe: Bool { fcntl(fileDescriptor, F_GETNOSIGPIPE) == 1 }
}
