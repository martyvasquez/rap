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

    /// Says when the main thread was held: a beat every 20 ms, and a line for each that came
    /// more than 100 ms late (drawing a long transcript, say). For `seconds`.
    static func watchMainThread(for seconds: Double) {
        Task { @MainActor in
            let clock = ContinuousClock()
            let end = clock.now + .seconds(seconds)
            var last = clock.now
            var worst = Duration.zero, total = Duration.zero
            while clock.now < end {
                try? await Task.sleep(for: .milliseconds(20))
                let held = clock.now - last - .milliseconds(20)
                last = clock.now
                if held > .milliseconds(100) {
                    note("main thread held \(held.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow)))")
                    total += held
                    worst = max(worst, held)
                }
            }
            note("main thread over \(Int(seconds)) s: held \(total.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))) in all, \(worst.formatted(.units(allowed: [.seconds, .milliseconds], width: .narrow))) at worst")
        }
    }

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
