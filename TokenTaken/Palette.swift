import AppKit
import SwiftUI
import TokenTakenKit

// Presentation tokens for the Atmosphere direction.

enum Radius {
    /// Floating tray, inset 8pt from the window edge so its corners sit concentric with the window's.
    static let tray: CGFloat = 16
    static let card: CGFloat = 16
    static let inner: CGFloat = 10
    static let badge: CGFloat = 6
}

extension Color {
    /// `#RRGGBB` or `RRGGBB`; invalid input yields gray so a bad catalog entry stays visible.
    init(hex: String) {
        let digits = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard digits.count == 6, let value = UInt32(digits, radix: 16) else {
            self = .gray
            return
        }
        self.init(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// Appearance-aware color. With Increase Contrast the `contrast` variant wins in every theme.
    init(
        light: String,
        dark: String,
        contrastLight: String? = nil,
        contrastDark: String? = nil,
        fieldLight: String? = nil,
        fieldDark: String? = nil,
        fieldContrastLight: String? = nil,
        fieldContrastDark: String? = nil
    ) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            if ThemeRuntime.isField, let fieldLight, let fieldDark {
                let hex = switch (isDark, increased) {
                case (false, false): fieldLight
                case (true, false): fieldDark
                case (false, true): fieldContrastLight ?? fieldLight
                case (true, true): fieldContrastDark ?? fieldDark
                }
                return NSColor(Color(hex: hex))
            }
            let hex = switch (isDark, increased) {
            case (false, false): light
            case (true, false): dark
            case (false, true): contrastLight ?? light
            case (true, true): contrastDark ?? dark
            }
            return NSColor(Color(hex: hex))
        })
    }
}

enum Palette {
    // MARK: Ink hierarchy

    static let ink1 = Color(
        light: "#131A24",
        dark: "#EEF2F8",
        contrastLight: "#090E14",
        contrastDark: "#FFFFFF",
        fieldLight: "#2B2A24",
        fieldDark: "#ECE6D6",
        fieldContrastLight: "#161511",
        fieldContrastDark: "#FBF7EC"
    )
    static let ink2 = Color(
        light: "#465264",
        dark: "#A9B5C7",
        contrastLight: "#283241",
        contrastDark: "#D4DCE8",
        fieldLight: "#55524A",
        fieldDark: "#C4BDAB",
        fieldContrastLight: "#33312B",
        fieldContrastDark: "#E4DEC9"
    )
    static let ink3 = Color(
        light: "#5D6879",
        dark: "#7B889C",
        contrastLight: "#3B4657",
        contrastDark: "#B0BCCF",
        fieldLight: "#6B675B",
        fieldDark: "#A9A392",
        fieldContrastLight: "#454239",
        fieldContrastDark: "#CFC9B8"
    )

    // MARK: Settings neutral chrome

    static var settingsPrimaryText: Color {
        ThemeKind.current == .field ? ink1 : Color(nsColor: .labelColor)
    }

    static var settingsSecondaryText: Color {
        ThemeKind.current == .field ? ink2 : Color(nsColor: .labelColor).opacity(0.7)
    }

    static var settingsTertiaryText: Color {
        ThemeKind.current == .field ? ink3 : Color(nsColor: .labelColor).opacity(0.5)
    }

    static func settingsOverlay(_ opacity: Double) -> Color {
        settingsPrimaryText.opacity(opacity)
    }

    // MARK: Surfaces & borders

