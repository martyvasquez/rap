import Foundation
import os

/// Newline-delimited JSON to and from an agent process. Callbacks arrive on
/// the main actor. Tests replace it with a scripted one.
protocol AgentTransport: AnyObject {
    var onLine: ((Data) -> Void)? { get set }
    var onExit: ((_ status: Int32, _ stderr: String) -> Void)? { get set }
    var isRunning: Bool { get }
    func start() throws
    /// Sends one line, after any sent before it, without waiting for the
    /// agent to read it. If it can't be delivered (the agent has stopped,
    /// no longer reads its input, or has too much unread), `ifFails` is
    /// called later, on the main actor.
    func write(_ line: Data, ifFails: @escaping (Error) -> Void)
    func closeInput()
    func signal(_ sig: Int32)
}

/// The real thing: a child process with stdin, stdout and stderr pipes.
///
/// Nothing here blocks the main thread. Writes go out in order on a queue
/// of their own: an agent that stops reading holds up that queue, not
/// Rap. Output is split into lines as it arrives, off the main thread, and
/// delivered in order. The exit is reported only once the process has
/// ended and both its output and its errors have been read to the end (or
/// `endGrace` after the process ended, if a process it started still
/// holds them open), so its last reply and last error line aren't lost.
final class ProcessTransport: AgentTransport {
    var onLine: ((Data) -> Void)?
    var onExit: ((Int32, String) -> Void)?

    private let process = Process()
    private let input = Pipe(), output = Pipe(), errors = Pipe()
    private var stderrTail: [String] = []
    private var recorder: FileHandle?

    // Writing: one queue, in order. Main-actor state.
    private let writer = DispatchQueue(label: "rap.agent.stdin", qos: .userInitiated)
    /// Bytes handed to the queue and not yet written.
    private var queuedBytes = 0
    /// Past this much unread, writes fail: the agent isn't reading.
    let maxQueuedBytes: Int
    /// A write failed: the agent closed its input; later ones fail at once.
    private var inputBroken = false
    /// Rap closed the input (stopping the agent): nothing more is sent.
    private var inputClosing = false
    private var nextWrite = 0
    private var failureHandlers: [Int: (Error) -> Void] = [:]

    // The end: the process's exit, and the end of each stream.
    private var exitStatus: Int32?
    private var outputEnded = false, errorsEnded = false, finished = false
    /// How long to wait for the streams once the process has ended.
    let endGrace: TimeInterval

