import Foundation

/// A changed file's diff against the last commit, parsed into lines with
/// their old and new numbers. (From Toasty's DiffDocument.swift.)

// MARK: - Lines

nonisolated struct DiffLine: Sendable, Equatable {
    enum Kind: Sendable { case context, added, removed, hunk, note }
    let kind: Kind
    /// The line's text; for a hunk, the function or section it's in.
    let text: String
    let old: Int?
    let new: Int?
}

extension GitChanges {
    /// The most of one diff the page shows: past either, it ends with a
    /// note. (A generated or minified file can be hundreds of megabytes.)
    nonisolated static let maxDiffLines = 8000
    nonisolated static let maxDiffBytes = 2_000_000

    /// The file's diff against the last commit, parsed into lines with
    /// their numbers.
    nonisolated static func diffLines(_ file: File) -> [DiffLine] {
        let root = file.root
        let result: GitResult
        if file.status == .untracked {
            result = git(["diff", "--no-index", "--no-color", "--", "/dev/null", file.path], in: root, limit: maxDiffBytes)
        } else {
            let hasHead = git(["rev-parse", "--verify", "--quiet", "HEAD"], in: root).status == 0
            var args = ["diff", "--no-color", "-M"]
            args += hasHead ? ["HEAD"] : ["--cached"]
            args += ["--"] + (file.oldPath.map { [$0] } ?? []) + [file.path]
            result = git(args, in: root, limit: maxDiffBytes)
        }
        return limited(result.text, cutShort: result.truncated)
    }

    /// The parsed diff, ending with a note when it's only the start: git's
    /// output was `cutShort` at `maxDiffBytes` (the last line is then
    /// incomplete, and left out), or it runs past `maxDiffLines`.
    nonisolated static func limited(_ text: String, cutShort: Bool) -> [DiffLine] {
        var text = Substring(text)
        if cutShort { text = text.lastIndex(of: "\n").map { text[..<$0] } ?? "" }
        let lines = parseDiff(String(text))
        let shown = Array(lines.prefix(maxDiffLines))
        let note: String
        if cutShort {
            note = shown.isEmpty ? "Too large to show" : "Too large to show in full"
        } else if lines.count > shown.count {
            let more = lines.count - shown.count
            note = more == 1 ? "1 more line" : "\(more.formatted()) more lines"
        } else {
            return lines
        }
        return shown + [DiffLine(kind: .note, text: note, old: nil, new: nil)]
    }

    nonisolated static func parseDiff(_ text: String) -> [DiffLine] {
        var lines: [DiffLine] = []
        var inHunk = false
        var old = 0, new = 0
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("@@") {
                inHunk = true
                // "@@ -12,6 +12,8 @@ func name()": the starts, and the context.
                let parts = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
                if parts.count >= 3 {
                    old = Int(parts[1].dropFirst().split(separator: ",").first ?? "") ?? 0
                    new = Int(parts[2].dropFirst().split(separator: ",").first ?? "") ?? 0
                }
                let context = line.range(of: "@@", range: line.index(line.startIndex, offsetBy: 2)..<line.endIndex)
                    .map { String(line[$0.upperBound...]).trimmingCharacters(in: .whitespaces) } ?? ""
                lines.append(DiffLine(kind: .hunk, text: context, old: nil, new: nil))
            } else if inHunk, let first = line.first, "+- ".contains(first) {
                let body = String(line.dropFirst())
                switch first {
                case "+":
                    lines.append(DiffLine(kind: .added, text: body, old: nil, new: new)); new += 1
                case "-":
                    lines.append(DiffLine(kind: .removed, text: body, old: old, new: nil)); old += 1
                default:
                    lines.append(DiffLine(kind: .context, text: body, old: old, new: new)); old += 1; new += 1
                }
            } else if line.hasPrefix("Binary files") {
                lines.append(DiffLine(kind: .note, text: "Binary file", old: nil, new: nil))
            } else if line.hasPrefix("diff --git") {
                inHunk = false
            }
        }
        while let last = lines.last, last.kind == .context, last.text.isEmpty { lines.removeLast() }
        // The first hunk's separator says nothing the numbers don't.
        if lines.first?.kind == .hunk { lines.removeFirst() }
        return lines
    }
}
