import AppKit
import SwiftUI

/// What one window shows.
final class WindowState: ObservableObject {
    @Published var project: Project?
    @Published var switcherOpen = false
    @Published var switcherFilter = ""
    @Published var gitOpen = false
    /// Room for the window buttons, from the bar's leading edge.
    @Published var leadingInset: CGFloat = 88
}

struct TitleBarActions {
    var toggleSwitcher: () -> Void
    var newTab: () -> Void
    var closeTab: (Tab) -> Void
    var closeOtherTabs: (Tab) -> Void
    var toggleGit: () -> Void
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
            if let project = state.project {
                GitBarButton(git: project.git, open: state.gitOpen, action: actions.toggleGit)
            }
        }
        .padding(.leading, state.leadingInset)
        .padding(.trailing, 12)
        .frame(height: Theme.controlHeight)
        // Hosted in macOS's 40 pt title bar, which is shorter than the bar:
        // the controls are padded down onto the bar's middle (they still end
        // inside the 40 pt, where clicks land).
        .padding(.top, (Theme.titleBarHeight - Theme.controlHeight) / 2)
        .frame(maxHeight: .infinity, alignment: .top)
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
                FolderGlyph().stroke(Theme.secondary, style: .init(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
                    .frame(width: 13, height: 13)
                Text(state.project?.name ?? "Projects").font(Theme.controlMedium).foregroundStyle(Theme.text).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: Theme.controlHeight)
            .background(state.switcherOpen ? Theme.pillOpen : Theme.pill, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Switch project (⌘P)")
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
                            ForEach(project.tabs) { tab in
                                TabButton(tab: tab, selected: tab.id == project.selectedTabID, width: width,
                                          select: { project.select(tab) },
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

private struct TabButton: View {
    @ObservedObject var tab: Tab
    let selected: Bool
    let width: CGFloat
    let select: () -> Void
    let close: () -> Void
    let closeOthers: () -> Void
    @State private var hovering = false

    var body: some View {
        Group {
            switch tab.content {
            case .new:
                Text("New Tab").font(Theme.control).foregroundStyle(selected ? Theme.text : Theme.secondary)
            case .terminal(let session):
                TerminalTabLabel(session: session, selected: selected)
            case .conversation(let conversation):
                ConversationTabLabel(conversation: conversation, selected: selected)
            case .diff(let path):
                HStack(spacing: 6) {
                    Text("±").font(Theme.codeControl)
                    Text((path as NSString).lastPathComponent).font(Theme.codeControl)
                }
                .foregroundStyle(selected ? Theme.text : Theme.secondary)
                .help(path)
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
            if hovering {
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
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Close Tab", action: close)
            Button("Close Other Tabs", action: closeOthers)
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
                .background(open ? Theme.pillOpen : .clear, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
                .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(Theme.hairline, lineWidth: 0.5))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Git (⇧⌘G)")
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

/// A conversation tab: its name in SF Pro 13. Orange while Claude waits on
/// you; brighter while it works (no dots on tabs, as in the design).
private struct ConversationTabLabel: View {
    @ObservedObject var conversation: Conversation
    let selected: Bool

    var body: some View {
        Text(conversation.displayTitle)
            .font(Theme.control)
            .foregroundStyle(conversation.needsInput ? Theme.attention
                             : selected || conversation.phase == .working ? Theme.text : Theme.secondary)
            .help(conversation.needsInput ? "Waiting for you" : conversation.phase == .working ? "Working" : conversation.displayTitle)
    }
}

/// A terminal tab: `>_` and what's running (the shell at its prompt), in SF Mono 12.
private struct TerminalTabLabel: View {
    @ObservedObject var session: TerminalSession
    let selected: Bool

    var body: some View {
        HStack(spacing: 6) {
            PromptGlyph().stroke(style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                .frame(width: 12, height: 12)
            Text(session.program ?? Self.shell).font(Theme.codeControl)
        }
        .foregroundStyle(selected ? Theme.text : Theme.secondary)
        .help(session.directory)
    }

    static let shell = (PTYProcess.loginShell as NSString).lastPathComponent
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
/// Settings says. (From Toasty's TitlebarTabs.swift.)
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            if event.clickCount == 2 {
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
