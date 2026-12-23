#if DEBUG
import Foundation

/// A log of what the phone did and when, for a device session's timings (the reconnect, the
/// attach, the first request's card). Debug builds only: `Documents/rap-phone.log`, which can
/// be copied off the phone; started again when it passes 1 MB. Nothing a conversation says
/// is written: ids, states and counts.
enum PhoneLog {
    private static let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("rap-phone.log")
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    static func note(_ words: String) {
        let line = Data("\(stamp.string(from: Date())) \(words)\n".utf8)
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if size > 1_000_000 { try? FileManager.default.removeItem(at: url) }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: line)
        } else {
            try? line.write(to: url)
        }
    }
}
#endif
