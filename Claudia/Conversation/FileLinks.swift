import Foundation

/// File paths in Claude's text, so they can be clicked: `Claudia/App/x.swift`,
/// `~/.claude.json`, `/Users/…/file:42`. Only paths that exist (relative ones
/// from the project's folder) count, so ordinary words never become links.
enum FileLinks {
    /// Each path found in `text`, by its range (UTF-16, for NSString), and the file.
    static func find(in text: String, root: String?,
                     exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [(NSRange, URL)] {
        let ns = text as NSString
        var found: [(NSRange, URL)] = []
        // Runs of characters a path can have; quotes, brackets and spaces end one.
        guard let words = try? NSRegularExpression(pattern: #"[^\s"'`()\[\]<>{},;|]+"#) else { return [] }
        for match in words.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var range = match.range
            var word = ns.substring(with: range)
            // Sentence punctuation after a path isn't part of it.
            while let last = word.last, ".:!?".contains(last) {
                word.removeLast()
                range.length -= 1
            }
            guard looksLikePath(word), let path = resolve(word, root: root), exists(path) else { continue }
            found.append((range, URL(fileURLWithPath: path)))
        }
        return found
    }

    /// Has a slash, or is a file name with an extension (`Theme.swift`).
    static func looksLikePath(_ word: String) -> Bool {
        guard word.count >= 2, word.count < 400, !word.contains("://") else { return false }
        if word.contains("/") { return true }
        return word.range(of: #"^[A-Za-z0-9_@+-][A-Za-z0-9_@.+-]*\.[A-Za-z0-9]{1,8}$"#, options: .regularExpression) != nil
    }

    /// The absolute path a word names: `~` expanded, relative ones from
    /// `root`, a `:line` or `:line:column` suffix dropped.
    static func resolve(_ word: String, root: String?) -> String? {
        var w = word
        if let r = w.range(of: #"(:\d+){1,2}$"#, options: .regularExpression) { w.removeSubrange(r) }
        if w.hasPrefix("~") { return (w as NSString).expandingTildeInPath }
        if w.hasPrefix("/") { return w }
        guard let root else { return nil }
        return (root as NSString).appendingPathComponent(w)
    }
}
