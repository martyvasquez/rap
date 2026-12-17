import AppKit
import Combine

/// A terminal tab: a shell that starts when first shown and keeps running
/// while hidden or while its workspace is in the background.
final class TerminalSession: ObservableObject, Identifiable {
    let id: UUID
    /// Where the shell started (restored as a fresh shell here).
    let startDirectory: String
    @Published private(set) var title = ""
    /// What's running in it now: the program's title (OSC 0/2), else its
    /// name; nil at the shell's prompt.
    @Published private(set) var program: String?
    /// The shell's current directory, as last seen.
    @Published private(set) var directory: String

    /// What the program in it says it's doing (OSC 7501).
    @Published private(set) var status = ProgramStatus()
    /// When its summary became working (for "how long" in the dropdown).
    private(set) var workingSince: Date?
    var isWorking: Bool { status.summary == .working }
    /// Done, error or needing you: for the notifications dropdown.
    let alerts = PassthroughSubject<Conversation.Alert, Never>()
    /// A notification the program asked for (OSC 9, OSC 777): title, body.
    var onDesktopNotification: ((String, String) -> Void)?
    private var hadProgram = false

    /// Called when the shell exits.
    var onExit: (() -> Void)?
    /// A terminal tab's: drawn on the page's background.
    var onPage = false

    private var _view: TerminalScrollView?
    private var cancellables: Set<AnyCancellable> = []
    private var poll: Timer?

    init(id: UUID = UUID(), cwd: String) {
        self.id = id
        self.startDirectory = cwd
        self.directory = cwd
    }

    var isStarted: Bool { _view != nil }

    /// The terminal view; starts the shell on first use.
    var view: TerminalScrollView {
        if let _view { return _view }
        let dir = FileManager.default.fileExists(atPath: startDirectory) ? startDirectory : NSHomeDirectory()
        let v = TerminalScrollView(cwd: dir)
        v.terminal.usesPageBackground = onPage
        _view = v
        v.terminal.onExit = { [weak self] _ in self?.onExit?() }
        v.terminal.onProgramStatus = { [weak self] report in self?.update { $0.apply(report) } }
        v.terminal.onPromptStart = { [weak self] in self?.update { $0.programEnded() } }
        v.terminal.onDesktopNotification = { [weak self] title, body in self?.onDesktopNotification?(title, body) }
        v.terminal.$title.combineLatest(v.terminal.$pwd)
            .sink { [weak self] _, _ in self?.refresh() }
            .store(in: &cancellables)
        // Without shell integration there's no OSC 7: follow the
        // foreground process (its name and directory) instead.
        poll = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
        return v
    }

    var terminalView: TerminalView? { _view?.terminal }

    var hasRunningProcess: Bool { _view?.terminal.pty?.hasRunningProcess ?? false }

    /// The tab's title: the program's title (OSC 0/2) unless it's the
    /// shell's `user@host:path`, else the directory's last component.
    private func refresh() {
        guard let t = _view?.terminal else { return }
        let pwd = !t.pwd.isEmpty ? t.pwd : (t.pty?.foregroundDirectory ?? directory)
        if pwd != directory { directory = pwd }
        let running: String?
        if t.pty?.hasRunningProcess == true {
            running = !t.title.isEmpty && !t.title.contains("@") ? t.title : t.pty?.foregroundName
        } else {
            running = nil
        }
        if running != program { program = running }
        // The program exited (polled: there's no event for it without
        // shell integration): what it was working on or asking is over.
        let has = t.pty?.hasRunningProcess == true
        if hadProgram && !has { update { $0.programEnded() } }
        hadProgram = has
        let name: String
        if !t.title.isEmpty, !t.title.contains("@") {
            name = t.title
        } else if let fg = t.pty?.foregroundName, t.pty?.hasRunningProcess == true {
            name = fg
        } else {
            name = pwd == NSHomeDirectory() ? "~" : (pwd as NSString).lastPathComponent
        }
        if name != title { title = name }
    }

    /// Changes the records, and says when that's news (done, error, blocked).
    private func update(_ change: (inout ProgramStatus) -> Void) {
        var new = status
        change(&new)
        guard new != status else { return }
        let old = status
        status = new
        if new.summary == .working, old.summary != .working { workingSince = Date() }
        if new.summary != .working { workingSince = nil }
        if let alert = new.alert(after: old) { alerts.send(alert) }
    }

    /// You looked at it: done and error have been seen.
    func statusSeen() { update { $0.seen() } }

    /// For the dropdown: the program and what it says ("claude · Waiting for approval").
    var statusLine: String? {
        guard let r = status.leading?.report else { return nil }
        let parts = [r.title.isEmpty ? (status.app ?? "") : r.title, r.message].map { UntrustedText.clean($0) }.filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func terminate() {
        poll?.invalidate()
        _view?.terminal.terminate()
    }

    /// Its tab's name: what's running, else the folder when it's not the
    /// one the shell started in, else "Terminal `number`".
    func label(number: Int) -> String {
        if let program { return program }
        if Self.same(directory, startDirectory) { return "Terminal \(number)" }
        return directory == NSHomeDirectory() ? "~" : (directory as NSString).lastPathComponent
    }

    /// The same folder (one may be spelled through a symlink, as /tmp).
    private static func same(_ a: String, _ b: String) -> Bool {
        func real(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path }
        return a == b || real(a) == real(b)
    }

    var displayTitle: String {
        if !title.isEmpty { return title }
        return directory == NSHomeDirectory() ? "~" : (directory as NSString).lastPathComponent
    }
}