    static let cardSurface = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if ThemeRuntime.isField { return NSColor(Color(hex: isDark ? "#262A23" : "#FBF8F0")) }
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if reduceTransparency {
            return isDark
                ? NSColor(srgbRed: 24 / 255, green: 33 / 255, blue: 47 / 255, alpha: 1)
                : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        }
        return isDark
            ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.055)
            : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.82)
    })

    /// Flat pale-gray settings card wash (Tivano-inspired tray surface).
    static let settingsTrayFill = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if ThemeRuntime.isField {
            let hex = switch (isDark, increased) {
            case (false, false): "#EFEADE"
            case (true, false): "#272B24"
            case (false, true): "#EAE3D2"
            case (true, true): "#2D3229"
            }
            return NSColor(Color(hex: hex))
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            return NSColor(Color(hex: isDark ? "#161E2B" : "#EBEEF4"))
        }
        let alpha: CGFloat = increased ? (isDark ? 0.08 : 0.06) : 0.03
        var resolved: NSColor?
        appearance.performAsCurrentDrawingAppearance {
            if let srgb = NSColor.labelColor.usingColorSpace(.sRGB) {
                resolved = srgb.withAlphaComponent(srgb.alphaComponent * alpha)
            }
        }
        return resolved ?? NSColor.labelColor.withAlphaComponent(alpha)
    })

    private static let settingsTileFillRest = makeSettingsTileFill(highlighted: false)
    private static let settingsTileFillHighlighted = makeSettingsTileFill(highlighted: true)

    /// Flat tile stage fill for visual pickers inside settings cards.
    static func settingsTileFill(highlighted: Bool) -> Color {
        highlighted ? settingsTileFillHighlighted : settingsTileFillRest
    }

    private static func makeSettingsTileFill(highlighted: Bool) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            if ThemeRuntime.isField {
                let hex = switch (isDark, highlighted) {
                case (false, true): "#E5DFCE"
                case (false, false): "#ECE6D6"
                case (true, true): "#33382E"
                case (true, false): "#2C3128"
                }
                return NSColor(Color(hex: hex))
            }
            if isDark {
                let alpha: CGFloat = switch (increased, highlighted) {
                case (false, true): 0.12
                case (false, false): 0.07
                case (true, true): 0.18
                case (true, false): 0.11
                }
                return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: alpha)
            }
            let alpha: CGFloat = switch (increased, highlighted) {
            case (false, true): 0.10
            case (false, false): 0.06
            case (true, true): 0.16
            case (true, false): 0.10
            }
            return NSColor(srgbRed: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: alpha)
        })
    }

    /// Clean text-field background inside flat pale-gray settings cards.
    static let settingsInputFill = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if ThemeRuntime.isField {
            return NSColor(Color(hex: isDark ? "#1E211C" : "#FBF8F0"))
        }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            return NSColor(Color(hex: isDark ? "#1D2635" : "#FFFFFF"))
        }
        return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: isDark ? 0.06 : 0.72)
    })

    static let sidebarSurface = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if ThemeRuntime.isField { return NSColor(Color(hex: isDark ? "#22261F" : "#EFE9DA")) }
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if reduceTransparency {
            return isDark
                ? NSColor(srgbRed: 20 / 255, green: 27 / 255, blue: 38 / 255, alpha: 1)
                : NSColor(srgbRed: 241 / 255, green: 244 / 255, blue: 248 / 255, alpha: 1)
        }
        return isDark
            ? NSColor(srgbRed: 18 / 255, green: 25 / 255, blue: 36 / 255, alpha: 0.72)
            : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.60)
    })

    /// The floating tray: a lighter, nearly opaque pane lifted off the frosted base.
    static let traySurface = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if ThemeRuntime.isField { return NSColor(Color(hex: isDark ? "#262A23" : "#FBF8F0")) }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            return isDark
                ? NSColor(srgbRed: 34 / 255, green: 42 / 255, blue: 55 / 255, alpha: 1)
                : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        }
        return isDark
            ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.075)
            : NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.78)
    })

    static let trayRim = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if ThemeRuntime.isField {
            let hex = switch (isDark, increased) {
            case (false, false): "#D9D2C0"
            case (true, false): "#3E4337"
            case (false, true): "#9F9680"
            case (true, true): "#6A725E"
            }
            return NSColor(Color(hex: hex))
        }
        return isDark
            ? NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10)
            : NSColor(srgbRed: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: 0.08)
    })

    static let barTrack = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if ThemeRuntime.isField {
            let hex = switch (isDark, increased) {
            case (false, false): "#E6DFCD"
            case (true, false): "#353A30"
            case (false, true): "#CFC6AE"
            case (true, true): "#4C5345"
            }
            return NSColor(Color(hex: hex))
        }
        if isDark {
            return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: increased ? 0.16 : 0.08)
        }
        return NSColor(srgbRed: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: increased ? 0.14 : 0.065)
    })

    static let hairline = Color(nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let increased = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        if ThemeRuntime.isField {
            let hex = switch (isDark, increased) {
            case (false, false): "#D9D2C0"
            case (true, false): "#3E4337"
            case (false, true): "#9F9680"
            case (true, true): "#6A725E"
            }
            return NSColor(Color(hex: hex))
        }
        if isDark {
            return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: increased ? 0.30 : 0.095)
        }
        return NSColor(srgbRed: 15 / 255, green: 23 / 255, blue: 42 / 255, alpha: increased ? 0.28 : 0.085)
    })

    /// Opaque base window surface (`--win-bg`), also used under Reduce Transparency.
    static let solid = Color(light: "#F4F6FA", dark: "#0D121A", fieldLight: "#F5F1E6", fieldDark: "#1E211C")

    // MARK: Semantic roles & health

    static let roleAccent = Color(
        light: "#0068D6",
        dark: "#56A8FF",
        contrastLight: "#004FA3",
        contrastDark: "#82BEFF",
        fieldLight: "#A94E2A",
        fieldDark: "#E28A62",
        fieldContrastLight: "#873818",
        fieldContrastDark: "#F0A27D"
    )
    /// Ink color on `roleAccent` fills, meeting WCAG AA across every theme and appearance.
    static let onAccent = Color(
        light: "#FFFFFF",
        dark: "#090E14",
        contrastLight: "#FFFFFF",
        contrastDark: "#030507",
        fieldLight: "#FFFFFF",
        fieldDark: "#161813",
        fieldContrastLight: "#FFFFFF",
        fieldContrastDark: "#0E100C"
    )
    static let healthOK = Color(
        light: "#178750",
        dark: "#3BD184",
        contrastLight: "#0E6339",
        contrastDark: "#6BE0A3",
        fieldLight: "#3F6B36",
        fieldDark: "#8FBE79",
        fieldContrastLight: "#2D5126",
        fieldContrastDark: "#AED49B"
    )
    static let healthWarn = Color(
        light: "#B56100",
        dark: "#FFB340",
        contrastLight: "#8A4800",
        contrastDark: "#FFC978",
        fieldLight: "#8F5A12",
        fieldDark: "#DFB35C",
        fieldContrastLight: "#6E4309",
        fieldContrastDark: "#EECA80"
    )
    static let healthFailed = Color(
        light: "#C43E3E",
        dark: "#EF6B6B",
        contrastLight: "#962424",
        contrastDark: "#FF9494",
        fieldLight: "#A4382B",
        fieldDark: "#E5806E",
        fieldContrastLight: "#7E251B",
        fieldContrastDark: "#F2A091"
    )
    static let healthScan = Color(
        light: "#0D7490",
        dark: "#4FB0CD",
        contrastLight: "#08566B",
        contrastDark: "#7AD0E6",
        fieldLight: "#3F6D6E",
        fieldDark: "#7EB2B2",
        fieldContrastLight: "#2A5051",
        fieldContrastDark: "#A2CECE"
    )

    static let muted = ink2
    static let accent = roleAccent
    static let liveDot = healthOK

    // MARK: Data colors

    /// Resolved once. `Color(light:dark:)` installs a dynamic provider that re-reads appearance,
    /// contrast and theme on every resolution, and building one per call was the cost.
    private static let categoryColors: [TokenCategory: Color] = [
        .input: Color(light: "#CF6B85", dark: "#E2829B"),
        .cacheRead: Color(light: "#6B84D1", dark: "#859DF0"),
        .cacheWrite: Color(light: "#CC8B4B", dark: "#E0A160"),
        .output: Color(light: "#4A9D7C", dark: "#62BA96"),
        .reasoning: Color(light: "#8772C5", dark: "#A18CE0"),
    ]

    /// Category order matches `TokenCategory.allCases`: input, cacheRead, cacheWrite, output, reasoning.
    static func color(for category: TokenCategory) -> Color {
        if ThemeRuntime.isField { return FieldCrop.color(for: category) }
        return categoryColors[category] ?? .gray
    }

    private static let sourceFallbackColors: [Color] = [
        Color(light: "#D47353", dark: "#E4896A"),
        Color(light: "#C8963E", dark: "#DFB059"),
        Color(light: "#517ED1", dark: "#6D98E8"),
        Color(light: "#C26F96", dark: "#D987AD"),
        Color(light: "#4C9E79", dark: "#68BA93"),
        Color(light: "#7D6EC4", dark: "#9788DE"),
        Color(light: "#5C6C8A", dark: "#7D8EAD"),
        Color(light: "#6B9969", dark: "#86B584"),
        Color(light: "#3A93AE", dark: "#4FB0CD"),
        Color(light: "#A87B5A", dark: "#C79875"),
    ]

    /// Twelve well-separated hues ordered so `+1` collision steps jump across the color wheel.
    private static let modelPalette: [Color] = [
        Color(light: "#4677CE", dark: "#6695EA"), // cobalt blue
        Color(light: "#D27147", dark: "#E68A62"), // terracotta
        Color(light: "#389A72", dark: "#56B990"), // sea jade
        Color(light: "#8662C7", dark: "#A380E2"), // amethyst
        Color(light: "#C2912E", dark: "#DCB04C"), // goldenrod amber
        Color(light: "#2B8EA8", dark: "#49AFC9"), // cerulean teal
        Color(light: "#C85B86", dark: "#E179A2"), // berry rose
        Color(light: "#789836", dark: "#95B652"), // olive
        Color(light: "#5B63BD", dark: "#7B83DC"), // indigo
        Color(light: "#C9545C", dark: "#E3727A"), // carmine
        Color(light: "#526E8C", dark: "#7390B0"), // petrol slate
        Color(light: "#AD5CA8", dark: "#C97AC4"), // orchid
    ]

    static func color(forSource id: String) -> Color {
        if ThemeRuntime.isField { return FieldCrop.color(forSource: id) }
        let key = id.lowercased()
        if let known = liquidSourceColors[key] { return known }
        let hash = fnv1a64(key)
        return sourceFallbackColors[Int(hash % UInt64(sourceFallbackColors.count))]
    }

    /// Same hues as the former per-call switch, built once because this runs per row per render.
    private static let liquidSourceColors: [String: Color] = {
        let hues: [(ids: [String], light: String, dark: String)] = [
            (["claude", "claude-code"], "#D47353", "#E4896A"),
            (["pi"], "#C8963E", "#DFB059"),
            (["codex"], "#517ED1", "#6D98E8"),
            (["kimi", "kimi-code"], "#C26F96", "#D987AD"),
            (["zcode"], "#4C9E79", "#68BA93"),
            (["omp", "oh-my-pi"], "#7D6EC4", "#9788DE"),
            (["grok"], "#5C6C8A", "#7D8EAD"),
            (["opencode"], "#6B9969", "#86B584"),
            (["gemini", "gemini-cli"], "#3A93AE", "#4FB0CD"),
            (["factory", "droid"], "#A87B5A", "#C79875"),
            (["devin", "devin-cli", "devin-desktop"], "#2F8F8A", "#4AABA6"),
            (["antigravity", "antigravity-cli", "antigravity-extension"], "#A35CC0", "#BD78D9"),
            (["dsh"], "#8F9A3A", "#ABB656"),
            (["fx"], "#C0505A", "#DB6C75"),
            (["mcode", "minimax-code"], "#B86B94", "#D586B0"),
            (["deepseek-cli", "deepseek"], "#4B7CA3", "#6A9BC2"),
            (["cursor"], "#5E6B7B", "#8594A6"),
            (["commandcode"], "#6E74B8", "#8B91D4"),
            (["copilot"], "#5D91A8", "#7BAEBF"),
            (["tivano-code"], "#B8844A", "#D4A066"),
        ]
        var out: [String: Color] = [:]
        for hue in hues {
            let color = Color(light: hue.light, dark: hue.dark)
            for id in hue.ids { out[id] = color }
        }
        return out
    }()

    /// Field and Liquid Glass assign distinct stable hues.
    static func modelColors(for ids: [String]) -> [String: Color] {
        if ThemeRuntime.isField { return FieldCrop.colors(forModels: ids) }
        let count = modelPalette.count
        guard count > 0, !ids.isEmpty else { return [:] }

        let uniqueSorted = Array(Set(ids)).sorted { lhs, rhs in
            let left = lhs.lowercased()
            let right = rhs.lowercased()
            return left == right ? lhs < rhs : left < right
        }

        var used = Set<Int>()
        var assigned: [String: Color] = [:]
        assigned.reserveCapacity(uniqueSorted.count)

        for id in uniqueSorted {
            if used.count == count {
                used.removeAll(keepingCapacity: true)
            }
            let start = Int(fnv1a64(id.lowercased()) % UInt64(count))
            var chosen = start
            for offset in 0..<count {
                let candidate = (start + offset) % count
                if !used.contains(candidate) {
                    chosen = candidate
                    break
                }
            }
            used.insert(chosen)
            assigned[id] = modelPalette[chosen]
        }
        return assigned
    }

    private static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return hash
    }
}

