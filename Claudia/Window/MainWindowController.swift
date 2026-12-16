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
    /// Hosting views for tabs that show SwiftUI (new tabs), by tab.
    private var hosted: [UUID: NSView] = [:]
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
        window.toolbar = NSToolbar(identifier: "Claudia")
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
            toggleGit: { [weak self] in self?.toggleGit() })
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
            // AppKit puts them back on its own line when it lays out the
            // title bar: each time, onto the bar's middle again.
            b.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: b, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.centreWindowButtons() }
            }
        }
        updateLeadingInset()
        centreWindowButtons()
    }

    /// macOS's compact title bar (the empty `.unifiedCompact` toolbar).
    static let systemBarHeight: CGFloat = 40

    /// Moves the window buttons down onto the taller bar's middle. Not in
    /// full screen, where macOS shows them in a bar of its own.
    private func centreWindowButtons() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        let target = window.frame.height - Theme.titleBarHeight / 2   // the bar's middle, from the window's bottom
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = window.standardWindowButton(kind), let bar = b.superview else { continue }
            let mid = b.convert(NSPoint(x: b.bounds.midX, y: b.bounds.midY), to: nil).y
            let shift = target - mid
            guard abs(shift) > 0.25 else { continue }
            var origin = b.frame.origin
            origin.y += bar.isFlipped ? -shift : shift
            b.setFrameOrigin(origin)
        }
    }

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

    /// Puts the selected tab's view in the panel.
    func refresh() {
        guard let window else { return }
        let project = state.project
        let view: NSView
        var focus: NSView?
        if let project, let tab = project.selectedTab {
            switch tab.content {
            case .new:
                view = hosted[tab.id] ?? NewTabHostingView(rootView: NewTabView(
                    projectName: project.name,
                    openConversation: { [weak self, weak tab] in
                        guard let self, let tab else { return }
                        self.state.project?.openConversation(in: tab)
                    },
                    openTerminal: { [weak self, weak tab] in
                        guard let self, let tab else { return }
                        self.state.project?.openTerminal(in: tab)
                    }))
                hosted[tab.id] = view
                focus = view
            case .conversation(let conversation):
                // A tab that was a new tab before keeps its id: replace its view.
                if let existing = hosted[tab.id] as? NSHostingView<ConversationView> {
                    view = existing
                } else {
                    view = NSHostingView(rootView: ConversationView(conversation: conversation, projectName: project.name) {
                        [weak project, weak conversation, weak tab] item in
                        guard let project, let conversation, let tab else { return }
                        project.fork(conversation, at: item, after: tab)
                    })
                    hosted[tab.id] = view
                }
                focus = view
            case .diff(let path):
                if let existing = hosted[tab.id] as? NSHostingView<DiffTabView>, existing.rootView.path == path {
                    view = existing
                } else {
                    view = NSHostingView(rootView: DiffTabView(git: project.git, path: path) { [weak project, weak tab] other in
                        guard let project, let tab else { return }
                        project.showDiff(other, in: tab)
                    })
                    hosted[tab.id] = view
                }
            case .terminal(let session):
                hosted[tab.id] = nil
                view = session.view
                focus = session.terminalView
            }
        } else if project == nil {
            view = hosted[Self.welcomeID] ?? NSHostingView(rootView: WelcomeView { [weak self] in self?.newProject() })
            hosted[Self.welcomeID] = view
        } else {
            return
        }
        // Forget hosting views of tabs that are gone.
        let live = Set(project?.tabs.map(\.id) ?? []).union([Self.welcomeID])
        hosted = hosted.filter { live.contains($0.key) }

        if panel.show(view), let focus, !FloatingPanel.shared.isOpen {
            window.makeFirstResponder(focus)
        }
        window.title = [project?.name, project?.selectedTab.flatMap(tabTitle)].compactMap { $0 }.joined(separator: " — ")
        if window.title.isEmpty { window.title = "Claudia" }
    }

    private static let welcomeID = UUID()

    private func tabTitle(_ tab: Tab) -> String? {
        switch tab.content {
        case .new: "New Tab"
        case .terminal(let s): s.program ?? s.displayTitle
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

    func closeSelectedTab() {
        guard let tab = state.project?.selectedTab else { return }
        close(tab)
    }

    /// Closes a tab, asking first if a program is running in it.
    func close(_ tab: Tab) {
        guard let project = state.project else { return }
        if case .new = tab.content, project.tabs.count == 1 { NSSound.beep(); return }
        if let c = tab.conversation, c.phase == .working, let window {
            let alert = NSAlert()
            alert.messageText = "Close this conversation?"
            alert.informativeText = "Claude is still working in it. Closing stops it; the conversation is saved and can be resumed."
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { project.close(tab) }
            }
            return
        }
        if let session = tab.terminal, session.hasRunningProcess, let window {
            let alert = NSAlert()
            alert.messageText = "Close this tab?"
            alert.informativeText = "\(session.program ?? "A program") is still running in it."
            alert.addButton(withTitle: "Close")
            alert.addButton(withTitle: "Cancel")
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { project.close(tab) }
            }
            return
        }
        project.close(tab)
    }

    func selectTab(number n: Int) { state.project?.selectTab(number: n) }
    func selectNeighbourTab(_ step: Int) { state.project?.selectNeighbour(step) }

    // MARK: Git

    func toggleGit() {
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
        let width: CGFloat = 420
        FloatingPanel.shared.show(view, in: window, topLeft: CGPoint(x: window.frame.width - width - 12, y: Theme.titleBarHeight - 2),
                                  width: width) { [weak self] in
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

    func windowDidBecomeKey(_ notification: Notification) { state.project?.git.checkRemote() }

    // MARK: Switcher

    func toggleSwitcher() {
        if state.switcherOpen { FloatingPanel.shared.close() } else { openSwitcher() }
    }

    func openSwitcher() {
        guard let window else { return }
        state.switcherFilter = ""
        state.switcherOpen = true
        let view = ProjectSwitcher(store: store, state: state, actions: switcherActions)
        FloatingPanel.shared.show(view, in: window, topLeft: CGPoint(x: state.leadingInset - 4, y: Theme.titleBarHeight - 2),
                                  width: 240, style: .field) { [weak self] in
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
            })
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
        alert.messageText = "Remove “\(project.name)” from Claudia?"
        alert.informativeText = project.hasRunningProcess
            ? "Its tabs close, and programs running in them are stopped. The folder isn't touched."
            : "Its tabs close. The folder isn't touched."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            AppDelegate.shared.projectWillBeRemoved(project)
            self.store.remove(project)
        }
    }

    // MARK: Window delegate

    func windowDidResize(_ notification: Notification) {
        updateLeadingInset()
        centreWindowButtons()
    }

    func windowDidEnterFullScreen(_ notification: Notification) { updateLeadingInset() }
    func windowDidExitFullScreen(_ notification: Notification) {
        updateLeadingInset()
        centreWindowButtons()
    }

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

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = Theme.NS.page.cgColor
        layer?.cornerRadius = Theme.panelRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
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
