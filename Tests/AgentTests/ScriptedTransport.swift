import Foundation

/// A transport with no process: the test feeds Claude Code's side and reads
/// what the session wrote. Control requests can be answered automatically.
final class ScriptedTransport: AgentTransport {
    var onLine: ((Data) -> Void)?
    var onExit: ((Int32, String) -> Void)?
    private(set) var isRunning = false
    private(set) var written: [JSONObject] = []
    private(set) var signals: [Int32] = []
    private(set) var inputClosed = false

    /// Answers to our control requests, by subtype: the `response` body.
    var answers: [String: JSONObject] = [:]
    /// Subtypes answered with an error instead.
    var refusals: [String: String] = [:]
    /// Answers to JSON-RPC requests (Codex app-server), by method: the `result`.
    var rpcAnswers: [String: JSONObject] = [:]

    func start() throws { isRunning = true }

    /// Writes fail as a closed pipe would (the agent stopped reading).
    var failWrites = false

    func write(_ line: Data, ifFails: @escaping (Error) -> Void) {
        if failWrites {
            // Reported later, as the real transport does.
            DispatchQueue.main.async { MainActor.assumeIsolated { ifFails(TransportError.inputClosed) } }
            return
        }
        guard let obj = try? JSONSerialization.jsonObject(with: line) as? JSONObject else { return }
        written.append(obj)
        if let method = obj["method"] as? String, let id = obj["id"], let result = rpcAnswers[method] {
            feed(["id": id, "result": result])
            return
        }
        guard obj["type"] as? String == "control_request", let id = obj["request_id"] as? String,
              let subtype = (obj["request"] as? JSONObject)?["subtype"] as? String else { return }
        if let error = refusals[subtype] {
            feed(["type": "control_response", "response": ["subtype": "error", "request_id": id, "error": error]])
        } else if let body = answers[subtype] {
            feed(["type": "control_response", "response": ["subtype": "success", "request_id": id, "response": body]])
        }
    }

    func closeInput() { inputClosed = true }
    func signal(_ sig: Int32) { signals.append(sig) }

    /// Claude Code writes `obj`.
    func feed(_ obj: JSONObject) {
        let data = try! JSONSerialization.data(withJSONObject: obj)
        // Delivered later, as a real pipe would.
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onLine?(data) } }
    }

    func exit(_ status: Int32, stderr: String = "") {
        isRunning = false
        DispatchQueue.main.async { MainActor.assumeIsolated { self.onExit?(status, stderr) } }
    }

    /// Control responses the session wrote (answers to Claude Code).
    var responses: [JSONObject] {
        written.filter { $0["type"] as? String == "control_response" }.compactMap { $0["response"] as? JSONObject }
    }
}

/// Lets queued main-queue work (fed lines) run.
func settle() async {
    for _ in 0..<5 { await Task.yield(); try? await Task.sleep(nanoseconds: 5_000_000) }
}
