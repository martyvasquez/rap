import AppKit
import SwiftUI

/// What one window shows.
final class WindowState: ObservableObject {
    @Published var project: Project?
    @Published var switcherOpen = false
    @Published var switcherFilter = ""
    @Published var gitOpen = false
    @Published var activityOpen = false
    /// Room for the window buttons, from the bar's leading edge.
    @Published var leadingInset: CGFloat = 88
}

struct TitleBarActions {
    var toggleSwitcher: () -> Void
    var newTab: () -> Void
    var closeTab: (Tab) -> Void
    var closeOtherTabs: (Tab) -> Void
    var toggleGit: () -> Void
    var toggleActivity: () -> Void
}

/// The 44 px title bar (Mono.dc.html): the project pill, the tabs, a +.
/// In the chrome colour with no line under it. Hosted in the window's
/// title bar view, since views under a transparent title bar get no clicks.
struct TitleBar: View {
    @ObservedObject var state: WindowState
    let actions: TitleBarActions

    var body: some View {
        HStack(spacing: 10) {
            ProjectPill(state: state, action: actions.toggleSwitcher)
            if let project = state.project {
                TabStrip(project: project, actions: actions)
            } else {
                Spacer(minLength: 0)
            }
            ActivityBarButton(center: .shared, open: state.activityOpen, action: actions.toggleActivity)
            if let project = state.project {
                GitBarButton(git: project.git, open: state.gitOpen, action: actions.toggleGit)
            }
        }
        .padding(.leading, state.leadingInset)
        .padding(.trailing, 12)
        .frame(height: Theme.controlHeight)
        // On the window buttons' line: the middle of macOS's 40 pt title bar.
        .frame(maxHeight: .infinity, alignment: .center)
        .background(WindowDragArea())
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Project pill

private struct ProjectPill: View {
    @ObservedObject var state: WindowState
    @ObservedObject var store = ProjectStore.shared
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                // A worktree: the folder-git glyph in place of the folder, and its
                // project's name; the Git button says which worktree (its
                // branch), so the header doesn't say it twice.
                if state.project?.isWorktree == true {
                    FolderGitGlyph().stroke(Theme.secondary, style: .init(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13)
                } else {
                    FolderGlyph().stroke(Theme.secondary, style: .init(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13)
                }
                // A long name is cut short, not pushing the tabs over; all of
                // it on hover.
                Text(state.project.map { store.parent(of: $0)?.name ?? $0.name } ?? "Projects").font(Theme.controlMedium).foregroundStyle(Theme.text).lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: 200, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.controlHeight)
            .background(state.switcherOpen ? Theme.pillOpen : Theme.pill, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(state.project.map { "\(store.displayName($0)) — Projects (⌘P)" } ?? "Projects (⌘P)")
    }

}

// MARK: - Tabs

/// The tabs, as in a browser (MonoGroups): each 180 pt until the bar runs
/// out of room, then all shrink equally to 96 pt, then the strip scrolls.
/// The + follows the last tab. Where there are no tabs, the bar drags the
/// window.
private struct TabStrip: View {
    @ObservedObject var project: Project
    let actions: TitleBarActions

    static let widest: CGFloat = 180
    static let narrowest: CGFloat = 96
    static let gap: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let n = CGFloat(max(project.tabs.count, 1))
            let plus = Theme.controlHeight + Self.gap
            let fit = (geo.size.width - plus - Self.gap * (n - 1)) / n
            let width = min(Self.widest, max(Self.narrowest, fit.rounded(.down)))
            let content = width * n + Self.gap * (n - 1) + plus
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: Self.gap) {
                            ForEach(Array(project.tabs.enumerated()), id: \.element.id) { i, tab in
                                TabButton(tab: tab, selected: tab.id == project.selectedTabID, width: width,
                                          shortcut: i == project.tabs.count - 1 ? "⌘9" : i < 8 ? "⌘\(i + 1)" : nil,
                                          select: { project.select(tab) },
                                          rename: { project.rename(tab, to: $0) },
                                          close: { actions.closeTab(tab) },
                                          closeOthers: { actions.closeOtherTabs(tab) })
                                    .id(tab.id)
                            }
                            Button(action: actions.newTab) {
                                Image(systemName: "plus").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                                    .frame(width: Theme.controlHeight, height: Theme.controlHeight)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(HoverFill())
                            .help("New Tab (⌘T)")
                        }
                        .frame(height: geo.size.height)
                    }
                    .scrollIndicators(.never)
                    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    .frame(width: min(content, geo.size.width))
                    // The selected tab comes into view when it's off the edge.
                    .onChange(of: project.selectedTabID) { _, id in
                        guard let id, content > geo.size.width else { return }
                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id) }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

struct TabButton: View {
    @ObservedObject var tab: Tab
    let selected: Bool
    let width: CGFloat
    /// ⌘1…⌘8, ⌘9 for the last tab (as the shortcut works).
    let shortcut: String?
    let select: () -> Void
    let rename: (String) -> Void
    let close: () -> Void
    let closeOthers: () -> Void
    @State private var hovering = false
    @State private var renaming = false

    var body: some View {
        Group {
            if renaming {
                RenameField(editing: $renaming, initial: name, font: Theme.control, commit: rename)
            } else if let custom = tab.customName {
                HStack(spacing: 6) {
                    if tab.isWorking {
                        WorkingSpinner()
                    } else if tab.terminal != nil {
                        PromptGlyph().stroke(style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round)).frame(width: 12, height: 12)
                    } else if let c = tab.conversation {
                        AgentGlyph(provider: c.provider, size: 12)
                    }
                    Text(custom).font(Theme.control)
                }
                .foregroundStyle(selected ? Theme.text : Theme.secondary)
            } else {
                automaticLabel
            }
        }
        .lineLimit(1)
        .truncationMode(.tail)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Room for the × while it shows.
        .padding(.leading, 10).padding(.trailing, hovering ? 24 : 10)
        .frame(width: width, height: Theme.controlHeight)
        .background(selected ? Theme.activeTab : hovering ? Theme.hover : .clear,
                    in: RoundedRectangle(cornerRadius: Theme.controlRadius))
        .overlay(alignment: .trailing) {
            if hovering && !renaming {
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.secondary)
                        .frame(width: 16, height: 16)
                        .background(Theme.chrome.opacity(selected ? 0 : 0.6), in: RoundedRectangle(cornerRadius: 4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 4)
                .help("Close Tab (⌘W)")
            }
        }
        .contentShape(Rectangle())
        .help(tooltip)
        .onTapGesture(perform: select)
        .holdToRename {
            select()
            renaming = true
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Rename…") { select(); renaming = true }
            Divider()
            Button("Close Tab", action: close)
            Button("Close Other Tabs", action: closeOthers)
        }
    }

    /// The name as shown (what renaming starts from).
    private var name: String {
        if let custom = tab.customName { return custom }
        switch tab.content {
        case .new: return "New Tab"
        case .terminal: return tab.activePane.terminalName
        case .conversation(let c): return c.displayTitle
        case .diff(let path): return (path as NSString).lastPathComponent
        }
    }

    @ViewBuilder private var automaticLabel: some View {
        Group {
            switch tab.content {
            case .new:
                HStack(spacing: 6) {
                    if tab.isWorking { WorkingSpinner() }
                    Text("New Tab").font(Theme.control).foregroundStyle(selected ? Theme.text : Theme.secondary)
                }
            case .terminal(let session):
                TerminalTabLabel(session: session, selected: selected, name: tab.activePane.terminalName,
                                 working: tab.isWorking)
            case .conversation(let conversation):
                ConversationTabLabel(conversation: conversation, selected: selected, working: tab.isWorking)
            case .diff(let path):
                HStack(spacing: 6) {
                    if tab.isWorking { WorkingSpinner() } else { Text("±").font(Theme.codeControl) }
                    Text((path as NSString).lastPathComponent).font(Theme.codeControl)
                }
                .foregroundStyle(selected ? Theme.text : Theme.secondary)
            }
        }
    }
}

/// The Git button (Mono.dc.html): branch in SF Mono, then changed files and
/// commits to push (`+3 ↑1`). Filled while its popover is open. Hidden
/// outside a git repository.
private struct GitBarButton: View {
    @ObservedObject var git: GitChanges
    let open: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        if git.state == .loaded {
            Button(action: action) {
                HStack(spacing: 7) {
                    BranchGlyph().stroke(Theme.secondary, style: .init(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13)
                    Text(git.branch ?? "detached").font(Theme.codeControl).foregroundStyle(Theme.text).lineLimit(1)
                    if !counts.isEmpty {
                        Text(counts).font(Theme.control.monospacedDigit()).foregroundStyle(Theme.secondary)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: Theme.controlHeight)
                // Hover fills it as it does a tab; open, a little more.
                .background(open ? Theme.pillOpen : hovering ? Theme.hover : .clear,
                            in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Git (⌘G)")
        }
    }

    private var counts: String {
        var parts: [String] = []
        if !git.files.isEmpty { parts.append("+\(git.files.count)") }
        if git.unpushedCount > 0 { parts.append("↑\(git.unpushedCount)") }
        if git.behind > 0 { parts.append("↓\(git.behind)") }
        return parts.joined(separator: " ")
    }
}

/// The eye (as in Rex): opens the notifications dropdown. With the number
/// of notifications beside it when there are any.
private struct ActivityBarButton: View {
    @ObservedObject var center: ActivityCenter
    let open: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "eye").font(.system(size: 13)).foregroundStyle(center.count > 0 ? Theme.text : Theme.secondary)
                if center.count > 0 {
                    Text("\(center.count)").font(Theme.control.monospacedDigit()).foregroundStyle(Theme.text)
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: Theme.controlHeight)
            .frame(height: Theme.controlHeight)
            .background(open ? Theme.pillOpen : hovering ? Theme.hover : .clear,
                        in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(center.count == 0 ? "Notifications (⌘J)" : "\(center.count) notification\(center.count == 1 ? "" : "s") (⌘J)")
    }
}

/// A conversation tab: its name in SF Pro 13. Orange while Claude waits on
/// you; brighter, with a spinner for its icon, while it works (or another
/// of the tab's panes does).
private struct ConversationTabLabel: View {
    @ObservedObject var conversation: Conversation
    let selected: Bool
    var working = false

    var body: some View {
        // The sparkle (the app icon's star), as a terminal has `>_`.
        HStack(spacing: 6) {
            if working && !conversation.needsInput {
                WorkingSpinner()
            } else {
                // Its agent's mark (the name turns orange while it waits on you).
                AgentGlyph(provider: conversation.provider, size: 12)
            }
            Text(conversation.displayTitle)
                .font(Theme.control)
                .foregroundStyle(conversation.needsInput ? Theme.attention
                                 : selected || conversation.phase == .working ? Theme.text : Theme.secondary)
        }
    }
}

/// A terminal tab: `>_` and what's running (the shell at its prompt), in SF Mono 12.
struct TerminalTabLabel: View {
    @ObservedObject var session: TerminalSession
    let selected: Bool
    /// The pane's name given by hand, in place of what's running.
    var name: String? = nil
    /// A conversation in another of the tab's panes is working.
    var working = false

    var body: some View {
        HStack(spacing: 6) {
            if working {
                WorkingSpinner()
            } else {
                PromptGlyph().stroke(style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: 12, height: 12)
            }
            Text(name ?? "Terminal").font(Theme.control)
        }
        .foregroundStyle(selected ? Theme.text : Theme.secondary)

    }

    static let shell = (PTYProcess.loginShell as NSString).lastPathComponent
}

/// Claude working: a small spinning arc, in place of a tab's or pane's icon.
struct WorkingSpinner: View {
    var size: CGFloat = 11

    var body: some View {
        // Driven by the clock, so the turning can't animate anything around it.
        TimelineView(.animation) { context in
            let turn = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.9) / 0.9
            Circle().trim(from: 0, to: 0.7)
                .stroke(Theme.text, style: .init(lineWidth: 1.6, lineCap: .round))
                .frame(width: size - 1.5, height: size - 1.5)
                .rotationEffect(.degrees(turn * 360))
                .frame(width: size, height: size)
        }
    }
}

/// The design's terminal glyph (16-unit viewBox).
nonisolated struct PromptGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(3, 4.5)); path.addLine(to: p(6.5, 8)); path.addLine(to: p(3, 11.5))
        path.move(to: p(8.5, 11.5)); path.addLine(to: p(13, 11.5))
        return path
    }
}

