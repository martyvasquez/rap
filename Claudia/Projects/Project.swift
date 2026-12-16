import AppKit
import Combine

/// A tab in a project: a terminal, or a new tab that hasn't been given
/// anything yet (where you choose a conversation or a terminal).
final class Tab: ObservableObject, Identifiable {
    enum Content {
        case new
        case terminal(TerminalSession)
        case conversation(Conversation)
        /// A changed file's diff (its path relative to the repository root).
        case diff(String)
    }

    let id: UUID
    @Published fileprivate(set) var content: Content

    init(id: UUID = UUID(), content: Content = .new) {
        self.id = id
        self.content = content
    }

    var terminal: TerminalSession? {
        if case .terminal(let session) = content { return session }
        return nil
    }

    var conversation: Conversation? {
        if case .conversation(let c) = content { return c }
        return nil
    }

    /// Stops whatever runs in the tab.
    func terminate() {
        terminal?.terminate()
        if let c = conversation { Task { await c.stop() } }
    }
}

/// A folder you work in, with its tabs. Its tabs belong to it, not to a
/// window: they keep running while another project is shown.
final class Project: ObservableObject, Identifiable {
    let id: UUID
    let path: String
    @Published var name: String
    @Published var groupID: UUID?
    @Published private(set) var tabs: [Tab] = []
    @Published private(set) var selectedTabID: UUID?

    init(id: UUID = UUID(), path: String, name: String? = nil, groupID: UUID? = nil) {
        self.id = id
        self.path = path
        self.name = name ?? (path as NSString).lastPathComponent
        self.groupID = groupID
    }

    var selectedTab: Tab? { tabs.first { $0.id == selectedTabID } }
    var selectedIndex: Int? { tabs.firstIndex { $0.id == selectedTabID } }

    /// The branch checked out in the project's folder, if it's a git repo.
    var branch: String? { Git.branch(at: path) }

    /// Its git status for the Git button and popover, read when first asked for.
    private(set) lazy var git = GitChanges(folder: path)

    /// Shows another file's diff in a diff tab (its ↑↓ buttons).
    func showDiff(_ file: String, in tab: Tab) {
        if let other = tabs.first(where: { $0.id != tab.id && { if case .diff(let p) = $0.content { p == file } else { false } }($0) }) {
            selectedTabID = other.id
        } else {
            setContent(.diff(file), of: tab)
        }
    }

    /// Shows `file`'s diff: its tab if open, else a new one.
    func openDiff(_ file: String) {
        if let tab = tabs.first(where: { if case .diff(let p) = $0.content { p == file } else { false } }) {
            selectedTabID = tab.id
        } else {
            addTab(.diff(file))
        }
    }

    var hasRunningProcess: Bool { tabs.contains { $0.terminal?.hasRunningProcess == true } }
    var hasWorkingConversation: Bool { tabs.contains { $0.conversation?.phase == .working } }

    // MARK: Tabs

