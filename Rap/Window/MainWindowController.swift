import AppKit
import Combine
import SwiftUI

/// One window: the title bar, and an inset panel showing the selected tab
/// of its project. A project shows in one window at a time (a terminal's
/// view can only be in one place).
final class MainWindowController: NSWindowController, NSWindowDelegate {
    let state = WindowState()
    private let store = ProjectStore.shared
    private let panel = ContentPanel()
    private var projectWatch: AnyCancellable?
    private var cancellables: Set<AnyCancellable> = []
    /// Each pane's content view (SwiftUI ones; a terminal keeps its own), by pane.
    private var hosted: [UUID: NSView] = [:]
    /// Each pane's box (header and content), by pane.
    private var boxes: [UUID: PaneBox] = [:]
    /// Each tab's panes view, by tab.
    private var tabViews: [UUID: TabPanesView] = [:]
    /// Each tab's capsules for its minimised panes, by tab.
    private var taskbars: [UUID: NSView] = [:]
    private var welcome: NSView?
    private var clickMonitor: Any?
    var onClose: ((MainWindowController) -> Void)?

    init(project: Project?, frame: NSRect?) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.tabbingMode = .disallowed
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = Theme.NS.chrome
        window.minSize = NSSize(width: 640, height: 400)
        // An empty compact toolbar makes the title bar tall enough for the
        // 44 px bar, with the window buttons centred in it.
        window.toolbar = NSToolbar(identifier: "Rap")
        window.toolbarStyle = .unifiedCompact
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self

