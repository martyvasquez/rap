import AppKit
import Combine

/// One pane of a tab: a terminal, a conversation, a diff, or a new pane
/// that hasn't been given anything yet (where you choose).
final class Pane: ObservableObject, Identifiable {
    enum Content {
        case new
        case terminal(TerminalSession)
        case conversation(Conversation)
        /// A changed file's diff (its path relative to the repository root).
        case diff(String)
    }

    let id: UUID
    @Published fileprivate(set) var content: Content
    /// A name given by hand (a terminal's; a conversation's name is the
    /// conversation's own). Nil: the automatic one.
    @Published fileprivate(set) var customName: String?
    /// A terminal's number in its project: "Terminal 2".
    @Published fileprivate(set) var terminalNumber: Int?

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

    /// A terminal's name: given by hand, else "Terminal 1", "Terminal 2"…
    var terminalName: String { customName ?? "Terminal \(terminalNumber ?? 1)" }

    var diffPath: String? {
        if case .diff(let p) = content { return p }
        return nil
    }

    /// Claude working in it, or a program in its terminal saying it's working (OSC 7501).
    var isWorking: Bool { conversation?.phase == .working || terminal?.isWorking == true }

    /// Stops whatever runs in it.
    func terminate() {
        terminal?.terminate()
        if let c = conversation { Task { await c.stop() } }
    }
}

/// A tab in a project: one pane, or several split right and down (as in
/// Rex). One is active: the tab is named after it, and the keyboard and
/// ⌘W act on it. One can fill the tab for a while (maximised).
final class Tab: ObservableObject, Identifiable {
    typealias Content = Pane.Content

    let id: UUID
    @Published fileprivate(set) var panes: [Pane]
    /// A name given by hand: the tab keeps it whichever pane is active.
    /// Nil: the active pane's name.
    @Published fileprivate(set) var customName: String?
    @Published fileprivate(set) var layout: PaneLayout
    @Published fileprivate(set) var activePaneID: UUID
    @Published fileprivate(set) var zoomedPaneID: UUID?
    /// Each conversation pane's phase, so the tab redraws its spinner.
    fileprivate var workingWatch: [UUID: AnyCancellable] = [:]
    /// Each conversation's session id and name: saved as soon as they change
    /// (not only at the next unrelated save), so a crash doesn't lose them.
    fileprivate var saveWatch: [UUID: AnyCancellable] = [:]
    /// Panes floating over the split as cards, back to front. They aren't in
    /// `layout`.
    @Published fileprivate(set) var floats: [Float] = []

    struct Float: Equatable {
        let pane: UUID
        /// In the tab's area (flipped: from the top-left).
        var frame: CGRect
        /// Shown as a capsule in the tab's bottom-right corner.
        var minimized = false
    }

    init(id: UUID = UUID(), pane: Pane = Pane()) {
        self.id = id
        panes = [pane]
        layout = .pane(pane.id)
        activePaneID = pane.id
    }

    var activePane: Pane { panes.first { $0.id == activePaneID } ?? panes[0] }
    func pane(_ id: UUID) -> Pane? { panes.first { $0.id == id } }
    var isSplit: Bool { panes.count > 1 }
    func float(_ pane: UUID) -> Float? { floats.first { $0.pane == pane } }
    /// More than one pane in the split itself (not floating): maximise and
    /// float make sense.
    var hasTiledSplit: Bool { layout.paneIDs.count > 1 }

    /// The active pane's: what the tab shows in the title bar.
    var content: Content { activePane.content }
    var terminal: TerminalSession? { activePane.terminal }
    var conversation: Conversation? { activePane.conversation }

    var hasRunningProcess: Bool { panes.contains { $0.terminal?.hasRunningProcess == true } }
    var hasWorkingConversation: Bool { panes.contains { $0.conversation?.phase == .working } }
    /// Any pane working (a conversation, or a terminal's program): the tab's spinner.
    var isWorking: Bool { panes.contains(where: \.isWorking) }

    /// Stops whatever runs in its panes.
    func terminate() { panes.forEach { $0.terminate() } }
}

