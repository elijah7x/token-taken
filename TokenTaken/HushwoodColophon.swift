import AppKit
import AppUpdateKit
import SwiftUI

// MARK: - Totem & Sidebar Brand Footer

/// Frameless monochrome totem that crossfades smoothly to its color variant on hover.
struct ColophonTotem: View {
    let monochromeAsset: String
    let colorAsset: String
    let size: CGFloat
    let isHovering: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        monochromeAsset: String,
        colorAsset: String,
        size: CGFloat,
        isHovering: Bool
    ) {
        self.monochromeAsset = monochromeAsset
        self.colorAsset = colorAsset
        self.size = size
        self.isHovering = isHovering
    }

    var body: some View {
        ZStack {
            Image(monochromeAsset)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .foregroundStyle(Palette.settingsPrimaryText.opacity(0.84))
                .opacity(isHovering ? 0 : 1)
            Image(colorAsset)
                .renderingMode(.original)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .opacity(isHovering ? 1 : 0)
        }
        .frame(width: size, height: size)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: isHovering)
        .accessibilityHidden(true)
    }
}

/// Standalone bottom-left Settings sidebar footer button detached from the tick-rail menu.
struct SettingsHushwoodFooterButton: View {
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var isHovering = false

    init(isSelected: Bool, action: @escaping () -> Void) {
        self.isSelected = isSelected
        self.action = action
    }

    private var hoverAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        let fillOpacity: Double = isSelected ? 0.10 : (isHovering ? 0.045 : 0)
        let foregroundOpacity: Double = isSelected ? 0.96 : (isHovering ? 0.88 : 0.56)

