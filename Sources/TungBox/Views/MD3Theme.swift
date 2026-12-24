import AppKit
import Foundation

// MARK: - Color Mix & Hex Helper

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex & 0xFF0000) >> 16) / 255.0
        let g = CGFloat((hex & 0x00FF00) >> 8) / 255.0
        let b = CGFloat(hex & 0x0000FF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    func mixed(with color: NSColor, ratio: CGFloat) -> NSColor {
        guard let selfRGB = self.usingColorSpace(.sRGB),
              let targetRGB = color.usingColorSpace(.sRGB) else {
            return self
        }

        let r = selfRGB.redComponent * (1.0 - ratio) + targetRGB.redComponent * ratio
        let g = selfRGB.greenComponent * (1.0 - ratio) + targetRGB.greenComponent * ratio
        let b = selfRGB.blueComponent * (1.0 - ratio) + targetRGB.blueComponent * ratio
        let a = selfRGB.alphaComponent * (1.0 - ratio) + targetRGB.alphaComponent * ratio

        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }

    /// Applies a Material 3 state layer (hover 8% / pressed 12%) cleanly on top of
    /// either an opaque container color or a transparent background without darkening
    /// transparent colors toward black.
    func applyingMD3StateLayer(tint: NSColor, opacity: CGFloat) -> NSColor {
        guard opacity > 0 else { return self }
        guard let selfRGB = self.usingColorSpace(.sRGB),
              let tintRGB = tint.usingColorSpace(.sRGB) else {
            return self
        }
        if selfRGB.alphaComponent <= 0.001 {
            return NSColor(
                srgbRed: tintRGB.redComponent,
                green: tintRGB.greenComponent,
                blue: tintRGB.blueComponent,
                alpha: opacity
            )
        }
        let r = selfRGB.redComponent * (1.0 - opacity) + tintRGB.redComponent * opacity
        let g = selfRGB.greenComponent * (1.0 - opacity) + tintRGB.greenComponent * opacity
        let b = selfRGB.blueComponent * (1.0 - opacity) + tintRGB.blueComponent * opacity
        let a = min(1.0, selfRGB.alphaComponent + opacity * (1.0 - selfRGB.alphaComponent))
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
    }
}

// MARK: - MD3 Design System Colors

struct MD3ColorScheme: Sendable {
    let name: String
    let lightPrimary: NSColor
    let lightAccent: NSColor
    let lightBackground: NSColor
    let darkPrimary: NSColor
    let darkAccent: NSColor
    let darkBackground: NSColor
}

@MainActor
private struct MD3Palette {
    let primary: NSColor
    let onPrimary: NSColor
    let primaryContainer: NSColor
    let onPrimaryContainer: NSColor
    let secondaryContainer: NSColor
    let onSecondaryContainer: NSColor
    let surface: NSColor
    let onSurface: NSColor
    let surfaceContainer: NSColor
    let surfaceContainerLow: NSColor
    let surfaceContainerHigh: NSColor
    let surfaceContainerHighest: NSColor
    let onSurfaceVariant: NSColor
    let outline: NSColor
    let outlineVariant: NSColor
    let background: NSColor
    let inverseSurface: NSColor
    let inverseOnSurface: NSColor
    let success: NSColor
    let successContainer: NSColor
    let onSuccessContainer: NSColor
    let error: NSColor
    let errorContainer: NSColor
    let onErrorContainer: NSColor
    let warning: NSColor
    let warningContainer: NSColor
    let onWarningContainer: NSColor
    let downloadColor: NSColor

