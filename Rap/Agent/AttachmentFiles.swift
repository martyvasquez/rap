import Foundation

/// Images an agent reads from files (Codex's `localImage`): written to a
/// folder of Rap's own, `<temp>/<bundle id>/attachments/<pid>/<session>/`,
/// and removed once they're used. Codex reads an image when its turn
/// starts and keeps it in its own session file (checked on Codex 0.178),
/// so a file can go when its turn completes; a session's folder goes
/// when it ends. At launch, the folders of copies of Rap that are no
/// longer running (a crash, a quit before cleanup) are cleared; another
/// copy's (Rap Debug has its own bundle id, a second Rap its own pid)
/// is never touched.
nonisolated enum AttachmentFiles {
    static var root: URL {
        let id = Bundle.main.bundleIdentifier ?? "com.martyvasquez.rap"
        return FileManager.default.temporaryDirectory.appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent("attachments", isDirectory: true)
    }

    /// A new folder for one session's images, in this process's folder.
    static func sessionFolder(in root: URL = root, pid: Int32 = getpid()) -> URL {
        root.appendingPathComponent("\(pid)", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
    }

    /// Writes `data` as a new file in `folder`; nil if it can't.
    static func write(_ data: Data, ext: String, in folder: URL) -> URL? {
        let url = folder.appendingPathComponent("\(UUID().uuidString).\(ext)")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try data.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    static func remove(_ urls: [URL]) {
        for url in urls { try? FileManager.default.removeItem(at: url) }
    }

    /// Removes the folders of processes that aren't running. Returns the
    /// pids whose folders it removed.
    @discardableResult
    static func sweep(_ root: URL = root, isRunning: (Int32) -> Bool = Self.isRunning) -> [Int32] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        var removed: [Int32] = []
        for name in names {
            guard let pid = Int32(name), pid != getpid(), !isRunning(pid) else { continue }
            if (try? FileManager.default.removeItem(at: root.appendingPathComponent(name))) != nil { removed.append(pid) }
        }
        return removed
    }

    /// Whether a process with this id exists (kill with no signal asks).
    static func isRunning(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }
}