        Button(action: action) {
            HStack(spacing: 7) {
                Image("HushwoodBrandSeal")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 17, height: 17)
                Image("HushwoodWordmark")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(height: 12.5)
            }
            .foregroundStyle(Palette.settingsPrimaryText.opacity(foregroundOpacity))
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background {
                shape.fill(Palette.settingsOverlay(fillOpacity))
            }
            .overlay {
                if isSelected && colorSchemeContrast == .increased {
                    shape.strokeBorder(Palette.hairline, lineWidth: ThemeChrome.ruleWidth)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .animation(hoverAnimation, value: isHovering)
        .animation(hoverAnimation, value: isSelected)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
        .padding(.leading, 8)
        .accessibilityLabel(Text(verbatim: "hushwood"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Host-Agnostic Studio Page

/// Standalone, host-agnostic Hushwood studio page shared across all Hushwood apps.
struct HushwoodStudioPage: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isBrandHovering = false
    @State private var isContactPopoverPresented = false

    private static let websiteURL = URL(string: "https://hushwood.io/")!
    private static let emailAddress = "desk@hushwood.io"
    private static let mailtoURL = URL(string: "mailto:desk@hushwood.io")!

    fileprivate struct PeerTool: Identifiable {
        let id: String
        let name: String
        let detail: LocalizedStringKey
        let url: URL
        let monochromeAsset: String
        let colorAsset: String
    }

    private static let peerTools: [PeerTool] = [
        PeerTool(
            id: "tivano",
            name: "Tivano",
            detail: "Native macOS multi-agent workbench: let agents work, keep judgement yours",
            url: URL(string: "https://hushwood.io/tivano/")!,
            monochromeAsset: "FamilyTotemTivano",
            colorAsset: "FamilyTotemTivanoGlaze"
        ),
        PeerTool(
            id: "token-taken",
            name: "Token Taken",
            detail: "A styled token dashboard to see where it went, reflect, and share",
            url: URL(string: "https://hushwood.io/token-taken/")!,
            monochromeAsset: "FamilyTotemTokenTaken",
            colorAsset: "FamilyTotemTokenTakenGlaze"
        ),
        PeerTool(
            id: "turna",
            name: "Turna",
            detail: "Menu bar account switcher focused purely on core AI providers",
            url: URL(string: "https://hushwood.io/turna/")!,
            monochromeAsset: "FamilyTotemTurna",
            colorAsset: "FamilyTotemTurnaGlaze"
        ),
        PeerTool(
            id: "markode",
            name: "Markode",
            detail: "Stage edit ideas on the fly and pass them cleanly to any agent",
            url: URL(string: "https://hushwood.io/markode/")!,
            monochromeAsset: "FamilyTotemMarkode",
            colorAsset: "FamilyTotemMarkodeGlaze"
        ),
        PeerTool(
            id: "beread",
            name: "BeRead",
            detail: "Calm reader for the AI era, built to focus and revise with AI",
            url: URL(string: "https://hushwood.io/beread/")!,
            monochromeAsset: "FamilyTotemBeRead",
            colorAsset: "FamilyTotemBeReadGlaze"
        ),
        PeerTool(
            id: "haustyle",
            name: "Haustyle",
            detail: "Curate your taste as a lasting asset, and co-create with AI in it",
            url: URL(string: "https://hushwood.io/haustyle/")!,
            monochromeAsset: "FamilyTotemHaustyle",
            colorAsset: "FamilyTotemHaustyleGlaze"
        ),
        PeerTool(
            id: "jing",
            name: "Jing",
            detail: "An unhurried, zen-minded macOS cleaner and uninstaller",
            url: URL(string: "https://hushwood.io/jing/")!,
            monochromeAsset: "FamilyTotemJing",
            colorAsset: "FamilyTotemJingGlaze"
        ),
    ]

    init() {}

    private var hoverAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HushwoodForestBackdrop()
                .frame(maxWidth: .infinity)
                .frame(height: 104)
                .padding(.horizontal, -12)

            headerRow
                .padding(.top, -10)

            Text("An open-source studio crafting small, thoughtful tools to make everyday creation simpler and calmer.")
                .font(ThemeFont.make(15, weight: .regular))
                .foregroundStyle(Palette.settingsPrimaryText.opacity(0.78))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)

            Text("Open-source tools")
                .font(ThemeFont.make(12, weight: .medium))
                .foregroundStyle(Palette.settingsSecondaryText.opacity(0.72))
                .padding(.top, 28)
                .padding(.bottom, 8)
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 2) {
                ForEach(Self.peerTools) { tool in
                    HushwoodPeerToolRow(tool: tool) {
                        openURL(tool.url)
                    }
                }
            }
            .padding(.horizontal, -10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headerRow: some View {
        HStack(alignment: .center, spacing: 12) {
            Button {
                openURL(Self.websiteURL)
            } label: {
                HStack(spacing: 11) {
                    Image("HushwoodBrandSeal")
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                    Image("HushwoodWordmark")
                        .renderingMode(.template)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(height: 21)
                }
                .foregroundStyle(Palette.settingsPrimaryText.opacity(isBrandHovering ? 1 : 0.90))
                .contentShape(.rect)
                .animation(hoverAnimation, value: isBrandHovering)
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .onHover { hovering in
                guard isBrandHovering != hovering else { return }
                isBrandHovering = hovering
            }
            .help(Text(verbatim: "hushwood.io"))
            .accessibilityLabel(Text(verbatim: "hushwood"))

            Spacer(minLength: 12)

            HStack(spacing: 10) {
                ColophonSketchPillButton(
                    title: "Visit website",
                    iconAsset: "HushwoodCircleGo",
                    isActive: false,
                    sketchVariant: 0
                ) {
                    openURL(Self.websiteURL)
                }
                .help(Text(verbatim: "hushwood.io"))

                ColophonSketchPillButton(
                    title: "Contact",
                    iconAsset: "HushwoodCircleMail",
                    isActive: isContactPopoverPresented,
                    sketchVariant: 1
                ) {
                    isContactPopoverPresented.toggle()
                }
                .help(Text(verbatim: Self.emailAddress))
                .anchoredPopover(isPresented: $isContactPopoverPresented, arrowEdge: .bottom) {
                    HushwoodContactPopover(
                        emailAddress: Self.emailAddress,
                        mailtoURL: Self.mailtoURL,
                        onDismiss: { isContactPopoverPresented = false }
                    )
                }
            }
        }
    }
}

/// Transparent-ground studio action framed by a delicate hand-sketched graphite/ink loop
/// matching the pine horizon's brushwork (zero heavy solid pill blocks).
private struct ColophonSketchPillButton: View {
    let title: LocalizedStringKey
    let iconAsset: String
    let isActive: Bool
    let sketchVariant: Int
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    private var isHighlighted: Bool { isHovering || isActive }

    var body: some View {
        let shape = Capsule(style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .font(ThemeFont.make(13, weight: .medium))
                    .foregroundStyle(Palette.settingsPrimaryText.opacity(isHighlighted ? 0.96 : 0.82))
                    .lineLimit(1)
                Image(iconAsset)
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 14.5, height: 14.5)
                    .foregroundStyle(Palette.settingsPrimaryText.opacity(isHighlighted ? 0.78 : 0.46))
                    .accessibilityHidden(true)
            }
            .padding(.leading, 13)
            .padding(.trailing, 9)
            .frame(height: 29)
            .background {
                if isHighlighted {
                    shape.fill(Palette.settingsOverlay(0.042))
                }
            }
            .overlay {
                SketchPillOutline(variant: sketchVariant, isHighlighted: isHighlighted)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHighlighted)
        }
        .buttonStyle(.plain)
        .pointerStyle(.default)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
    }
}

/// Delicate double-pass hand-sketched ink loop with subtle organic wobble and tapered overlap,
/// evoking a fine pencil or fountain-pen flourish rather than a machined capsule border.
private struct SketchPillOutline: View {
    let variant: Int
    let isHighlighted: Bool

    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let isIncreased = colorSchemeContrast == .increased
        let primaryInk = Palette.settingsPrimaryText.opacity(
            isIncreased
                ? (isHighlighted ? 0.60 : 0.36)
                : (isHighlighted ? 0.44 : 0.23)
        )
        let secondaryInk = Palette.settingsPrimaryText.opacity(
            isIncreased
                ? (isHighlighted ? 0.28 : 0.15)
                : (isHighlighted ? 0.20 : 0.09)
        )

        Canvas { context, size in
            guard size.width > 12, size.height > 12 else { return }

            let primaryPath = sketchedLoop(
                in: CGRect(origin: .zero, size: size).insetBy(dx: 1.2, dy: 1.2),
                seed: variant == 0 ? 17 : 53,
                amplitude: 0.55,
                overshoot: 0.055
            )
            let echoPath = sketchedLoop(
                in: CGRect(origin: .zero, size: size).insetBy(dx: 1.9, dy: 1.7),
                seed: variant == 0 ? 89 : 131,
                amplitude: 0.75,
                overshoot: 0.025
            )

            context.stroke(
                primaryPath,
                with: .color(primaryInk),
                style: StrokeStyle(lineWidth: 0.9, lineCap: .round, lineJoin: .round)
            )
            context.stroke(
                echoPath,
                with: .color(secondaryInk),
                style: StrokeStyle(lineWidth: 0.55, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func sketchedLoop(
        in rect: CGRect,
        seed: Int,
        amplitude: CGFloat,
        overshoot: CGFloat
    ) -> Path {
        let r = min(rect.height * 0.5, rect.width * 0.5)
        let straight = max(0, rect.width - 2 * r)
        let arcLen = CGFloat.pi * r
        let perimeter = 2 * straight + 2 * arcLen
        guard perimeter > 1 else { return Path() }

        let steps = 56
        let total = 1.0 + overshoot
        let startOffset: CGFloat = variant == 0 ? 0.08 : 0.56
        let s = CGFloat(seed)

        func pointOnCapsule(u rawU: CGFloat) -> (CGPoint, CGPoint) {
            let u = rawU.truncatingRemainder(dividingBy: 1.0)
            var d = (u < 0 ? u + 1.0 : u) * perimeter
            let cxL = rect.minX + r
            let cxR = rect.maxX - r
            let cy = rect.midY

            if d <= straight {
                let x = cxL + d
                return (CGPoint(x: x, y: rect.minY), CGPoint(x: 0, y: -1))
            }
            d -= straight
            if d <= arcLen {
                let a = -CGFloat.pi * 0.5 + (d / arcLen) * CGFloat.pi
                return (CGPoint(x: cxR + cos(a) * r, y: cy + sin(a) * r), CGPoint(x: cos(a), y: sin(a)))
            }
            d -= arcLen
            if d <= straight {
                let x = cxR - d
                return (CGPoint(x: x, y: rect.maxY), CGPoint(x: 0, y: 1))
            }
            d -= straight
            let a = CGFloat.pi * 0.5 + (d / arcLen) * CGFloat.pi
            return (CGPoint(x: cxL + cos(a) * r, y: cy + sin(a) * r), CGPoint(x: cos(a), y: sin(a)))
        }

        var path = Path()
        for i in 0...steps {
            let frac = CGFloat(i) / CGFloat(steps)
            let u = startOffset + frac * total
            let (pt, normal) = pointOnCapsule(u: u)
            let w1 = sin(frac * 6.28318 * 2.0 + s * 0.7) * 0.55
            let w2 = cos(frac * 6.28318 * 5.0 + s * 1.3) * 0.28
            let endLift = frac > 0.88 ? (frac - 0.88) * 3.8 : 0
            let offset = (w1 + w2) * amplitude + endLift * (variant == 0 ? 0.55 : -0.55)
            let p = CGPoint(x: pt.x + normal.x * offset, y: pt.y + normal.y * offset)
            if i == 0 {
                path.move(to: p)
            } else {
                path.addLine(to: p)
            }
        }
        return path
    }
}

private struct HushwoodContactPopover: View {
    let emailAddress: String
    let mailtoURL: URL
    let onDismiss: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var didCopy = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Studio inbox")
                    .font(ThemeFont.make(12, weight: .regular))
                    .foregroundStyle(Palette.settingsSecondaryText)
                Text(verbatim: emailAddress)
                    .font(ThemeFont.make(14, weight: .medium, numeric: true))
                    .monospacedDigit()
                    .foregroundStyle(Palette.settingsPrimaryText)
                    .textSelection(.enabled)
            }

            HStack(spacing: 8) {
                ColophonPopoverPillButton(title: "Write email", isProminent: true) {
                    openURL(mailtoURL)
                    onDismiss()
                }

                ColophonPopoverPillButton(
                    title: didCopy ? "Copied" : "Copy address",
                    isProminent: false
                ) {
                    copyAddress()
                }
            }
        }
        .padding(14)
        .frame(minWidth: 248, alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
            didCopy = false
        }
    }

    private func copyAddress() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(emailAddress, forType: .string)
        didCopy = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            didCopy = false
            copyResetTask = nil
        }
    }
}

