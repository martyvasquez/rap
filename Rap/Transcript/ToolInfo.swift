import Foundation

/// How a tool call reads in one line: `Bash(git push origin main)`.
enum ToolInfo {
    static func displayName(_ tool: String) -> String {
        if tool.hasPrefix("mcp__") {
            let parts = tool.dropFirst(5).split(separator: "_", omittingEmptySubsequences: true)
            // mcp__server__tool: "server: tool"
            let pieces = tool.dropFirst(5).components(separatedBy: "__")
            if pieces.count >= 2 { return "\(pieces[0]): \(pieces[1...].joined(separator: " "))" }
            return parts.joined(separator: " ")
        }
        return tool
    }

    /// The call's main argument, shortened (paths relative to `cwd`).
    static func argument(_ tool: String, _ input: JSONObject, cwd: String) -> String {
        func path(_ key: String) -> String? {
            guard let p = input[key] as? String else { return nil }
            if p.hasPrefix(cwd + "/") { return String(p.dropFirst(cwd.count + 1)) }
            return (p as NSString).abbreviatingWithTildeInPath
        }
        switch tool {
        case "Bash": return firstLine(input["command"] as? String ?? "")
        case "Read", "Write", "Edit", "MultiEdit", "NotebookEdit": return path("file_path") ?? path("notebook_path") ?? ""
        case "Grep": return input["pattern"] as? String ?? ""
        case "Glob": return input["pattern"] as? String ?? ""
        case "WebFetch": return input["url"] as? String ?? ""
        case "WebSearch": return input["query"] as? String ?? ""
        case "Task", "Agent": return input["description"] as? String ?? ""
        case "Skill": return input["skill"] as? String ?? ""
        case "TodoWrite": return ""
        default:
            for key in ["description", "file_path", "path", "url", "query", "command", "name"] {
                if let s = input[key] as? String { return firstLine(s) }
            }
            return ""
        }
    }

    static func line(_ tool: String, _ input: JSONObject, cwd: String) -> String {
        if tool == "TodoWrite" { return "Updated the to-do list" }
        let arg = argument(tool, input, cwd: cwd)
        return arg.isEmpty ? displayName(tool) : "\(displayName(tool))(\(arg))"
    }

    private static func firstLine(_ s: String) -> String {
        let line = s.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        return line.count > 120 ? String(line.prefix(120)) + "…" : line
    }

    /// The tool's result for the expanded step: the first lines.
    static func resultPreview(_ text: String, lines: Int = 8) -> String {
        let all = text.split(separator: "\n", omittingEmptySubsequences: false)
        let head = all.prefix(lines).joined(separator: "\n")
        return all.count > lines ? head + "\n… \(all.count - lines) more lines" : head
    }
}
