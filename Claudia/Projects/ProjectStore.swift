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

    private let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let name = Bundle.main.bundleIdentifier ?? "com.martyvasquez.claudia"
        return base.appendingPathComponent(name, isDirectory: true).appendingPathComponent("state.json")
    }()

    private var saveScheduled = false

    // MARK: Loading and saving

    func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let snap = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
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
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(snap).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Claudia: could not save state: \(error)")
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

    func remove(_ project: Project) {
        project.terminateAll()
        projects.removeAll { $0.id == project.id }
        setNeedsSave()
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

        var id: String {
            switch self {
            case .group(let g, _): "g-\(g.id)"
            case .project(let p, _): "p-\(p.id)"
            }
        }
    }

    /// Projects with no group first, then each group under its header
    /// (a collapsed group shows its header only). Visible projects are
    /// numbered 1…9 for ⌘1…⌘9. A filter gives a flat list of matches.
    func rows(filter: String) -> [Row] {
        var rows: [Row] = []
        var n = 0
        func next() -> Int? { n += 1; return n <= 9 ? n : nil }
        let query = filter.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty {
            for p in projects where p.name.localizedCaseInsensitiveContains(query) || p.path.localizedCaseInsensitiveContains(query) {
                rows.append(.project(p, number: next()))
            }
            return rows
        }
        let known = Set(groups.map(\.id))
        for p in projects where p.groupID == nil || !known.contains(p.groupID!) {
            rows.append(.project(p, number: next()))
        }
        for g in groups {
            let members = projects.filter { $0.groupID == g.id }
            rows.append(.group(g, count: members.count))
            if !g.collapsed { for p in members { rows.append(.project(p, number: next())) } }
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