/// Compact two-letter source monogram badge matching the Confluence chart (`22pt`, `Radius.badge`, `0.14` tint).
struct SourceMonogramBadge: View {
    let sourceID: String
    let name: String
    var size: CGFloat = 22

    @Environment(\.colorScheme) private var scheme

    private var color: Color { Palette.color(forSource: sourceID) }

    var body: some View {
        Text(verbatim: Self.monogram(for: sourceID, name: name))
            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
            .minimumScaleFactor(0.75)
            .foregroundStyle(
                scheme == .dark ? color.mix(with: .white, by: 0.20) : color.mix(with: .black, by: 0.28)
            )
            .frame(width: size, height: size)
            .background {
                RadiusRole.badge.shape
                    .fill(color.opacity(0.14))
            }
            .accessibilityHidden(true)
    }

    static func monogram(for id: String, name: String) -> String {
        switch id.lowercased() {
        case "claude", "claude-code": return "CC"
        case "codex": return "CX"
        case "zcode": return "ZC"
        case "omp", "oh-my-pi": return "OM"
        case "pi": return "PI"
        case "kimi", "kimi-code": return "KM"
        case "grok": return "GB"
        case "opencode": return "OC"
        case "gemini", "gemini-cli": return "GM"
        case "factory", "droid": return "FD"
        case "devin", "devin-cli", "devin-desktop": return "DV"
        case "antigravity", "antigravity-cli", "antigravity-extension": return "AG"
        case "dsh": return "DS"
        case "fx": return "FX"
        case "mcode", "minimax-code": return "MC"
        case "deepseek-cli", "deepseek": return "CW"
        case "cursor": return "CR"
        case "commandcode": return "CC"
        case "copilot": return "CP"
        case "tivano-code": return "TC"
        default:
            let words = name
                .split { !$0.isLetter && !$0.isNumber }
                .filter { !$0.isEmpty }
            if words.count >= 2, let first = words[0].first, let second = words[1].first {
                return "\(first)\(second)".uppercased()
            }
            let chars = name.filter { $0.isLetter || $0.isNumber }
            let prefix = String(chars.prefix(2)).uppercased()
            return prefix.isEmpty ? "••" : prefix
        }
    }
}

