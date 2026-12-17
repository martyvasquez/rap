import AppKit
import SwiftUI

/// What a pane's header buttons do.
struct PaneActions {
    var splitRight: () -> Void
    var splitDown: () -> Void
    var toggleZoom: () -> Void
    var toggleFloat: () -> Void
    var minimize: () -> Void
    var close: () -> Void
    var focus: () -> Void
    /// The pane renamed (held title): empty goes back to the automatic name.
    var rename: (String) -> Void
    /// A floating pane's header dragged (window points; `done` on release).
    var drag: (CGSize, Bool) -> Void
}

/// A tab's panes, laid out from its `PaneLayout`: each pane its own rounded
/// box (as the panel was), 8 pt apart, with a draggable divider in each gap.
/// A maximised pane fills the tab. Floating panes sit over the split as
/// cards; minimised ones are capsules in the bottom-right corner.
final class TabPanesView: NSView {
    override var isFlipped: Bool { true }

    private(set) var boxes: [UUID: PaneBox] = [:]
    private var dividers: [DividerView] = []
    private var layoutModel: PaneLayout = .pane(UUID())
    private var zoomed: UUID?
    private var floats: [Tab.Float] = []
    private var taskbar: NSView?
    /// A divider dragged: the new ratio, live (`done` on mouse-up).
    var onRatio: ((UUID, CGFloat, Bool) -> Void)?
    /// A floating pane moved or resized.
    var onFloatFrame: ((UUID, CGRect, Bool) -> Void)?

    static let gap: CGFloat = Theme.panelInset
    static let minFloat = CGSize(width: 260, height: 160)

    /// Shows a tab's panes: `make` gives a pane's box (kept between calls).
    func update(layout: PaneLayout, zoomed: UUID?, active: UUID, floats: [Tab.Float], taskbar: NSView,
                boxes make: (UUID) -> PaneBox) {
        self.layoutModel = layout
        self.zoomed = zoomed
        self.floats = floats
        let tiled = layout.paneIDs
        let ids = Set(tiled + floats.map(\.pane))
        for (id, box) in boxes where !ids.contains(id) {
            box.removeFromSuperview()
            boxes[id] = nil
        }
        let many = ids.count > 1
        for id in tiled {
            let box = make(id)
            if box.superview !== self { addSubview(box) }
            boxes[id] = box
            box.isFloating = false
            box.isActive = id == active && many
            box.isHidden = zoomed != nil && zoomed != id
        }
        // Floating cards above the split, back to front, then the capsules.
        let minimized = Set(floats.filter(\.minimized).map(\.pane))
        var shrinking: [(UUID, NSImage, CGRect)] = []
        for f in floats {
            let box = make(f.pane)
            boxes[f.pane] = box
            box.isFloating = true
            box.isActive = f.pane == active
            // Just minimised: a picture of it, before it's hidden, to shrink away.
            if f.minimized, !wasMinimized.contains(f.pane), !box.isHidden, box.window != nil,
               let image = box.snapshot() {
                shrinking.append((f.pane, image, box.frame))
            }
            box.isHidden = f.minimized
            box.onResize = { [weak self] delta, done in self?.resizeFloat(f.pane, by: delta, done: done) }
            addSubview(box, positioned: .above, relativeTo: nil)
        }
        if taskbar.superview !== self { addSubview(taskbar) } else { addSubview(taskbar, positioned: .above, relativeTo: nil) }
        self.taskbar = taskbar
        taskbar.isHidden = minimized.isEmpty
        let growing = wasMinimized.subtracting(minimized).filter { id in floats.contains { $0.pane == id } }
        wasMinimized = minimized
        needsLayout = true
        // Animate after layout, when the capsules and frames are where they'll be.
        guard !shrinking.isEmpty || !growing.isEmpty else { return }
        layoutSubtreeIfNeeded()
        for (_, image, from) in shrinking { fly(image, from: from, to: capsuleRect, appearing: false) }
        for id in growing {
            guard let box = boxes[id], let image = box.snapshot() else { continue }
            box.alphaValue = 0
            fly(image, from: capsuleRect, to: box.frame, appearing: true) { box.alphaValue = 1 }
        }
    }

    /// Floating panes minimised as of the last update.
    private var wasMinimized: Set<UUID> = []