    private static let srgbWhite = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    private static let srgbBlack = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)

    static func build(isDark: Bool, scheme: MD3ColorScheme) -> MD3Palette {
        if isDark {
            let baseBg = scheme.darkBackground
            return MD3Palette(
                primary: scheme.darkPrimary,
                onPrimary: scheme.darkPrimary.mixed(with: srgbBlack, ratio: 0.78),
                primaryContainer: scheme.darkAccent,
                onPrimaryContainer: scheme.darkPrimary.mixed(with: srgbWhite, ratio: 0.65),
                secondaryContainer: scheme.darkAccent.mixed(with: baseBg, ratio: 0.36),
                onSecondaryContainer: scheme.darkPrimary.mixed(with: srgbWhite, ratio: 0.74),
                surface: baseBg.mixed(with: srgbWhite, ratio: 0.02),
                onSurface: NSColor(hex: 0xE6E1E5),
                surfaceContainer: baseBg.mixed(with: srgbWhite, ratio: 0.055),
                surfaceContainerLow: baseBg.mixed(with: srgbWhite, ratio: 0.035),
                surfaceContainerHigh: baseBg.mixed(with: srgbWhite, ratio: 0.085),
                surfaceContainerHighest: baseBg.mixed(with: srgbWhite, ratio: 0.115),
                onSurfaceVariant: NSColor(hex: 0xC4C7C5),
                outline: NSColor(hex: 0x8E918F),
                outlineVariant: NSColor(hex: 0x444746).mixed(with: scheme.darkPrimary, ratio: 0.06),
                background: baseBg,
                inverseSurface: NSColor(hex: 0xE6E1E5),
                inverseOnSurface: NSColor(hex: 0x1F1F1F),
                success: NSColor(hex: 0x81C995),
                successContainer: NSColor(hex: 0x0F3D22),
                onSuccessContainer: NSColor(hex: 0xC4EED0),
                error: NSColor(hex: 0xF2B8B5),
                errorContainer: NSColor(hex: 0x601410),
                onErrorContainer: NSColor(hex: 0xF9DEDC),
                warning: NSColor(hex: 0xFCD34D),
                warningContainer: NSColor(hex: 0x3F2E09),
                onWarningContainer: NSColor(hex: 0xFDE68A),
                downloadColor: NSColor(hex: 0x38BDF8)
            )
        } else {
            return MD3Palette(
                primary: scheme.lightPrimary,
                onPrimary: srgbWhite,
                primaryContainer: scheme.lightAccent,
                onPrimaryContainer: scheme.lightPrimary.mixed(with: srgbBlack, ratio: 0.50),
                secondaryContainer: scheme.lightAccent.mixed(with: srgbWhite, ratio: 0.25),
                onSecondaryContainer: scheme.lightPrimary.mixed(with: srgbBlack, ratio: 0.56),
                surface: srgbWhite,
                onSurface: NSColor(hex: 0x1D1B20),
                surfaceContainer: srgbWhite.mixed(with: scheme.lightPrimary, ratio: 0.032),
                surfaceContainerLow: srgbWhite.mixed(with: scheme.lightPrimary, ratio: 0.018),
                surfaceContainerHigh: srgbWhite.mixed(with: scheme.lightPrimary, ratio: 0.052),
                surfaceContainerHighest: srgbWhite.mixed(with: scheme.lightPrimary, ratio: 0.075),
                onSurfaceVariant: NSColor(hex: 0x49454F),
                outline: NSColor(hex: 0x79747E),
                outlineVariant: NSColor(hex: 0xCAC4D0).mixed(with: scheme.lightPrimary, ratio: 0.05),
                background: scheme.lightBackground,
                inverseSurface: NSColor(hex: 0x322F35),
                inverseOnSurface: NSColor(hex: 0xF5EFF7),
                success: NSColor(hex: 0x146C2E),
                successContainer: NSColor(hex: 0xC4EED0),
                onSuccessContainer: NSColor(hex: 0x072711),
                error: NSColor(hex: 0xB3261E),
                errorContainer: NSColor(hex: 0xF9DEDC),
                onErrorContainer: NSColor(hex: 0x410E0B),
                warning: NSColor(hex: 0xB45309),
                warningContainer: NSColor(hex: 0xFEF3C7),
                onWarningContainer: NSColor(hex: 0x451A03),
                downloadColor: NSColor(hex: 0x0284C7)
            )
        }
    }
}

@MainActor
enum MD3 {
    nonisolated static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    static var isDark: Bool {
        get { _isDark }
        set { _isDark = newValue }
    }
    private static var _isDark = UserDefaults.standard.bool(forKey: "appearanceIsDark")

