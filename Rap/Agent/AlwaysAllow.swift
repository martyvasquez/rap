import Foundation

extension PermissionRequest {
    /// Claude Code's "always allow" for a request, from the rules it suggests
    /// (`permission_suggestions`): one plain pick, answered by allowing with
    /// those rules. Worded here once, for the card on the Mac and for a device
    /// on the link (RequestCard.swift, RemoteAnswers.swift).
    struct AlwaysAllow {
        /// "Always allow", or "Allow all edits this session".
        var title: String
        /// What and where, beside the title: "git push in rap". All of what's allowed: an
        /// approval doesn't hide part of it. (Past `longestAlwaysAllow` characters it ends in "…", so
        /// it shows that it was shortened; it used to stop at 60 with no sign, partway
        /// through a path.)
        var code: String?
        var detail: String
        /// The whole of it on one line, for a list that shows only labels:
        /// "Always allow git push in rap", "Always allow everywhere".
        var label: String
    }

    /// The most of what's allowed that's shown: several long paths, not a page.
    static let longestAlwaysAllow = 300

    /// Nil when Claude Code suggests no rule (or for another provider, whose
    /// own choices say it).
    func alwaysAllow(projectName: String) -> AlwaysAllow? {
        guard !suggestions.isEmpty else { return nil }
        var what: [String] = []
        var destination = "this session"
        var mode: String?
        for s in suggestions {
            switch s["type"] as? String {
            case "addRules", "replaceRules":
                for r in s["rules"] as? [JSONObject] ?? [] {
                    let content = (r["ruleContent"] as? String).map { $0.replacingOccurrences(of: ":*", with: "") }
                    what.append(content ?? (r["toolName"] as? String ?? ""))
                }
            case "setMode": mode = s["mode"] as? String
            case "addDirectories":
                what += (s["directories"] as? [String] ?? []).map { ($0 as NSString).abbreviatingWithTildeInPath }
            default: break
            }
            switch s["destination"] as? String {
            case "localSettings", "projectSettings": destination = "in \(projectName)"
            case "userSettings": destination = "everywhere"
            default: break
            }
        }
        if mode == "acceptEdits" {
            return AlwaysAllow(title: "Allow all edits this session", code: nil,
                               detail: "Edits won’t ask again until you change the mode.", label: "Allow all edits this session")
        }
        let joined = what.filter { !$0.isEmpty }.joined(separator: ", ")
        let detail = destination == "this session" ? "You won’t be asked again this session."
            : destination == "everywhere" ? "You won’t be asked again in any project." : "You won’t be asked again in this project."
        let shown = joined.count > Self.longestAlwaysAllow ? String(joined.prefix(Self.longestAlwaysAllow)) + "…" : joined
        let code = joined.isEmpty ? nil : shown + " " + destination
        return AlwaysAllow(title: "Always allow", code: code, detail: detail, label: "Always allow " + (code ?? destination))
    }
}