private struct ColophonPopoverPillButton: View {
    let title: LocalizedStringKey
    let isProminent: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var isHovering = false

    var body: some View {
        let shape = Capsule(style: .continuous)
        Button(action: action) {
            Text(title)
                .font(ThemeFont.make(13, weight: .medium))
                .foregroundStyle(isProminent ? Palette.onAccent : Palette.settingsPrimaryText)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background {
                    if isProminent {
                        shape.fill(Palette.roleAccent.opacity(isHovering ? 0.90 : 1))
                    } else {
                        shape.fill(Palette.settingsTileFill(highlighted: isHovering))
                    }
                }
                .overlay {
                    if !isProminent && (ThemeKind.current == .field || reduceTransparency || colorSchemeContrast == .increased) {
                        shape.strokeBorder(Palette.hairline, lineWidth: reduceTransparency ? 1 : ThemeChrome.ruleWidth)
                    }
                }
                .contentShape(shape)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
    }
}

private struct HushwoodPeerToolRow: View {
    let tool: HushwoodStudioPage.PeerTool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button(action: action) {
            HStack(alignment: .center, spacing: 10) {
                ColophonTotem(
                    monochromeAsset: tool.monochromeAsset,
                    colorAsset: tool.colorAsset,
                    size: 24,
                    isHovering: isHovering
                )

                Text(verbatim: tool.name)
                    .font(ThemeFont.make(13.5, weight: .medium))
                    .foregroundStyle(Palette.ink1)
                    .lineLimit(1)
                    .frame(width: 100, alignment: .leading)

                Text(tool.detail)
                    .font(ThemeFont.make(13, weight: .regular))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Image("HushwoodCircleGo")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 15, height: 15)
                    .foregroundStyle(Palette.settingsPrimaryText.opacity(isHovering ? 0.64 : 0.18))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 10)
            .frame(height: 38)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isHovering {
                    shape.fill(Palette.settingsOverlay(0.05))
                }
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
        .help(Text(verbatim: tool.url.absoluteString.replacingOccurrences(of: "https://", with: "")))
    }
}

