import Foundation

/// JSON-RPC over a newline-delimited transport, as Codex app-server and ACP
/// agents speak it: Rap's requests and their responses, the agent's own
/// requests (approvals), and its notifications. Main actor throughout.
/// `jsonrpc: "2.0"` is sent only when asked (Codex leaves it out; ACP wants it).
final class JSONRPCClient {
    let transport: AgentTransport
    private let version: Bool
    private var nextID = 1
    private var waiting: [Int: CheckedContinuation<JSONBox, Error>] = [:]

    /// The agent's notifications: method and params.
    var onNotification: ((String, JSONObject) -> Void)?
    /// The agent's requests: method, params and the id to answer with.
    var onRequest: ((String, JSONObject, Any) -> Void)?
    /// Every message as the agent wrote it (tests, recording).
    var onMessage: ((JSONObject) -> Void)?
    var onExit: ((Int32, String) -> Void)?
    /// A notification or answer that couldn't be sent, and why.
    var onWriteFailed: ((String) -> Void)?
    /// The agent's name in error messages.
    var agentName = "The agent"

    init(transport: AgentTransport, jsonrpcField: Bool = false) {
        self.transport = transport
        version = jsonrpcField
        transport.onLine = { [weak self] in self?.receive($0) }
        transport.onExit = { [weak self] status, stderr in
            guard let self else { return }
            for (_, c) in self.waiting { c.resume(throwing: AgentError.exited("\(self.agentName) stopped.")) }
            self.waiting.removeAll()
            self.onExit?(status, stderr)
        }
    }

    func request(_ method: String, _ params: JSONObject, timeout: TimeInterval = 60) async throws -> JSONObject {
        guard transport.isRunning else { throw AgentError.notRunning }
        let id = nextID
        nextID += 1
        let box: JSONBox = try await withCheckedThrowingContinuation { c in
            waiting[id] = c
            write(["id": id, "method": method, "params": params]) { [weak self] error in
                guard let self else { return }
                self.waiting.removeValue(forKey: id)?.resume(throwing: AgentError.exited(self.notSent(error)))
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                MainActor.assumeIsolated {
                    self?.waiting.removeValue(forKey: id)?.resume(throwing: AgentError.timedOut(method))
                }
            }
        }
        return box.value
    }

    func notify(_ method: String, _ params: JSONObject = [:]) { send(["method": method, "params": params]) }

    func respond(to id: Any, result: JSONObject) { send(["id": id, "result": result]) }

    func respond(to id: Any, errorCode: Int, message: String) {
        send(["id": id, "error": ["code": errorCode, "message": message]])
    }

    /// A notification or answer that couldn't be sent goes to `onWriteFailed`
    /// (a request's failure is thrown to its caller instead).
    private func send(_ m: JSONObject) {
        write(m) { [weak self] error in
            guard let self, self.transport.isRunning else { return }
            self.onWriteFailed?(self.notSent(error))
        }
    }

    /// Sends `m`; `ifFails` (later, on the main actor) if it can't be.
    private func write(_ m: JSONObject, ifFails: @escaping (Error) -> Void) {
        var m = m
        if version { m["jsonrpc"] = "2.0" }
        guard let data = try? JSONSerialization.data(withJSONObject: m) else { return }
        transport.write(data, ifFails: ifFails)
    }

    private func notSent(_ error: Error) -> String {
        "Couldn’t send to \(agentName): \(error.localizedDescription)."
    }

    private func receive(_ line: Data) {
        guard let m = try? JSONSerialization.jsonObject(with: line) as? JSONObject else { return }
        onMessage?(m)
        let method = m["method"] as? String
        if method == nil, let id = m["id"] as? Int {
            guard let c = waiting.removeValue(forKey: id) else { return }
            if let error = m["error"] as? JSONObject {
                c.resume(throwing: AgentError.refused(error["message"] as? String ?? "\(agentName) refused the request."))
            } else {
                c.resume(returning: JSONBox(value: m["result"] as? JSONObject ?? [:]))
            }
            return
        }
        guard let method else { return }
        let params = m["params"] as? JSONObject ?? [:]
        if let id = m["id"] {
            onRequest?(method, params, id)
        } else {
            onNotification?(method, params)
        }
    }
}
