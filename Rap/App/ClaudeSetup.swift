import AppKit
import SwiftUI

/// What conversations need on this Mac, checked at every launch (from
/// Toasty's ClaudeSetup, without Node or the SDK: Rap talks to `claude`
/// directly).
///
/// What can be wrong: Claude Code missing, older than Rap has been tested
/// with, or not signed in. With everything in place the check is silent.
/// Otherwise a sheet covers the window until it's fixed: Fix in Terminal runs
/// the missing steps in a terminal inside the sheet, checks again when they
/// finish, and the sheet closes itself once everything passes. There's no way
/// to skip it; Quit Rap is the other way out. (Rap ▸ Check Agent Setup… now
/// opens Settings ▸ Agents, covering every agent.) Rap ▸ Check Claude Setup… showed
/// it any time.
@MainActor
final class ClaudeSetup: ObservableObject {
    /// The oldest Claude Code Rap has been checked against (gate/, the
    /// stream-json protocol). Newer ones are fine; it updates itself.
    nonisolated static let minimumClaude = "2.1.348"
    static let claudeInstall = "curl -fsSL https://claude.ai/install.sh | bash"

    enum Status: Equatable {
        case found(path: String, version: String?)
        case tooOld(path: String, version: String)
        case missing

        var isOK: Bool { if case .found = self { true } else { false } }
    }

    /// From `claude auth status`.
    enum SignIn: Equatable {
        case signedIn(email: String?)
        case signedOut
        /// No `claude` to ask, or it didn't answer: not held against setup.
        case unknown
    }

    enum Fix: Equatable {
        case idle
        case running
        /// It ended with this status; nonzero leaves its output up.
        case finished(Int32)
    }

    @Published private(set) var checking = true
    @Published private(set) var claude: Status = .missing
    @Published private(set) var signIn: SignIn = .unknown
    @Published private(set) var fix: Fix = .idle
    /// The terminal Fix in Terminal runs in.
    private(set) var fixTerminal: TerminalScrollView?
    /// Shown at launch because something was missing: closes by itself once
    /// everything passes.
    var closesWhenReady = false

    var allSet: Bool { !checking && claude.isOK && signIn != .signedOut }

    #if DEBUG
    /// Debug only: pretend these are wrong ("claude", "oldclaude",
    /// "signedout"), to see the sheet on a Mac that has everything:
    /// -RapDebugSetup claude
    var simulate: Set<String> = []
    #endif

    /// Looks for `claude` (asking the login shell again when `fresh`), reads
    /// its version and whether it's signed in.
    func check(fresh: Bool = false) {
        checking = true
        ClaudeEnvironment.resolve(fresh: fresh) { [weak self] found in
            Task.detached(priority: .userInitiated) {
                let version = found.claude.flatMap { Self.version(of: $0, environment: found.variables) }
                let signIn = found.claude.map { Self.signIn(claude: $0, environment: found.variables) } ?? .unknown
                await MainActor.run { self?.finish(path: found.claude, version: version, signIn: signIn) }
            }
        }
    }