// MARK: - Mist Disclosure Tray & Height Reveal

/// Divider-free, flat shadowless settings disclosure tray shared by About Colophon sections.
struct ColophonMistDisclosureTray<Content: View>: View {
    let title: String
    let summary: String
    let isExpanded: Bool
    let onToggle: () -> Void
    private let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var isHeaderHovering = false

    init(
        title: String,
        summary: String = "",
        isExpanded: Bool,
        onToggle: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.summary = summary
        self.isExpanded = isExpanded
        self.onToggle = onToggle
        self.content = content
    }

    private var showsBorder: Bool {
        ThemeKind.current == .field || reduceTransparency || colorSchemeContrast == .increased
    }

    private var hoverAnimation: Animation? {
        reduceMotion ? nil : .easeOut(duration: 0.12)
    }

    private var revealAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.2)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(alignment: .center, spacing: 12) {
                    Text(verbatim: title)
                        .font(ThemeFont.make(14, weight: .medium))
                        .foregroundStyle(Palette.settingsPrimaryText)
                        .lineLimit(1)

                    Spacer(minLength: 12)

                    if !summary.isEmpty {
                        Text(verbatim: summary)
                            .font(ThemeFont.make(13, weight: .regular, numeric: true))
                            .monospacedDigit()
                            .foregroundStyle(Palette.settingsSecondaryText.opacity(isHeaderHovering ? 0.94 : 0.80))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.settingsSecondaryText.opacity(isHeaderHovering ? 0.95 : 0.65))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(revealAnimation, value: isExpanded)
                        .frame(width: 14, height: 14)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .frame(minHeight: 48)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                guard isHeaderHovering != hovering else { return }
                withAnimation(hoverAnimation) {
                    isHeaderHovering = hovering
                }
            }
            .onKeyPress(.leftArrow) {
                guard isExpanded else { return .ignored }
                onToggle()
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !isExpanded else { return .ignored }
                onToggle()
                return .handled
            }
            .accessibilityElement(children: .combine)
            .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))

            ColophonHeightReveal(isExpanded: isExpanded, reduceMotion: reduceMotion) {
                content()
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            trayBackground(in: shape)
                .animation(hoverAnimation, value: isHeaderHovering)
        }
        .clipShape(shape)
        .overlay {
            if showsBorder {
                shape.strokeBorder(Palette.hairline, lineWidth: ThemeChrome.ruleWidth)
            }
        }
    }

    @ViewBuilder
    private func trayBackground(in shape: RoundedRectangle) -> some View {
        if ThemeKind.current == .field || reduceTransparency {
            shape
                .fill(Palette.settingsTrayFill)
                .overlay {
                    if isHeaderHovering {
                        shape.fill(Palette.settingsOverlay(0.024))
                    }
                }
        } else {
            shape.fill(
                isHeaderHovering
                    ? Palette.settingsOverlay(colorSchemeContrast == .increased ? 0.095 : 0.048)
                    : Palette.settingsTrayFill
            )
        }
    }
}

