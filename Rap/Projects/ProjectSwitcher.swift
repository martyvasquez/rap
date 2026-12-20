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
    /// A worktree of the project, on a branch named so (Worktrees.swift).
    var newWorktree: (Project, String) -> Void
    var removeWorktree: (Project) -> Void
}

/// The project pill's popover (MonoGroups): a filter, groups as
/// collapsible headers, each project with its branch and ⌘1…⌘9, then New
/// Project and New Group.
struct ProjectSwitcher: View {
    @ObservedObject var store: ProjectStore
    @ObservedObject var state: WindowState
    let actions: SwitcherActions

    @State private var highlighted: UUID?
    /// Renaming in place (hold a name): the project or group, by id.
    @State private var renaming: UUID?
    /// A hold just started renaming: the click that ends it does nothing else.
    @State private var swallowClick = false
    /// The project whose new worktree's branch is being typed.
    @State private var namingWorktree: UUID?
    /// The row a drag is over ("p-<id>" or "g-<id>"), and which half: the
    /// drop goes above it or below it.
    @State private var dropTarget: String?
    @State private var dropBelow = false
    /// Dragging reorders; not while filtering (the list is flat then).
    private var canReorder: Bool { query.isEmpty }
    @FocusState private var filterFocused: Bool

    private var rows: [ProjectStore.Row] { store.rows(filter: state.switcherFilter, naming: namingWorktree) }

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
                        case .creating(let c): creatingRow(c)
                        case .naming(let parent): namingRow(parent)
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
            // Worktrees made or removed elsewhere (git, Claude Code) show up.
            store.syncWorktrees()
        }
        .onChange(of: state.switcherFilter) {
            highlighted = projectsShown.first?.id
            FloatingPanel.shared.fitToContent()
        }
        .onChange(of: store.groups) { FloatingPanel.shared.fitToContent() }
        .onChange(of: store.projects.count) { FloatingPanel.shared.fitToContent() }
        .onChange(of: store.creatingWorktrees) { FloatingPanel.shared.fitToContent() }
        .onChange(of: namingWorktree) { FloatingPanel.shared.fitToContent() }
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
        .frame(height: 30)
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
            if swallowClick { swallowClick = false; return }
            guard renaming != g.id else { return }
            var changed = g
            changed.collapsed.toggle()
            store.update(changed)
        } label: {
            HStack(spacing: 8) {
                if renaming == g.id {
                    RenameField(editing: renamingBinding(g.id), initial: g.name, font: .system(size: 11, weight: .semibold)) { name in
                        let n = name.trimmingCharacters(in: .whitespaces)
                        guard !n.isEmpty else { return }
                        var changed = g; changed.name = n; store.update(changed)
                    }
                } else {
                    Text(g.name).font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.secondary)
                        .holdToRename { startRename(g.id) }
                }
                Spacer(minLength: 8)
                if g.collapsed { Text("\(count)").font(Theme.shortcut).foregroundStyle(Theme.secondary) }
                Image(systemName: g.collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.secondary)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle())
        .background(dropTarget == "g-\(g.id)" && draggingProject ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: dropBelow ? .bottom : .top) { if dropTarget == "g-\(g.id)" && !draggingProject { DropLine(below: dropBelow) } }
        .padding(.top, 4)
        .modifier(Reorder(enabled: canReorder, payload: "group:\(g.id)", id: "g-\(g.id)", target: $dropTarget,
                          below: $dropBelow, dragging: $dragging) { item, below in
            dropOnGroup(item, g, below: below)
        })
        .contextMenu {
            Button("Rename…") { actions.renameGroup(g) }
            Divider()
            Button("Delete Group") { store.delete(g) }
        }
    }

    private func projectRow(_ p: Project, number: Int?) -> some View {
        let current = p.id == state.project?.id
        let lit = p.id == highlighted
        return Button {
            if swallowClick { swallowClick = false; return }
            guard renaming != p.id else { return }
            actions.open(p)
        } label: {
            HStack(spacing: 8) {
                Group {
                    if current {
                        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.accent)
                    } else {
                        Color.clear
                    }
                }
                .frame(width: 16)
                // A worktree, under its project: indented, with the folder-git glyph
                // (in a filtered list, "project › branch" instead).
                if p.isWorktree && query.isEmpty {
                    FolderGitGlyph().stroke(Theme.secondary, style: .init(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                        .frame(width: 11, height: 11)
                        .padding(.leading, 6)
                }
                if renaming == p.id {
                    RenameField(editing: renamingBinding(p.id), initial: p.name, font: current ? Theme.controlMedium : Theme.control) {
                        store.rename(p, to: $0)
                    }
                } else {
                    Text(p.isWorktree && !query.isEmpty ? store.displayName(p) : p.name)
                        .font(current ? Theme.controlMedium : Theme.control).foregroundStyle(Theme.text).lineLimit(1)
                        .truncationMode(.tail)
                        .holdToRename { startRename(p.id) }
                }
                Spacer(minLength: 8)
                Text(number.map { "⌘\($0)" } ?? "").font(Theme.shortcut).foregroundStyle(Theme.secondary)
                    .frame(width: 26, alignment: .trailing)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(current ? Theme.selection : lit ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle(highlightsOnHover: !current && !lit))
        .onHover { if $0 { highlighted = p.id } }
        .help(p.path)
        .overlay(alignment: dropBelow ? .bottom : .top) { if dropTarget == "p-\(p.id)" && draggingProject { DropLine(below: dropBelow) } }
        // A worktree goes with its project: it isn't dragged, or dropped on.
        .modifier(Reorder(enabled: canReorder && !p.isWorktree, payload: "project:\(p.id)", id: "p-\(p.id)", target: $dropTarget,
                          below: $dropBelow, dragging: $dragging) { item, below in
            dropOnProject(item, p, below: below)
        })
        .contextMenu {
            if p.isWorktree {
                Button("Open in New Window") { actions.openInNewWindow(p) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)]) }
                Divider()
                Button("Remove Worktree…") { actions.removeWorktree(p) }
            } else {
                projectMenu(p)
            }
        }
    }

    @ViewBuilder private func projectMenu(_ p: Project) -> some View {
            Button("Open in New Window") { actions.openInNewWindow(p) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p.path)]) }
            Button("Rename…") { actions.rename(p) }
            if Worktrees.isInRepository(p.path) {
                Button("New Worktree…") {
                    state.switcherFilter = ""
                    namingWorktree = p.id
                }
            }
            Divider()
            Menu("Move to Group") {
                ForEach(store.groups) { g in
                    Button {
                        store.move(p, to: g)
                    } label: {
                        if p.groupID == g.id { Label(g.name, systemImage: "checkmark") } else { Text(g.name) }
                    }
                }
                if !store.groups.isEmpty { Divider() }
                Button("New Group…") { actions.newGroup(p) }
                Button("No Group") { store.move(p, to: nil) }.disabled(p.groupID == nil)
            }
            Divider()
            Button("Remove from Rap…") { actions.remove(p) }
    }

    // MARK: New worktrees

    /// Where a worktree row's name starts: past the check column, the
    /// indent and the glyph.
    private func worktreeLead<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 8) {
            Color.clear.frame(width: 16)
            FolderGitGlyph().stroke(Theme.faint, style: .init(lineWidth: 1.3, lineCap: .round, lineJoin: .round))
                .frame(width: 11, height: 11)
                .padding(.leading, 6)
            content()
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
    }

    /// The new worktree's branch, typed under its project; ⏎ makes it, Esc
    /// or clicking away doesn't.
    private func namingRow(_ parent: UUID) -> some View {
        worktreeLead {
            RenameField(editing: Binding(get: { namingWorktree == parent }, set: { if !$0, namingWorktree == parent { namingWorktree = nil } }),
                        initial: "", prompt: "Branch name", saveOnBlur: false) { name in
                guard let p = store.project(id: parent), !Worktrees.branchName(name).isEmpty else { return }
                actions.newWorktree(p, name)
            }
        }
    }

    private func creatingRow(_ c: ProjectStore.CreatingWorktree) -> some View {
        worktreeLead {
            Text("Creating “\(c.name)”…").font(Theme.control).foregroundStyle(Theme.secondary).lineLimit(1)
            ProgressView().controlSize(.mini)
        }
    }

    // MARK: Renaming in place

    private func startRename(_ id: UUID) {
        swallowClick = true
        renaming = id
    }

    private func renamingBinding(_ id: UUID) -> Binding<Bool> {
        Binding(get: { renaming == id }, set: { if !$0, renaming == id { renaming = nil } })
    }

    // MARK: Drag and drop

    /// What's being dragged ("project:<id>" or "group:<id>"), while it is.
    @State private var dragging: String?
    private var draggingProject: Bool { dragging?.hasPrefix("project:") ?? true }

    private func project(from item: String) -> Project? {
        guard item.hasPrefix("project:"), let id = UUID(uuidString: String(item.dropFirst(8))) else { return nil }
        return store.project(id: id)
    }

    private func group(from item: String) -> ProjectGroup? {
        guard item.hasPrefix("group:"), let id = UUID(uuidString: String(item.dropFirst(6))) else { return nil }
        return store.group(id: id)
    }

    /// A project onto a project: above it (its top half) or below it (its
    /// bottom half), in its group. So the end of a group is its last row's
    /// bottom half.
    private func dropOnProject(_ item: String, _ target: Project, below: Bool) -> Bool {
        guard let p = project(from: item) else { return false }
        withAnimation(.easeOut(duration: 0.15)) {
            if below { store.move(p, after: target) } else { store.move(p, before: target, group: target.groupID) }
        }
        return true
    }

    /// A project onto a group's header: into the group, at its end. A group
    /// onto a header: just above it.
    private func dropOnGroup(_ item: String, _ target: ProjectGroup, below: Bool) -> Bool {
        if let p = project(from: item) {
            withAnimation(.easeOut(duration: 0.15)) { store.move(p, before: nil, group: target.id) }
            return true
        }
        if let g = group(from: item) {
            withAnimation(.easeOut(duration: 0.15)) { store.moveGroup(g, before: target, after: below) }
            return true
        }
        return false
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
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(RowStyle())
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

/// A git worktree: Lucide's folder-git-2 (24-unit viewBox), for projects
/// that are worktrees, in the switcher and the pill. The Git button keeps
/// BranchGlyph: that's Git management, this is a place to work.
nonisolated struct FolderGitGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        // The branch: M18 19 a5 5 0 0 1 -5-5 v8.
        path.move(to: p(18, 19))
        path.addArc(tangent1End: p(13, 19), tangent2End: p(13, 14), radius: 5 * s)
        path.addLine(to: p(13, 22))
        // The folder, open where the branch is: M9 20 H4 a2 2 … v5.
        path.move(to: p(9, 20))
        path.addLine(to: p(4, 20))
        path.addArc(tangent1End: p(2, 20), tangent2End: p(2, 18), radius: 2 * s)
        path.addLine(to: p(2, 5))
        path.addArc(tangent1End: p(2, 3), tangent2End: p(4, 3), radius: 2 * s)
        path.addLine(to: p(7.9, 3))
        // The tab's slope, rounded where it meets the top and the shoulder.
        path.addQuadCurve(to: p(9.59, 3.9), control: p(8.98, 3))
        path.addLine(to: p(10.4, 5.1))
        path.addQuadCurve(to: p(12.07, 6), control: p(11.01, 6))
        path.addLine(to: p(20, 6))
        path.addArc(tangent1End: p(22, 6), tangent2End: p(22, 8), radius: 2 * s)
        path.addLine(to: p(22, 13))
        // The commits.
        path.addEllipse(in: CGRect(origin: p(11, 10), size: CGSize(width: 4 * s, height: 4 * s)))
        path.addEllipse(in: CGRect(origin: p(18, 17), size: CGSize(width: 4 * s, height: 4 * s)))
        return path
    }
}

