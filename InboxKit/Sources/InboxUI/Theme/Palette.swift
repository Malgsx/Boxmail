import SwiftUI

/// The page tones style.md names. Only Paper is built; the others (White, Mist, Sand) slot in
/// here with their own grey ramps.
public enum PageTone: String, CaseIterable, Sendable {
    case paper

    /// The page itself, from style.md's "Page (OKLCH)" table.
    public func page(dark: Bool) -> OKLCH {
        switch self {
        case .paper: dark ? OKLCH(0.178, 0.003, 285) : OKLCH(0.988, 0.0015, 95)
        }
    }
}

/// The accents style.md names. Only Indigo is built; the other eight are a row each here.
public enum AccentHue: String, CaseIterable, Sendable {
    case indigo

    /// style.md's "Accent (OKLCH)" table. Increase Contrast takes one stronger step: deeper in
    /// light, lighter in dark, at the same hue.
    public func oklch(dark: Bool, increaseContrast: Bool = false) -> OKLCH {
        switch self {
        case .indigo:
            if dark { return increaseContrast ? OKLCH(0.78, 0.11, 268) : OKLCH(0.72, 0.12, 268) }
            return increaseContrast ? OKLCH(0.455, 0.15, 268) : OKLCH(0.515, 0.15, 268)
        }
    }
}

/// Which page and accent; the one value a future Appearance setting writes.
public struct Look: Sendable, Hashable {
    public var page: PageTone
    public var accent: AccentHue
    public init(page: PageTone = .paper, accent: AccentHue = .indigo) {
        self.page = page
        self.accent = accent
    }
}

/// Every colour the screens use, resolved for one look, appearance and contrast setting.
/// No label colours: account chips are `fill` with `muted` letters.
public struct Palette: Sendable {
    public var isDark: Bool
    public var page: Color
    /// Text (mockup --ink).
    public var ink: Color
    /// Secondary text (--ink2).
    public var muted: Color
    /// Faint: times, counts, headings (--ink3).
    public var faint: Color
    /// Ink at 8.5% light, white at 8% dark (--hair).
    public var hairline: Color
    /// The quiet fill of chips and the reply field (--fill).
    public var fill: Color
    /// The cursor's row / a pressed row: ink at 7.5%, white at 7.5%.
    public var selected: Color
    /// Menus, the drawer, the notice (--raised).
    public var raised: Color
    /// Under overlays: 14% ink light, 42% black dark (--scrim).
    public var scrim: Color
    /// The one accent: unread dot, caret and selection, focus. Nothing else.
    public var accent: Color
    /// Foreground text on top of `accent` (white in light mode, dark ink in dark mode for >= 4.5:1 contrast).
    public var onAccent: Color
    /// Problems the person must act on (sign in again, certificate, storage). Always beside words.
    public var danger: Color
    /// The camera well on Connect (#141416 in both modes).
    public var cameraWell: Color
    /// Shadow under raised things in light; dark relies on the edge.
    public var shadow: Color

    public static func resolve(_ look: Look = Look(), dark: Bool, increaseContrast: Bool) -> Palette {
        let accent = look.accent.oklch(dark: dark, increaseContrast: increaseContrast).sRGB.clamped
        let page = look.page.page(dark: dark)
        switch (look.page, dark) {
        case (.paper, false):
            let ink = Color(hex: 0x1B1C1D)
            return Palette(
                isDark: false,
                page: Color(rgb: page.sRGB.clamped),
                ink: ink,
                muted: increaseContrast ? Color(hex: 0x45464A) : Color(hex: 0x5D5E63),
                faint: increaseContrast ? Color(hex: 0x55565B) : Color(hex: 0x6E6F74),
                hairline: ink.opacity(increaseContrast ? 0.2 : 0.085),
                fill: ink.opacity(increaseContrast ? 0.09 : 0.05),
                selected: ink.opacity(increaseContrast ? 0.12 : 0.075),
                raised: Color(hex: 0xFFFFFF),
                scrim: ink.opacity(0.14),
                accent: Color(rgb: accent),
                onAccent: Color.white,
                danger: increaseContrast ? Color(hex: 0x9E1F17) : Color(hex: 0xB8322A),
                cameraWell: Color(hex: 0x141416),
                shadow: Color.black.opacity(0.4)
            )
        case (.paper, true):
            let white = Color.white
            return Palette(
                isDark: true,
                page: Color(rgb: page.sRGB.clamped),
                ink: Color(hex: 0xECECEC),
                muted: increaseContrast ? Color(hex: 0xC6C7CA) : Color(hex: 0xA9AAAE),
                faint: increaseContrast ? Color(hex: 0x9C9DA2) : Color(hex: 0x77787D),
                hairline: white.opacity(increaseContrast ? 0.2 : 0.08),
                fill: white.opacity(increaseContrast ? 0.11 : 0.065),
                selected: white.opacity(increaseContrast ? 0.12 : 0.075),
                raised: Color(rgb: OKLCH(0.245, 0.004, 285).sRGB.clamped),
                scrim: Color.black.opacity(0.42),
                accent: Color(rgb: accent),
                onAccent: Color(hex: 0x121216),
                danger: increaseContrast ? Color(hex: 0xFFA59D) : Color(hex: 0xF28B82),
                cameraWell: Color(hex: 0x141416),
                shadow: Color.black.opacity(0.4)
            )
        }
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }

    init(rgb: OKLCH.RGB) {
        self.init(.sRGB, red: rgb.red, green: rgb.green, blue: rgb.blue, opacity: 1)
    }
}

private struct PaletteKey: EnvironmentKey {
    static let defaultValue = Palette.resolve(dark: false, increaseContrast: false)
}

private struct LookKey: EnvironmentKey {
    static let defaultValue = Look()
}

extension EnvironmentValues {
    /// The resolved colours; set by `.inboxTheme()`.
    public var palette: Palette {
        get { self[PaletteKey.self] }
        set { self[PaletteKey.self] = newValue }
    }

    public var inboxLook: Look {
        get { self[LookKey.self] }
        set { self[LookKey.self] = newValue }
    }
}

/// Resolves the palette from the system appearance and Increase Contrast, and puts the accent on
/// the caret, selection and focus (the tint).
struct InboxTheme: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.inboxLook) private var look

    func body(content: Content) -> some View {
        let palette = Palette.resolve(look, dark: scheme == .dark, increaseContrast: contrast == .increased)
        content
            .environment(\.palette, palette)
            .tint(palette.accent)
            .foregroundStyle(palette.ink)
    }
}

extension View {
    public func inboxTheme() -> some View { modifier(InboxTheme()) }
}