private struct ColophonRevealLayout: Layout {
    var fraction: CGFloat

    var animatableData: CGFloat {
        get { fraction }
        set { fraction = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let natural = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: natural.width, height: natural.height * min(max(fraction, 0), 1))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(
            at: bounds.origin,
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: nil)
        )
    }
}

private struct ColophonHeightReveal<Content: View>: View {
    let isExpanded: Bool
    let reduceMotion: Bool
    private let content: () -> Content

    @State private var keepMountedWhileCollapsing: Bool

    init(
        isExpanded: Bool,
        reduceMotion: Bool,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.isExpanded = isExpanded
        self.reduceMotion = reduceMotion
        self.content = content
        self._keepMountedWhileCollapsing = State(initialValue: isExpanded)
    }

    var body: some View {
        let shouldMount = isExpanded || (!reduceMotion && keepMountedWhileCollapsing)
        ColophonRevealLayout(fraction: isExpanded ? 1 : 0) {
            if shouldMount {
                content()
                    .allowsHitTesting(isExpanded)
                    .accessibilityHidden(!isExpanded)
                    .transition(.identity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isExpanded)
        .onChange(of: isExpanded) { _, expanded in
            if expanded {
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    keepMountedWhileCollapsing = true
                }
            } else if reduceMotion {
                keepMountedWhileCollapsing = false
            }
        }
        .task(id: isExpanded) {
            guard !isExpanded, keepMountedWhileCollapsing else { return }
            if !reduceMotion {
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled, !isExpanded else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                keepMountedWhileCollapsing = false
            }
        }
    }
}

// MARK: - Flat Circle-Go Link

/// External link button using the flat negative-space HushwoodCircleGo mark (no thin line arrows).
struct ColophonCircleGoLink: View {
    let title: LocalizedStringKey
    let destination: URL
    private let helpKey: LocalizedStringKey?

    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    init(
        _ title: LocalizedStringKey,
        destination: URL,
        help: LocalizedStringKey
    ) {
        self.title = title
        self.destination = destination
        self.helpKey = help
    }