    init(executable: String, arguments: [String], environment: [String: String], cwd: String,
         maxQueuedBytes: Int = 64 << 20, endGrace: TimeInterval = 2) {
        self.maxQueuedBytes = maxQueuedBytes
        self.endGrace = endGrace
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
        // Lines are split here, off the main thread (one handler call at a time).
        let framer = OSAllocatedUnfairLock(initialState: LineFramer())
        let recorder = recorder
        output.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                let rest = framer.withLock { $0.finish() }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.outputDidEnd(rest) } }
                return
            }
            try? recorder?.write(contentsOf: data)
            let lines = framer.withLock { $0.append(data) }
            if !lines.isEmpty {
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.deliver(lines) } }
            }
        }
        errors.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            if data.isEmpty {
                h.readabilityHandler = nil
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.errorsDidEnd() } }
                return
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.receiveStderr(data) } }
        }
        process.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.processDidEnd(status) } }
        }
        try process.run()
    }

    // MARK: Writing

    func write(_ line: Data, ifFails: @escaping (Error) -> Void) {
        // Rap closed the input to stop the agent: what's left is dropped.
        if inputClosing { return }
        let id = nextWrite
        nextWrite += 1
        failureHandlers[id] = ifFails
        let data = line + Data([0x0A])
        let refused: TransportError? = !process.isRunning ? .notRunning
            : inputBroken ? .inputClosed
            : queuedBytes + data.count > maxQueuedBytes ? .backedUp : nil
        if let refused {
            // Reported later, as every failure is, never while the caller is still in write.
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.wrote(id, bytes: 0, failure: refused) } }
            return
        }
        queuedBytes += data.count
        let handle = input.fileHandleForWriting
        writer.async { [weak self] in
            var failure: TransportError?
            do { try handle.write(contentsOf: data) } catch { failure = .inputClosed }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.wrote(id, bytes: data.count, failure: failure) } }
        }
    }

    private func wrote(_ id: Int, bytes: Int, failure: TransportError?) {
        queuedBytes -= bytes
        let ifFails = failureHandlers.removeValue(forKey: id)
        guard let failure else { return }
        if failure == .inputClosed { inputBroken = true }
        ifFails?(failure)
    }

    /// Closes the agent's input once what's queued has been written.
    func closeInput() {
        guard !inputClosing else { return }
        inputClosing = true
        let handle = input.fileHandleForWriting
        writer.async { try? handle.close() }
    }

    func signal(_ sig: Int32) {
        if process.isRunning { kill(process.processIdentifier, sig) }
    }

    // MARK: Reading

    private func deliver(_ lines: [Data]) {
        guard !finished else { return }
        for line in lines { onLine?(line) }
    }

    private func receiveStderr(_ data: Data) {
        stderrTail.append(contentsOf: String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
        if stderrTail.count > 40 { stderrTail.removeFirst(stderrTail.count - 40) }
    }

    // MARK: The end

    private func outputDidEnd(_ rest: Data?) {
        if let rest { deliver([rest]) }
        outputEnded = true
        finishIfDone()
    }

    private func errorsDidEnd() {
        errorsEnded = true
        finishIfDone()
    }

    private func processDidEnd(_ status: Int32) {
        exitStatus = status
        finishIfDone()
        guard !finished else { return }
        // A process it started may hold the streams open: don't wait for good.
        DispatchQueue.main.asyncAfter(deadline: .now() + endGrace) { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
    }

    private func finishIfDone() {
        if exitStatus != nil, outputEnded, errorsEnded { finish() }
    }

    private func finish() {
        guard !finished, let status = exitStatus else { return }
        finished = true
        output.fileHandleForReading.readabilityHandler = nil
        errors.fileHandleForReading.readabilityHandler = nil
        try? recorder?.close()
        recorder = nil
        onExit?(status, stderrTail.joined(separator: "\n"))
    }
}

/// Splits a byte stream into lines. A line ends at "\n" only (JSON allows
/// U+2028 inside a string); empty lines are skipped. It remembers how far
/// it has looked, so a long line arriving in many pieces is searched once,
/// and drops what it has handed out once per piece, not once per line.
nonisolated struct LineFramer: Sendable {
    private var buffer = Data()
    /// Bytes of `buffer` already searched for a newline.
    private var scanned = 0

    /// Adds `data`; returns the lines it completes.
    mutating func append(_ data: Data) -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        var lineStart = 0
        let found: [Int] = buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return [] }
            var hits: [Int] = []
            var i = scanned
            while i < raw.count, let hit = memchr(base + i, 0x0A, raw.count - i) {
                let at = base.distance(to: hit)
                hits.append(at)
                i = at + 1
            }
            return hits
        }
        for nl in found {
            if nl > lineStart { lines.append(buffer.subdata(in: lineStart..<nl)) }
            lineStart = nl + 1
        }
        if lineStart > 0 {
            buffer = buffer.subdata(in: lineStart..<buffer.count)
        }
        scanned = buffer.count
        return lines
    }

    /// The end of the stream: a last line with no newline, if any.
    mutating func finish() -> Data? {
        defer { buffer = Data(); scanned = 0 }
        return buffer.isEmpty ? nil : buffer
    }
}

/// Why a line couldn't be sent to an agent.
nonisolated enum TransportError: LocalizedError, Sendable {
    case notRunning
    case inputClosed
    /// Too much sent and not yet read: the agent isn't reading.
    case backedUp

    var errorDescription: String? {
        switch self {
        case .notRunning: "it has stopped"
        case .inputClosed: "it no longer reads what Rap sends"
        case .backedUp: "it isn’t reading what Rap sends"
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