        let content = NSView()
        content.wantsLayer = true
        content.layer?.backgroundColor = Theme.NS.chrome.cgColor
        window.contentView = content
        panel.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(panel)
        NSLayoutConstraint.activate([
            panel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Theme.panelInset),
            panel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -Theme.panelInset),
            panel.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -Theme.panelInset),
            panel.topAnchor.constraint(equalTo: content.safeAreaLayoutGuide.topAnchor,
                                       constant: Theme.titleBarHeight - Self.systemBarHeight),
        ])

        if let frame, NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        installTitleBar()
        installClickFocus()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated {
                self?.markSeen()
                // The key window may be set just after Rap becomes active.
                DispatchQueue.main.async { self?.markSeen() }
            }
        }

        state.$project
            .sink { [weak self] p in self?.watch(p) }
            .store(in: &cancellables)
        state.project = project
        startGitPolling()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Title bar

    private func installTitleBar() {
        guard let window, let bar = window.standardWindowButton(.closeButton)?.superview else { return }
        let actions = TitleBarActions(
            toggleSwitcher: { [weak self] in self?.toggleSwitcher() },
            newTab: { [weak self] in self?.newTab() },
            closeTab: { [weak self] tab in self?.close(tab) },
            closeOtherTabs: { [weak self] tab in self?.state.project?.closeOthers(than: tab) },
            toggleGit: { [weak self] in self?.toggleGit() },
            toggleActivity: { [weak self] in self?.toggleActivity() })
        let host = NSHostingView(rootView: TitleBar(state: state, actions: actions))
        host.sizingOptions = []
        host.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: bar.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
            host.topAnchor.constraint(equalTo: bar.topAnchor),
            host.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
        ])
        // The window buttons stay above the bar.
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = window.standardWindowButton(kind) else { continue }
            b.superview?.addSubview(b, positioned: .above, relativeTo: host)
        }
        updateLeadingInset()
    }

    /// macOS's compact title bar (the empty `.unifiedCompact` toolbar): the
    /// window buttons sit on its middle, and so do the bar's controls.
    static let systemBarHeight: CGFloat = 40

    /// The pill starts 18 pt after the zoom button (the canvas: 8 + 10).
    private func updateLeadingInset() {
        guard let zoom = window?.standardWindowButton(.zoomButton), let bar = zoom.superview else { return }
        let inset = zoom.convert(zoom.bounds, to: bar).maxX + 18
        if abs(state.leadingInset - inset) > 0.5 { state.leadingInset = inset }
    }

    // MARK: Showing a project

    private func watch(_ project: Project?) {
        projectWatch = project?.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.refresh()
                self?.store.setNeedsSave()
            }
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// Puts the selected tab's panes in the panel.
    func refresh() {
        guard let window else { return }
        guard let project = state.project else {
            let view = welcome ?? NSHostingView(rootView: WelcomeView { [weak self] in self?.newProject() })
            welcome = view
            panel.boxed = true
            panel.show(view)
            window.title = "Rap"
            return
        }
        guard let tab = project.selectedTab else { return }
        let tabView = tabViews[tab.id] ?? {
            let v = TabPanesView()
            v.onRatio = { [weak project, weak tab] split, ratio, done in
                guard let project, let tab else { return }
                project.setRatio(ratio, of: split, in: tab, done: done)
            }
            v.onFloatFrame = { [weak project, weak tab] pane, frame, done in
                guard let project, let tab else { return }
                project.setFloatFrame(frame, of: pane, in: tab, done: done)
            }
            return v
        }()
        tabViews[tab.id] = tabView
        let taskbar = taskbars[tab.id] ?? NSHostingView(rootView: FloatTaskbar(tab: tab) { [weak project, weak tab] pane in
            guard let project, let tab else { return }
            project.focus(pane, in: tab)
        })
        taskbars[tab.id] = taskbar
        tabView.update(layout: tab.layout, zoomed: tab.zoomedPaneID, active: tab.activePaneID, floats: tab.floats,
                       taskbar: taskbar) { id in
            self.box(for: tab.pane(id)!, in: tab, project: project)
        }
        // Forget the views of tabs and panes that are gone.
        let liveTabs = Set(project.tabs.map(\.id))
        tabViews = tabViews.filter { liveTabs.contains($0.key) || $0.key == tab.id }
        taskbars = taskbars.filter { liveTabs.contains($0.key) || $0.key == tab.id }
        let livePanes = Set(project.tabs.flatMap(\.panes).map(\.id))
        boxes = boxes.filter { livePanes.contains($0.key) }
        hosted = hosted.filter { livePanes.contains($0.key) }

        panel.boxed = false
        let changed = panel.show(tabView)
        // The keyboard to the active pane: when the tab or the active pane changed.
        let focusKey = "\(tab.id)/\(tab.activePaneID)/\(tab.zoomedPaneID?.uuidString ?? "")/\(String(describing: tab.content))"
        if (changed || focusKey != lastFocusKey), !FloatingPanel.shared.isOpen,
           let focus = focusView(for: tab.activePane) {
            window.makeFirstResponder(focus)
        }
        lastFocusKey = focusKey
        window.title = [project.name, tabTitle(tab)].compactMap { $0 }.joined(separator: " — ")
        ActivityCenter.shared.prune()
        markSeen()
    }

    /// The keyboard is in this window (or its dropdown), with Rap in front.
    var isFront: Bool {
        guard NSApp.isActive, let window, let key = NSApp.keyWindow else { return false }
        return key === window || key.parent === window
    }

    /// The pane in front of you: the selected tab's active one.
    var focusedPaneID: UUID? { isFront ? state.project?.selectedTab?.activePaneID : nil }

    /// Its notification goes once you're looking at it.
    private func markSeen() {
        if let id = focusedPaneID { ActivityCenter.shared.seen(id) }
    }

    private var lastFocusKey = ""

    /// A pane's box, made once; its content view swapped in when its content changes.
    private func box(for pane: Pane, in tab: Tab, project: Project) -> PaneBox {
        let box = boxes[pane.id] ?? {
            let actions = PaneActions(
                splitRight: { [weak self, weak tab] in if let tab { self?.focusAndSplit(tab, pane, .horizontal) } },
                splitDown: { [weak self, weak tab] in if let tab { self?.focusAndSplit(tab, pane, .vertical) } },
                toggleZoom: { [weak project, weak tab] in
                    guard let project, let tab else { return }
                    project.focus(pane, in: tab)
                    project.toggleZoom(tab)
                },
                toggleFloat: { [weak self, weak tab] in if let tab { self?.toggleFloat(pane, in: tab) } },
                minimize: { [weak project, weak tab] in if let project, let tab { project.minimize(pane, in: tab) } },
                close: { [weak self, weak tab] in if let tab { self?.close(pane, in: tab) } },
                focus: { [weak project, weak tab] in if let project, let tab { project.focus(pane, in: tab) } },
                rename: { [weak project, weak tab] name in if let project, let tab { project.rename(pane, in: tab, to: name) } },
                drag: { [weak self, weak tab] translation, done in
                    guard let self, let tab else { return }
                    self.tabViews[tab.id]?.moveFloat(pane.id, by: translation, done: done)
                })
            return PaneBox(header: PaneHeader(tab: tab, pane: pane, actions: actions))
        }()
        boxes[pane.id] = box
        box.setBody(body(for: pane, in: tab, project: project))
        return box
    }

    private func focusAndSplit(_ tab: Tab, _ pane: Pane, _ axis: PaneLayout.Axis) {
        guard let project = state.project else { return }
        project.focus(pane, in: tab)
        project.split(tab, axis: axis)
    }

    /// A pane's content view: the chooser, a conversation, a diff, a terminal.
    private func body(for pane: Pane, in tab: Tab, project: Project) -> NSView {
        switch pane.content {
        case .new:
            if let v = hosted[pane.id] as? NewTabHostingView { return v }
            let v = NewTabHostingView(rootView: NewTabView(
                projectName: project.name,
                isPane: tab.isSplit,
                openConversation: { [weak project, weak tab, weak pane] in
                    guard let project, let tab, let pane else { return }
                    let status = AgentStatus.shared
                    let (provider, model, effort) = NewConversationDefaults.choice(
                        start: NewConversationDefaults.start, last: NewConversationDefaults.last,
                        pinned: NewConversationDefaults.pinned, defaultProvider: status.defaultProvider,
                        usable: status.usable, models: ModelCatalog.models)
                    project.openConversation(in: tab, pane: pane, model: model, effort: effort, provider: provider)
                },
                openTerminal: { [weak project, weak tab, weak pane] in
                    guard let project, let tab, let pane else { return }
                    project.openTerminal(in: tab, pane: pane)
                }))
            hosted[pane.id] = v
            return v
        case .conversation(let conversation):
            // The same conversation (an agent switched before the first prompt is a new one).
            if let v = hosted[pane.id] as? NSHostingView<ConversationView>, v.rootView.conversation === conversation { return v }
            let v = NSHostingView(rootView: ConversationView(conversation: conversation, projectName: project.name, fork: {
                [weak project, weak conversation, weak tab] item in
                guard let project, let conversation, let tab else { return }
                project.fork(conversation, at: item, after: tab)
            }, handoff: { [weak project, weak conversation, weak tab] provider, model, item in
                guard let project, let conversation, let tab else { return }
                project.handOff(conversation, upTo: item, to: provider, model: model, after: tab)
            }, switchAgent: { [weak project, weak tab, weak pane] provider, model, effort in
                guard let project, let tab, let pane else { return }
                project.switchAgent(of: pane, in: tab, to: provider, model: model, effort: effort)
            }))
            hosted[pane.id] = v
            return v
        case .diff(let path):
            if let v = hosted[pane.id] as? NSHostingView<DiffTabView>, v.rootView.path == path { return v }
            let v = NSHostingView(rootView: DiffTabView(git: project.git, path: path) { [weak project, weak tab, weak pane] other in
                guard let project, let tab, let pane else { return }
                project.showDiff(other, in: pane, of: tab)
            })
            hosted[pane.id] = v
            return v
        case .terminal(let session):
            hosted[pane.id] = nil
            return session.view
        }
    }

    /// Where a pane takes the keyboard.
    private func focusView(for pane: Pane) -> NSView? {
        switch pane.content {
        case .terminal(let s): s.terminalView
        case .diff: nil
        default: hosted[pane.id]
        }
    }

    /// A click in a pane makes it the active one.
    private func installClickFocus() {
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, e.window === self.window, let project = self.state.project, let tab = project.selectedTab,
                  let id = self.tabViews[tab.id]?.pane(at: e.locationInWindow), let pane = tab.pane(id) else { return e }
            project.focus(pane, in: tab)
            return e
        }
    }

    private func tabTitle(_ tab: Tab) -> String? {
        switch tab.content {
        case .new: "New Tab"
        case .terminal: tab.activePane.terminalName
        case .conversation(let c): c.displayTitle
        case .diff(let path): path
        }
    }

    func show(_ project: Project) {
        if state.project?.id != project.id { state.project = project }
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Tabs

    func newTab() {
        guard let project = state.project else { newProject(); return }
        project.addTab()
    }

    func newTerminalTab() {
        guard let project = state.project else { return }
        let tab = project.addTab()
        project.openTerminal(in: tab)
    }

    /// ⌘W: the active pane; its tab when it's the last.
    func closeSelectedTab() {
        guard let tab = state.project?.selectedTab else { return }
        if tab.isSplit { close(tab.activePane, in: tab) } else { close(tab) }
    }

    /// Closes a tab, asking first if Claude works or a program runs in it.
    func close(_ tab: Tab) {
        guard let project = state.project else { return }
        if !tab.isSplit, case .new = tab.content, project.tabs.count == 1 { NSSound.beep(); return }
        confirmClosing(tab.panes, what: "tab") { project.close(tab) }
    }

    /// Closes a pane (its tab, if it's the last), asking first as for a tab.
    func close(_ pane: Pane, in tab: Tab) {
        guard let project = state.project else { return }
        guard tab.isSplit else { close(tab); return }
        confirmClosing([pane], what: "pane") { project.closePane(pane, in: tab) }
    }

    private func confirmClosing(_ panes: [Pane], what: String, then close: @escaping () -> Void) {
        guard let window else { close(); return }
        let alert = NSAlert()
        if panes.contains(where: { $0.conversation?.phase == .working }) {
            alert.messageText = what == "tab" && panes.count == 1 ? "Close this conversation?" : "Close this \(what)?"
            alert.informativeText = "Claude is still working in it. Closing stops it; the conversation is saved and can be resumed."
        } else if let session = panes.compactMap(\.terminal).first(where: \.hasRunningProcess) {
            alert.messageText = "Close this \(what)?"
            alert.informativeText = "\(session.program ?? "A program") is still running in it."
        } else {
            close()
            return
        }
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { close() } }
    }

    // MARK: Panes (⌘D, ⇧⌘D, ⇧⌘↩, ⌥⌘ arrows)

    func splitActivePane(_ axis: PaneLayout.Axis) {
        guard let project = state.project, let tab = project.selectedTab else { return }
        project.split(tab, axis: axis)
    }

    func toggleFloat(_ pane: Pane? = nil, in tab: Tab? = nil) {
        guard let project = state.project, let tab = tab ?? project.selectedTab,
              let area = tabViews[tab.id]?.bounds else { return }
        let pane = pane ?? tab.activePane
        guard tab.float(pane.id) != nil || tab.hasTiledSplit else { NSSound.beep(); return }
        project.toggleFloat(pane, in: tab, area: area)
    }

    func toggleZoom() {
        guard let project = state.project, let tab = project.selectedTab, tab.hasTiledSplit else { NSSound.beep(); return }
        project.toggleZoom(tab)
    }

    func focusPane(_ direction: PaneLayout.Direction) {
        guard let project = state.project, let tab = project.selectedTab,
              let size = tabViews[tab.id]?.bounds,
              let next = tab.layout.neighbour(of: tab.activePaneID, toward: direction, in: size), let pane = tab.pane(next)
        else { NSSound.beep(); return }
        project.focus(pane, in: tab)
    }

    func selectTab(number n: Int) { state.project?.selectTab(number: n) }
    func selectNeighbourTab(_ step: Int) { state.project?.selectNeighbour(step) }

    // MARK: Git

    func toggleGit() {
        // A click on the Git button while it's open: the click itself closed it.
        if FloatingPanel.shared.justClosed(by: "git") { return }
        if state.gitOpen { FloatingPanel.shared.close() } else { openGit() }
    }

    func openGit() {
        guard let window, let project = state.project, project.git.state == .loaded else { NSSound.beep(); return }
        FloatingPanel.shared.close()
        state.gitOpen = true
        let view = GitPopover(git: project.git, openDiff: { [weak project] file in
            FloatingPanel.shared.close()
            project?.openDiff(file.path)
        }, close: { FloatingPanel.shared.close() })
        let width: CGFloat = 360
        FloatingPanel.shared.show(view, in: window, topLeft: CGPoint(x: window.frame.width - width - 12, y: Theme.titleBarHeight - 2),
                                  width: width, style: .field, owner: "git") { [weak self] in
            self?.state.gitOpen = false
            self?.refresh()
        }
    }

    /// Git status while the window is in front: on a timer (cheap: the
    /// reads take no locks), and whenever the window comes forward.
    private var gitTimer: Timer?

    private func startGitPolling() {
        gitTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, NSApp.isActive, self.window?.isVisible == true,
                      self.window?.occlusionState.contains(.visible) == true else { return }
                self.state.project?.git.refresh()
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        state.project?.git.checkRemote()
        markSeen()
    }

    // MARK: Notifications

    func toggleActivity() {
        if FloatingPanel.shared.justClosed(by: "activity") { return }
        if state.activityOpen { FloatingPanel.shared.close() } else { openActivity() }
    }

    func openActivity() {
        guard let window else { return }
        FloatingPanel.shared.close()
        ActivityCenter.shared.prune()
        state.activityOpen = true
        let view = ActivityPopover(center: .shared) { [weak self] entry in
            FloatingPanel.shared.close()
            AppDelegate.shared.go(to: entry, from: self)
        }
        let width: CGFloat = 340
        FloatingPanel.shared.show(view, in: window, topLeft: CGPoint(x: window.frame.width - width - 12, y: Theme.titleBarHeight - 2),
                                  width: width, style: .field, owner: "activity") { [weak self] in
            self?.state.activityOpen = false
            self?.refresh()
        }
    }

    /// ⌘`n` while the notifications dropdown is open.
    func openActivityEntry(number n: Int) {
        guard let entry = ActivityCenter.shared.entry(number: n) else { NSSound.beep(); return }
        FloatingPanel.shared.close()
        AppDelegate.shared.go(to: entry, from: self)
    }

    // MARK: Switcher

    func toggleSwitcher() {
        // A click on the project pill while it's open: the click itself closed it.
        if FloatingPanel.shared.justClosed(by: "switcher") { return }
        if state.switcherOpen { FloatingPanel.shared.close() } else { openSwitcher() }
    }

    func openSwitcher() {
        guard let window else { return }
        state.switcherFilter = ""
        state.switcherOpen = true
        let view = ProjectSwitcher(store: store, state: state, actions: switcherActions)
        FloatingPanel.shared.show(view, in: window, topLeft: CGPoint(x: state.leadingInset - 4, y: Theme.titleBarHeight - 2),
                                  width: 240, style: .field, owner: "switcher") { [weak self] in
            self?.state.switcherOpen = false
            self?.refresh()
        }
    }

    /// ⌘`n` while the switcher is open.
    func openSwitcherProject(number n: Int) {
        guard let p = store.project(number: n, filter: state.switcherFilter) else { NSSound.beep(); return }
        FloatingPanel.shared.close()
        AppDelegate.shared.open(p, in: self)
    }

    private var switcherActions: SwitcherActions {
        SwitcherActions(
            open: { [weak self] p in
                guard let self else { return }
                FloatingPanel.shared.close()
                AppDelegate.shared.open(p, in: self)
            },
            openInNewWindow: { p in
                FloatingPanel.shared.close()
                AppDelegate.shared.open(p, in: nil)
            },
            newProject: { [weak self] name in
                FloatingPanel.shared.close()
                self?.newProject(named: name)
            },
            newGroup: { [weak self] project in
                FloatingPanel.shared.close()
                guard let name = Prompt.text("New Group", placeholder: "Group name") else { return }
                let group = self?.store.addGroup(named: name)
                if let project, let group { self?.store.move(project, to: group) }
                self?.openSwitcher()
            },
            rename: { [weak self] p in
                FloatingPanel.shared.close()
                if let name = Prompt.text("Rename Project", initial: p.name) { self?.store.rename(p, to: name) }
                self?.openSwitcher()
            },
            renameGroup: { [weak self] g in
                FloatingPanel.shared.close()
                if let name = Prompt.text("Rename Group", initial: g.name) {
                    var changed = g; changed.name = name; self?.store.update(changed)
                }
                self?.openSwitcher()
            },
            remove: { [weak self] p in
                FloatingPanel.shared.close()
                self?.remove(p)
            },
            newWorktree: { [weak self] parent, branch in self?.createWorktree(of: parent, branch: branch) },
            removeWorktree: { [weak self] w in
                FloatingPanel.shared.close()
                self?.removeWorktree(w)
            })
    }

    // MARK: Worktrees (Worktrees.swift)

    /// Makes the worktree (a "Creating…" row under its project meanwhile),
    /// then opens it here.
    func createWorktree(of parent: Project, branch: String) {
        let pending = ProjectStore.CreatingWorktree(parent: parent.id, name: Worktrees.branchName(branch))
        store.creatingWorktrees.append(pending)
        let folder = parent.path
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Worktrees.create(from: folder, branch: branch) }
            }.value
            store.creatingWorktrees.removeAll { $0.id == pending.id }
            switch result {
            case .success(let made):
                let w = store.addWorktree(of: parent, path: made.path, branch: made.branch)
                FloatingPanel.shared.close()
                AppDelegate.shared.open(w, in: self)
            case .failure(let error):
                alert("Couldn’t create the worktree", error.localizedDescription)
            }
        }
    }

    /// Says what would be lost, then deletes the worktree's folder and branch.
    private func removeWorktree(_ w: Project) {
        guard let window else { return }
        let path = w.path
        Task {
            let removal = await Task.detached(priority: .userInitiated) { Worktrees.removal(of: path) }.value
            let alert = NSAlert()
            alert.messageText = "Remove the worktree “\(store.displayName(w))”?"
            if let removal {
                alert.informativeText = Worktrees.removalMessage(removal, running: w.hasRunningProcess)
                if removal.uncommitted > 0 || removal.unsaved > 0 { alert.alertStyle = .critical }
                alert.addButton(withTitle: "Remove Worktree")
            } else {
                alert.informativeText = "Git doesn’t list it as a worktree any more. It’s taken off Rap’s list; its folder isn’t touched."
                alert.addButton(withTitle: "Remove from Rap")
            }
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { [weak self] response in
                guard let self, response == .alertFirstButtonReturn else { return }
                AppDelegate.shared.projectWillBeRemoved(w)
                self.store.remove(w)
                guard let removal else { return }
                Task {
                    let failed = await Task.detached(priority: .userInitiated) { () -> String? in
                        do { try Worktrees.remove(removal); return nil } catch { return error.localizedDescription }
                    }.value
                    if let failed { self.alert("Couldn’t remove the worktree", failed) }
                }
            }
        }
    }

    private func alert(_ title: String, _ message: String) {
        guard let window else { return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        a.beginSheetModal(for: window)
    }

    // MARK: Projects

    func newProject(named name: String? = nil) {
        guard let window else { return }
        let open = NSOpenPanel()
        open.canChooseDirectories = true
        open.canChooseFiles = false
        open.canCreateDirectories = true
        open.allowsMultipleSelection = true
        open.prompt = "Add Project"
        open.message = "Choose a project folder."
        open.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, !open.urls.isEmpty else { return }
            var first: Project?
            for (i, url) in open.urls.enumerated() {
                let p = self.store.addProject(at: url, name: i == 0 ? name : nil)
                first = first ?? p
            }
            if let first { AppDelegate.shared.open(first, in: self) }
        }
    }

    private func remove(_ project: Project) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Remove “\(project.name)” from Rap?"
        alert.informativeText = project.hasRunningProcess
            ? "Its tabs close, and programs running in them are stopped. The folder isn't touched."
            : "Its tabs close. The folder isn't touched."
        alert.addButton(withTitle: "Remove from Rap")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            AppDelegate.shared.projectWillBeRemoved(project)
            self.store.remove(project)
        }
    }

    // MARK: Window delegate

    func windowDidResize(_ notification: Notification) { updateLeadingInset() }

    func windowDidEnterFullScreen(_ notification: Notification) { updateLeadingInset() }
    func windowDidExitFullScreen(_ notification: Notification) { updateLeadingInset() }

    func windowWillClose(_ notification: Notification) {
        gitTimer?.invalidate()
        if FloatingPanel.shared.parentWindow === window { FloatingPanel.shared.close() }
        onClose?(self)
    }

    var saved: ProjectStore.SavedWindow {
        ProjectStore.SavedWindow(projectID: state.project?.id, frame: window.map { NSStringFromRect($0.frame) })
    }
}

/// The inset content panel: 8 pt from the window edges, radius 10, a
/// hairline border, in the page colour.
final class ContentPanel: NSView {
    private(set) var current: NSView?

    /// The page-coloured rounded box around what it shows (the welcome
    /// view); off for a tab, whose panes are boxes of their own.
    var boxed = true {
        didSet {
            layer?.backgroundColor = boxed ? Theme.NS.page.cgColor : NSColor.clear.cgColor
            layer?.borderWidth = boxed ? 0.5 : 0
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.NS.page.cgColor
        layer?.cornerRadius = Theme.panelRadius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        layer?.borderColor = Theme.NS.panelBorder.cgColor
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows `view`; false if it was already showing.
    @discardableResult
    func show(_ view: NSView) -> Bool {
        if current === view { return false }
        current?.removeFromSuperview()
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        current = view
        return true
    }
}
/// A one-line text prompt.
enum Prompt {
    static func text(_ title: String, initial: String = "", placeholder: String = "") -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespaces)
        return value.isEmpty ? nil : value
    }
}