    init(
        _ title: LocalizedStringKey,
        destination: URL
    ) {
        self.title = title
        self.destination = destination
        self.helpKey = nil
    }

    var body: some View {
        Button {
            openURL(destination)
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(ThemeFont.make(13, weight: .medium))
                    .foregroundStyle(Palette.settingsPrimaryText.opacity(isHovering ? 0.94 : 0.72))
                Image("HushwoodCircleGo")
                    .renderingMode(.template)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: 14, height: 14)
                    .foregroundStyle(Palette.settingsPrimaryText.opacity(isHovering ? 0.78 : 0.46))
                    .accessibilityHidden(true)
            }
            .contentShape(.rect)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovering)
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
        .modifier(ColophonOptionalHelpModifier(helpKey: helpKey))
    }
}

private struct ColophonOptionalHelpModifier: ViewModifier {
    let helpKey: LocalizedStringKey?

    func body(content: Content) -> some View {
        if let helpKey {
            content.help(Text(helpKey))
        } else {
            content
        }
    }
}

// MARK: - Unified Full-Width Release Notes Stream

/// Cardless full-width release notes reading stream with a minimalist text-only underline category
/// filter bar whenever two or more structured categories are present.
struct ColophonReleaseNotesStreamView: View {
    let digest: ReleaseNotesDigest
    let fallbackNotes: String?
    let locale: Locale

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedCategory: ReleaseNoteCategory?
    @Namespace private var filterUnderlineNamespace

