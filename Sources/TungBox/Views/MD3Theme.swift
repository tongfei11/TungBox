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
            let baseBg = NSColor(hex: 0x111318).mixed(with: scheme.darkPrimary, ratio: 0.025)
            return MD3Palette(
                primary: scheme.darkPrimary,
                onPrimary: scheme.darkPrimary.mixed(with: srgbBlack, ratio: 0.78),
                primaryContainer: scheme.darkAccent,
                onPrimaryContainer: scheme.darkPrimary.mixed(with: srgbWhite, ratio: 0.65),
                secondaryContainer: scheme.darkAccent.mixed(with: baseBg, ratio: 0.30),
                onSecondaryContainer: scheme.darkPrimary.mixed(with: srgbWhite, ratio: 0.72),
                surface: NSColor(hex: 0x14161C).mixed(with: scheme.darkPrimary, ratio: 0.03),
                onSurface: NSColor(hex: 0xE3E3E6),
                surfaceContainer: NSColor(hex: 0x1E2128).mixed(with: scheme.darkPrimary, ratio: 0.055),
                surfaceContainerLow: NSColor(hex: 0x181B21).mixed(with: scheme.darkPrimary, ratio: 0.04),
                surfaceContainerHigh: NSColor(hex: 0x262A32).mixed(with: scheme.darkPrimary, ratio: 0.07),
                surfaceContainerHighest: NSColor(hex: 0x313640).mixed(with: scheme.darkPrimary, ratio: 0.085),
                onSurfaceVariant: NSColor(hex: 0xC4C7C5),
                outline: NSColor(hex: 0x8E918F),
                outlineVariant: NSColor(hex: 0x444746).mixed(with: scheme.darkPrimary, ratio: 0.08),
                background: baseBg,
                inverseSurface: NSColor(hex: 0xE3E3E6),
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
                secondaryContainer: scheme.lightAccent.mixed(with: scheme.lightPrimary, ratio: 0.16),
                onSecondaryContainer: scheme.lightPrimary.mixed(with: srgbBlack, ratio: 0.56),
                surface: srgbWhite,
                onSurface: NSColor(hex: 0x1F1F1F),
                surfaceContainer: srgbWhite.mixed(with: scheme.lightPrimary, ratio: 0.06),
                surfaceContainerLow: srgbWhite.mixed(with: scheme.lightPrimary, ratio: 0.035),
                surfaceContainerHigh: srgbWhite.mixed(with: scheme.lightPrimary, ratio: 0.095),
                surfaceContainerHighest: srgbWhite.mixed(with: scheme.lightPrimary, ratio: 0.145),
                onSurfaceVariant: NSColor(hex: 0x444746),
                outline: NSColor(hex: 0x747775).mixed(with: scheme.lightPrimary, ratio: 0.06),
                outlineVariant: NSColor(hex: 0xC4C7C5).mixed(with: scheme.lightPrimary, ratio: 0.10),
                background: srgbWhite.mixed(with: scheme.lightPrimary, ratio: 0.075),
                inverseSurface: NSColor(hex: 0x303030).mixed(with: scheme.lightPrimary, ratio: 0.04),
                inverseOnSurface: NSColor(hex: 0xF2F2F2),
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
            name: "经典蓝 (Classic Blue)",
            lightPrimary: NSColor(hex: 0x1A73E8),
            lightAccent: NSColor(hex: 0xE8F0FE),
            lightBackground: NSColor(hex: 0xFAFAFF),
            darkPrimary: NSColor(hex: 0x8AB4F8),
            darkAccent: NSColor(hex: 0x174EA6),
            darkBackground: NSColor(hex: 0x0E1015)
        ),
        MD3ColorScheme(
            name: "翡翠绿 (Emerald Green)",
            lightPrimary: NSColor(hex: 0x0F9D58),
            lightAccent: NSColor(hex: 0xE6F4EA),
            lightBackground: NSColor(hex: 0xFAFBFB),
            darkPrimary: NSColor(hex: 0x81C995),
            darkAccent: NSColor(hex: 0x0D522C),
            darkBackground: NSColor(hex: 0x0E1310)
        ),
        MD3ColorScheme(
            name: "夕阳橙 (Sunset Orange)",
            lightPrimary: NSColor(hex: 0xE65100),
            lightAccent: NSColor(hex: 0xFDF0E6),
            lightBackground: NSColor(hex: 0xFCFAF9),
            darkPrimary: NSColor(hex: 0xFFB74D),
            darkAccent: NSColor(hex: 0x8D3C00),
            darkBackground: NSColor(hex: 0x13110E)
        ),
        MD3ColorScheme(
            name: "樱花粉 (Sakura Pink)",
            lightPrimary: NSColor(hex: 0xD81B60),
            lightAccent: NSColor(hex: 0xFCE4EC),
            lightBackground: NSColor(hex: 0xFFF9FA),
            darkPrimary: NSColor(hex: 0xF48FB1),
            darkAccent: NSColor(hex: 0x880E4F),
            darkBackground: NSColor(hex: 0x140E10)
        ),
        MD3ColorScheme(
            name: "紫罗兰 (Purple Velvet)",
            lightPrimary: NSColor(hex: 0x7B1FA2),
            lightAccent: NSColor(hex: 0xF3E5F5),
            lightBackground: NSColor(hex: 0xFAF9FB),
            darkPrimary: NSColor(hex: 0xCE93D8),
            darkAccent: NSColor(hex: 0x4A148C),
            darkBackground: NSColor(hex: 0x110E14)
        ),
        MD3ColorScheme(
            name: "深海绿 (Teal Breeze)",
            lightPrimary: NSColor(hex: 0x00796B),
            lightAccent: NSColor(hex: 0xE0F2F1),
            lightBackground: NSColor(hex: 0xF9FBFB),
            darkPrimary: NSColor(hex: 0x80CBC4),
            darkAccent: NSColor(hex: 0x004D40),
            darkBackground: NSColor(hex: 0x0E1313)
        ),
        MD3ColorScheme(
            name: "琥珀金 (Sandy Gold)",
            lightPrimary: NSColor(hex: 0xE6A100),
            lightAccent: NSColor(hex: 0xFFFDE7),
            lightBackground: NSColor(hex: 0xFCFCFA),
            darkPrimary: NSColor(hex: 0xFFD54F),
            darkAccent: NSColor(hex: 0x5F4B00),
            darkBackground: NSColor(hex: 0x13120E)
        ),
        MD3ColorScheme(
            name: "绯红红 (Crimson Red)",
            lightPrimary: NSColor(hex: 0xC62828),
            lightAccent: NSColor(hex: 0xFFEBEE),
            lightBackground: NSColor(hex: 0xFFFDFD),
            darkPrimary: NSColor(hex: 0xEF9A9A),
            darkAccent: NSColor(hex: 0x7F0000),
            darkBackground: NSColor(hex: 0x140E0E)
        ),
        MD3ColorScheme(
            name: "极客灰 (Charcoal Gray)",
            lightPrimary: NSColor(hex: 0x37474F),
            lightAccent: NSColor(hex: 0xECEFF1),
            lightBackground: NSColor(hex: 0xF8F9FA),
            darkPrimary: NSColor(hex: 0x90A4AE),
            darkAccent: NSColor(hex: 0x263238),
            darkBackground: NSColor(hex: 0x101213)
        ),
        MD3ColorScheme(
            name: "靛蓝夜 (Indigo Night)",
            lightPrimary: NSColor(hex: 0x3F51B5),
            lightAccent: NSColor(hex: 0xE8EAF6),
            lightBackground: NSColor(hex: 0xFAF9FD),
            darkPrimary: NSColor(hex: 0x9FA8DA),
            darkAccent: NSColor(hex: 0x1A237E),
            darkBackground: NSColor(hex: 0x0E0F14)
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