struct WindowBackdrop: View {
    let theme: AppTheme
    let transparency: Double

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var opacity: Double {
        theme == .liquidGlass ? 1 - min(max(transparency, 0), 1) : 1
    }

    private var isTransparent: Bool {
        theme == .liquidGlass && !reduceTransparency
    }

    /// The scrim over Liquid Glass for a backdrop opacity: stock scrim at midpoint,
    /// none at 0, solid base at 1, linear either side (matching Tivano's WindowBackdrop).
    static func scrim(for opacity: Double, isDark: Bool) -> Double {
        let t = min(max(opacity, 0), 1)
        let stock: Double = isDark ? 0.26 : 0.18
        return t <= 0.5 ? stock * (t / 0.5) : stock + (1 - stock) * ((t - 0.5) / 0.5)
    }

    /// Subtle tint washed over Liquid Glass surfaces (matching Tivano's `Chrome.glassTint`).
    static func glassTint(isDark: Bool) -> Color {
        isDark ? Color(hex: "#1E1E20") : Color.white
    }

    var body: some View {
        let shape = ContainerRelativeShape()
        let isDark = scheme == .dark
        Group {
            if theme == .field {
                FieldPalette.paper
            } else if reduceTransparency || opacity >= 0.98 {
                shape
                    .fill(isDark ? Color.black : Color.white)
                    .overlay {
                        shape.fill(Self.glassTint(isDark: isDark).opacity(0.12))
                    }
            } else {
                shape
                    .fill(.clear)
                    .glassEffect(.regular, in: shape)
                    .overlay {
                        shape
                            .fill(isDark ? Color.black : Color.white)
                            .opacity(Self.scrim(for: opacity, isDark: isDark))
                    }
                    .overlay {
                        shape.fill(Self.glassTint(isDark: isDark).opacity(0.12))
                    }
            }
        }
        .ignoresSafeArea()
        .background { BackdropWindowConfigurator(isTransparent: isTransparent && opacity < 0.98) }
    }
}

