import Foundation
import Testing

/// The saved state's file is never written over when it exists but won't
/// load (StateFile.swift).
@Suite struct StateFileTests {
    struct Saved: Codable, Equatable {
        var projects: [String]
    }

    let dir: URL
    let url: URL

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("rap-state-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("state.json")
    }

    private func contents() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()) ?? []
    }

    @Test func aMissingFileIsAFirstLaunch() throws {
        let file = StateFile(url: url)
        #expect(file.load(Saved.self) == nil)
        #expect(file.problem == nil && !file.savesBlocked)
        try file.save(Saved(projects: ["a"]))
        #expect(StateFile(url: url).load(Saved.self) == Saved(projects: ["a"]))
    }

    @Test func aFileThatWontDecodeIsKeptAsideAndNotWrittenOver() throws {
        let damaged = Data(#"{"projects": [1, 2]}"#.utf8)  // e.g. from a newer Rap
        try damaged.write(to: url)
        let file = StateFile(url: url)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(file.load(Saved.self, now: now) == nil)
        guard case .unreadable(let kept?, let reason) = file.problem else {
            Issue.record("expected the file kept aside, got \(String(describing: file.problem))")
            return
        }
        #expect(reason.contains("projects"))
        #expect(kept.lastPathComponent.hasPrefix("state.broken-") && kept.pathExtension == "json")
        #expect(try Data(contentsOf: kept) == damaged)
        // Saves go on to a fresh state.json; the kept one is untouched.
        #expect(!file.savesBlocked)
        try file.save(Saved(projects: []))
        #expect(try Data(contentsOf: kept) == damaged)
        #expect(contents().count == 2)
    }

    @Test func invalidJSONIsKeptAsideToo() throws {
        try Data("{ not json".utf8).write(to: url)
        let file = StateFile(url: url)
        #expect(file.load(Saved.self) == nil)
        guard case .unreadable(let kept?, _) = file.problem else { Issue.record("not kept"); return }
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func twoBrokenFilesInTheSameSecondBothSurvive() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for text in ["{ one", "{ two"] {
            try Data(text.utf8).write(to: url)
            _ = StateFile(url: url).load(Saved.self, now: now)
        }
        #expect(contents().count == 2)
        #expect(contents().allSatisfy { $0.hasPrefix("state.broken-") })
    }

    /// A damaged file in a folder Rap can't change: it can't be moved, so
    /// nothing is saved over it.
    @Test func aFileThatCantBeMovedAsideBlocksSaves() throws {
        let damaged = Data("{ not json".utf8)
        try damaged.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path) }
        let file = StateFile(url: url)
        #expect(file.load(Saved.self) == nil)
        #expect(file.problem == .unreadable(keptAt: nil, reason: "not valid JSON"))
        #expect(file.savesBlocked)
        try file.save(Saved(projects: ["would overwrite"]))
        #expect(try Data(contentsOf: url) == damaged)
    }

    /// One that can't be read at all is left where it is, and not saved over.
    @Test func aFileThatCantBeReadIsLeftAndBlocksSaves() throws {
        let original = Data(#"{"projects": ["keep"]}"#.utf8)
        try original.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        let file = StateFile(url: url)
        #expect(file.load(Saved.self) == nil)
        guard case .inaccessible = file.problem else { Issue.record("got \(String(describing: file.problem))"); return }
        #expect(file.savesBlocked)
        try file.save(Saved(projects: []))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(try Data(contentsOf: url) == original)
        #expect(contents() == ["state.json"])
    }
}
