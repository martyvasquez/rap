import AppKit
import SwiftUI

/// What a pane's header buttons do.
struct PaneActions {
    var splitRight: () -> Void
    var splitDown: () -> Void
    var toggleZoom: () -> Void
    var close: () -> Void
    var focus: () -> Void
}

/// A tab's panes, laid out from its `PaneLayout`: each pane its own rounded
/// box (as the panel was), 8 pt apart, with a draggable divider in each gap.
/// A maximised pane fills the tab. One pane looks as a tab always did, with
/// a header on top (as in Rex).
final class TabPanesView: NSView {
    override var isFlipped: Bool { true }

    private(set) var boxes: [UUID: PaneBox] = [:]
    private var dividers: [DividerView] = []
    private var layoutModel: PaneLayout = .pane(UUID())
    private var zoomed: UUID?
    /// A divider dragged: the new ratio, live (`done` on mouse-up).
    var onRatio: ((UUID, CGFloat, Bool) -> Void)?

    static let gap: CGFloat = Theme.panelInset

    /// Shows `tab`'s panes: `make` gives a pane's box (kept between calls).
    func update(layout: PaneLayout, zoomed: UUID?, active: UUID, boxes make: (UUID) -> PaneBox) {
        self.layoutModel = layout
        self.zoomed = zoomed
        let ids = Set(layout.paneIDs)
        for (id, box) in boxes where !ids.contains(id) {
            box.removeFromSuperview()
            boxes[id] = nil
        }
        for id in layout.paneIDs {
            let box = make(id)
            if box.superview !== self { addSubview(box) }
            boxes[id] = box
            box.isActive = id == active && layout.paneIDs.count > 1
            box.isHidden = zoomed != nil && zoomed != id
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        if let zoomed, let box = boxes[zoomed] {
            box.frame = bounds
            dividers.forEach { $0.isHidden = true }
            return
        }
        let (frames, lines) = layoutModel.frames(in: bounds, gap: Self.gap)
        for (id, frame) in frames { boxes[id]?.frame = frame }
        // One divider view per gap, reused.
        while dividers.count < lines.count {
            let d = DividerView()
            d.onDrag = { [weak self] split, ratio, done in self?.dragged(split, ratio, done) }
            addSubview(d)
            dividers.append(d)
        }
        for (i, d) in dividers.enumerated() {
            if i < lines.count {
                d.isHidden = false
                d.divider = lines[i]
                d.frame = lines[i].frame
            } else {
                d.isHidden = true
            }
        }
    }

    private func dragged(_ split: UUID, _ ratio: CGFloat, _ done: Bool) {
        layoutModel = layoutModel.settingRatio(ratio, of: split)
        needsLayout = true
        onRatio?(split, ratio, done)
    }

    /// The pane under a point in the window (for focusing it on a click).
    func pane(at windowPoint: NSPoint) -> UUID? {
        let p = convert(windowPoint, from: nil)
        return boxes.first { !$0.value.isHidden && $0.value.frame.contains(p) }?.key
    }
}

/// The gap between two panes: drag it to resize them.
final class DividerView: NSView {
    var divider: PaneLayout.Divider?
    var onDrag: ((UUID, CGFloat, Bool) -> Void)?

    override func resetCursorRects() {
        guard let divider else { return }
        addCursorRect(bounds, cursor: divider.axis == .horizontal ? .resizeLeftRight : .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseDragged(with event: NSEvent) { report(event, done: false) }
    override func mouseUp(with event: NSEvent) { report(event, done: true) }

    private func report(_ event: NSEvent, done: Bool) {
        guard let divider, let superview else { return }
        let p = superview.convert(event.locationInWindow, from: nil)
        let a = divider.area
        let gap = TabPanesView.gap
        let ratio = divider.axis == .horizontal
            ? (p.x - a.minX - gap / 2) / max(1, a.width - gap)
            : (p.y - a.minY - gap / 2) / max(1, a.height - gap)
        onDrag?(divider.split, ratio, done)
    }
}

/// One pane: its own rounded box (the page colour, radius 10, a hairline
/// border), a header, and the pane's content under it.
final class PaneBox: NSView {
    override var isFlipped: Bool { true }

    let header: NSHostingView<AnyView>
    private(set) var body: NSView?
    static let headerHeight: CGFloat = 36

    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            layer?.borderColor = (isActive ? NSColor.white.withAlphaComponent(0.16) : Theme.NS.panelBorder).cgColor
        }
    }

