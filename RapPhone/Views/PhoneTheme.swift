import SwiftUI

/// The phone's look, begun from the Mac's Monospace design (Rap/App/Theme.swift): the "Ink"
/// colours, dark only, SF Mono for the conversation and SF Pro for the app's controls. The
/// colours are the Mac's; sizes follow the phone's text size setting.
enum PhoneTheme {
    // Surfaces
    static let chrome = Color(hex: 0x0B0C0F)
    static let page = Color(hex: 0x111318)
    static let field = Color(hex: 0x1A1D23)

    // Colour: one accent, the rest only for meaning
    static let accent = Color(hex: 0x0A84FF)
    static let code = Color(hex: 0x60AFFF)
    static let attention = Color(hex: 0xFF9F0A)
    static let link = Color(hex: 0x419CFF)
    static let error = Color(hex: 0xFF6B60)
    /// A line a change adds.
    static let added = Color(hex: 0x7FD88F)

    // Text
    static let text = Color.white.opacity(0.85)
    static let reply = Color(hex: 0xDFE0E0)
    static let secondary = Color.white.opacity(0.55)
    static let faint = Color.white.opacity(0.40)

    // Fills and strokes
    static let promptFill = Color.white.opacity(0.05)
    static let separator = Color.white.opacity(0.12)

    // Type. Content is the Mac's 13/22 SF Mono, one step up for a phone held further away
    // than a line of code is read, and scaled with the text size setting.
    static let content = Font.system(.subheadline, design: .monospaced)
    static let contentBold = Font.system(.subheadline, design: .monospaced).weight(.semibold)
    static let contentSmall = Font.system(.footnote, design: .monospaced)
    static let contentLineSpacing: CGFloat = 5
    /// How far a reply sits in from the prompt's ❯, as on the Mac.
    static let indent: CGFloat = 20
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: 1)
    }
}
