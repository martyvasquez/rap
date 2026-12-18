import Foundation

/// "Message drafted by Claude": a commit message from the changes, by a
/// one-off `claude -p` on Haiku with no tools, no hooks, no MCP servers and
/// nothing saved, so it runs nothing of the project's and leaves no session.
extension GitChanges {
    /// What the commit would take, for knowing whether a draft still
    /// describes it: the scope and each file going in, by its staged
    /// content (the index's blob) when only staged changes go in, else by
    /// its line counts. Staging something, or restaging it, is a new draft;
    /// unstaged edits that Commit Staged leaves out are not.
    var fingerprint: String {
        let scope = commitScope
        return "\(scope)|" + committing.map { f in
            let what = scope == .staged ? (f.indexHash ?? "") : "+\(f.added ?? -1)-\(f.removed ?? -1)"
            return "\(f.status.rawValue)\(f.oldPath ?? "")>\(f.path)\u{0}\(what)"
        }.joined(separator: "|")
    }

    /// Drafts a message for the current changes, unless one was already
    /// drafted for exactly these or the user has typed their own.
    func draftMessage(force: Bool = false) {
        guard let root, !files.isEmpty else { return }
        let print = fingerprint
        // An untouched draft for other changes would read as this commit's
        // message: cleared at once, even while a draft is under way (Draft
        // Again keeps the old one up as it works). Typed text is never cleared.
        if messageIsDraft, draftedFor != print { message = ""; messageIsDraft = false; draftedFor = nil }
        guard !drafting else { return }
        if !force {
            guard draftedFor != print else { return }
            guard message.isEmpty || messageIsDraft else { return }
        }
        drafting = true
        draftError = nil
        let files = committing
        let staged = commitScope == .staged
        if let draftOverride {
            Task { finishDraft(await draftOverride(root, files, staged), for: print) }
            return
        }
        ClaudeEnvironment.resolve { [weak self] env in
            guard let self else { return }
            guard let claude = env.claude else {
                self.finishDraft(.failure(AgentError.notInstalled), for: print)
                return
            }
            Task {
                let result = await Task.detached(priority: .userInitiated) {
                    Self.draft(root: root, files: files, staged: staged, claude: claude, env: env.variables)
                }.value
                self.finishDraft(result, for: print)
            }
        }
    }

    /// A draft is back. If what the commit takes changed while it was
    /// drafted (something staged, a file added), it describes something
    /// else: dropped, and drafted again for what's there now (unless the
    /// user has typed their own message meanwhile).
    private func finishDraft(_ result: Result<String, Error>, for print: String) {
        drafting = false
        guard fingerprint == print else {
            draftMessage()
            return
        }
        switch result {
        case .success(let text):
            // Not if the user started typing while it drafted.
            guard message.isEmpty || messageIsDraft else { return }
            message = text
            messageIsDraft = true
            draftedFor = print
        case .failure(let error):
            draftError = error.localizedDescription
        }
    }

    nonisolated static let draftSystemPrompt = """
        You write git commit messages. Reply with the message only: one line, \
        at most 72 characters, no quotes, no trailing period, no prefix like \
        "feat:" unless the recent subjects use one. Say what the change does, \
        in the imperative mood. Match the style of the recent commit subjects.
        """

    /// What Claude is asked to describe: the files a commit takes and
    /// their diff. `staged`: only what's staged (`git diff --cached`), as
    /// the commit will be; else every change against HEAD, and the start
    /// of each new file.
    nonisolated static func draftPrompt(root: String, files: [File], staged: Bool) -> String {
        let hasHead = git(["rev-parse", "--verify", "--quiet", "HEAD"], in: root).status == 0
        let diff = staged ? git(["diff", "--cached", "--no-color", "-M"], in: root, limit: 40_000).text
            : hasHead ? git(["diff", "HEAD", "--no-color", "-M"], in: root, limit: 40_000).text : ""
        let recent = hasHead ? git(["log", "-8", "--format=%s"], in: root).text : ""
        let new = staged ? [] : files.filter { $0.status == .untracked }.map(\.path)
        var prompt = "Recent commit subjects:\n\(recent.isEmpty ? "(none yet)" : recent)\n"
        prompt += "Changed files:\n" + files.map { "\($0.status.rawValue) \($0.path)" }.joined(separator: "\n") + "\n"
        if !new.isEmpty {
            // New files aren't in `git diff HEAD`: their first lines.
            for path in new.prefix(5) {
                let head = (try? String(contentsOf: URL(fileURLWithPath: root).appendingPathComponent(path), encoding: .utf8))
                    .map { String($0.prefix(1500)) } ?? "(binary)"
                prompt += "\nNew file \(path):\n\(head)\n"
            }
        }
        prompt += "\nDiff:\n\(diff.prefix(40_000))"
        return prompt
    }

    /// `files`: what the commit takes (`committing`); `staged`: its scope.
    nonisolated static func draft(root: String, files: [File], staged: Bool = false, claude: String,
                                  env: [String: String]) -> Result<String, Error> {
        let prompt = draftPrompt(root: root, files: files, staged: staged)

        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = ["-p", "--model", "haiku", "--output-format", "text", "--tools", "",
                       "--no-session-persistence", "--strict-mcp-config", "--disable-slash-commands",
                       "--settings", #"{"disableAllHooks":true}"#, "--system-prompt", draftSystemPrompt]
        p.environment = env.filter { $0.key != "CLAUDECODE" && $0.key != "CLAUDE_CODE_ENTRYPOINT" }
        p.currentDirectoryURL = URL(fileURLWithPath: root)
        let input = Pipe(), out = Pipe(), err = Pipe()
        p.standardInput = input
        input.fileHandleForWriting.ignoreBrokenPipe()  // claude may exit before reading it all
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return .failure(error) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 45) { if p.isRunning { p.terminate() } }
        try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
        try? input.fileHandleForWriting.close()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        let line = String(decoding: data, as: UTF8.self)
            .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        let clean = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
        guard p.terminationStatus == 0, !clean.isEmpty else {
            let why = errText.trimmingCharacters(in: .whitespacesAndNewlines)
            return .failure(AgentError.refused(why.isEmpty ? "Claude couldn’t draft a message." : String(why.prefix(300))))
        }
        return .success(clean)
    }
}