    init(header: some View) {
        self.header = NSHostingView(rootView: AnyView(header))
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = Theme.NS.page.cgColor
        layer?.cornerRadius = Theme.panelRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = Theme.NS.panelBorder.cgColor
        self.header.sizingOptions = []
        addSubview(self.header)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Shows `view` under the header (no-op if it already does).
    func setBody(_ view: NSView) {
        guard body !== view else { return }
        body?.removeFromSuperview()
        body = view
        addSubview(view)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        body?.frame = NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: max(0, bounds.height - Self.headerHeight))
    }
}

// MARK: - The header

/// A pane's header (Rex): its icon and title; on the active pane, split
/// right, split down, maximise and close, each with its key.
struct PaneHeader: View {
    @ObservedObject var tab: Tab
    @ObservedObject var pane: Pane
    let actions: PaneActions

    private var active: Bool { tab.activePaneID == pane.id }
    private var zoomed: Bool { tab.zoomedPaneID == pane.id }

    var body: some View {
        HStack(spacing: 8) {
            PaneTitle(pane: pane, bright: active || !tab.isSplit, inSplit: tab.isSplit)
            Spacer(minLength: 8)
            if active {
                HStack(spacing: 2) {
                    button("rectangle.split.2x1", "Split Right", "⌘D", actions.splitRight)
                    button("rectangle.split.1x2", "Split Down", "⇧⌘D", actions.splitDown)
                    if tab.isSplit {
                        button(zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                               zoomed ? "Restore" : "Maximize", "⇧⌘↩", actions.toggleZoom, lit: zoomed)
                    }
                    button("xmark", tab.isSplit ? "Close Pane" : "Close Tab", "⌘W", actions.close)
                }
            }
        }
        .padding(.leading, 14).padding(.trailing, 8)
        .frame(height: PaneBox.headerHeight)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(perform: actions.focus)
        .environment(\.colorScheme, .dark)
    }

    private func button(_ symbol: String, _ title: String, _ key: String, _ action: @escaping () -> Void,
                        lit: Bool = false) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12))
                .foregroundStyle(lit ? Theme.accent : Theme.secondary)
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(HoverFill())
        .help("\(title) (\(key))")
    }
}

/// The pane's icon and title: `zsh ~/path` for a terminal, the
/// conversation's name, a diff's path, "New Pane".
private struct PaneTitle: View {
    @ObservedObject var pane: Pane
    let bright: Bool
    var inSplit = false

    var body: some View {
        Group {
            switch pane.content {
            case .new:
                label(Image(systemName: "plus.square").font(.system(size: 12)), inSplit ? "New Pane" : "New Tab", nil)
            case .terminal(let session):
                TerminalTitle(session: session, bright: bright)
            case .conversation(let c):
                ConversationTitle(conversation: c, bright: bright)
            case .diff(let path):
                label(Text("±").font(Theme.codeControl), (path as NSString).lastPathComponent,
                      (path as NSString).deletingLastPathComponent)
            }
        }
        .lineLimit(1)
    }

    private func label(_ icon: some View, _ title: String, _ detail: String?) -> some View {
        HStack(spacing: 7) {
            icon.foregroundStyle(Theme.secondary)
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(bright ? Theme.text : Theme.secondary)
            if let detail, !detail.isEmpty { Text(detail).font(.system(size: 13)).foregroundStyle(Theme.faint) }
        }
    }

    private struct TerminalTitle: View {
        @ObservedObject var session: TerminalSession
        let bright: Bool
        var body: some View {
            HStack(spacing: 7) {
                PromptGlyph().stroke(style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: 13, height: 13).foregroundStyle(Theme.secondary)
                Text(session.program ?? TerminalTabLabel.shell).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(bright ? Theme.text : Theme.secondary)
                Text((session.directory as NSString).abbreviatingWithTildeInPath).font(.system(size: 13))
                    .foregroundStyle(Theme.faint).truncationMode(.head)
            }
        }
    }

    private struct ConversationTitle: View {
        @ObservedObject var conversation: Conversation
        let bright: Bool
        var body: some View {
            HStack(spacing: 7) {
                Text("✻").font(.system(size: 13)).foregroundStyle(conversation.needsInput ? Theme.attention : Theme.secondary)
                Text(conversation.displayTitle).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(conversation.needsInput ? Theme.attention : bright ? Theme.text : Theme.secondary)
            }
        }
    }
}
