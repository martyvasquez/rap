import AppKit
import SwiftUI

/// What the switcher asks its window to do.
struct SwitcherActions {
    var open: (Project) -> Void
    var openInNewWindow: (Project) -> Void
    var newProject: (_ name: String?) -> Void
    var newGroup: (_ project: Project?) -> Void
    var rename: (Project) -> Void
    var renameGroup: (ProjectGroup) -> Void
    var remove: (Project) -> Void
}

/// The project pill's popover (MonoGroups): a filter, groups as
/// collapsible headers, each project with its branch and ⌘1…⌘9, then New
/// Project and New Group.
struct ProjectSwitcher: View {
    @ObservedObject var store: ProjectStore
    @ObservedObject var state: WindowState
    let actions: SwitcherActions

    @State private var highlighted: UUID?
    @FocusState private var filterFocused: Bool

    private var rows: [ProjectStore.Row] { store.rows(filter: state.switcherFilter) }

    private var projectsShown: [Project] {
        rows.compactMap { if case .project(let p, _) = $0 { p } else { nil } }
    }

    private var query: String { state.switcherFilter.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            filterField
            ScrollView {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        switch row {
                        case .group(let g, let count): groupHeader(g, count: count)
                        case .project(let p, let n): projectRow(p, number: n)
                        }
                    }
                    if !query.isEmpty && projectsShown.isEmpty {
                        actionRow(symbol: "plus", title: "New Project “\(query)”…", shortcut: "⏎") {
                            actions.newProject(query)
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 460)
            .fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Theme.separator).frame(height: 0.5).padding(.horizontal, 8).padding(.vertical, 4)
            actionRow(symbol: "plus", title: "New Project…", shortcut: "⇧⌘N") { actions.newProject(nil) }
            actionRow(folder: Theme.secondary, title: "New Group…") { actions.newGroup(nil) }
        }
        .onAppear {
            highlighted = state.project?.id ?? projectsShown.first?.id
            filterFocused = true
        }
        .onChange(of: state.switcherFilter) {
            highlighted = projectsShown.first?.id
            FloatingPanel.shared.fitToContent()
        }
        .onChange(of: store.groups) { FloatingPanel.shared.fitToContent() }
        .onChange(of: store.projects.count) { FloatingPanel.shared.fitToContent() }
    }

    // MARK: Filter

    private var filterField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(Theme.secondary)
            TextField("", text: $state.switcherFilter, prompt: Text("Filter or create…").foregroundStyle(Theme.faint))
                .textFieldStyle(.plain)
                .font(Theme.control)
                .foregroundStyle(Theme.text)
                .focused($filterFocused)
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onSubmit(choose)
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(Theme.filterField, in: RoundedRectangle(cornerRadius: 8))
    }

    private func move(_ step: Int) {
        let shown = projectsShown
        guard !shown.isEmpty else { return }
        let i = shown.firstIndex { $0.id == highlighted } ?? (step > 0 ? -1 : shown.count)
        highlighted = shown[min(max(i + step, 0), shown.count - 1)].id
    }

    private func choose() {
        if let p = projectsShown.first(where: { $0.id == highlighted }) ?? projectsShown.first {
            actions.open(p)
        } else if !query.isEmpty {
            actions.newProject(query)
        }
    }

    // MARK: Rows

    private func groupHeader(_ g: ProjectGroup, count: Int) -> some View {
        Button {
            var changed = g
            changed.collapsed.toggle()
            store.update(changed)
        } label: {
            HStack(spacing: 8) {
                FolderGlyph().stroke(Color(hex: g.color), style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .frame(width: 14, height: 14).frame(width: 16)
                Text(g.name).font(Theme.groupHeader).foregroundStyle(Theme.text)
                Spacer(minLength: 8)
                if g.collapsed { Text("\(count)").font(Theme.shortcut).foregroundStyle(Theme.secondary) }
                Image(systemName: g.collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle())
        .padding(.top, 6)
        .contextMenu {
            Button("Rename…") { actions.renameGroup(g) }
            Menu("Colour") {
                ForEach(Theme.groupColors, id: \.self) { c in
                    Button {
                        var changed = g; changed.color = c; store.update(changed)
                    } label: {
                        Label { Text(colorName(c)) } icon: { Image(nsImage: swatch(c)) }
                    }
                }
            }
            Divider()
            Button("Delete Group") { store.delete(g) }
        }
    }

    private func projectRow(_ p: Project, number: Int?) -> some View {
        let current = p.id == state.project?.id
        let lit = p.id == highlighted
        return Button { actions.open(p) } label: {
            HStack(spacing: 8) {
                Group {
                    if current {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 16)
                Text(p.name).font(current ? Theme.controlMedium : Theme.control).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 8)
                if let branch = p.branch {
                    Text(branch).font(Theme.codeSmall).foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.middle)
                }
                Text(number.map { "⌘\($0)" } ?? "").font(Theme.shortcut).foregroundStyle(Theme.secondary)
                    .frame(width: 26, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(current ? Theme.selection : lit ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle(highlightsOnHover: !current && !lit))
        .onHover { if $0 { highlighted = p.id } }
        .help(p.path)
        .contextMenu {
            Button("Open in New Window") { actions.openInNewWindow(p) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)]) }
            Button("Rename…") { actions.rename(p) }
            Divider()
            Menu("Move to Group") {
                ForEach(store.groups) { g in
                    Button {
                        store.move(p, to: g)
                    } label: {
                        Label { Text(g.name) } icon: { Image(nsImage: swatch(g.color, checked: p.groupID == g.id)) }
                    }
                }
                if !store.groups.isEmpty { Divider() }
                Button("New Group…") { actions.newGroup(p) }
                Button("No Group") { store.move(p, to: nil) }.disabled(p.groupID == nil)
            }
            Divider()
            Button("Remove") { actions.remove(p) }
        }
    }

    private func actionRow(symbol: String? = nil, folder: Color? = nil, title: String, shortcut: String? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Group {
                    if let folder {
                        FolderGlyph().stroke(folder, style: .init(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                            .frame(width: 14, height: 14)
                    } else if let symbol {
                        Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Theme.secondary)
                    }
                }
                .frame(width: 16)
                Text(title).font(Theme.control).foregroundStyle(Theme.text)
                Spacer()
                if let shortcut { Text(shortcut).font(Theme.shortcut).foregroundStyle(Theme.secondary) }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle())
    }

    // MARK: Swatches for menus (menus draw images, not SwiftUI colours)

    private func swatch(_ color: UInt32, checked: Bool = false) -> NSImage {
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            NSColor(hex: color).setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 2, yRadius: 2).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    private func colorName(_ c: UInt32) -> String {
        switch c {
        case 0xA596F2: "Violet"
        case 0x78B8B4: "Teal"
        case 0xE8A86B: "Orange"
        case 0x7FB0F0: "Blue"
        case 0xE88AA8: "Pink"
        case 0xA8C97F: "Green"
        default: "Grey"
        }
    }
}

/// A row: no chrome; a faint fill on hover.
struct RowStyle: ButtonStyle {
    var highlightsOnHover = true
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(highlightsOnHover && hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
            .onHover { hovering = $0 }
    }
}

/// The design's folder outline (16-unit viewBox, as in the canvas).
nonisolated struct FolderGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 16
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        path.move(to: p(2.5, 4.5))
        path.addQuadCurve(to: p(3.5, 3.5), control: p(2.5, 3.5))
        path.addLine(to: p(6.5, 3.5))
        path.addLine(to: p(8, 5))
        path.addLine(to: p(12.5, 5))
        path.addQuadCurve(to: p(13.5, 6), control: p(13.5, 5))
        path.addLine(to: p(13.5, 12))
        path.addQuadCurve(to: p(12.5, 13), control: p(13.5, 13))
        path.addLine(to: p(3.5, 13))
        path.addQuadCurve(to: p(2.5, 12), control: p(2.5, 13))
        path.closeSubpath()
        return path
    }
}