    private static let refinementsTint = Color(
        light: "#6D52B8",
        dark: "#9D84E4",
        contrastLight: "#503693",
        contrastDark: "#BEB0F4",
        fieldLight: "#76649E",
        fieldDark: "#A99BD0",
        fieldContrastLight: "#55457A",
        fieldContrastDark: "#C7BCE4"
    )

    init(
        digest: ReleaseNotesDigest,
        fallbackNotes: String? = nil,
        locale: Locale = .autoupdatingCurrent
    ) {
        self.digest = digest
        self.fallbackNotes = fallbackNotes
        self.locale = locale
    }

    private var showsFilterBar: Bool {
        digest.isStructuredOnly && digest.sections.count >= 2
    }

    private var visibleSections: [ReleaseNotesDigest.Section] {
        guard let selectedCategory else { return digest.sections }
        return digest.sections.filter { $0.category == selectedCategory }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if digest.isStructuredOnly {
                if showsFilterBar {
                    filterBar
                }

                VStack(alignment: .leading, spacing: 16) {
                    ForEach(visibleSections) { section in
                        categoryBlock(section, showsHeading: selectedCategory == nil)
                    }
                }
                .textSelection(.enabled)
            } else if let fallbackNotes,
                      !fallbackNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                fallbackReleaseNotesView(fallbackNotes)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.locale, locale)
        .onChange(of: digest) { _, newDigest in
            if let selectedCategory,
               !newDigest.sections.contains(where: { $0.category == selectedCategory }) {
                self.selectedCategory = nil
            }
        }
    }

    private var filterBar: some View {
        HStack(spacing: 18) {
            ColophonReleaseNotesFilterTab(
                title: "All",
                count: nil,
                isSelected: selectedCategory == nil,
                underlineNamespace: filterUnderlineNamespace
            ) {
                selectCategory(nil)
            }

            ForEach(digest.sections) { section in
                ColophonReleaseNotesFilterTab(
                    title: categoryTitleKey(for: section.category),
                    count: section.bullets.count,
                    isSelected: selectedCategory == section.category,
                    underlineNamespace: filterUnderlineNamespace
                ) {
                    selectCategory(section.category)
                }
            }

            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Palette.settingsOverlay(0.065))
                .frame(height: 1)
        }
    }

    private func selectCategory(_ category: ReleaseNoteCategory?) {
        if reduceMotion {
            selectedCategory = category
        } else {
            withAnimation(.snappy(duration: 0.2)) {
                selectedCategory = category
            }
        }
    }

    private func categoryBlock(
        _ section: ReleaseNotesDigest.Section,
        showsHeading: Bool
    ) -> some View {
        let tint = categoryTint(for: section.category)
        return VStack(alignment: .leading, spacing: 8) {
            if showsHeading {
                HStack(spacing: 7) {
                    Circle()
                        .fill(tint.opacity(0.88))
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(categoryTitleKey(for: section.category))
                        .font(ThemeFont.make(13, weight: .semibold))
                        .foregroundStyle(Palette.settingsPrimaryText.opacity(0.92))
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(section.bullets.enumerated()), id: \.offset) { _, bullet in
                    HStack(alignment: .top, spacing: 9) {
                        Circle()
                            .fill(showsHeading ? Palette.settingsOverlay(0.28) : tint.opacity(0.80))
                            .frame(width: showsHeading ? 4 : 5.5, height: showsHeading ? 4 : 5.5)
                            .padding(.top, showsHeading ? 7 : 6.25)
                            .accessibilityHidden(true)

                        inlineMarkdownText(bullet)
                            .font(ThemeFont.make(13, weight: .regular))
                            .foregroundStyle(Palette.settingsSecondaryText)
                            .lineSpacing(3.5)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(.leading, showsHeading ? 12.5 : 0)
                }
            }
        }
    }

    private func categoryTint(for category: ReleaseNoteCategory) -> Color {
        switch category {
        case .newFeatures:
            Palette.roleAccent
        case .refinements:
            Self.refinementsTint
        case .bugFixes:
            Palette.healthOK
        }
    }

    private func categoryTitleKey(for category: ReleaseNoteCategory) -> LocalizedStringKey {
        switch category {
        case .newFeatures:
            "New features"
        case .refinements:
            "Refinements"
        case .bugFixes:
            "Bug fixes"
        }
    }

    private func fallbackReleaseNotesView(_ notes: String) -> some View {
        var lines = notes.split(separator: "\n", omittingEmptySubsequences: false)
        if let heading = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            let firstHeading = lines[heading].trimmingCharacters(in: .whitespaces)
            if firstHeading.hasPrefix("## Token Taken ") || firstHeading.hasPrefix("## [") {
                lines.remove(at: heading)
            }
        }
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }

        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                let text = line.trimmingCharacters(in: .whitespaces)
                if isMarkdownHorizontalRule(text) {
                    EmptyView()
                } else if text.hasPrefix("#### ") {
                    inlineMarkdownText(String(text.dropFirst(5)))
                        .font(ThemeFont.make(13, weight: .semibold))
                        .foregroundStyle(Palette.settingsPrimaryText)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if text.hasPrefix("### ") {
                    inlineMarkdownText(String(text.dropFirst(4)))
                        .font(ThemeFont.make(13, weight: .semibold))
                        .foregroundStyle(Palette.settingsPrimaryText)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if text.hasPrefix("## ") {
                    inlineMarkdownText(String(text.dropFirst(3)))
                        .font(ThemeFont.make(13, weight: .semibold))
                        .foregroundStyle(Palette.settingsPrimaryText)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if let bullet = fallbackBulletText(from: text) {
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(Palette.settingsTertiaryText)
                            .frame(width: 4, height: 4)
                            .padding(.top, 7)
                            .accessibilityHidden(true)
                        inlineMarkdownText(bullet)
                            .lineSpacing(3.5)
                    }
                } else if text.isEmpty {
                    Color.clear.frame(height: 4)
                } else {
                    inlineMarkdownText(text)
                        .lineSpacing(3.5)
                }
            }
        }
        .font(ThemeFont.make(13, weight: .regular))
        .foregroundStyle(Palette.settingsSecondaryText)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fallbackBulletText(from text: String) -> String? {
        for prefix in ["- ", "* ", "• ", "– ", "— "] {
            if text.hasPrefix(prefix) {
                return String(text.dropFirst(prefix.count))
            }
        }
        return nil
    }

    private func isMarkdownHorizontalRule(_ text: String) -> Bool {
        let compact = text.filter { $0 != " " && $0 != "\t" }
        guard compact.count >= 3, let first = compact.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return compact.allSatisfy { $0 == first }
    }

    private func inlineMarkdownText(_ source: String) -> Text {
        let attributed = (try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        )) ?? AttributedString(source)
        return Text(attributed)
    }
}

private struct ColophonReleaseNotesFilterTab: View {
    let title: LocalizedStringKey
    let count: Int?
    let isSelected: Bool
    let underlineNamespace: Namespace.ID
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(ThemeFont.make(13, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(
                        isSelected
                            ? Palette.settingsPrimaryText
                            : (isHovering ? Palette.settingsPrimaryText.opacity(0.84) : Palette.settingsSecondaryText)
                    )
                if let count {
                    Text(verbatim: "\(count)")
                        .font(ThemeFont.make(11.5, weight: .regular, numeric: true))
                        .monospacedDigit()
                        .foregroundStyle(Palette.settingsSecondaryText.opacity(isSelected ? 0.78 : 0.52))
                }
            }
            .padding(.bottom, 8)
            .overlay(alignment: .bottom) {
                if isSelected {
                    Capsule(style: .continuous)
                        .fill(Palette.settingsPrimaryText.opacity(0.86))
                        .frame(height: 1.5)
                        .matchedGeometryEffect(id: "releaseNotesFilterUnderline", in: underlineNamespace)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            if reduceMotion {
                isHovering = hovering
            } else {
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovering = hovering
                }
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
