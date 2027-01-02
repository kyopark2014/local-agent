import AppKit
import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case light
    case dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var colorScheme: ColorScheme {
        self == .light ? .light : .dark
    }

    static var stored: AppAppearance {
        if let raw = UserDefaults.standard.string(forKey: "appearance"),
           let value = AppAppearance(rawValue: raw) {
            return value
        }
        return .light
    }
}

/// Codex-like neutral tokens for light/dark surfaces.
enum CodexTheme {
    static var appearance: AppAppearance = .stored
    /// Text size factor (⌘+/⌘−). Fonts are re-laid out at this size, so glyphs stay sharp.
    static var textScale: CGFloat = 1

    private static var isLight: Bool { appearance == .light }

    static var canvas: Color { hex(isLight ? 0xffffff : 0x181818) }
    static var sidebar: Color { hex(isLight ? 0xf9f9f9 : 0x121212) }
    static var elevated: Color { hex(isLight ? 0xf4f4f4 : 0x242424) }
    static var elevated2: Color { hex(isLight ? 0xececec : 0x2f2f2f) }
    static var composer: Color { hex(isLight ? 0xffffff : 0x242424) }
    static var border: Color { hex(isLight ? 0xe6e6e6 : 0x333333) }
    static var textPrimary: Color { hex(isLight ? 0x0d0d0d : 0xececec) }
    static var textSecondary: Color { hex(isLight ? 0x5d5d5d : 0xafafaf) }
    static var textMuted: Color { hex(isLight ? 0x8f8f8f : 0x7d7d7d) }
    /// Controls stay monochrome; color is reserved for links and status.
    static var accent: Color { textPrimary }
    /// Send button only: a light blue that still carries a white arrow.
    static var send: Color { hex(isLight ? 0x6cb2f5 : 0x4f97d9) }
    static var success: Color { hex(isLight ? 0x0d8c6d : 0x10a37f) }
    static var codeBg: Color { hex(isLight ? 0xf9f9f9 : 0x101010) }
    static var selection: Color {
        isLight ? Color.black.opacity(0.055) : Color.white.opacity(0.08)
    }

    static var nsTextPrimary: NSColor { ns(isLight ? 0x0d0d0d : 0xececec) }
    static var nsTextSecondary: NSColor { ns(isLight ? 0x5d5d5d : 0xafafaf) }
    static var nsLink: NSColor { ns(isLight ? 0x0969da : 0x6cb6ff) }
    static var nsCodeBg: NSColor { ns(isLight ? 0xf0f0f0 : 0x2a2a2a) }

    static var bodySize: CGFloat { 14 * textScale }
    static var contentMaxWidth: CGFloat { 736 * max(textScale, 1) }
    static let chatHorizontalPadding: CGFloat = 24

    private static func hex(_ value: Int) -> Color {
        Color(
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255
        )
    }

    private static func ns(_ value: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat((value >> 16) & 0xff) / 255,
            green: CGFloat((value >> 8) & 0xff) / 255,
            blue: CGFloat(value & 0xff) / 255,
            alpha: 1
        )
    }
}

extension View {
    /// 메시지·입력창을 채팅 영역 가로 중앙에 맞춤 (ScrollView는 전체 폭 유지 → 스크롤바는 창 오른쪽).
    func chatContentColumn() -> some View {
        self
            .frame(maxWidth: CodexTheme.contentMaxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.horizontal, CodexTheme.chatHorizontalPadding)
    }
}

extension Font {
    /// System font that follows the text size setting.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size * CodexTheme.textScale, weight: weight, design: design)
    }
}
