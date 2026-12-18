import Foundation
import Testing

/// Rap's folder for image files (AttachmentFiles.swift).
@Suite struct AttachmentFilesTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("rap-attach-\(UUID().uuidString.prefix(8))")

    @Test func aSessionsFilesLiveUnderThisProcess() throws {
        let folder = AttachmentFiles.sessionFolder(in: root)
        #expect(folder.deletingLastPathComponent().lastPathComponent == "\(getpid())")
        let url = try #require(AttachmentFiles.write(Data([1, 2, 3]), ext: "png", in: folder))
        #expect(url.deletingLastPathComponent() == folder && url.pathExtension == "png")
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        #expect(mode == 0o700)  // the user's own
        AttachmentFiles.remove([url])
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    /// At launch: folders of processes that have ended go; this process's
    /// and other running ones' stay; other names are left alone.
    @Test func theSweepRemovesOnlyEndedProcessesFolders() throws {
        for name in ["\(getpid())", "4242", "5151", "notes"] {
            let dir = root.appendingPathComponent(name).appendingPathComponent("s")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data([0]).write(to: dir.appendingPathComponent("a.png"))
        }
        let removed = AttachmentFiles.sweep(root, isRunning: { $0 == 5151 })
        #expect(removed == [4242])
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        #expect(left == ["5151", "\(getpid())", "notes"].sorted())
    }

    @Test func aProcessThatExistsIsRunning() throws {
        #expect(AttachmentFiles.isRunning(getpid()))
        #expect(AttachmentFiles.isRunning(1))  // launchd: not ours, still running
        let ended = Process()
        ended.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try ended.run()
        ended.waitUntilExit()
        #expect(!AttachmentFiles.isRunning(ended.processIdentifier))
    }
}
