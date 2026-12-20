import AppKit
import Combine

/// All projects and groups, and what windows were open: saved as one JSON
/// file in Application Support, so tabs come back on relaunch.
final class ProjectStore: ObservableObject {
    static let shared = ProjectStore()

    @Published private(set) var projects: [Project] = []
    @Published private(set) var groups: [ProjectGroup] = []
    /// Windows open when the app last quit, oldest first.
    private(set) var savedWindows: [SavedWindow] = []

    struct SavedWindow: Codable {
        var projectID: UUID?
        var frame: String?
    }

    private struct Snapshot: Codable {
        var groups: [ProjectGroup]
        var projects: [Project.Saved]
        var windows: [SavedWindow]
    }

    /// Never written over if it exists but won't load (StateFile.swift).
    let file: StateFile = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let name = Bundle.main.bundleIdentifier ?? "com.martyvasquez.rap"
        return StateFile(url: base.appendingPathComponent(name, isDirectory: true).appendingPathComponent("state.json"))
    }()

    private var saveScheduled = false

    // MARK: Loading and saving

    func load() {
        guard let snap = file.load(Snapshot.self) else { return }
        groups = snap.groups
        projects = snap.projects.map(Project.init(saved:))
        savedWindows = snap.windows
    }

    /// Saves on the next turn of the run loop (several changes, one write).
    func setNeedsSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.async { [weak self] in self?.save() }
    }

    func save(windows: [SavedWindow]? = nil) {
        saveScheduled = false
        if let windows { savedWindows = windows }
        let snap = Snapshot(groups: groups, projects: projects.map(\.saved), windows: savedWindows)
        do {
            try file.save(snap)
        } catch {
            NSLog("Rap: could not save state: \(error)")
        }
    }

    // MARK: Projects

    func project(id: UUID?) -> Project? { projects.first { $0.id == id } }

    /// Adds a folder as a project, or returns the project it already is.
    @discardableResult
    func addProject(at url: URL, name: String? = nil) -> Project {
        let path = url.standardizedFileURL.path
        if let existing = projects.first(where: { $0.path == path }) { return existing }
        let project = Project(path: path, name: name)
        project.addTab()
        projects.append(project)
        setNeedsSave()
        return project
    }

    /// Takes a project off Rap's list (its folder isn't touched), and its
    /// worktrees with it.
    func remove(_ project: Project) {
        for p in [project] + worktrees(of: project) { p.terminateAll() }
        projects.removeAll { $0.id == project.id || $0.parentID == project.id }
        setNeedsSave()
    }

    // MARK: Worktrees (Worktrees.swift)

    /// A project's worktrees, in the order they were added.
    func worktrees(of project: Project) -> [Project] {
        projects.filter { $0.parentID == project.id }
    }

    /// The project a worktree is of (nil for others, or if it's gone).
    func parent(of project: Project) -> Project? {
        project.parentID.flatMap { id in projects.first { $0.id == id } }
    }

    /// "claudia › quic" for a worktree, else the name.
    func displayName(_ project: Project) -> String {
        parent(of: project).map { "\($0.name) › \(project.name)" } ?? project.name
    }

    /// Adds a worktree's folder as a project under `parent` (or returns
    /// the project that already has that folder).
    @discardableResult
    func addWorktree(of parent: Project, path: String, branch: String?) -> Project {
        if let known = projects.first(where: { Worktrees.normalize($0.path) == Worktrees.normalize(path) }) { return known }
        let w = Project(path: path, name: branch ?? (path as NSString).lastPathComponent, parentID: parent.id)
        w.addTab()
        projects.append(w)
        setNeedsSave()
        return w
    }

    /// Worktrees being made: a "Creating…" row under their project.
    struct CreatingWorktree: Identifiable, Equatable {
        let id = UUID()
        let parent: UUID
        let name: String
    }

    @Published var creatingWorktrees: [CreatingWorktree] = []

    private var syncing = false

    /// Shows each repository's worktrees under its project, those made
    /// outside Rap included, and drops those whose folder is gone (not
    /// while programs run in their tabs). Git is read off the main thread.
    func syncWorktrees() {
        guard !syncing else { return }
        syncing = true
        let tops = projects.filter { $0.parentID == nil }.map { ($0.id, $0.path) }
        let all = projects.map { (id: $0.id, path: $0.path, parent: $0.parentID) }
        Task.detached(priority: .utility) {
            var found: [UUID: [Worktrees.Entry]] = [:]
            for (id, path) in tops where Worktrees.isInRepository(path) {
                // Only a repository's main folder lists its worktrees.
                guard let entries = Worktrees.list(in: path), let main = entries.first,
                      Worktrees.normalize(main.path) == Worktrees.normalize(path) else { continue }
                found[id] = Worktrees.shown(entries)
            }
            let plan = Worktrees.plan(projects: all, found: found)
            await MainActor.run { self.apply(plan) }
        }
    }

    private func apply(_ plan: Worktrees.SyncPlan) {
        syncing = false
        for a in plan.add {
            if let parent = project(id: a.parent) { addWorktree(of: parent, path: a.path, branch: a.branch) }
        }
        for id in plan.drop {
            guard let w = project(id: id), !w.hasRunningProcess else { continue }
            AppDelegate.shared?.projectWillBeRemoved(w)
            remove(w)
        }
    }

    func rename(_ project: Project, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        project.name = trimmed
        objectWillChange.send()
        setNeedsSave()
    }

    func move(_ project: Project, to group: ProjectGroup?) {
        project.groupID = group?.id
        if let group, let i = groups.firstIndex(where: { $0.id == group.id }) { groups[i].collapsed = false }
        objectWillChange.send()
        setNeedsSave()
    }

    /// Drag and drop in the dropdown: `project` goes just before `target`
    /// (in `target`'s group), or with no target to the end of `group`.
    func move(_ project: Project, before target: Project?, group: UUID?) {
        guard target?.id != project.id else { return }
        projects.removeAll { $0.id == project.id }
        project.groupID = target?.groupID ?? group
        if let target, let i = projects.firstIndex(where: { $0.id == target.id }) {
            projects.insert(project, at: i)
        } else if let last = projects.lastIndex(where: { $0.groupID == project.groupID }) {
            projects.insert(project, at: last + 1)
        } else {
            projects.append(project)
        }
        // Moved into a collapsed group: open it, so you see where it went.
        if let g = project.groupID, let i = groups.firstIndex(where: { $0.id == g }) { groups[i].collapsed = false }
        setNeedsSave()
    }

    /// Drag and drop: `project` goes just after `target`, in its group.
    func move(_ project: Project, after target: Project) {
        guard target.id != project.id else { return }
        projects.removeAll { $0.id == project.id }
        project.groupID = target.groupID
        let i = projects.firstIndex { $0.id == target.id }.map { $0 + 1 } ?? projects.count
        projects.insert(project, at: i)
        setNeedsSave()
    }

    /// Drag and drop of a group header: `group` goes just before (or after) `target`.
    func moveGroup(_ group: ProjectGroup, before target: ProjectGroup, after: Bool = false) {
        guard group.id != target.id, let from = groups.firstIndex(where: { $0.id == group.id }) else { return }
        let moved = groups.remove(at: from)
        let to = groups.firstIndex { $0.id == target.id }.map { after ? $0 + 1 : $0 } ?? groups.count
        groups.insert(moved, at: to)
        setNeedsSave()
    }

    // MARK: Groups

    @discardableResult
    func addGroup(named name: String) -> ProjectGroup {
        let used = Set(groups.map(\.color))
        let color = Theme.groupColors.first { !used.contains($0) } ?? Theme.groupColors[groups.count % Theme.groupColors.count]
        let group = ProjectGroup(name: name, color: color)
        groups.append(group)
        setNeedsSave()
        return group
    }

    func group(id: UUID?) -> ProjectGroup? { groups.first { $0.id == id } }

    func update(_ group: ProjectGroup) {
        guard let i = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[i] = group
        setNeedsSave()
    }

    /// Deletes a group; its projects stay, with no group.
    func delete(_ group: ProjectGroup) {
        for p in projects where p.groupID == group.id { p.groupID = nil }
        groups.removeAll { $0.id == group.id }
        setNeedsSave()
    }

    // MARK: The switcher's order

    enum Row: Identifiable {
        case group(ProjectGroup, count: Int)
        case project(Project, number: Int?)
        /// A worktree being made under `parent`.
        case creating(CreatingWorktree)
        /// The field for a new worktree's branch, under `parent`.
        case naming(parent: UUID)

        var id: String {
            switch self {
            case .group(let g, _): "g-\(g.id)"
            case .project(let p, _): "p-\(p.id)"
            case .creating(let c): "c-\(c.id)"
            case .naming(let parent): "n-\(parent)"
            }
        }
    }

    /// Projects with no group first, then each group under its header
    /// (a collapsed group shows its header only); each project followed by
    /// its worktrees. Visible projects and worktrees are numbered 1…9 for
    /// ⌘1…⌘9. A filter gives a flat list of matches (a worktree matches by
    /// its project's name too). `naming`: the project whose new worktree's
    /// branch is being typed.
    func rows(filter: String, naming: UUID? = nil) -> [Row] {
        var rows: [Row] = []
        var n = 0
        func next() -> Int? { n += 1; return n <= 9 ? n : nil }
        let query = filter.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            for p in projects where displayName(p).localizedCaseInsensitiveContains(query) || p.path.localizedCaseInsensitiveContains(query) {
                rows.append(.project(p, number: next()))
            }
            return rows
        }
        // A worktree whose project is gone stands on its own.
        let tops = projects.filter { parent(of: $0) == nil }
        func add(_ p: Project) {
            rows.append(.project(p, number: next()))
            for w in worktrees(of: p) { rows.append(.project(w, number: next())) }
            for c in creatingWorktrees where c.parent == p.id { rows.append(.creating(c)) }
            if naming == p.id { rows.append(.naming(parent: p.id)) }
        }
        let known = Set(groups.map(\.id))
        for p in tops where p.groupID == nil || !known.contains(p.groupID!) { add(p) }
        for g in groups {
            let members = tops.filter { $0.groupID == g.id }
            rows.append(.group(g, count: members.count))
            if !g.collapsed { members.forEach(add) }
        }
        return rows
    }

    /// The project ⌘`n` opens in the switcher.
    func project(number n: Int, filter: String) -> Project? {
        for row in rows(filter: filter) {
            if case .project(let p, let number) = row, number == n { return p }
        }
        return nil
    }

    var anyRunningProcess: Bool { projects.contains { $0.hasRunningProcess } }
}