    /// Where minimised panes go: the capsules in the bottom-right corner.
    private var capsuleRect: CGRect {
        if let taskbar, !taskbar.isHidden, taskbar.frame.width > 0 { return taskbar.frame }
        return CGRect(x: bounds.maxX - 232, y: bounds.maxY - 56, width: 220, height: 44)
    }

    /// A pane's picture moving (and fading) between its card and the corner,
    /// so you can see where a minimised pane went and where it came from.
    private func fly(_ image: NSImage, from: CGRect, to: CGRect, appearing: Bool, done: @escaping () -> Void = {}) {
        let ghost = NSImageView(frame: from)
        ghost.image = image
        ghost.imageScaling = .scaleAxesIndependently
        ghost.wantsLayer = true
        ghost.layer?.cornerRadius = Theme.panelRadius
        ghost.layer?.masksToBounds = true
        ghost.alphaValue = appearing ? 0.2 : 1
        addSubview(ghost, positioned: .above, relativeTo: nil)
        // AppKit calls back on the main thread.
        nonisolated(unsafe) let finish = done
        nonisolated(unsafe) let view = ghost
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.28
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            ghost.animator().frame = to
            ghost.animator().alphaValue = appearing ? 1 : 0.15
        } completionHandler: {
            MainActor.assumeIsolated {
                view.removeFromSuperview()
                finish()
            }
        }
    }

    override func layout() {
        super.layout()
        if let zoomed, let box = boxes[zoomed] {
            box.frame = bounds
            dividers.forEach { $0.isHidden = true }
        } else {
            let (frames, lines) = layoutModel.frames(in: bounds, gap: Self.gap)
            for (id, frame) in frames { boxes[id]?.frame = frame }
            // One divider view per gap, reused.
            while dividers.count < lines.count {
                let d = DividerView()
                d.onDrag = { [weak self] split, ratio, done in self?.dragged(split, ratio, done) }
                addSubview(d, positioned: .below, relativeTo: nil)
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
        for f in floats { boxes[f.pane]?.frame = clamped(dragFrames[f.pane] ?? f.frame) }
        if let taskbar {
            let size = taskbar.fittingSize
            taskbar.frame = NSRect(x: bounds.maxX - size.width - 12, y: bounds.maxY - size.height - 12,
                                   width: size.width, height: size.height)
        }
    }

    /// Inside the tab, and not smaller than a pane can be used at.
    private func clamped(_ r: CGRect) -> CGRect {
        var f = r
        f.size.width = min(max(f.width, Self.minFloat.width), bounds.width)
        f.size.height = min(max(f.height, Self.minFloat.height), bounds.height)
        f.origin.x = min(max(f.minX, bounds.minX), bounds.maxX - f.width)
        f.origin.y = min(max(f.minY, bounds.minY), bounds.maxY - f.height)
        return f.integral
    }

    private func dragged(_ split: UUID, _ ratio: CGFloat, _ done: Bool) {
        layoutModel = layoutModel.settingRatio(ratio, of: split)
        needsLayout = true
        onRatio?(split, ratio, done)
    }

    // MARK: Moving and resizing floating panes

    /// Frames while a drag is under way, and where each drag started.
    private var dragFrames: [UUID: CGRect] = [:]
    private var dragStarts: [UUID: CGRect] = [:]

    func moveFloat(_ id: UUID, by t: CGSize, done: Bool) {
        guard let current = floats.first(where: { $0.pane == id })?.frame else { return }
        let start = dragStarts[id] ?? current
        dragStarts[id] = start
        update(id, clamped(start.offsetBy(dx: t.width, dy: t.height)), done: done)
    }

    func resizeFloat(_ id: UUID, by d: CGSize, done: Bool) {
        guard let current = floats.first(where: { $0.pane == id })?.frame else { return }
        let start = dragStarts[id] ?? current
        dragStarts[id] = start
        update(id, clamped(CGRect(x: start.minX, y: start.minY, width: start.width + d.width, height: start.height + d.height)),
               done: done)
    }

    private func update(_ id: UUID, _ frame: CGRect, done: Bool) {
        dragFrames[id] = frame
        boxes[id]?.frame = frame
        if let i = floats.firstIndex(where: { $0.pane == id }) { floats[i].frame = frame }
        if done {
            dragFrames[id] = nil
            dragStarts[id] = nil
        }
        onFloatFrame?(id, frame, done)
    }

    /// The pane under a point in the window (for focusing it on a click):
    /// floating ones first, front to back.
    func pane(at windowPoint: NSPoint) -> UUID? {
        let p = convert(windowPoint, from: nil)
        if let taskbar, !taskbar.isHidden, taskbar.frame.contains(p) { return nil }
        for f in floats.reversed() where !f.minimized {
            if let box = boxes[f.pane], box.frame.contains(p) { return f.pane }
        }
        return layoutModel.paneIDs.first { id in
            guard let box = boxes[id], !box.isHidden else { return false }
            return box.frame.contains(p)
        }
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

/// One pane: a rounded box (the page colour, radius 10, a hairline border)
/// with a header and the pane's content under it. Floating, it casts a
/// shadow and has a resize grip in its bottom-right corner.
final class PaneBox: NSView {
    override var isFlipped: Bool { true }

    let header: NSHostingView<AnyView>
    /// The rounded, clipped part (the shadow is drawn outside it).
    private let clip = FlippedView()
    private let grip = ResizeGrip()
    private(set) var body: NSView?
    static let headerHeight: CGFloat = 36
    /// Where the content starts: a little room under the header (as Rex).
    static let bodyTop: CGFloat = 42
    var onResize: ((CGSize, Bool) -> Void)? {
        didSet { grip.onDrag = onResize }
    }

    var isActive = false { didSet { if isActive != oldValue { style() } } }
    var isFloating = false { didSet { if isFloating != oldValue { style() } } }

    init(header: some View) {
        self.header = NSHostingView(rootView: AnyView(header))
        super.init(frame: .zero)
        wantsLayer = true
        clip.wantsLayer = true
        clip.layer?.backgroundColor = Theme.NS.page.cgColor
        clip.layer?.cornerRadius = Theme.panelRadius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds = true
        clip.layer?.borderWidth = 0.5
        addSubview(clip)
        self.header.sizingOptions = []
        clip.addSubview(self.header)
        addSubview(grip)
        style()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func style() {
        clip.layer?.borderColor = (isActive ? NSColor.white.withAlphaComponent(isFloating ? 0.22 : 0.16) : Theme.NS.panelBorder).cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = isFloating ? 0.55 : 0
        layer?.shadowRadius = 18
        layer?.shadowOffset = CGSize(width: 0, height: -6)
        grip.isHidden = !isFloating
    }

    /// A picture of the pane as drawn now (for the minimise animation).
    func snapshot() -> NSImage? {
        let wasHidden = isHidden
        isHidden = false
        defer { isHidden = wasHidden }
        guard bounds.width > 0, let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    /// Shows `view` under the header (no-op if it already does).
    func setBody(_ view: NSView) {
        guard body !== view else { return }
        body?.removeFromSuperview()
        body = view
        clip.addSubview(view)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        clip.frame = bounds
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        body?.frame = NSRect(x: 0, y: Self.bodyTop, width: bounds.width, height: max(0, bounds.height - Self.bodyTop))
        grip.frame = NSRect(x: bounds.maxX - 16, y: bounds.maxY - 16, width: 16, height: 16)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: Theme.panelRadius, cornerHeight: Theme.panelRadius, transform: nil)
    }
}

/// A floating pane's bottom-right corner: drag to resize it.
final class ResizeGrip: NSView {
    var onDrag: ((CGSize, Bool) -> Void)?
    private var start: NSPoint?

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }
    override func mouseDragged(with event: NSEvent) { report(event, done: false) }
    override func mouseUp(with event: NSEvent) { report(event, done: true); start = nil }

    private func report(_ event: NSEvent, done: Bool) {
        guard let start else { return }
        let p = event.locationInWindow
        // Window points are y-up; the panes are laid out y-down.
        onDrag?(CGSize(width: p.x - start.x, height: start.y - p.y), done)
    }
}

/// The capsules of a tab's minimised panes, in its bottom-right corner:
/// click one to bring it back.
struct FloatTaskbar: View {
    @ObservedObject var tab: Tab
    let restore: (Pane) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(tab.floats.filter(\.minimized), id: \.pane) { f in
                if let pane = tab.pane(f.pane) {
                    Button { restore(pane) } label: {
                        PaneTitle(pane: pane, bright: true)
                            .frame(maxWidth: 220, alignment: .leading)
                            .padding(.horizontal, 12).frame(height: 32)
                            .background(Theme.field, in: RoundedRectangle(cornerRadius: 10))
                            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                            .shadow(color: .black.opacity(0.4), radius: 10, y: 3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Restore")
                }
            }
        }
        .padding(8)
        .fixedSize()
        .environment(\.colorScheme, .dark)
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
    private var floating: Bool { tab.float(pane.id) != nil }
    @State private var renaming = false

    var body: some View {
        HStack(spacing: 8) {
            if renaming {
                RenameField(editing: $renaming, initial: PaneTitle.name(of: pane, inSplit: tab.isSplit),
                            font: .system(size: 13, weight: .medium), commit: actions.rename)
                    .frame(maxWidth: 320)
            } else {
                PaneTitle(pane: pane, bright: active || !tab.isSplit, inSplit: tab.isSplit)
                    .holdToRename {
                        actions.focus()
                        renaming = true
                    }
            }
            Spacer(minLength: 8)
            if active {
                HStack(spacing: 2) {
                    if floating {
                        button("square.on.square", "Dock Pane", "⌥⌘F", actions.toggleFloat, lit: true)
                        button("minus", "Minimize", nil, actions.minimize)
                    } else {
                        button("rectangle.split.2x1", "Split Right", "⌘D", actions.splitRight)
                        button("rectangle.split.1x2", "Split Down", "⇧⌘D", actions.splitDown)
                        if tab.hasTiledSplit {
                            button("square.on.square", "Float Pane", "⌥⌘F", actions.toggleFloat)
                            button(zoomed ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                   zoomed ? "Restore" : "Maximize", "⇧⌘↩", actions.toggleZoom, lit: zoomed)
                        }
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
        .contextMenu { Button("Rename…") { actions.focus(); renaming = true } }
        // A floating pane moves by its header.
        .gesture(floating ? DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { actions.drag($0.translation, false) }
                    .onEnded { actions.drag($0.translation, true) } : nil)
        .environment(\.colorScheme, .dark)
    }

    private func button(_ symbol: String, _ title: String, _ key: String?, _ action: @escaping () -> Void,
                        lit: Bool = false) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12))
                .foregroundStyle(lit ? Theme.accent : Theme.secondary)
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(HoverFill())
        .help(key.map { "\(title) (\($0))" } ?? title)
    }
}

/// The pane's icon and title: `zsh ~/path` for a terminal, the
/// conversation's name, a diff's path, "New Pane".
struct PaneTitle: View {
    @ObservedObject var pane: Pane
    let bright: Bool
    var inSplit = false

    /// The name as shown (what renaming starts from).
    static func name(of pane: Pane, inSplit: Bool) -> String {
        if let c = pane.conversation { return c.displayTitle }
        if let custom = pane.customName { return custom }
        switch pane.content {
        case .new: return inSplit ? "New Pane" : "New Tab"
        case .terminal: return pane.terminalName
        case .diff(let path): return (path as NSString).lastPathComponent
        case .conversation(let c): return c.displayTitle
        }
    }

    var body: some View {
        Group {
            switch pane.content {
            case .new:
                label(Image(systemName: "plus.square").font(.system(size: 12)), pane.customName ?? (inSplit ? "New Pane" : "New Tab"), nil)
            case .terminal(let session):
                TerminalTitle(session: session, bright: bright, name: pane.terminalName)
            case .conversation(let c):
                ConversationTitle(conversation: c, bright: bright)
            case .diff(let path):
                label(Text("±").font(Theme.codeControl), pane.customName ?? (path as NSString).lastPathComponent,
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
        var name: String? = nil
        var body: some View {
            HStack(spacing: 7) {
                if session.isWorking {
                    WorkingSpinner(size: 12).frame(width: 13, height: 13)
                } else {
                    PromptGlyph().stroke(style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        .frame(width: 13, height: 13).foregroundStyle(Theme.secondary)
                }
                Text(name ?? "Terminal").font(.system(size: 13, weight: .medium))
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
                if conversation.phase == .working && !conversation.needsInput {
                    WorkingSpinner(size: 12)
                } else {
                    SparkleGlyph().fill(conversation.needsInput ? Theme.attention : Theme.secondary)
                        .frame(width: 12, height: 12)
                }
                Text(conversation.displayTitle).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(conversation.needsInput ? Theme.attention : bright ? Theme.text : Theme.secondary)
            }
        }
    }
}
