import SwiftUI

/// Rap for iPhone (docs/IPHONE-MILESTONE-1.md). Step A: it finds the owner's Macs that run
/// Rap, connects, and lists their conversations.
@main
struct RapPhoneApp: App {
    @State private var model = PhoneModel.shared
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MacListView()
                .environment(model)
                .task { model.load() }
        }
        // The link is told each time the app comes and goes: that's how the Mac learns the
        // phone is away, and how a connection gone stale in the background is replaced.
        .onChange(of: phase) { _, now in
            switch now {
            case .active: model.cameToFront()
            case .background: model.wentAway()
            default: break
            }
        }
    }
}