/// Where a dragged row will land: a short blue line on the row's top or
/// bottom edge.
private struct DropLine: View {
    var below = false
    var body: some View {
        Capsule().fill(Theme.accent).frame(height: 2).padding(.horizontal, 8).offset(y: below ? 1.5 : -1.5)
            .allowsHitTesting(false)
    }
}

/// A row you can drag, and drop onto. Which half the pointer is over says
/// whether the drop goes above or below it; `id` names the row for the
/// marker; `drop` gets the dragged row's payload and the half.
private struct Reorder: ViewModifier {
    let enabled: Bool
    let payload: String
    let id: String
    @Binding var target: String?
    @Binding var below: Bool
    @Binding var dragging: String?
    let drop: (String, Bool) -> Bool
    @State private var height: CGFloat = 28

    func body(content: Content) -> some View {
        if enabled {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                .draggable(payload) {
                    // What follows the pointer: the row's own look, small.
                    content.frame(width: 220).background(Theme.field, in: RoundedRectangle(cornerRadius: 8))
                        .onAppear { dragging = payload }
                }
                .onDrop(of: [.utf8PlainText, .plainText], delegate: RowDrop(id: id, payload: payload, height: height,
                                                                            target: $target, below: $below,
                                                                            dragging: $dragging, drop: drop))
        } else {
            content
        }
    }
}

private struct RowDrop: DropDelegate {
    let id: String
    let payload: String
    let height: CGFloat
    @Binding var target: String?
    @Binding var below: Bool
    @Binding var dragging: String?
    let drop: (String, Bool) -> Bool

    private func track(_ info: DropInfo) {
        if target != id { target = id }
        let lower = info.location.y > height / 2
        if below != lower { below = lower }
    }

    func dropEntered(info: DropInfo) { track(info) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        track(info)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { if target == id { target = nil } }

    func performDrop(info: DropInfo) -> Bool {
        let lower = info.location.y > height / 2
        target = nil
        guard let provider = info.itemProviders(for: [.utf8PlainText, .plainText]).first else { dragging = nil; return false }
        nonisolated(unsafe) let drop = drop
        let own = payload
        _ = provider.loadObject(ofClass: NSString.self) { object, _ in
            let item = (object as? NSString).map { String($0) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let item, item != own { _ = drop(item, lower) }
                }
            }
        }
        dragging = nil
        return true
    }
}