    private func finish(path: String?, version: String?, signIn: SignIn) {
        if let path {
            if let version, Self.isOlder(version, than: Self.minimumClaude) {
                claude = .tooOld(path: path, version: version)
            } else {
                claude = .found(path: path, version: version)
            }
        } else {
            claude = .missing
        }
        self.signIn = path == nil ? .unknown : signIn
        #if DEBUG
        if simulate.contains("claude") { claude = .missing; self.signIn = .unknown }
        if simulate.contains("oldclaude") { claude = .tooOld(path: "~/.local/bin/claude", version: "2.1.200") }
        if simulate.contains("signedout") { self.signIn = .signedOut }
        #endif
        checking = false
        if allSet, closesWhenReady {
            // A beat to see it turn green.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                guard let self, self.allSet else { return }
                Self.dismiss()
            }
        }
    }

    /// `claude --version` → "2.1.349". Nil if it doesn't answer in a few seconds.
    nonisolated private static func version(of tool: String, environment: [String: String]) -> String? {
        guard let text = run(tool, ["--version"], environment: environment),
              let r = text.range(of: #"\d+\.\d+(\.\d+)?"#, options: .regularExpression) else { return nil }
        return String(text[r])
    }

    /// `claude auth status --json`: local, no network.
    nonisolated private static func signIn(claude: String, environment: [String: String]) -> SignIn {
        guard let text = run(claude, ["auth", "status", "--json"], environment: environment) else { return .unknown }
        return parseSignIn(text)
    }

    nonisolated static func parseSignIn(_ text: String) -> SignIn {
        guard let start = text.firstIndex(of: "{"),
              let json = try? JSONSerialization.jsonObject(with: Data(text[start...].utf8)) as? [String: Any],
              let loggedIn = json["loggedIn"] as? Bool else { return .unknown }
        return loggedIn ? .signedIn(email: json["email"] as? String) : .signedOut
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String], environment: [String: String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.environment = environment
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let timer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timer)
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timer.cancel()
        return String(decoding: data, as: UTF8.self)
    }

    nonisolated static func isOlder(_ version: String, than minimum: String) -> Bool {
        version.compare(minimum, options: .numeric) == .orderedAscending
    }

    // MARK: Fixing

    /// The shell command that fixes what's wrong.
    var fixCommand: String? {
        var steps: [(String, String)] = []
        switch claude {
        case .missing: steps.append(("Installing Claude Code", Self.claudeInstall))
        // The `claude` the check found, by path; Homebrew's is updated by Homebrew.
        case .tooOld(let path, _):
            let brew = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first { FileManager.default.isExecutableFile(atPath: $0) }
            let update = Self.homebrewPackage(path).flatMap { package in brew.map { "\($0) upgrade \(package)" } }
            steps.append(("Updating Claude Code", update ?? "\(Self.shellQuoted(path)) update"))
        case .found: break
        }
        if claude == .missing || signIn == .signedOut {
            steps.append(("Signing in to Claude", "claude auth login"))
        }
        return Self.script(steps)
    }

    /// zsh: each step under a bold heading, stopping at the first failure.
    /// `~/.local/bin` first, where the installer puts `claude`.
    nonisolated static func script(_ steps: [(title: String, command: String)]) -> String? {
        guard !steps.isEmpty else { return nil }
        let parts = steps.map { "printf '\\033[1m%s…\\033[0m\\n\\n' '\($0.title)' && \($0.command) && echo" }
        return (["export PATH=\"$HOME/.local/bin:$PATH\""] + parts).joined(separator: " && ")
    }

    /// The Homebrew formula or cask `path` comes from, nil when it isn't Homebrew's.
    nonisolated static func homebrewPackage(_ path: String) -> String? {
        let parts = URL(fileURLWithPath: path).resolvingSymlinksInPath().path.split(separator: "/").map(String.init)
        guard let i = parts.firstIndex(where: { $0 == "Caskroom" || $0 == "Cellar" }), i + 1 < parts.count,
              parts[i + 1].range(of: #"^[a-z0-9@._+-]+$"#, options: .regularExpression) != nil else { return nil }
        return parts[i + 1]
    }

    nonisolated static func shellQuoted(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func runFix() {
        guard let command = fixCommand, fix != .running else { return }
        fixTerminal?.terminal.terminate()
        let view = TerminalScrollView(cwd: NSHomeDirectory(), command: command, shell: "/bin/zsh")
        view.terminal.onExit = { [weak self] status in
            guard let self else { return }
            self.fix = .finished(status)
            self.check(fresh: true)
        }
        fixTerminal = view
        fix = .running
        DispatchQueue.main.async { view.window?.makeFirstResponder(view.terminal) }
    }

    func stopFix() { fixTerminal?.terminal.terminate() }

    // MARK: Presenting

    private static var sheetWindow: NSWindow?
    private static var sheetModel: ClaudeSetup?

    /// Every launch: quiet when everything's there; otherwise the sheet.
    static func checkAtLaunch() {
        let model = ClaudeSetup()
        model.closesWhenReady = true
        #if DEBUG
        if let s = UserDefaults.standard.string(forKey: "RapDebugSetup") {
            model.simulate = Set(s.split(separator: ",").map(String.init))
        }
        #endif
        model.check()
        Task {
            while model.checking { try? await Task.sleep(for: .milliseconds(100)) }
            guard !model.allSet else { return }
            // Rap needs one agent, not Claude Code in particular: quiet when
            // another that's turned on is ready, or Claude Code is turned off.
            let status = AgentStatus.shared
            for _ in 0..<50 where Providers.all.contains(where: { status.state($0) == .checking }) {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let others = Providers.all.filter { $0.id != "claude" && AgentStatus.isEnabled($0) && status.state($0).isReady }
            if !AgentStatus.isEnabled(Providers.claude) || !others.isEmpty { return }
            present(model)
        }
    }

    /// Rap ▸ Check Claude Setup…: always shows, checking afresh.
    static func show() {
        let model = ClaudeSetup()
        model.check(fresh: true)
        present(model)
    }

    private static func present(_ model: ClaudeSetup) {
        guard sheetWindow == nil, let window = AppDelegate.shared.frontWindow else { return }
        let host = NSHostingController(rootView: ClaudeSetupView(model: model) { dismiss() })
        host.sizingOptions = [.preferredContentSize]
        let sheet = NSWindow(contentViewController: host)
        sheet.appearance = NSAppearance(named: .darkAqua)
        sheetWindow = sheet
        sheetModel = model
        window.beginSheet(sheet)
    }

    /// The sheet Quit Rap closed, until the quit goes through.
    private static var quitModel: ClaudeSetup?

    /// AppKit ignores a quit while the window has a sheet: close it first,
    /// quit once it's gone, and bring it back if the quit is cancelled.
    static func quit() {
        let window = sheetWindow?.sheetParent
        quitModel = sheetModel
        dismiss()
        func whenClosed(_ tries: Int) {
            if window?.attachedSheet == nil || tries == 0 { NSApp.terminate(nil); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { whenClosed(tries - 1) }
        }
        whenClosed(40)
    }

    static func quitCancelled() {
        guard let model = quitModel else { return }
        quitModel = nil
        present(model)
    }

    static func dismiss() {
        sheetModel?.stopFix()
        sheetModel = nil
        if let sheet = sheetWindow { sheet.sheetParent?.endSheet(sheet) }
        sheetWindow = nil
    }
}

/// Rap ▸ Check Claude Setup…
final class ClaudeSetupMenu: NSObject {
    static let shared = ClaudeSetupMenu()
    @objc func show(_ sender: Any?) { ClaudeSetup.show() }
}

struct ClaudeSetupView: View {
    @ObservedObject var model: ClaudeSetup
    let dismiss: () -> Void

    private var ready: Bool { model.allSet }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(ready ? "Claude is ready" : "Set up Claude Code")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.white)
                Text(ready ? "Everything Rap needs is on this Mac."
                           : "Rap runs Claude Code on this Mac. Fix the items below to continue.")
                    .font(Theme.control).foregroundStyle(Theme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)

            Rectangle().fill(Theme.separator).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 16) {
                claudeRow
                signInRow
            }
            .padding(20)

            if let terminal = model.fixTerminal, !ready {
                TerminalBox(view: terminal)
                    .frame(height: 240)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
                    .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.hairline))
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
            }

            if let note {
                Text(note)
                    .font(Theme.small).foregroundStyle(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
            }

            Rectangle().fill(Theme.separator).frame(height: 0.5)

            HStack {
                if ready {
                    Spacer()
                    Button("Done", action: dismiss).keyboardShortcut(.defaultAction)
                } else {
                    Button("Quit Rap") { ClaudeSetup.quit() }
                    Spacer()
                    if model.fix == .running {
                        Button("Stop") { model.stopFix() }
                    } else {
                        Button("Check Again") { model.check(fresh: true) }
                            .disabled(model.checking)
                        if model.fixCommand != nil {
                            Button(model.fix == .idle ? "Fix in Terminal" : "Try Again") { model.runFix() }
                                .keyboardShortcut(.defaultAction)
                                .disabled(model.checking)
                        }
                    }
                }
            }
            .padding(16)
        }
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.page)
    }

    private var note: String? {
        guard !ready, !model.checking else { return nil }
        switch model.fix {
        case .running: return "Follow the steps in the terminal. Signing in opens your browser."
        case .finished(let status) where status != 0: return "That didn't finish. Check the terminal above, then try again."
        default: return model.claude == .missing ? "Already installed? Rap looks on your login shell's PATH." : nil
        }
    }

    @ViewBuilder private var claudeRow: some View {
        switch model.claude {
        case .found(let path, let version):
            Row(state: .ok, title: "Claude Code", detail: (version.map { "Version \($0) at " } ?? "At ") + abbreviate(path),
                checking: model.checking)
        case .tooOld(let path, let version):
            Row(state: .warning, title: "Claude Code",
                detail: "Version \(version) at \(abbreviate(path)) is too old. Rap needs \(ClaudeSetup.minimumClaude) or later.",
                checking: model.checking)
        case .missing:
            Row(state: .missing, title: "Claude Code", detail: "Not installed.", checking: model.checking)
        }
    }

    @ViewBuilder private var signInRow: some View {
        switch model.signIn {
        case .signedIn(let email):
            Row(state: .ok, title: "Claude account", detail: email.map { "Signed in as \($0)" } ?? "Signed in.",
                checking: model.checking)
        case .signedOut:
            Row(state: .missing, title: "Claude account", detail: "Not signed in.", checking: model.checking)
        case .unknown:
            Row(state: model.claude == .missing ? .missing : .ok, title: "Claude account",
                detail: model.claude == .missing ? "Sign in after installing Claude Code." : "Signed in.",
                checking: model.checking)
        }
    }

    private func abbreviate(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    private enum RowState { case ok, warning, missing }

    private struct Row: View {
        let state: RowState
        let title: String
        let detail: String
        let checking: Bool

        var body: some View {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Group {
                    if checking {
                        ProgressView().controlSize(.mini)
                    } else {
                        switch state {
                        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.attention)
                        case .missing: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.error)
                        }
                    }
                }
                .font(.system(size: 13))
                .frame(width: 16)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Theme.controlMedium).foregroundStyle(Color.white)
                    Text(checking ? "Checking…" : detail)
                        .font(Theme.small).foregroundStyle(Theme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private struct TerminalBox: NSViewRepresentable {
        let view: TerminalScrollView
        func makeNSView(context: Context) -> TerminalScrollView { view }
        func updateNSView(_ nsView: TerminalScrollView, context: Context) {}
    }
}
