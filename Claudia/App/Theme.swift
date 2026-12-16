import AppKit
import SwiftUI

/// Claudia's one look: the canvas's "Ink" theme, dark only. Colours and
/// sizes come from the Monospace set (PLAN.md ▸ Design).
enum Theme {
    /// AppKit colours.
    enum NS {
        static let chrome = NSColor(hex: 0x0B0C0F)
        static let page = NSColor(hex: 0x111318)
        static let field = NSColor(hex: 0x1A1D23)
        static let floating = NSColor(hex: 0x262A31)
        static let panelBorder = NSColor.white.withAlphaComponent(0.09)
    }

    // Surfaces
    static let chrome = Color(nsColor: NS.chrome)
    static let page = Color(nsColor: NS.page)
    static let field = Color(nsColor: NS.field)
    static let floating = Color(nsColor: NS.floating)

    // Colour: one accent, the rest only for meaning
    static let accent = Color(hex: 0x0A84FF)
    static let code = Color(hex: 0x60AFFF)
    static let attention = Color(hex: 0xFF9F0A)

    // Text
    static let text = Color.white.opacity(0.85)
    static let secondary = Color.white.opacity(0.55)
    static let faint = Color.white.opacity(0.40)

    // Fills and strokes
    static let activeTab = Color.white.opacity(0.08)
    static let hover = Color.white.opacity(0.06)
    static let pill = Color.white.opacity(0.06)
    static let pillOpen = Color.white.opacity(0.12)
    static let filterField = Color.white.opacity(0.07)
    static let selection = Color(hex: 0x0A84FF).opacity(0.16)
    static let hairline = Color.white.opacity(0.10)
    static let separator = Color.white.opacity(0.12)

    /// Group colours, in the order new groups take them.
    static let groupColors: [UInt32] = [0xA596F2, 0x78B8B4, 0xE8A86B, 0x7FB0F0, 0xE88AA8, 0xA8C97F, 0x9498A0]

    // Metrics
    /// Where the content starts. macOS's compact title bar is 40 with the
    /// window buttons on its middle, and the bar's controls share that line;
    /// the content starts 4 lower, for room under the bar. (Moving the window
    /// buttons down instead doesn't hold: AppKit lays each out again on its
    /// own, and they ended up at different heights.)
    static let titleBarHeight: CGFloat = 44
    static let panelInset: CGFloat = 8
    static let panelRadius: CGFloat = 10
    static let controlHeight: CGFloat = 28
    static let controlRadius: CGFloat = 8

    // Type: SF Pro for the app's controls, SF Mono for content and code-like text
    static let control = Font.system(size: 13)
    static let controlMedium = Font.system(size: 13, weight: .medium)
    static let small = Font.system(size: 12)
    static let groupHeader = Font.system(size: 12, weight: .semibold)
    static let shortcut = Font.system(size: 11).monospacedDigit()
    static let codeSmall = Font.system(size: 11, design: .monospaced)
    static let codeControl = Font.system(size: 12, design: .monospaced)
    static let content = Font.system(size: 13, design: .monospaced)
    static let contentBold = Font.system(size: 13, weight: .semibold, design: .monospaced)
    static let contentSmall = Font.system(size: 12, design: .monospaced)
    /// 13/22: SF Mono 13 is about 16 high.
    static let contentLineSpacing: CGFloat = 6

    // Conversation colours (Mono.dc.html)
    /// A reply's text.
    static let reply = Color(hex: 0xDFE0E0)
    static let link = Color(hex: 0x419CFF)
    static let error = Color(hex: 0xFF6B60)
    /// The prompt row's fill.
    static let promptFill = Color.white.opacity(0.05)
    /// A request card's border.
    static let attentionBorder = Color(hex: 0xFF9F0A).opacity(0.45)
    static let choiceBorder = Color.white.opacity(0.08)
    static let choiceSelected = Color(hex: 0x0A84FF).opacity(0.16)
    static let choiceSelectedBorder = Color(hex: 0x0A84FF).opacity(0.55)
    static let column: CGFloat = 760
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    init(hex: UInt32) { self.init(nsColor: NSColor(hex: hex)) }
}
