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

/// Browser `agent.css` tokens for light/dark surfaces.
enum CodexTheme {
    static var appearance: AppAppearance = .stored

    static var canvas: Color { appearance == .light ? hex(0xffffff) : hex(0x0d0d0d) }
    static var sidebar: Color { appearance == .light ? hex(0xf7f7f9) : hex(0x171717) }
    static var elevated: Color { appearance == .light ? hex(0xececf1) : hex(0x212121) }
    static var elevated2: Color { appearance == .light ? hex(0xe8e8ed) : hex(0x2a2a2a) }
    static var border: Color { appearance == .light ? hex(0xe2e2e8) : hex(0x333333) }
    static var textPrimary: Color { appearance == .light ? hex(0x0d0d0d) : hex(0xececec) }
    static var textSecondary: Color { appearance == .light ? hex(0x5f5f5f) : hex(0x9b9b9b) }
    static var textMuted: Color { appearance == .light ? hex(0x8e8e8e) : hex(0x6b6b6b) }
    static var accent: Color { appearance == .light ? hex(0x0d8c6d) : hex(0x10a37f) }
    static var userTint: Color { appearance == .light ? hex(0xececf1) : hex(0x2f2f2f) }
    static var codeBg: Color { appearance == .light ? hex(0xf7f7f9) : hex(0x0d0d0d) }
    static var selection: Color {
        appearance == .light ? Color.black.opacity(0.06) : Color.white.opacity(0.08)
    }

    static var nsTextPrimary: NSColor { ns(appearance == .light ? 0x0d0d0d : 0xececec) }
    static var nsTextSecondary: NSColor { ns(appearance == .light ? 0x5f5f5f : 0x9b9b9b) }
    static var nsAccent: NSColor { ns(appearance == .light ? 0x0d8c6d : 0x10a37f) }
    static var nsCodeBg: NSColor { ns(appearance == .light ? 0xe8e8ed : 0x2a2a2a) }

    static let contentMaxWidth: CGFloat = 760
    static let chatHorizontalPadding: CGFloat = 32

    private static func hex(_ value: Int) -> Color {
        Color(
            red: Double((value >> 16) & 0xff) / 255,
            green: Double((value >> 8) & 0xff) / 255,
            blue: Double(value & 0xff) / 255
        )
    }

    private static func ns(_ value: Int) -> NSColor {
        NSColor(
            calibratedRed: CGFloat((value >> 16) & 0xff) / 255,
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