extension View {
    /// Native glass, or an opaque panel with a ruled edge under Field.
    @ViewBuilder
    func themedGlass<S: Shape>(_ glass: Glass = .regular, in shape: S) -> some View {
        switch ThemeKind.current {
        case .field:
            background { shape.fill(FieldPalette.panel) }
                .overlay { shape.stroke(FieldPalette.rule, lineWidth: ThemeChrome.ruleWidth) }
        case .liquidGlass:
            glassEffect(glass, in: shape)
        }
    }

    @ViewBuilder
    func themedGlassButton() -> some View {
        switch ThemeKind.current {
        case .field:
            buttonStyle(FieldButtonStyle())
        case .liquidGlass:
            buttonStyle(.glass)
        }
    }

    /// Floating tooltip: Liquid Glass normally, an opaque surface under Field or Reduce Transparency.
    @ViewBuilder
    func tooltipSurface(reduceTransparency: Bool, cornerRadius: CGFloat = Radius.inner) -> some View {
        let shape = cornerRadius == Radius.inner
            ? RadiusRole.inner.shape
            : RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            background {
                shape
                    .fill(Palette.cardSurface)
                    .overlay {
                        shape.strokeBorder(Palette.hairline, lineWidth: ThemeChrome.ruleWidth)
                    }
            }
        } else {
            themedGlass(.regular, in: shape)
        }
    }

    /// Rounded Atmosphere card.
    func atmosphereCard(reduceTransparency: Bool, isDark: Bool) -> some View {
        let shape = RadiusRole.card.shape
        let shadowOpacity: Double = reduceTransparency ? 0 : (isDark ? 0.22 : 0.04)
        return self
            .background { shape.fill(Palette.cardSurface) }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Palette.hairline, lineWidth: ThemeChrome.ruleWidth) }
            .shadow(color: .black.opacity(shadowOpacity), radius: 10, x: 0, y: 3)
    }

    /// Flat pale-gray Settings card: borderless and shadowless in standard Liquid Glass.
    func settingsCard(reduceTransparency: Bool, isDark: Bool) -> some View {
        modifier(SettingsCardModifier(reduceTransparency: reduceTransparency))
    }
}