/// A folder you work in, with its tabs. Its tabs belong to it, not to a
/// window: they keep running while another project is shown.
final class Project: ObservableObject, Identifiable {
    let id: UUID
    let path: String
    @Published var name: String
    @Published var groupID: UUID?
    /// A git worktree's project: the project it's a worktree of, under
    /// which it's shown (Worktrees.swift). It goes in that one's group.
    let parentID: UUID?
    @Published private(set) var tabs: [Tab] = []
    @Published private(set) var selectedTabID: UUID?

    init(id: UUID = UUID(), path: String, name: String? = nil, groupID: UUID? = nil, parentID: UUID? = nil) {
        self.id = id
        self.path = path
        self.name = name ?? (path as NSString).lastPathComponent
        self.groupID = groupID
        self.parentID = parentID
    }

    var isWorktree: Bool { parentID != nil }

    var selectedTab: Tab? { tabs.first { $0.id == selectedTabID } }
    var selectedIndex: Int? { tabs.firstIndex { $0.id == selectedTabID } }

    /// The branch checked out in the project's folder, if it's a git repo.
    var branch: String? { Git.branch(at: path) }

    /// Its git status for the Git button and popover, read when first asked for.
    private(set) lazy var git = GitChanges(folder: path)

    /// Shows another file's diff in a diff pane (its ↑↓ buttons).
    func showDiff(_ file: String, in pane: Pane, of tab: Tab) {
        setContent(.diff(file), of: pane, in: tab)
    }

    /// Shows `file`'s diff: a pane already showing it, else a new tab.
    func openDiff(_ file: String) {
        if let tab = tabs.first(where: { $0.panes.contains { $0.diffPath == file } }),
           let pane = tab.panes.first(where: { $0.diffPath == file }) {
            selectedTabID = tab.id
            focus(pane, in: tab)
        } else {
            addTab(.diff(file))
        }
    }

    var hasRunningProcess: Bool { tabs.contains(where: \.hasRunningProcess) }
    var hasWorkingConversation: Bool { tabs.contains(where: \.hasWorkingConversation) }

    // MARK: Tabs

