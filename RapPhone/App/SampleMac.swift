#if DEBUG
import Foundation
import RapLinkCore
import RapLinkHost
import RapSessionContract

/// A Mac inside the app, for looking at the screens in the simulator with no Mac, iCloud or
/// network: the link's own host engine over memory (`LoopbackLink`) around a few made-up
/// conversations. Debug builds only, and only when launched with `-RapSampleMac YES`.
enum SampleMac {
    static var wanted: Bool { UserDefaults.standard.bool(forKey: "RapSampleMac") }

    private static var link: LoopbackLink?

    static func start() async -> PhoneMac {
        let link = LoopbackLink(sessions: Sessions(), hostName: "Sample Mac")
        self.link = link
        // A sample that can't start is a programming mistake, in a Debug build.
        let client = try! await link.connect(deviceName: "Sample iPhone", contract: SessionContract.id)
        return PhoneMac(sample: "Sample Mac", connection: client)
    }

    /// Lists four conversations; the first works and rests in turn, so the list can be seen
    /// changing. Nothing can be followed.
    @MainActor final class Sessions: SessionService {
        nonisolated let contracts = [SessionContract.id]
        nonisolated let changes: AsyncStream<Void>
        private let launch = UUID().uuidString
        private var working = true

        init() {
            let (changes, changed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
            self.changes = changes
            Task { [weak self] in
                while let self {
                    try? await Task.sleep(for: .seconds(4))
                    self.working.toggle()
                    changed.yield()
                }
            }
        }

        private var list: [WireSummary] {
            func s(_ n: Int, _ project: String, _ folder: String, _ agent: String, _ title: String,
                   _ phase: WirePhase = .idle, waiting: Bool = false) -> WireSummary {
                WireSummary(id: "ses_sample\(n)", project: project, folder: folder, provider: agent.lowercased(),
                            agentName: agent, title: title, phase: phase, waiting: waiting)
            }
            return [s(1, "rap", "rap", "Claude", "Join streamed pieces before they become entries", working ? .working : .idle),
                    s(2, "rap", "rap", "Claude", "Why does the sidebar flicker when a tab closes?", .working, waiting: true),
                    s(3, "rap › server", "server", "Grok", "The iPhone app's first screen"),
                    s(4, "website", "website", "Codex", "New conversation")]
        }

        func sessionCount() async -> Int { 4 }
        func call(_ request: Data, from device: DeviceID) async throws -> Data {
            guard case .list? = try? WireRequest(data: request) else { throw ProtocolError(.unsupported, "the sample Mac only lists") }
            return try WireReply.conversations(launch: launch, list: list).data()
        }
        func descriptor(for session: SessionID) async throws -> Data { throw ProtocolError(.notFound, "the sample Mac's conversations can't be followed") }
        func eventLog(for session: SessionID) async throws -> EventLog { throw ProtocolError(.notFound, "the sample Mac's conversations can't be followed") }
    }
}
#endif
