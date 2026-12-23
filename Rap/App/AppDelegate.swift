import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) var shared: AppDelegate!

    private let store = ProjectStore.shared
    private var windows: [MainWindowController] = []
    private var keyMonitor: Any?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A write to a pipe whose reader has gone (an agent, git, a hook)
        // fails with EPIPE instead of ending Rap. Children don't inherit
        // this: Process resets their signals, and PTY.swift does for shells.
        signal(SIGPIPE, SIG_IGN)
        // Images left by a Rap that's no longer running (AttachmentFiles.swift).
        DispatchQueue.global(qos: .utility).async { AttachmentFiles.sweep() }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        // Outside Applications, Rap asks to move there first (it can't update itself otherwise).
        if AppMover.checkAtLaunch() { return }
        NSApp.mainMenu = MainMenu.make()
        store.load()
        launched = true
        // Git commands (a commit's hooks) get the user's shell environment.
        ClaudeEnvironment.resolve { env in GitChanges.shellEnvironment.withLock { $0 = env.variables } }
        restoreWindows()
        // Worktrees made or removed while Rap wasn't running; and on coming back.
        store.syncWorktrees()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ProjectStore.shared.syncWorktrees() }
        }
        #if DEBUG
        DebugPerf.runIfAsked(in: current?.state.project)
        #endif
        if let problem = store.file.problem {
            DispatchQueue.main.async { self.reportStateProblem(problem) }
        }
        installKeyMonitor()
        SystemNotifications.shared.start()
        ActivityCenter.shared.isFocused = { [weak self] pane in
            self?.windows.contains { $0.focusedPaneID == pane } ?? false
        }
        AgentStatus.shared.refresh()
        ClaudeSetup.checkAtLaunch()
        Updater.shared.start()
        #if DEBUG
        // Reachable from the owner's other devices, if Settings ▸ Devices is on (off by default).
        LinkController.shared.startIfEnabled()
        #endif
        #if DEBUG
        // For screenshots without driving the UI: -RapDebugOpen switcher|git|diff|activity
        switch UserDefaults.standard.string(forKey: "RapDebugOpen") {
        case "switcher":
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.current?.openSwitcher() }
        case "git":
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.current?.openGit() }
        case "picker":
            // -RapDebugOpen picker [-RapDebugOpenDelay 15]: the model picker on the front tab's conversation.
            let delay = max(2, UserDefaults.standard.double(forKey: "RapDebugOpenDelay"))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard let w = self.current, let window = w.window, let c = w.state.project?.selectedTab?.conversation else { return }
                let rect = NSRect(x: window.frame.width - 300, y: 60, width: 200, height: 28)
                FloatingPanel.shared.show(ModelPicker(conversation: c, actions: ModelPickerActions(), maxHeight: 420),
                                          in: window, above: rect, width: ModelPicker.width, owner: "modelPicker")
            }
        case "settings":
            // -RapDebugSettingsTab 0|1|2: which tab.
            let tab = SettingsWindow.Tab(rawValue: UserDefaults.standard.integer(forKey: "RapDebugSettingsTab"))
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { SettingsWindow.shared.open(tab) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                let w = NSApp.windows.first { $0.contentViewController is NSTabViewController }
                NSLog("RapDebugSettings title=%@ size=%@", w?.title ?? "-", w.map { NSStringFromSize($0.frame.size) } ?? "-")
            }
        case "activity":
            // -RapDebugOpenDelay 30: after a prompt's reply has come.
            let delay = max(2, UserDefaults.standard.double(forKey: "RapDebugOpenDelay"))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { self.current?.openActivity() }
        case "diff":
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let p = self.current?.state.project, let f = p.git.files.first else { return }
                p.openDiff(f.path)
            }
        default: break
        }
        // -RapDebugNewTabKey t: a new tab, then that key posted through the
        // window as a keypress would be; logs what the tab became.
        if let key = UserDefaults.standard.string(forKey: "RapDebugNewTabKey") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let w = self.current, let window = w.window else { return }
                w.newTab()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    let code: UInt16 = key == "return" ? 36 : key == "t" ? 17 : 8
                    let chars = key == "return" ? "\r" : key
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0,
                                                    windowNumber: window.windowNumber, context: nil, characters: chars,
                                                    charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                            window.sendEvent(e)
                        }
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                        let tab = w.state.project?.selectedTab
                        let kind = tab?.terminal != nil ? "terminal" : tab?.conversation != nil ? "conversation" : "still a new tab"
                        NSLog("RapDebugNewTabKey %@: first responder was %@, tab is now %@", key,
                              String(describing: type(of: window.firstResponder as Any)), kind)
                    }
                }
            }
        }
        // -RapDebugRenderGit /path.png: the front project's Git panel drawn
        // to an image (no need for the app to be in front).
        if let path = UserDefaults.standard.string(forKey: "RapDebugRenderGit") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.current?.state.project?.git.refresh() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                guard let git = self.current?.state.project?.git else { return }
                let view = GitPopover(git: git, openDiff: { _ in }, close: {})
                    .padding(6).frame(width: 360)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
            }
        }
        // -RapDebugRenderActivity /path.png [-RapDebugOpenDelay 30]: the
        // notifications dropdown drawn to an image.
        if let path = UserDefaults.standard.string(forKey: "RapDebugRenderActivity") {
            let delay = max(2, UserDefaults.standard.double(forKey: "RapDebugOpenDelay"))
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                let view = ActivityPopover(center: .shared, open: { _ in }, forImage: true)
                    .padding(6).frame(width: 340)
                    .background(Theme.field, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5))
                    .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                   let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: path))
                }
            }
        }
        // -RapDebugNotifications YES: sample conversations in background tabs
        // (not started), each with a notification, two working, then the dropdown.
        if UserDefaults.standard.bool(forKey: "RapDebugNotifications") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let w = self.current, let project = w.state.project else { return }
                let other = self.store.projects.first { $0 !== project } ?? project
                let samples: [(String, Conversation.Alert, Project)] = [
                    ("Fix the failing Git tests", .attention, project),
                    ("Refactor the pane layout", .error, other),
                    ("Review the diff view", .attention, other),
                    ("Write the release notes", .done, project),
                    ("Add OSC 7501 parsing", .done, other),
                    ("Tidy the settings window", .done, project),
                ]
                for (name, kind, p) in samples {
                    let tab = p.addTab(select: false)
                    p.openConversation(in: tab, title: name, restoring: true)
                    tab.conversation?.alerts.send(kind)
                }
                // Two shown as working (they never finish).
                for (name, p, minutes) in [("Port the diff parser", project, 3.0), ("Run the live tests", other, 0.5)] {
                    let tab = p.addTab(select: false)
                    p.openConversation(in: tab, title: name, restoring: true)
                    tab.conversation?.turnStarted = Date().addingTimeInterval(-minutes * 60)
                    tab.conversation?.phase = .working
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { w.openActivity() }
            }
        }
        // -RapDebugTerminalStatus YES: a background terminal tab whose
        // "program" reports working, then blocked, then done (OSC 7501),
        // and asks for a notification (OSC 9), a few seconds apart; logs
        // what the terminal and the dropdown make of it.
        if UserDefaults.standard.bool(forKey: "RapDebugTerminalStatus") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let w = self.current, let project = w.state.project else { return }
                let tab = project.addTab(select: false)
                project.openTerminal(in: tab)
                guard let session = tab.terminal else { return }
                _ = session.view  // start it, though it isn't shown
                let steps: [(Double, String)] = [
                    (1, "\u{1B}]7501;state=working:app=test:msg=V29ya2luZw==\u{07}"),
                    (4, "\u{1B}]7501;state=blocked:kind=permission:app=test:msg=QXBwbHk/\u{07}"),
                    (7, "\u{1B}]7501;state=done:app=test:msg=QWxsIGRvbmU=\u{07}"),
                    (8, "\u{1B}]9;Build finished in Terminal\u{07}"),
                ]
                for (t, seq) in steps {
                    DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                        session.terminalView?.vt.writeLocal(seq)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                            let c = ActivityCenter.shared
                            NSLog("RapTerminalStatus summary=%@ line=%@ working=%@ entries=%@", String(describing: session.status.summary),
                                  session.statusLine ?? "-", c.working.map(\.title).joined(separator: ","),
                                  c.entries.map { "\($0.section):\($0.title)" }.joined(separator: ","))
                        }
                    }
                }
            }
        }
        // -RapDebugResume <session id>: a tab resuming that Claude Code
        // session; logs how long until its transcript has laid out.
        if let id = UserDefaults.standard.string(forKey: "RapDebugResume") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let project = self.current?.state.project else { return }
                let start = Date()
                let tab = project.addTab()
                project.openConversation(in: tab, sessionID: id, restoring: true)
                NSLog("RapDebugResume history read in %.0f ms, %d items", Date().timeIntervalSince(start) * 1000,
                      tab.conversation?.items.count ?? 0)
                DispatchQueue.main.async {
                    self.current?.window?.contentView?.layoutSubtreeIfNeeded()
                    self.current?.window?.displayIfNeeded()
                    NSLog("RapDebugResume shown in %.0f ms", Date().timeIntervalSince(start) * 1000)
                }
            }
        }
        // -RapDebugSwitchTo codex -RapDebugSwitchPrompt "…": a new conversation
        // with the default agent, switched to that one before anything is
        // sent (as the picker does), then sent the prompt.
        if let to = UserDefaults.standard.string(forKey: "RapDebugSwitchTo") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let project = self.current?.state.project, let provider = Providers.provider(id: to) else { return }
                let tab = project.addTab()
                project.openConversation(in: tab, provider: AgentStatus.shared.defaultProvider)
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    project.switchAgent(of: tab.activePane, in: tab, to: provider, model: nil, effort: nil)
                    NSLog("RapDebugSwitchTo now %@", tab.conversation?.provider.id ?? "?")
                    if let prompt = UserDefaults.standard.string(forKey: "RapDebugSwitchPrompt") { tab.conversation?.post(prompt) }
                }
            }
        }
        // -RapDebugPanes "right,terminal,down,conversation": pane steps on
        // the front tab, half a second apart (right, down, terminal,
        // conversation, zoom, left, up, close).
        if let steps = UserDefaults.standard.string(forKey: "RapDebugPanes") {
            for (i, step) in steps.split(separator: ",").enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2 + Double(i) * 0.5) {
                    guard let w = self.current, let p = w.state.project, let tab = p.selectedTab else { return }
                    switch step {
                    case "right": w.splitActivePane(.horizontal)
                    case "down": w.splitActivePane(.vertical)
                    case "terminal": p.openTerminal(in: tab)
                    case "conversation": p.openConversation(in: tab)
                    case "zoom": w.toggleZoom()
                    case "left": w.focusPane(.left)
                    case "up": w.focusPane(.up)
                    case "close": w.closeSelectedTab()
                    case "float": w.toggleFloat()
                    case "minimize": p.minimize(tab.activePane, in: tab)
                    default: break
                    }
                }
            }
        }
        // -RapDebugSnapshot /path.png [-RapDebugSnapshotDelay 4]: the
        // front window's views (or its sheet's) drawn to an image (no
        // screen capture needed).
        if let path = UserDefaults.standard.string(forKey: "RapDebugSnapshot") {
            let delay = UserDefaults.standard.double(forKey: "RapDebugSnapshotDelay")
            // -RapDebugSnapshotSeries 10: that many, a second apart (path-1.png, path-2.png…).
            let series = max(1, UserDefaults.standard.integer(forKey: "RapDebugSnapshotSeries"))
            for i in 0..<series {
            let path = series == 1 ? path : (path as NSString).deletingPathExtension + "-\(i + 1).png"
            DispatchQueue.main.asyncAfter(deadline: .now() + (delay > 0 ? delay : 4) + Double(i)) {
                // -RapDebugOpen settings: the Settings window.
                let open = UserDefaults.standard.string(forKey: "RapDebugOpen")
                let window = open == "settings" ? NSApp.windows.first { $0.contentViewController is NSTabViewController }
                    : open == "picker" ? FloatingPanel.shared.parentWindow?.childWindows?.first : self.current?.window
                // -RapDebugSnapshotFrame YES: with the title bar (the window's frame view).
                let frame = UserDefaults.standard.bool(forKey: "RapDebugSnapshotFrame")
                let content = (window?.attachedSheet ?? window)?.contentView
                guard let view = frame ? content?.superview : content,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                NSLog("RapSnapshot %@", (path as NSString).lastPathComponent)
            }
            }
        }
        // -RapDebugQuotes YES: quotes in the open conversation's composer,
        // and a sent prompt with quotes (shown only, not sent).
        if UserDefaults.standard.bool(forKey: "RapDebugQuotes") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard let c = self.current?.state.project?.selectedTab?.conversation else { return }
                let reply = c.items.last { $0.kind == .assistant }
                let sample = [Quote(text: "A point release like a 5.6 could still ship whenever the classifier pause lifts.",
                                    note: "How likely is that this quarter?"),
                              Quote(text: "Many of these sites contradict each other")]
                c.addQuotes(["Anthropic hasn't announced a successor to Opus 5.5 or given a release date."], source: reply?.id)
                c.quotes[0].note = "Is this still true?"
                c.addQuotes(["Smaller-scale work continues, including post-training of existing base models."], source: reply?.id)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    c.items.append(ConversationItem(kind: .user, text: QuoteFormat.prompt(sample, typed: "Summarise in one line.")))
                }
            }
        }
        // -RapDebugPrompt "…" [-RapDebugMode default]: a new conversation
        // in the front window's project, sent that prompt.
        if let prompt = UserDefaults.standard.string(forKey: "RapDebugPrompt") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                guard let project = self.current?.state.project else { return }
                let tab = project.addTab()
                // -RapDebugProvider codex: on another agent.
                let provider = Providers.provider(id: UserDefaults.standard.string(forKey: "RapDebugProvider")) ?? Providers.claude
                project.openConversation(in: tab, provider: provider)
                if let mode = UserDefaults.standard.string(forKey: "RapDebugMode") {
                    tab.conversation?.setPermissionMode(mode)
                }
                tab.conversation?.post(prompt)
                // -RapDebugDraft "/co" [-RapDebugDraftDelay 20]: typed into its composer later.
                if let draft = UserDefaults.standard.string(forKey: "RapDebugDraft"), let c = tab.conversation {
                    let delay = max(1, UserDefaults.standard.double(forKey: "RapDebugDraftDelay"))
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { c.draft = draft }
                }
                // -RapDebugHandoff codex -RapDebugHandoffPrompt "…": once the first
                // turn has ended, the conversation handed off to that agent in a
                // new tab, which is sent the prompt.
                if let toID = UserDefaults.standard.string(forKey: "RapDebugHandoff"), let c = tab.conversation {
                    func handOffWhenIdle() {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            guard c.phase == .idle && c.items.count > 1 else { handOffWhenIdle(); return }
                            guard let to = Providers.provider(id: toID) else { return }
                            project.handOff(c, upTo: nil, to: to, model: nil, after: tab)
                            NSLog("RapDebugHandoff opened")
                            if let next = UserDefaults.standard.string(forKey: "RapDebugHandoffPrompt") {
                                project.selectedTab?.conversation?.post(next)
                            }
                        }
                    }
                    handOffWhenIdle()
                }
                // -RapDebugThenPrompt "…": sent once the first turn has ended
                // (a prompt sent at the end of a long transcript).
                if let next = UserDefaults.standard.string(forKey: "RapDebugThenPrompt"), let c = tab.conversation {
                    func sendWhenIdle() {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            guard c.phase == .idle && c.items.count > 1 else { sendWhenIdle(); return }
                            NSLog("RapDebugThenPrompt sent")
                            // -RapDebugThenQuote YES: sent as a reply quoting the last answer, as by hand.
                            if UserDefaults.standard.bool(forKey: "RapDebugThenQuote"), let reply = c.items.last(where: { $0.kind == .assistant }) {
                                let lines = reply.text.split(separator: "\n").map(String.init)
                                c.addQuotes([lines.first ?? reply.text], source: reply.id)
                                c.quotes[0].note = "Why this one?"
                                c.addQuotes([lines.last ?? reply.text], source: reply.id)
                                c.draft = next
                                c.submit()
                            } else {
                                c.post(next)
                            }
                        }
                    }
                    sendWhenIdle()
                }
            }
        }
        #endif
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { newWindow(nil) }
        return true
    }

    /// False while Rap quits to move to Applications: nothing was loaded,
    /// so nothing may be saved over what's there.
    private var launched = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard launched else { return .terminateNow }
        if store.projects.contains(where: \.hasWorkingConversation) {
            let alert = NSAlert()
            alert.messageText = "Quit Rap?"
            alert.informativeText = "Claude is still working in some conversations. Quitting stops it; conversations resume when you reopen them."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn { ClaudeSetup.quitCancelled(); return .terminateCancel }
        } else if store.anyRunningProcess {
            let alert = NSAlert()
            alert.messageText = "Quit Rap?"
            alert.informativeText = "Programs are still running in some terminal tabs. Quitting stops them."
            alert.addButton(withTitle: "Quit")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn { ClaudeSetup.quitCancelled(); return .terminateCancel }
        }
        // Saved now: windows may close on the way out, and closing one
        // takes it off the list.
        terminating = true
        store.save(windows: windows.map(\.saved))
        return .terminateNow
    }

    private var terminating = false

    func applicationWillTerminate(_ notification: Notification) {
        guard launched else { return }
        store.save()
        // Devices following along are told Rap is going, before their agents stop.
        LinkController.shared.stopForQuit()
        // Claude Code first, all at once (close input, then signals), so
        // quitting waits at most a few seconds however many tabs there are.
        let panes = store.projects.flatMap(\.tabs).flatMap(\.panes)
        AgentSessions.stopAll(panes.compactMap { $0.conversation?.session })
        CodexHistory.shared.stop()
        panes.forEach { $0.terminal?.terminate() }
    }

    /// The saved projects couldn't be loaded (StateFile.swift): say what
    /// became of the file, once, after the windows are up.
    private func reportStateProblem(_ problem: StateFile.Problem) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Rap couldn’t load your saved projects"
        let notSaving = "Rap won’t save over it while it runs, so projects and tabs you change now won’t be kept after you quit."
        let shown: URL
        switch problem {
        case .unreadable(let kept?, let reason):
            alert.informativeText = "The file is damaged or from a newer version of Rap (\(reason)). It was kept as \(kept.lastPathComponent), and Rap started with no projects."
            shown = kept
        case .unreadable(nil, let reason):
            alert.informativeText = "The file is damaged or from a newer version of Rap (\(reason)), and couldn’t be moved aside. \(notSaving)"
            shown = store.file.url
        case .inaccessible(let reason):
            alert.informativeText = "The file couldn’t be opened (\(reason)). It was left as it is. \(notSaving)"
            shown = store.file.url
        }
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Show in Finder")
        if alert.runModal() == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([shown])
        }
    }

    // MARK: Windows

    private func restoreWindows() {
        var shown = Set<UUID>()
        for saved in store.savedWindows {
            let project = store.project(id: saved.projectID)
            if let id = project?.id {
                if shown.contains(id) { continue }
                shown.insert(id)
            }
            makeWindow(project: project, frame: saved.frame.map(NSRectFromString))
        }
        if windows.isEmpty { makeWindow(project: store.projects.first, frame: nil) }
    }

    @discardableResult
    private func makeWindow(project: Project?, frame: NSRect?) -> MainWindowController {
        let controller = MainWindowController(project: project, frame: frame)
        controller.onClose = { [weak self] c in
            guard let self, !self.terminating else { return }
            self.windows.removeAll { $0 === c }
            self.store.save(windows: self.windows.map(\.saved))
        }
        windows.append(controller)
        controller.showWindow(nil)
        return controller
    }

    /// Shows `project` in `controller`'s window, or a new window if nil. A
    /// project already open in another window is brought forward there.
    func open(_ project: Project, in controller: MainWindowController?) {
        if let other = windows.first(where: { $0.state.project?.id == project.id }) {
            other.show(project)
            return
        }
        if let controller {
            controller.show(project)
        } else {
            makeWindow(project: project, frame: nil)
        }
        store.save(windows: windows.map(\.saved))
    }

    /// Windows showing a project that's going away (and its worktrees, which
    /// go with it) switch to another: a worktree's window to its project.
    func projectWillBeRemoved(_ project: Project) {
        let going = Set([project.id] + store.worktrees(of: project).map(\.id))
        for w in windows {
            guard let id = w.state.project?.id, going.contains(id) else { continue }
            let shown = Set(windows.compactMap { $0.state.project?.id })
            let parent = store.parent(of: project).flatMap { going.contains($0.id) || shown.contains($0.id) ? nil : $0 }
            w.state.project = parent ?? store.projects.first { !going.contains($0.id) && !shown.contains($0.id) }
        }
    }

    /// The window that menu commands and shortcuts act on: the key window,
    /// or the one a dropdown panel belongs to.
    /// The window a sheet (Claude setup) goes on.
    var frontWindow: NSWindow? { current?.window }
    /// The front window's project (Settings shows its own permission defaults).
    var frontProject: Project? { current?.state.project }

    private var current: MainWindowController? {
        let key = NSApp.keyWindow
        let window = (key?.windowController as? MainWindowController) != nil ? key : (key?.parent ?? NSApp.mainWindow)
        if let c = window?.windowController as? MainWindowController { return c }
        // Nothing key (the app just started, or is in the background): the front window.
        let front = NSApp.orderedWindows.first { $0.windowController is MainWindowController }
        return front?.windowController as? MainWindowController ?? windows.last
    }

    // MARK: ⌘1…⌘9: projects while the switcher is open, notifications while theirs is, tabs otherwise (as Rex)

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let flags = e.modifierFlags.intersection([.command, .shift, .option, .control])
            guard flags == .command, let c = e.charactersIgnoringModifiers, let n = Int(c), (1...9).contains(n),
                  let w = self?.current else { return e }
            // The model picker's own ⌘1…⌘9 (its models).
            if FloatingPanel.shared.owner == AnyHashable("modelPicker") { return e }
            if w.state.switcherOpen { w.openSwitcherProject(number: n) }
            else if w.state.activityOpen { w.openActivityEntry(number: n) }
            else { w.selectTab(number: n) }
            return nil
        }
    }

    // MARK: Menu actions

    @objc func newWindow(_ sender: Any?) {
        let shown = Set(windows.compactMap { $0.state.project?.id })
        let project = store.projects.first { !shown.contains($0.id) }
        makeWindow(project: project, frame: nil)
    }

    @objc func newTab(_ sender: Any?) {
        if let w = current { w.newTab() } else { newWindow(nil) }
    }

    @objc func newTerminalTab(_ sender: Any?) { current?.newTerminalTab() }

    @objc func newProject(_ sender: Any?) {
        FloatingPanel.shared.close()
        if let w = current { w.newProject() } else { makeWindow(project: nil, frame: nil).newProject() }
    }

    @objc func closeTab(_ sender: Any?) {
        if FloatingPanel.shared.isOpen { FloatingPanel.shared.close(); return }
        if let w = current { w.closeSelectedTab() } else { NSApp.keyWindow?.performClose(nil) }
    }

    @objc func closeWindow(_ sender: Any?) {
        FloatingPanel.shared.close()
        (current?.window ?? NSApp.keyWindow)?.performClose(nil)
    }

    @objc func showSwitcher(_ sender: Any?) { current?.toggleSwitcher() }
    @objc func showGit(_ sender: Any?) { current?.toggleGit() }
    @objc func showActivity(_ sender: Any?) { current?.toggleActivity() }

    /// A notification clicked: its project (in the window showing it, else
    /// this one), its tab, its pane. Looking at it clears it.
    func go(to entry: ActivityCenter.Entry, from controller: MainWindowController?) {
        guard entry.isLive, let project = entry.project, let tab = entry.tab, let pane = entry.pane else { return }
        go(to: pane, in: tab, of: project, from: controller)
    }

    /// Runs `command` in a new terminal tab of the front project (a fix from
    /// Settings ▸ Agents, which checks again when it's next in front).
    func runInTerminal(_ command: String) {
        guard let w = current, let project = w.state.project else { return }
        let tab = project.addTab()
        project.openTerminal(in: tab)
        guard let session = tab.terminal else { return }
        _ = session.view   // start the shell
        w.window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            session.terminalView?.pty?.write(Data((command + "\n").utf8))
        }
    }

    /// A macOS notification clicked: the pane it came from, if it's still open.
    func go(toPane id: UUID) {
        for project in store.projects {
            for tab in project.tabs {
                if let pane = tab.pane(id) { go(to: pane, in: tab, of: project, from: nil); return }
            }
        }
    }

    private func go(to pane: Pane, in tab: Tab, of project: Project, from controller: MainWindowController?) {
        open(project, in: controller ?? current)
        project.select(tab)
        project.focus(pane, in: tab)
        NSApp.activate()
        ActivityCenter.shared.seen(pane.id)
    }

    @objc func splitRight(_ sender: Any?) { current?.splitActivePane(.horizontal) }
    @objc func splitDown(_ sender: Any?) { current?.splitActivePane(.vertical) }
    @objc func toggleZoomPane(_ sender: Any?) { current?.toggleZoom() }
    @objc func toggleFloatPane(_ sender: Any?) { current?.toggleFloat() }
    @objc func focusPaneLeft(_ sender: Any?) { current?.focusPane(.left) }
    @objc func focusPaneRight(_ sender: Any?) { current?.focusPane(.right) }
    @objc func focusPaneUp(_ sender: Any?) { current?.focusPane(.up) }
    @objc func focusPaneDown(_ sender: Any?) { current?.focusPane(.down) }

    @objc func toggleFullWidthConversations(_ sender: Any?) {
        Appearance.shared.fullWidthConversations.toggle()
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleFullWidthConversations(_:)) {
            item.state = Appearance.shared.fullWidthConversations ? .on : .off
        }
        let tab = current?.state.project?.selectedTab
        if item.action == #selector(closeTab(_:)) {
            item.title = tab?.isSplit == true ? "Close Pane" : "Close Tab"
        }
        if item.action == #selector(toggleZoomPane(_:)) {
            item.title = tab?.zoomedPaneID != nil ? "Restore Pane" : "Maximize Pane"
            return tab?.hasTiledSplit == true
        }
        if item.action == #selector(toggleFloatPane(_:)) {
            let floating = tab.map { $0.float($0.activePaneID) != nil } ?? false
            item.title = floating ? "Dock Pane" : "Float Pane"
            return floating || tab?.hasTiledSplit == true
        }
        if [#selector(focusPaneLeft(_:)), #selector(focusPaneRight(_:)), #selector(focusPaneUp(_:)),
            #selector(focusPaneDown(_:))].contains(item.action) {
            return tab?.isSplit == true
        }
        return true
    }
    @objc func nextTab(_ sender: Any?) { current?.selectNeighbourTab(1) }
    @objc func previousTab(_ sender: Any?) { current?.selectNeighbourTab(-1) }
}