    /// A new tab after the selected one, selected.
    @discardableResult
    func addTab(_ content: Tab.Content = .new, select: Bool = true) -> Tab {
        let tab = Tab()
        let at = selectedIndex.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: at)
        setContent(content, of: tab.activePane, in: tab)
        if select { selectedTabID = tab.id }
        return tab
    }

    /// Turns a pane (the tab's active one by default) into a terminal in
    /// `directory` (the project's folder by default).
    func openTerminal(in tab: Tab, pane: Pane? = nil, directory: String? = nil) {
        let session = TerminalSession(cwd: directory ?? path)
        session.onPage = true
        let target = pane ?? tab.activePane
        // The lowest number no other terminal in the project has.
        let taken = Set(tabs.flatMap(\.panes).filter { $0.id != target.id && $0.terminal != nil }.compactMap(\.terminalNumber))
        target.terminalNumber = (1...).first { !taken.contains($0) }
        setContent(.terminal(session), of: target, in: tab)
    }

    /// Turns a pane (the tab's active one by default) into a conversation
    /// (a resumed one with `sessionID`).
    /// A new conversation (not a restored one or a fork) starts Claude Code
    /// right away, so its model menu and commands are there before the
    /// first prompt.
    func openConversation(in tab: Tab, pane: Pane? = nil, id: UUID? = nil, sessionID: String? = nil, model: String? = nil,
                          effort: String? = nil,
                          title: String? = nil, fork: Conversation.ForkSource? = nil, handoff: Handoff? = nil,
                          carried: [ConversationItem] = [], mode: String? = nil, provider: Provider = Providers.claude,
                          restoring: Bool = false) {
        let conversation = Conversation(id: id ?? UUID(), cwd: path, sessionID: sessionID, pickedModel: model, effort: effort, title: title,
                                        forkSource: sessionID == nil ? fork : nil, handoff: sessionID == nil ? handoff : nil,
                                        carried: carried, mode: mode, provider: provider)
        setContent(.conversation(conversation), of: pane ?? tab.activePane, in: tab)
        if !restoring, sessionID == nil, fork == nil { conversation.startIfNeeded() }
    }

    /// "Fork from here": a new tab after `tab` with the conversation up to
    /// `item` (a turn's last reply); its first prompt starts the fork.
    func fork(_ conversation: Conversation, at item: ConversationItem, after tab: Tab) {
        guard let session = conversation.sessionID, let entry = item.entryUUID else { return }
        select(tab)
        let new = addTab()
        let source = Conversation.ForkSource(sessionID: session, entryUUID: entry, title: conversation.displayTitle)
        openConversation(in: new, model: conversation.pickedModel, effort: conversation.effort,
                         title: "\(conversation.displayTitle) (fork)", fork: source,
                         provider: conversation.provider)
    }

    /// "Continue in a new tab with…" (P4): a new tab after `tab` on another
    /// agent (or model), carrying the conversation over as text, up to and
    /// including `item` (a reply: "from here"), or all of it.
    func handOff(_ conversation: Conversation, upTo item: ConversationItem?, to provider: Provider, model: String?,
                 after tab: Tab) {
        var items = conversation.items
        if let item, let i = items.firstIndex(where: { $0 === item }) { items = Array(items[...i]) }
        // The model only when it's known (a tab not started yet doesn't know it).
        let sourceModel = conversation.model != nil ? conversation.modelName.map { " (\($0))" } ?? "" : ""
        let h = Handoff(items: items, source: conversation.provider.productName + sourceModel,
                        sourceAgent: conversation.provider.agentName)
        select(tab)
        let new = addTab()
        openConversation(in: new, model: model, title: "\(conversation.displayTitle) (\(provider.agentName))",
                         handoff: h, carried: items, provider: provider)
    }

    /// Before anything is sent, another agent for this tab: its conversation
    /// is replaced (the first agent stopped), keeping a handoff it carries.
    func switchAgent(of pane: Pane, in tab: Tab, to provider: Provider, model: String?, effort: String?) {
        guard let old = pane.conversation, !old.items.contains(where: { $0.kind == .user && !$0.carried }) else { return }
        Task { await old.stop() }
        let carried = old.items.filter(\.carried)
        openConversation(in: tab, pane: pane, model: model, effort: effort, title: old.title, handoff: old.handoff,
                         carried: carried, provider: provider)
    }

    private func setContent(_ content: Tab.Content, of pane: Pane, in tab: Tab) {
        objectWillChange.send()
        tab.objectWillChange.send()
        pane.content = content
        if case .conversation(let c) = content {
            ActivityCenter.shared.watch(c, in: pane, of: tab, project: self)
            // The tab's spinner follows every pane's conversation, not only the active one's.
            tab.workingWatch[pane.id] = c.$phase.removeDuplicates().dropFirst().sink { [weak tab] _ in
                tab?.objectWillChange.send()
            }
            tab.saveWatch[pane.id] = c.$sessionID.removeDuplicates().combineLatest(c.$title.removeDuplicates())
                .dropFirst().sink { _ in ProjectStore.shared.setNeedsSave() }
        }
        if case .terminal(let session) = content {
            ActivityCenter.shared.watch(session, in: pane, of: tab, project: self)
            tab.workingWatch[pane.id] = session.$status.map(\.summary).removeDuplicates().dropFirst().sink { [weak tab] _ in
                tab?.objectWillChange.send()
            }
            session.onDesktopNotification = { [weak self, weak pane] title, body in
                guard let self, let pane else { return }
                SystemNotifications.shared.terminalAsked(title: title, body: body, pane: pane, project: self)
            }
            // The shell exiting closes its pane (and the tab, if it was the last).
            session.onExit = { [weak self, weak tab, weak pane] in
                guard let self, let tab, let pane else { return }
                self.closePane(pane, in: tab, terminate: false)
            }
        }
    }

    // MARK: Names

    /// A tab's own name; empty goes back to its active pane's.
    func rename(_ tab: Tab, to name: String) {
        objectWillChange.send()
        tab.customName = Self.clean(name)
    }

    /// A pane's name; empty goes back to the automatic one. A conversation's
    /// is the conversation's own, and its Claude Code session is renamed too.
    func rename(_ pane: Pane, in tab: Tab, to name: String) {
        objectWillChange.send()
        tab.objectWillChange.send()
        if let c = pane.conversation {
            if let n = Self.clean(name) { c.rename(n) }
        } else {
            pane.customName = Self.clean(name)
        }
    }

    private static func clean(_ s: String) -> String? {
        let t = s.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    // MARK: Panes

    /// Splits the tab's active pane: a new pane (the chooser) to its right
    /// or below it, active. A floating pane splits the split's last pane.
    @discardableResult
    func split(_ tab: Tab, axis: PaneLayout.Axis) -> Pane {
        objectWillChange.send()
        let pane = Pane()
        tab.panes.append(pane)
        let target = tab.layout.contains(tab.activePaneID) ? tab.activePaneID : tab.layout.paneIDs.last!
        tab.layout = tab.layout.splitting(target, axis: axis, new: pane.id)
        tab.zoomedPaneID = nil
        tab.activePaneID = pane.id
        return pane
    }

    /// Closes a pane; the last one closes its tab.
    func closePane(_ pane: Pane, in tab: Tab, terminate: Bool = true) {
        guard tab.panes.contains(where: { $0.id == pane.id }) else { return }
        // The split's last pane closing with panes still floating: the
        // frontmost floating one takes the split.
        if tab.layout.paneIDs == [pane.id], let top = tab.floats.last {
            objectWillChange.send()
            if terminate { pane.terminate() }
            tab.floats.removeLast()
            tab.panes.removeAll { $0.id == pane.id }
            tab.layout = .pane(top.pane)
            tab.zoomedPaneID = nil
            tab.activePaneID = top.pane
            return
        }
        guard tab.isSplit, let layout = tab.layout.removing(pane.id) else { close(tab, terminate: terminate); return }
        objectWillChange.send()
        if terminate { pane.terminate() }
        let order = tab.layout.paneIDs + tab.floats.map(\.pane)
        tab.panes.removeAll { $0.id == pane.id }
        tab.floats.removeAll { $0.pane == pane.id }
        tab.layout = layout
        if tab.zoomedPaneID == pane.id { tab.zoomedPaneID = nil }
        if tab.activePaneID == pane.id {
            // The one before it, else the one after.
            let i = order.firstIndex(of: pane.id) ?? 0
            let rest = layout.paneIDs + tab.floats.filter { !$0.minimized }.map(\.pane)
            tab.activePaneID = order[..<i].last(where: rest.contains) ?? rest.first ?? tab.panes[0].id
        }
    }

    func focus(_ pane: Pane, in tab: Tab) {
        guard tab.panes.contains(where: { $0.id == pane.id }) else { return }
        // A floating pane comes to the front (and back from its capsule).
        if let i = tab.floats.firstIndex(where: { $0.pane == pane.id }),
           i != tab.floats.count - 1 || tab.floats[i].minimized {
            objectWillChange.send()
            var f = tab.floats.remove(at: i)
            f.minimized = false
            tab.floats.append(f)
        }
        guard tab.activePaneID != pane.id else { return }
        objectWillChange.send()
        tab.activePaneID = pane.id
        if tab.zoomedPaneID != nil, tab.layout.contains(pane.id) { tab.zoomedPaneID = pane.id }
    }

    /// The active pane fills the tab, or back to the split.
    func toggleZoom(_ tab: Tab) {
        guard tab.hasTiledSplit, tab.layout.contains(tab.activePaneID) || tab.zoomedPaneID != nil else { return }
        objectWillChange.send()
        tab.zoomedPaneID = tab.zoomedPaneID == nil ? tab.activePaneID : nil
    }

    // MARK: Floating panes

    /// Floats a pane over the split as a card (`area` is the tab's, for
    /// where it lands), or docks a floating one back: to the right of the
    /// split's last pane. The split's last pane can't float.
    func toggleFloat(_ pane: Pane, in tab: Tab, area: CGRect) {
        objectWillChange.send()
        if tab.floats.contains(where: { $0.pane == pane.id }) {
            tab.floats.removeAll { $0.pane == pane.id }
            tab.layout = tab.layout.splitting(tab.layout.paneIDs.last!, axis: .horizontal, new: pane.id)
        } else {
            guard tab.hasTiledSplit, let layout = tab.layout.removing(pane.id) else { return }
            tab.layout = layout
            if tab.zoomedPaneID == pane.id { tab.zoomedPaneID = nil }
            // Centred, most of the area; each further one a little lower and right.
            let size = CGSize(width: max(320, area.width * 0.55), height: max(220, area.height * 0.6))
            let step = CGFloat(tab.floats.count) * 24
            let frame = CGRect(x: area.midX - size.width / 2 + step, y: area.midY - size.height / 2 + step,
                               width: size.width, height: size.height)
            tab.floats.append(Tab.Float(pane: pane.id, frame: frame))
        }
        tab.activePaneID = pane.id
    }

    /// A floating pane moved or resized. Not published while dragging.
    func setFloatFrame(_ frame: CGRect, of pane: UUID, in tab: Tab, done: Bool) {
        guard let i = tab.floats.firstIndex(where: { $0.pane == pane }) else { return }
        tab.floats[i].frame = frame
        if done { objectWillChange.send() }
    }

    /// To its capsule in the tab's corner; the active pane moves to the split.
    func minimize(_ pane: Pane, in tab: Tab) {
        guard let i = tab.floats.firstIndex(where: { $0.pane == pane.id }) else { return }
        objectWillChange.send()
        tab.floats[i].minimized = true
        if tab.activePaneID == pane.id, let first = tab.layout.paneIDs.first { tab.activePaneID = first }
    }

    /// A divider dragged. Not published while dragging (the panes are laid
    /// out directly); `done` saves.
    func setRatio(_ ratio: CGFloat, of split: UUID, in tab: Tab, done: Bool) {
        tab.layout = tab.layout.settingRatio(ratio, of: split)
        if done { objectWillChange.send() }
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
        /// A worktree's project (absent for others, and before worktrees).
        var parentID: UUID?
        var tabs: [SavedTab]
        var selectedTab: Int?
    }

    /// A tab as saved: a terminal reopens as a fresh shell in the folder it
    /// was last in.
    struct SavedTab: Codable {
        var kind: String
        var directory: String?
        /// A conversation's own id, the same across launches: a device on the link follows
        /// it by this (docs/LINK.md). Absent in saves from before; it gets one then.
        var conversationID: UUID?
        /// A conversation resumes its agent's session.
        var sessionID: String?
        /// Which agent (docs/PROVIDERS.md); absent in saves from before
        /// there was a choice: Claude Code.
        var provider: String?
        /// The reasoning effort chosen in it (Codex).
        var effort: String?
        /// The permission mode chosen in it (not the agent's default).
        var mode: String?
        /// A handoff not sent yet (P4): where from, and the text it sends.
        var handoffSource: String?
        var handoffContext: String?
        var model: String?
        var title: String?
        /// A fork not started yet: where it forks from.
        var forkFrom: String?
        var forkAt: String?
        var forkTitle: String?
        /// A split tab: its panes (each saved as a tab is), how they're
        /// laid out, and which is active. Absent for one pane (as before).
        var panes: [SavedTab]?
        var layout: PaneLayout.Saved?
        var activePane: Int?
        /// Floating panes, back to front: which pane, where, minimised.
        var floats: [SavedFloat]?
        /// Names given by hand: the pane's (a terminal's), and the tab's.
        var name: String?
        var tabName: String?
    }

    struct SavedFloat: Codable {
        var pane: Int
        var x, y, width, height: Double
        var minimized: Bool?
    }

    /// A pane as saved. A diff isn't kept: a split's diff pane comes back
    /// as a new pane.
    private static func savedPane(_ pane: Pane) -> SavedTab {
        switch pane.content {
        case .new, .diff: SavedTab(kind: "new")
        case .terminal(let s): SavedTab(kind: "terminal", directory: s.directory, name: pane.customName)
        case .conversation(let c):
            SavedTab(kind: "conversation", conversationID: c.id, sessionID: c.sessionID, provider: c.provider.id, effort: c.effort,
                     mode: c.chosenMode, handoffSource: c.handoff?.source, handoffContext: c.handoff?.context,
                     model: c.pickedModel, title: c.title,
                     forkFrom: c.forkSource?.sessionID, forkAt: c.forkSource?.entryUUID, forkTitle: c.forkSource?.title)
        }
    }

    private static func savedTab(_ tab: Tab) -> SavedTab? {
        guard tab.isSplit else {
            // A lone diff tab is a view of the moment: not kept.
            guard tab.activePane.diffPath == nil else { return nil }
            var s = savedPane(tab.activePane)
            s.tabName = tab.customName
            return s
        }
        let order = tab.layout.paneIDs + tab.floats.map(\.pane)
        var s = savedPane(tab.activePane)
        let panes = order.compactMap(tab.pane)
        s.panes = panes.map(savedPane)
        s.layout = tab.layout.saved { order.firstIndex(of: $0) ?? 0 }
        s.activePane = order.firstIndex(of: tab.activePaneID)
        s.tabName = tab.customName
        s.floats = tab.floats.compactMap { f in
            order.firstIndex(of: f.pane).map {
                SavedFloat(pane: $0, x: f.frame.minX, y: f.frame.minY, width: f.frame.width, height: f.frame.height,
                           minimized: f.minimized ? true : nil)
            }
        }
        return s
    }

    /// A saved conversation's id, unless a conversation restored before it has it (a state
    /// file put together by hand): two can't share one.
    private static var restoredIDs: Set<UUID> = []
    private static func restoredID(_ saved: UUID?) -> UUID? {
        guard let saved, restoredIDs.insert(saved).inserted else {
            // It gets a new one: written now, so it's the same next time whatever happens.
            ProjectStore.shared.setNeedsSave()
            return nil
        }
        return saved
    }

    /// Sets a restored pane's content.
    private func restore(_ s: SavedTab, into pane: Pane, of tab: Tab) {
        pane.customName = s.name
        if s.kind == "terminal" { openTerminal(in: tab, pane: pane, directory: s.directory) }
        if s.kind == "conversation" {
            let fork = s.forkFrom.flatMap { from in s.forkAt.map { Conversation.ForkSource(sessionID: from, entryUUID: $0, title: s.forkTitle ?? "") } }
            // A provider this build doesn't know (saved by a newer Rap): kept as it was, not started.
            let provider = Providers.provider(id: s.provider) ?? UnknownProvider(id: s.provider ?? "unknown")
            let handoff = s.handoffSource.flatMap { src in s.handoffContext.map { Handoff(source: src, context: $0) } }
            openConversation(in: tab, pane: pane, id: Self.restoredID(s.conversationID), sessionID: s.sessionID, model: s.model, effort: s.effort, title: s.title, fork: fork,
                             handoff: handoff, mode: s.mode,
                             provider: provider, restoring: true)
        }
    }

    var saved: Saved {
        Saved(id: id, name: name, path: path, groupID: groupID, parentID: parentID,
              tabs: tabs.compactMap(Self.savedTab),
              selectedTab: selectedIndex.map { i in tabs[..<i].filter { Self.savedTab($0) != nil }.count })
    }

    convenience init(saved: Saved) {
        self.init(id: saved.id, path: saved.path, name: saved.name, groupID: saved.groupID, parentID: saved.parentID)
        for s in saved.tabs {
            let tab = addTab(select: false)
            tab.customName = s.tabName
            guard let saved = s.panes, saved.count > 1, let savedLayout = s.layout else {
                restore(s, into: tab.activePane, of: tab)
                continue
            }
            // A split tab: its panes, then their layout.
            var panes = [tab.activePane]
            for _ in saved.dropFirst() { panes.append(Pane()) }
            guard let layout = PaneLayout(saved: savedLayout, panes: panes.map(\.id)) else {
                restore(s, into: tab.activePane, of: tab)
                continue
            }
            tab.panes = panes
            tab.layout = layout
            tab.floats = (s.floats ?? []).compactMap { f in
                guard panes.indices.contains(f.pane), !layout.contains(panes[f.pane].id) else { return nil }
                return Tab.Float(pane: panes[f.pane].id, frame: CGRect(x: f.x, y: f.y, width: f.width, height: f.height),
                                 minimized: f.minimized ?? false)
            }
            // Every pane is in the split or floating; others are dropped.
            let placed = Set(layout.paneIDs + tab.floats.map(\.pane))
            tab.panes = panes.filter { placed.contains($0.id) }
            for (p, ps) in zip(panes, saved) where placed.contains(p.id) { restore(ps, into: p, of: tab) }
            if let a = s.activePane, panes.indices.contains(a) { tab.activePaneID = panes[a].id }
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
