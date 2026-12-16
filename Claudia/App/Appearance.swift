import Foundation
import Combine

/// Appearance choices, kept between launches. (No settings window yet: they
/// live in the View menu.)
final class Appearance: ObservableObject {
    static let shared = Appearance()

    private static let fullWidthKey = "ClaudiaFullWidthConversations"

    /// Conversations across the whole window, like a terminal, with the
    /// composer docked along the bottom; otherwise a centred 760 pt column.
    @Published var fullWidthConversations: Bool {
        didSet { UserDefaults.standard.set(fullWidthConversations, forKey: Self.fullWidthKey) }
    }

    private init() {
        fullWidthConversations = UserDefaults.standard.bool(forKey: Self.fullWidthKey)
    }
}