struct HoverFill: ButtonStyle {
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.activeTab : hovering ? Theme.hover : .clear,
                        in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .onHover { hovering = $0 }
    }
}

// MARK: - Dragging the window by its bar

/// Drags the window, and double-click zooms or minimizes as System
/// Settings says. (From Toasty's TitlebarTabs.swift.) In the system's own
/// title-bar strip macOS does that itself: doing it here too zoomed twice,
/// and the window sprang back. Below it (Rap's bar is taller), it's ours.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
                if event.locationInWindow.y >= window.contentLayoutRect.maxY { return }
                let defaults = UserDefaults.standard
                switch defaults.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                case "Maximize", "Fill": window.performZoom(nil)
                default:
                    if defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick") { window.performMiniaturize(nil) }
                    else { window.performZoom(nil) }
                }
            } else {
                window.performDrag(with: event)
            }
        }
    }
}

extension TabButton {
    /// What the tab is, then its key: "zsh · ~/Development/rap (⌘2)".
    var tooltip: String {
        var what: String
        switch tab.content {
        case .new: what = "New Tab"
        case .terminal(let s): what = "\(tab.activePane.terminalName) · \((s.directory as NSString).abbreviatingWithTildeInPath)"
        case .conversation(let c):
            what = c.displayTitle + (c.needsInput ? " · waiting for you" : c.phase == .working ? " · working" : "")
        case .diff(let path): what = path
        }
        if let custom = tab.customName { what = custom + " · " + what }
        return shortcut.map { "\(what) (\($0))" } ?? what
    }
}