    static let colorSchemes: [MD3ColorScheme] = [
        MD3ColorScheme(
            name: "钢青蓝 (Ocean Slate)",
            lightPrimary: NSColor(hex: 0x36618E),
            lightAccent: NSColor(hex: 0xD1E4FF),
            lightBackground: NSColor(hex: 0xF8F9FF),
            darkPrimary: NSColor(hex: 0xA0CAFD),
            darkAccent: NSColor(hex: 0x194975),
            darkBackground: NSColor(hex: 0x111318)
        ),
        MD3ColorScheme(
            name: "鼠尾草绿 (Sage Green)",
            lightPrimary: NSColor(hex: 0x2E6A44),
            lightAccent: NSColor(hex: 0xB1F1C1),
            lightBackground: NSColor(hex: 0xF6FBF4),
            darkPrimary: NSColor(hex: 0x96D5A6),
            darkAccent: NSColor(hex: 0x13512E),
            darkBackground: NSColor(hex: 0x101511)
        ),
        MD3ColorScheme(
            name: "赤陶暖棕 (Terracotta)",
            lightPrimary: NSColor(hex: 0x8F4C38),
            lightAccent: NSColor(hex: 0xFFDBD1),
            lightBackground: NSColor(hex: 0xFFF8F6),
            darkPrimary: NSColor(hex: 0xFFB5A0),
            darkAccent: NSColor(hex: 0x723523),
            darkBackground: NSColor(hex: 0x1A110F)
        ),
        MD3ColorScheme(
            name: "烟熏玫瑰 (Dusty Rose)",
            lightPrimary: NSColor(hex: 0x8E4958),
            lightAccent: NSColor(hex: 0xFFD9DF),
            lightBackground: NSColor(hex: 0xFFF8F8),
            darkPrimary: NSColor(hex: 0xFFB1C0),
            darkAccent: NSColor(hex: 0x723341),
            darkBackground: NSColor(hex: 0x191113)
        ),
        MD3ColorScheme(
            name: "薰衣草紫 (M3 Baseline)",
            lightPrimary: NSColor(hex: 0x6750A4),
            lightAccent: NSColor(hex: 0xEADDFF),
            lightBackground: NSColor(hex: 0xFEF7FF),
            darkPrimary: NSColor(hex: 0xD0BCFF),
            darkAccent: NSColor(hex: 0x4F378B),
            darkBackground: NSColor(hex: 0x141218)
        ),
        MD3ColorScheme(
            name: "深海青 (Deep Teal)",
            lightPrimary: NSColor(hex: 0x006A6A),
            lightAccent: NSColor(hex: 0x9CF1F0),
            lightBackground: NSColor(hex: 0xF4FBFA),
            darkPrimary: NSColor(hex: 0x80D5D4),
            darkAccent: NSColor(hex: 0x004F4F),
            darkBackground: NSColor(hex: 0x0E1414)
        ),
        MD3ColorScheme(
            name: "流沙金 (Warm Ochre)",
            lightPrimary: NSColor(hex: 0x7A590C),
            lightAccent: NSColor(hex: 0xFFDEA6),
            lightBackground: NSColor(hex: 0xFFF8F2),
            darkPrimary: NSColor(hex: 0xECC06C),
            darkAccent: NSColor(hex: 0x5D4200),
            darkBackground: NSColor(hex: 0x17130B)
        ),
        MD3ColorScheme(
            name: "砖红酒 (Muted Crimson)",
            lightPrimary: NSColor(hex: 0x904A43),
            lightAccent: NSColor(hex: 0xFFDAD6),
            lightBackground: NSColor(hex: 0xFFF8F7),
            darkPrimary: NSColor(hex: 0xFFB4AB),
            darkAccent: NSColor(hex: 0x73332D),
            darkBackground: NSColor(hex: 0x1A1110)
        ),
        MD3ColorScheme(
            name: "石墨灰 (Graphite Gray)",
            lightPrimary: NSColor(hex: 0x475569),
            lightAccent: NSColor(hex: 0xE2E8F0),
            lightBackground: NSColor(hex: 0xF8FAFC),
            darkPrimary: NSColor(hex: 0xCBD5E1),
            darkAccent: NSColor(hex: 0x334155),
            darkBackground: NSColor(hex: 0x0F1216)
        ),
        MD3ColorScheme(
            name: "暮光靛 (Twilight Indigo)",
            lightPrimary: NSColor(hex: 0x4B5C92),
            lightAccent: NSColor(hex: 0xDBE1FF),
            lightBackground: NSColor(hex: 0xFAF8FF),
            darkPrimary: NSColor(hex: 0xB4C5FF),
            darkAccent: NSColor(hex: 0x334478),
            darkBackground: NSColor(hex: 0x121318)
        )
    ]

