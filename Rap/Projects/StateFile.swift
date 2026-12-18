import Foundation

/// The saved state's file, kept safe from Rap itself: a file that exists
/// but can't be read or decoded is never written over.
///
/// - Missing: a first launch. Start empty; saves go ahead.
/// - Decodes: loaded; saves go ahead.
/// - Exists but won't decode (damaged, or written by a newer Rap): moved
///   aside as `state.broken-<time>.json`, and Rap starts empty. If it can't
///   be moved, saves stop for this run, so it stays as it is.
/// - Exists but can't be read (permissions, a failing disk): left where it
///   is, and saves stop for this run.
final class StateFile {
    let url: URL

    enum Problem: Equatable {
        /// Couldn't be decoded; kept at `keptAt` (nil: left in place, as it
        /// couldn't be moved).
        case unreadable(keptAt: URL?, reason: String)
        /// Couldn't be read; left in place.
        case inaccessible(reason: String)
    }

    /// What went wrong at load, for the user to be told once.
    private(set) var problem: Problem?
    /// Saves are refused: the file on disk mustn't be replaced.
    private(set) var savesBlocked = false

    init(url: URL) {
        self.url = url
    }

    /// The saved value, or nil to start empty (see the type's notes).
    func load<T: Decodable>(_ type: T.Type, now: Date = Date()) -> T? {
        problem = nil
        savesBlocked = false
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if Self.isMissing(error) { return nil }
            problem = .inaccessible(reason: error.localizedDescription)
            savesBlocked = true
            NSLog("Rap: can't read %@ (%@); not saving over it", url.path, error.localizedDescription)
            return nil
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            let reason = Self.describe(error)
            let kept = keepAside(now: now)
            if kept == nil { savesBlocked = true }
            problem = .unreadable(keptAt: kept, reason: reason)
            NSLog("Rap: can't decode %@ (%@); %@", url.path, reason,
                  kept.map { "kept as \($0.lastPathComponent)" } ?? "couldn't move it, so not saving over it")
            return nil
        }
    }

    /// Writes `value` (atomically), unless saves are blocked.
    func save<T: Encodable>(_ value: T) throws {
        guard !savesBlocked else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    /// Moves the file to `state.broken-<time>.json` beside it; nil if it can't.
    private func keepAside(now: Date) -> URL? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let base = url.deletingPathExtension().lastPathComponent
        let dir = url.deletingLastPathComponent()
        var target = dir.appendingPathComponent("\(base).broken-\(f.string(from: now)).json")
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = dir.appendingPathComponent("\(base).broken-\(f.string(from: now))-\(n).json")
            n += 1
        }
        do {
            try FileManager.default.moveItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }

    private static func isMissing(_ error: Error) -> Bool {
        let e = error as NSError
        if e.domain == NSCocoaErrorDomain, e.code == NSFileReadNoSuchFileError { return true }
        if e.domain == NSPOSIXErrorDomain, e.code == Int(ENOENT) { return true }
        if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError, u.domain == NSPOSIXErrorDomain, u.code == Int(ENOENT) { return true }
        return false
    }

    /// Which field, where possible ("tabs[2].kind: missing"), else the error.
    private static func describe(_ error: Error) -> String {
        func path(_ c: [CodingKey]) -> String {
            c.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        }
        switch error as? DecodingError {
        case .keyNotFound(let key, let ctx)?: return "\(path(ctx.codingPath + [key])): missing"
        case .typeMismatch(_, let ctx)?, .valueNotFound(_, let ctx)?: return "\(path(ctx.codingPath)): \(ctx.debugDescription)"
        case .dataCorrupted(let ctx)?: return ctx.codingPath.isEmpty ? "not valid JSON" : "\(path(ctx.codingPath)): \(ctx.debugDescription)"
        default: return error.localizedDescription
        }
    }
}