private struct SettingsCardModifier: ViewModifier {
    let reduceTransparency: Bool

    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RadiusRole.card.shape
        let showsBorder = ThemeKind.current == .field || reduceTransparency || contrast == .increased
        content
            .background { shape.fill(Palette.settingsTrayFill) }
            .clipShape(shape)
            .overlay {
                if showsBorder {
                    shape.strokeBorder(Palette.hairline, lineWidth: ThemeChrome.ruleWidth)
                }
            }
    }
}

private struct BackdropWindowConfigurator: NSViewRepresentable {
    let isTransparent: Bool

    func makeNSView(context: Context) -> BackdropWindowView {
        let view = BackdropWindowView()
        view.isTransparent = isTransparent
        return view
    }

    func updateNSView(_ view: BackdropWindowView, context: Context) {
        view.isTransparent = isTransparent
        view.repositionWindowControls()
    }
}

private final class BackdropWindowView: NSView {
    /// Match Tivano's floating-tray traffic-light placement (`8pt` tray inset + `18pt` leading / `16pt` top)
    /// so the buttons stay pinned at exact window coordinates regardless of macOS unified toolbar height.
    private static let trafficLightLeading: CGFloat = ThemeChrome.trayInset + 18
    private static let trafficLightTop: CGFloat = ThemeChrome.trayInset + 16
    private static let trafficLightTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]

    var isTransparent = false {
        didSet {
            if isTransparent != oldValue {
                applyWindowAppearance()
            }
        }
    }

    private var defaultButtonX: [NSWindow.ButtonType: CGFloat] = [:]
    private weak var observedWindow: NSWindow?
    private weak var observedButtonSuperview: NSView?
    private var isAdjustingButtons = false

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureWindowObservers()
        applyWindowAppearance()
        Task { @MainActor [weak self] in
            self?.repositionWindowControls()
        }
    }

    override func layout() {
        super.layout()
        repositionWindowControls()
    }

    private func configureWindowObservers() {
        guard observedWindow !== window else { return }
        if let oldWindow = observedWindow {
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.didResizeNotification, object: oldWindow)
            center.removeObserver(self, name: NSWindow.didEndLiveResizeNotification, object: oldWindow)
            center.removeObserver(self, name: NSWindow.didExitFullScreenNotification, object: oldWindow)
        }
        if let oldSuperview = observedButtonSuperview {
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.frameDidChangeNotification,
                object: oldSuperview
            )
        }
        observedWindow = window
        observedButtonSuperview = nil
        defaultButtonX.removeAll()

        guard let window else { return }
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(windowLayoutDidChange(_:)),
            name: NSWindow.didResizeNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowLayoutDidChange(_:)),
            name: NSWindow.didEndLiveResizeNotification,
            object: window
        )
        center.addObserver(
            self,
            selector: #selector(windowLayoutDidChange(_:)),
            name: NSWindow.didExitFullScreenNotification,
            object: window
        )
    }

    private func observeButtonSuperviewIfNeeded(_ superview: NSView) {
        guard observedButtonSuperview !== superview else { return }
        if let oldSuperview = observedButtonSuperview {
            NotificationCenter.default.removeObserver(
                self,
                name: NSView.frameDidChangeNotification,
                object: oldSuperview
            )
        }
        observedButtonSuperview = superview
        superview.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowLayoutDidChange(_:)),
            name: NSView.frameDidChangeNotification,
            object: superview
        )
    }

    @objc private func windowLayoutDidChange(_ notification: Notification) {
        repositionWindowControls()
        if notification.name == NSWindow.didExitFullScreenNotification {
            Task { @MainActor [weak self] in
                self?.repositionWindowControls()
            }
        }
    }

    private func applyWindowAppearance() {
        guard let window else { return }
        insetWindowControls(in: window)
        window.isOpaque = !isTransparent
        window.backgroundColor = isTransparent
            ? NSColor.white.withAlphaComponent(0.000001)
            : NSColor(Palette.solid)
    }

    /// An empty unified toolbar provides a tall transparent titlebar band;
    /// `repositionWindowControls` pins the traffic lights at Tivano's exact coordinates inside the 8pt-inset floating tray.
    private func insetWindowControls(in window: NSWindow) {
        if window.toolbar == nil {
            window.toolbar = NSToolbar(identifier: "TokenTakenMainWindow")
            window.toolbarStyle = .unified
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.layoutIfNeeded()
        }
        repositionWindowControls()
    }

    func repositionWindowControls() {
        guard !isAdjustingButtons,
              let window,
              !window.styleMask.contains(.fullScreen),
              let closeButton = window.standardWindowButton(.closeButton),
              let superview = closeButton.superview,
              superview.bounds.height >= 36
        else { return }

        observeButtonSuperviewIfNeeded(superview)

        if defaultButtonX.count < Self.trafficLightTypes.count {
            for type in Self.trafficLightTypes where defaultButtonX[type] == nil {
                guard let button = window.standardWindowButton(type),
                      let buttonSuperview = button.superview,
                      buttonSuperview.bounds.height >= 36
                else { continue }
                defaultButtonX[type] = button.frame.minX
            }
        }

        let closeBaseX = defaultButtonX[.closeButton] ?? closeButton.frame.minX

        isAdjustingButtons = true
        defer { isAdjustingButtons = false }

        for type in Self.trafficLightTypes {
            guard let button = window.standardWindowButton(type),
                  let buttonSuperview = button.superview,
                  let baseX = defaultButtonX[type]
            else { continue }
            let superviewRectInWindow = buttonSuperview.convert(buttonSuperview.bounds, to: nil)
            let superviewLeftInWindow = superviewRectInWindow.minX
            let superviewTopFromWindowTop = window.frame.height - superviewRectInWindow.maxY
            let targetX = (Self.trafficLightLeading - superviewLeftInWindow) + (baseX - closeBaseX)
            let targetTop = max(0, Self.trafficLightTop - superviewTopFromWindowTop)
            let targetY = buttonSuperview.isFlipped
                ? targetTop
                : (buttonSuperview.bounds.height - targetTop - button.frame.height)
            if abs(button.frame.origin.x - targetX) > 0.5 || abs(button.frame.origin.y - targetY) > 0.5 {
                button.setFrameOrigin(NSPoint(x: targetX, y: targetY))
            }
        }
    }
}

