import Foundation
import Combine

/// Appearance choices, kept between launches. (No settings window yet: they
/// live in the View menu.)
final class Appearance: ObservableObject {
    static let shared = Appearance()

    private static let fullWidthKey = "RapFullWidthConversations"

    /// Conversations across the whole window, like a terminal, with the
    /// composer docked along the bottom (the default); otherwise a centred
    /// 760 pt column.
    @Published var fullWidthConversations: Bool {
        didSet { UserDefaults.standard.set(fullWidthConversations, forKey: Self.fullWidthKey) }
    }

    private init() {
        fullWidthConversations = UserDefaults.standard.object(forKey: Self.fullWidthKey) as? Bool ?? true
    }
}
