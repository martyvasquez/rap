import Foundation

/// Changing an agent's own default permission mode, in its user-level
/// settings, so it holds in every project, in Rap and in a terminal
/// (Settings ▸ Agents). Careful with a file the agent also writes: read
/// just before writing, change only that setting, keep a backup
/// (`<file>.rap-backup`), write atomically, and the caller reads it back.
enum AgentSettingsFile {
    enum Failure: LocalizedError {
        case unreadable(String)
        var errorDescription: String? {
            switch self { case .unreadable(let why): why }
        }
    }

    // MARK: Claude Code: permissions.defaultMode in settings.json

    /// Sets (or, nil, removes) `permissions.defaultMode`. When the key is
    /// already there, only its value changes in the text (the file keeps its
    /// layout); otherwise the JSON is rewritten (same content, re-indented).
    static func setClaudeDefaultMode(_ mode: String?, file: String) throws {
        let fm = FileManager.default
        let text = fm.fileExists(atPath: file) ? try String(contentsOfFile: file, encoding: .utf8) : "{}"
        guard var json = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
            throw Failure.unreadable("\((file as NSString).abbreviatingWithTildeInPath) isn’t valid JSON, so Rap left it alone. Fix it, or change the mode there.")
        }
        let pattern = #""defaultMode"\s*:\s*"[^"]*""#
        let matches = (try? NSRegularExpression(pattern: pattern))?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
        var out: String
        if let mode, matches.count == 1, let r = Range(matches[0].range, in: text) {
            out = text.replacingCharacters(in: r, with: "\"defaultMode\": \"\(mode)\"")
        } else {
            var permissions = json["permissions"] as? [String: Any] ?? [:]
            permissions["defaultMode"] = mode
            json["permissions"] = permissions.isEmpty ? nil : permissions
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            out = String(decoding: data, as: UTF8.self) + "\n"
        }
        try write(out, to: file, previous: fm.fileExists(atPath: file) ? text : nil)
    }

    // MARK: Codex: approval_policy and sandbox_mode at config.toml's top level

    /// Sets (or, nil, removes) the two top-level keys, line by line: only
    /// lines before the first `[table]` are touched.
    static func setCodexDefault(approval: String?, sandbox: String?, file: String) throws {
        let fm = FileManager.default
        let text = fm.fileExists(atPath: file) ? try String(contentsOfFile: file, encoding: .utf8) : ""
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        let tableStart = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
        func key(_ line: String) -> String? {
            let t = line.trimmingCharacters(in: .whitespaces)
            guard !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { return nil }
            return t[..<eq].trimmingCharacters(in: .whitespaces)
        }
        var top = Array(lines[..<tableStart])
        let rest = Array(lines[tableStart...])
        for (name, value) in [("approval_policy", approval), ("sandbox_mode", sandbox)] {
            if let i = top.firstIndex(where: { key($0) == name }) {
                if let value { top[i] = "\(name) = \"\(value)\"" } else { top.remove(at: i) }
            } else if let value {
                // After the top-level keys already there (or at the very top).
                let at = (top.lastIndex { key($0) != nil }).map { $0 + 1 } ?? 0
                top.insert("\(name) = \"\(value)\"", at: at)
            }
        }
        // A blank line before the tables, as config.toml has them.
        if !rest.isEmpty, let last = top.last, !last.trimmingCharacters(in: .whitespaces).isEmpty { top.append("") }
        let out = (top + rest).joined(separator: "\n") + "\n"
        try write(out, to: file, previous: fm.fileExists(atPath: file) ? text : nil)
    }

    // MARK: Writing

    private static func write(_ text: String, to file: String, previous: String?) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if let previous { try previous.write(toFile: file + ".rap-backup", atomically: true, encoding: .utf8) }
        try text.write(toFile: file, atomically: true, encoding: .utf8)
    }
}