    private static var _currentSchemeIndex: Int = {
        let val = UserDefaults.standard.integer(forKey: "MD3ColorSchemeIndex")
        return (val >= 0 && val < colorSchemes.count) ? val : 0
    }()

    static var currentSchemeIndex: Int {
        get { _currentSchemeIndex }
        set {
            let clamped = (newValue >= 0 && newValue < colorSchemes.count) ? newValue : 0
            _currentSchemeIndex = clamped
            UserDefaults.standard.set(clamped, forKey: "MD3ColorSchemeIndex")
        }
    }

    static var currentScheme: MD3ColorScheme {
        colorSchemes[currentSchemeIndex]
    }

    private static var cachedPaletteKey: (isDark: Bool, schemeIndex: Int)?
    private static var cachedPalette: MD3Palette?

    private static var currentPalette: MD3Palette {
        let key = (_isDark, _currentSchemeIndex)
        if let cachedPaletteKey, cachedPaletteKey == key, let cachedPalette {
            return cachedPalette
        }
        let palette = MD3Palette.build(isDark: key.0, scheme: colorSchemes[key.1])
        cachedPaletteKey = key
        cachedPalette = palette
        return palette
    }

    static var primary: NSColor { currentPalette.primary }
    static var onPrimary: NSColor { currentPalette.onPrimary }
    static var primaryContainer: NSColor { currentPalette.primaryContainer }
    static var onPrimaryContainer: NSColor { currentPalette.onPrimaryContainer }

    static var secondaryContainer: NSColor { currentPalette.secondaryContainer }
    static var onSecondaryContainer: NSColor { currentPalette.onSecondaryContainer }

    static var surface: NSColor { currentPalette.surface }
    static var onSurface: NSColor { currentPalette.onSurface }
    static var surfaceContainer: NSColor { currentPalette.surfaceContainer }
    static var surfaceContainerLow: NSColor { currentPalette.surfaceContainerLow }
    static var surfaceContainerHigh: NSColor { currentPalette.surfaceContainerHigh }
    static var surfaceContainerHighest: NSColor { currentPalette.surfaceContainerHighest }
    static var onSurfaceVariant: NSColor { currentPalette.onSurfaceVariant }
    static var outline: NSColor { currentPalette.outline }
    static var outlineVariant: NSColor { currentPalette.outlineVariant }
    static var background: NSColor { currentPalette.background }
    static var inverseSurface: NSColor { currentPalette.inverseSurface }
    static var inverseOnSurface: NSColor { currentPalette.inverseOnSurface }

    // Status colors
    static var success: NSColor { currentPalette.success }
    static var successContainer: NSColor { currentPalette.successContainer }
    static var onSuccessContainer: NSColor { currentPalette.onSuccessContainer }

    static var error: NSColor { currentPalette.error }
    static var errorContainer: NSColor { currentPalette.errorContainer }
    static var onErrorContainer: NSColor { currentPalette.onErrorContainer }

    static var warning: NSColor { currentPalette.warning }
    static var warningContainer: NSColor { currentPalette.warningContainer }
    static var onWarningContainer: NSColor { currentPalette.onWarningContainer }

    /// Primary accent for download speeds & traffic across light and dark modes
    static var downloadColor: NSColor { currentPalette.downloadColor }

    /// Text color for a latency string: < 400ms green, < 800ms orange, ≥ 800ms red.
    /// Non-numeric (未测试 / — / 失败) → neutral.
    static func latencyTextColor(_ delay: String) -> NSColor {
        let cleaned = delay.replacingOccurrences(of: " ms", with: "").trimmingCharacters(in: .whitespaces)
        guard let ms = Int(cleaned) else { return onSurfaceVariant }
        if ms < 400 { return success }
        if ms < 800 { return warning }
        return error
    }
}

// MARK: - View Theme Refresh Helper

@MainActor
protocol MD3Themeable: AnyObject {
    func themeChanged()
}

extension NSView {
    func refreshSubviews() {
        self.needsDisplay = true
        if let themeable = self as? MD3Themeable {
            themeable.themeChanged()
        }
        for subview in subviews {
            subview.refreshSubviews()
        }
    }
}
