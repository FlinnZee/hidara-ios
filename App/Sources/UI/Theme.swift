import SwiftUI

/// hidara's palette (Android 0.6+): true black page, iOS grey surfaces, white type, Ember orange as the one tint.
enum Theme {
    static let bg0 = Color.black
    static let bg1 = Color(hex: 0x1C1C1E)
    static let bg2 = Color(hex: 0x2C2C2E)
    static let bg3 = Color(hex: 0x3A3A3C)
    static let fg0 = Color.white
    static let fg1 = Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.6)
    static let fg2 = Color(hex: 0x8E8E93)
    static let fg3 = Color(red: 235 / 255, green: 235 / 255, blue: 245 / 255).opacity(0.3)
    static let accent = Color(hex: 0xFF7A45)
    static let accent2 = Color(hex: 0xFFB547)
    static let danger = Color(hex: 0xFF453A)
    static let line = Color(hex: 0x38383A)

    static let gutter: CGFloat = 20

    /// Figtree everywhere; Unbounded only for the wordmark.
    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .custom("Figtree", size: size).weight(weight)
    }

    static let largeTitle = font(34, .heavy)
    static let headline = font(22, .bold)
    static let title = font(18, .bold)
    static let rowTitle = font(16, .medium)
    static let body = font(15)
    static let caption = font(13)
    static let label = font(12, .medium)
    static let wordmark = Font.custom("Unbounded", size: 22).weight(.semibold)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}