// MARK: - Window visibility

/// Reports whether the hosting window is actually on screen, so idle animation can stop when the
/// window is minimised, hidden or fully covered. Same check the Confluence particles pause on.
struct WindowVisibilityProbe: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> WindowVisibilityProbeView {
        let view = WindowVisibilityProbeView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: WindowVisibilityProbeView, context: Context) {
        view.onChange = onChange
    }
}

final class WindowVisibilityProbeView: NSView {
    var onChange: (@MainActor (Bool) -> Void)?
    private var reported = true

    /// Sits behind its host's content; it must never take a click meant for the drawing on top of it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(
                self,
                selector: #selector(report),
                name: NSWindow.didChangeOcclusionStateNotification,
                object: window
            )
        }
        report()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func report() {
        let visible = window?.occlusionState.contains(.visible) ?? true
        guard visible != reported else { return }
        reported = visible
        // Hop out of window notifications and layout passes before writing hosting state.
        let onChange = onChange
        Task { @MainActor in onChange?(visible) }
    }
}

// MARK: - Labels and formatting

extension TokenCategory {
    var title: LocalizedStringKey {
        switch self {
        case .input: "New input"
        case .cacheRead: "Cache read"
        case .cacheWrite: "Cache write"
        case .output: "Output"
        case .reasoning: "Reasoning"
        }
    }
}

extension Period {
    var title: LocalizedStringKey {
        switch self {
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        case .all: "All"
        }
    }
}

enum Share {
    /// One decimal, as in the reference (`12.3%`). Zero total renders `0.0%`;
    /// a non-zero part that would round to `0.0%` renders `<0.1%`.
    static func percent(_ part: Int64, of total: Int64, locale: Locale = .current) -> String {
        let ratio = total > 0 ? Double(part) / Double(total) : 0
        let format = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(1)).locale(locale)
        let text = ratio.formatted(format)
        // Compare against the formatted zero so ties that round down (e.g. exactly 0.05%) are caught too.
        if part > 0, text == 0.0.formatted(format) {
            return "<" + 0.001.formatted(format)
        }
        return text
    }

    static func ratio(_ part: Int64, of total: Int64) -> Double {
        total > 0 ? Double(part) / Double(total) : 0
    }
}
