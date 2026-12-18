#if DEBUG
import AppKit

/// Phase 3's in-app measurement (docs/PERFORMANCE.md), Rap Debug only:
/// conversations with a stand-in `claude` (Tests/AgentTests/Fixtures/
/// fake-claude.py), drawn as they stream, with the main thread's stalls
/// and Rap's memory logged. Launch Rap Debug with:
///
///   -RapDebugClaudePath /path/to/fake-claude.py      the stand-in
///   -RapDebugAgentEnv "FAKE_RATE=100 FAKE_DELTAS=1000"  its settings
///   -RapDebugPerf 4                                   conversations at once
///   -RapDebugPerfTurns 50                             prompts to each
///   -RapDebugPerfQuit YES                             quit when done
///   -RapDebugPerfKeep 10                              seconds to leave them open (to look)
///
/// It opens the conversations as tabs in the front project (the first
/// selected, so it's the one drawn), sends each prompt to all of them,
/// logs "RapDebugPerf …" lines, then closes its tabs again.
@MainActor
enum DebugPerf {
    static func runIfAsked(in project: Project?) {
        let n = UserDefaults.standard.integer(forKey: "RapDebugPerf")
        guard n > 0, let project else { return }
        let turns = max(1, UserDefaults.standard.integer(forKey: "RapDebugPerfTurns"))
        Task { await run(project, conversations: n, turns: turns) }
    }

    private static func run(_ project: Project, conversations n: Int, turns: Int) async {
        var tabs: [Tab] = []
        for _ in 0..<n {
            let tab = project.addTab(select: false)
            project.openConversation(in: tab)
            tabs.append(tab)
        }
        project.select(tabs[0])
        let convs = tabs.compactMap(\.conversation)
        await until(30) { convs.allSatisfy { $0.phase == .idle && $0.models.count > 0 } }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let start = footprintMB()
        log(String(format: "start: %d conversations, footprint %.0f MB", n, start))
        let meter = Meter()
        var worst = 0.0
        for turn in 1...turns {
            meter.start()
            for c in convs { c.post("go") }
            await until(1) { convs.allSatisfy { $0.phase == .working } }
            await until(300) { convs.allSatisfy { $0.phase == .idle } }
            let r = meter.stop()
            worst = max(worst, r.max)
            if [1, 2, 5, 10, 25, 50, 75, 100, 150, 200].contains(turn) || turn == turns {
                let items = convs[0].items.count
                log(String(format: "turn %d: %@; the drawn one has %d items; footprint %.0f MB (+%.0f)",
                           turn, r.text, items, footprintMB(), footprintMB() - start))
            }
        }
        log(String(format: "worst stall over %d turns: %.0f ms", turns, worst))
        let keep = UserDefaults.standard.double(forKey: "RapDebugPerfKeep")
        if keep > 0 {
            func textViews(_ v: NSView) -> Int { (v is QuoteTextView ? 1 : 0) + v.subviews.reduce(0) { $0 + textViews($1) } }
            let count = NSApp.windows.compactMap(\.contentView).reduce(0) { $0 + textViews($1) }
            log("open for a look: \(count) text views in the window")
            try? await Task.sleep(nanoseconds: UInt64(keep * 1e9))
        }
        for tab in tabs { project.close(tab) }
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        log(String(format: "done: tabs closed, footprint %.0f MB", footprintMB()))
        if UserDefaults.standard.bool(forKey: "RapDebugPerfQuit") { NSApp.terminate(nil) }
    }

    private static func log(_ s: String) { NSLog("RapDebugPerf %@", s) }

    private static func until(_ seconds: Double, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !condition(), Date() < end { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// How late a 5 ms timer on the main thread fires.
    final class Meter {
        private var timer: DispatchSourceTimer?
        private var last: UInt64 = 0
        private var lateness: [Double] = []
        private var started = Date()

        func start() {
            lateness = []
            started = Date()
            last = DispatchTime.now().uptimeNanoseconds
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + .milliseconds(5), repeating: .milliseconds(5), leeway: .nanoseconds(0))
            t.setEventHandler { [weak self] in
                guard let self else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                self.lateness.append(max(0, Double(now - self.last) / 1e6 - 5))
                self.last = now
            }
            t.resume()
            timer = t
        }

        func stop() -> (max: Double, text: String) {
            timer?.cancel()
            timer = nil
            let sorted = lateness.sorted()
            func pct(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
            let elapsed = Date().timeIntervalSince(started)
            let busy = lateness.reduce(0, +) / 1000 / max(elapsed, 0.001) * 100
            let worst = sorted.last ?? 0
            return (worst, String(format: "max stall %.0f ms, p99 %.1f ms, p95 %.1f ms, busy ~%.0f%% of %.1f s",
                                  worst, pct(0.99), pct(0.95), busy, elapsed))
        }
    }
}
#endif