    /// A new tab after the selected one, selected.
    @discardableResult
    func addTab(_ content: Tab.Content = .new, select: Bool = true) -> Tab {
        let tab = Tab()
        let at = selectedIndex.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: at)
        setContent(content, of: tab)
        if select { selectedTabID = tab.id }
        return tab
    }

    /// Turns a tab into a terminal in `directory` (the project's folder by default).
    func openTerminal(in tab: Tab, directory: String? = nil) {
        let session = TerminalSession(cwd: directory ?? path)
        session.onPage = true
        setContent(.terminal(session), of: tab)
    }

    /// Turns a tab into a conversation (a resumed one with `sessionID`).
    func openConversation(in tab: Tab, sessionID: String? = nil, model: String? = nil, title: String? = nil,
                          fork: Conversation.ForkSource? = nil) {
        setContent(.conversation(Conversation(cwd: path, sessionID: sessionID, pickedModel: model, title: title,
                                              forkSource: sessionID == nil ? fork : nil)), of: tab)
    }

    /// "Fork from here": a new tab after `tab` with the conversation up to
    /// `item` (a turn's last reply); its first prompt starts the fork.
    func fork(_ conversation: Conversation, at item: ConversationItem, after tab: Tab) {
        guard let session = conversation.sessionID, let entry = item.entryUUID else { return }
        select(tab)
        let new = addTab()
        let source = Conversation.ForkSource(sessionID: session, entryUUID: entry, title: conversation.displayTitle)
        openConversation(in: new, model: conversation.pickedModel, title: "\(conversation.displayTitle) (fork)", fork: source)
    }

    private func setContent(_ content: Tab.Content, of tab: Tab) {
        objectWillChange.send()
        tab.content = content
        if case .terminal(let session) = content {
            // The shell exiting closes its tab.
            session.onExit = { [weak self, weak tab] in
                guard let self, let tab else { return }
                self.close(tab, terminate: false)
            }
        }
    }

    func select(_ tab: Tab) {
        if tabs.contains(where: { $0.id == tab.id }) { selectedTabID = tab.id }
    }

    /// ⌘1…⌘8 the nth tab; ⌘9 the last, as in Safari.
    func selectTab(number n: Int) {
        guard !tabs.isEmpty else { return }
        let i = n == 9 ? tabs.count - 1 : n - 1
        if tabs.indices.contains(i) { selectedTabID = tabs[i].id }
    }

    func selectNeighbour(_ step: Int) {
        guard let i = selectedIndex, !tabs.isEmpty else { return }
        selectedTabID = tabs[(i + step + tabs.count) % tabs.count].id
    }

    /// Closes a tab. The last one is replaced by a new tab, so a project
    /// always shows something.
    func close(_ tab: Tab, terminate: Bool = true) {
        guard let i = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        if terminate { tab.terminate() }
        let wasSelected = tab.id == selectedTabID
        tabs.remove(at: i)
        if tabs.isEmpty {
            addTab()
        } else if wasSelected {
            selectedTabID = tabs[min(i, tabs.count - 1)].id
        }
    }

    func closeOthers(than keep: Tab) {
        for tab in tabs where tab.id != keep.id { tab.terminate() }
        tabs = tabs.filter { $0.id == keep.id }
        selectedTabID = keep.id
    }

    func terminateAll() {
        for tab in tabs { tab.terminate() }
    }

    // MARK: Saving

    struct Saved: Codable {
        var id: UUID
        var name: String
        var path: String
        var groupID: UUID?
        var tabs: [SavedTab]
        var selectedTab: Int?
    }

    /// A tab as saved: a terminal reopens as a fresh shell in the folder it
    /// was last in.
    struct SavedTab: Codable {
        var kind: String
        var directory: String?
        /// A conversation resumes its Claude Code session.
        var sessionID: String?
        var model: String?
        var title: String?
        /// A fork not started yet: where it forks from.
        var forkFrom: String?
        var forkAt: String?
        var forkTitle: String?
    }

    var saved: Saved {
        Saved(id: id, name: name, path: path, groupID: groupID,
              // Diff tabs are views of the moment: not kept.
              tabs: tabs.compactMap { tab in
                  switch tab.content {
                  case .diff: nil
                  case .new: SavedTab(kind: "new")
                  case .terminal(let s): SavedTab(kind: "terminal", directory: s.directory)
                  case .conversation(let c):
                      SavedTab(kind: "conversation", sessionID: c.sessionID, model: c.pickedModel, title: c.title,
                               forkFrom: c.forkSource?.sessionID, forkAt: c.forkSource?.entryUUID, forkTitle: c.forkSource?.title)
                  }
              },
              selectedTab: selectedIndex.map { i in tabs[..<i].filter { if case .diff = $0.content { false } else { true } }.count })
    }

    convenience init(saved: Saved) {
        self.init(id: saved.id, path: saved.path, name: saved.name, groupID: saved.groupID)
        for s in saved.tabs {
            let tab = addTab(select: false)
            if s.kind == "terminal" { openTerminal(in: tab, directory: s.directory) }
            if s.kind == "conversation" {
                let fork = s.forkFrom.flatMap { from in s.forkAt.map { Conversation.ForkSource(sessionID: from, entryUUID: $0, title: s.forkTitle ?? "") } }
                openConversation(in: tab, sessionID: s.sessionID, model: s.model, title: s.title, fork: fork)
            }
        }
        if tabs.isEmpty { addTab(select: false) }
        let i = min(max(saved.selectedTab ?? 0, 0), tabs.count - 1)
        selectedTabID = tabs[i].id
    }
}

/// A named, coloured set of projects in the switcher.
struct ProjectGroup: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var color: UInt32
    var collapsed = false
}

/// Reads the checked-out branch straight from `.git`, without running git.
enum Git {
    static func branch(at path: String) -> String? {
        let fm = FileManager.default
        var dir = URL(fileURLWithPath: path).standardizedFileURL
        while true {
            let git = dir.appendingPathComponent(".git")
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: git.path, isDirectory: &isDir) {
                var gitDir = git
                if !isDir.boolValue {
                    // A worktree or submodule: ".git" is a file naming the real one.
                    guard let text = try? String(contentsOf: git, encoding: .utf8),
                          let line = text.split(separator: "\n").first, line.hasPrefix("gitdir: ") else { return nil }
                    let target = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
                    gitDir = target.hasPrefix("/") ? URL(fileURLWithPath: target)
                                                   : dir.appendingPathComponent(target).standardizedFileURL
                }
                guard let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
                if head.hasPrefix("ref: refs/heads/") { return String(head.dropFirst(16)) }
                return String(head.prefix(7))  // detached
            }
            let parent = dir.deletingLastPathComponent()
            if parent.path == dir.path { return nil }
            dir = parent
        }
    }
}
