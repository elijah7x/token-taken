import AppKit
import AppUpdateKit
import CoreImage
import CoreImage.CIFilterBuiltins
import ServiceManagement
import SwiftUI
import TokenTakenKit

/// Shared typography scale for Settings, built on `ThemeFont.make` so Field stays serif and Liquid Glass stays sans.
private enum SettingsType {
    static var navRegular: Font { ThemeFont.make(14, weight: .regular) }
    static var navStrong: Font { ThemeFont.make(14, weight: .medium) }
    static var sectionHeader: Font { ThemeFont.make(14, weight: .semibold) }
    static var rowTitle: Font { ThemeFont.make(14, weight: .regular) }
    static var rowValue: Font { ThemeFont.make(13, weight: .regular, numeric: true) }
    static var rowDetail: Font { ThemeFont.make(12, weight: .regular) }
    static var control: Font { ThemeFont.make(13.5, weight: .medium) }
    static var caption: Font { ThemeFont.make(11, weight: .regular) }
    static var releaseHeading: Font { ThemeFont.make(13, weight: .semibold) }
    static var releaseBody: Font { ThemeFont.make(13, weight: .regular) }
}

private enum SettingsMetrics {
    static let sectionSpacing: CGFloat = 36
    static let sectionHeaderSpacing: CGFloat = 12
    static let rowVerticalPadding: CGFloat = 11
    static let rowMinHeight: CGFloat = 48
    static let cardLeading: CGFloat = 16
    static let cardTrailing: CGFloat = 12
}

/// The selected settings section on the themed window base; the tray carries the section list.
struct SettingsView: View {
    @Environment(MainWindowRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            sectionContent
                .frame(maxWidth: 680, alignment: .topLeading)
                .padding(.top, ThemeChrome.trayInset + 62)
                .padding(.leading, 32)
                .padding(.trailing, 32)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .id(router.settingsSection)
                .transition(.opacity)
        }
        .scrollIndicators(.automatic)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: router.settingsSection)
    }

    @ViewBuilder
    private var sectionContent: some View {
        switch router.settingsSection {
        case .general:
            GeneralSettingsTab()
        case .sources:
            SourcesSettingsTab()
        case .sync:
            SyncSettingsTab()
        case .about:
            AboutSettingsTab()
        }
    }
}

/// Settings section list shown in the tray, with a way back to the dashboard.
struct SettingsSidebar: View {
    @Environment(MainWindowRouter.self) private var router
    @FocusState private var focusedSection: SettingsSection?
    @State private var hoveredIndex: Int?

    var body: some View {
        @Bindable var router = router
        VStack(alignment: .leading, spacing: 0) {
            SettingsBackRow {
                router.route = .dashboard
            }

            VStack(spacing: 1) {
                ForEach(Array(SettingsSection.allCases.enumerated()), id: \.element.id) { index, section in
                    SettingsNavigationButton(
                        section: section,
                        index: index,
                        selection: $router.settingsSection,
                        hoveredIndex: $hoveredIndex
                    )
                    .focused($focusedSection, equals: section)
                    .onKeyPress(.upArrow) {
                        moveSelection(by: -1)
                        return .handled
                    }
                    .onKeyPress(.downArrow) {
                        moveSelection(by: 1)
                        return .handled
                    }
                }
            }
            .padding(.top, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Settings"))

            Spacer(minLength: 16)

            HStack(spacing: 6) {
                Circle()
                    .fill(Palette.ink3)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text("Local data · Read-only")
                    .lineLimit(1)
            }
            .font(SettingsType.caption)
            .foregroundStyle(Palette.ink3)
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .accessibilityElement(children: .combine)
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .onAppear { focusedSection = router.settingsSection }
    }

    private func moveSelection(by offset: Int) {
        let sections = SettingsSection.allCases
        guard let index = sections.firstIndex(of: router.settingsSection) else { return }
        let newIndex = min(max(index + offset, 0), sections.count - 1)
        router.settingsSection = sections[newIndex]
        focusedSection = router.settingsSection
    }
}

/// Tivano-family sculpted rounded swallowtail back mark pointing left.
private struct SettingsBackMark: Shape {
    private let tipRadius: CGFloat = 0.78
    private let wingRadius: CGFloat = 0.85
    private let notchDepth: CGFloat = 0.38
    private let frontCurve: CGFloat = 0.04

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        guard w > 0, h > 0 else { return Path() }

        let tip = CGPoint(x: rect.minX, y: rect.midY)
        let topWing = CGPoint(x: rect.maxX, y: rect.minY)
        let bottomWing = CGPoint(x: rect.maxX, y: rect.maxY)
        let notch = CGPoint(x: rect.maxX - w * notchDepth, y: rect.midY)

        func point(from a: CGPoint, toward b: CGPoint, distance: CGFloat) -> CGPoint {
            let dx = b.x - a.x
            let dy = b.y - a.y
            let length = hypot(dx, dy)
            guard length > 0 else { return a }
            let t = min(distance / length, 0.45)
            return CGPoint(x: a.x + dx * t, y: a.y + dy * t)
        }

        let tipToTop = point(from: tip, toward: topWing, distance: tipRadius)
        let topFromTip = point(from: topWing, toward: tip, distance: wingRadius)
        let topToNotch = point(from: topWing, toward: notch, distance: wingRadius)
        let notchFromTop = point(from: notch, toward: topWing, distance: wingRadius)
        let notchToBottom = point(from: notch, toward: bottomWing, distance: wingRadius)
        let bottomFromNotch = point(from: bottomWing, toward: notch, distance: wingRadius)
        let bottomToTip = point(from: bottomWing, toward: tip, distance: wingRadius)
        let tipFromBottom = point(from: tip, toward: bottomWing, distance: tipRadius)

        let frontLength = hypot(topWing.x - tip.x, topWing.y - tip.y)
        let bow = frontLength * frontCurve
        let upperUx = (topWing.x - tip.x) / frontLength
        let upperUy = (topWing.y - tip.y) / frontLength
        let upperControl = CGPoint(
            x: (tipToTop.x + topFromTip.x) * 0.5 + upperUy * bow,
            y: (tipToTop.y + topFromTip.y) * 0.5 - upperUx * bow
        )
        let lowerControl = CGPoint(
            x: upperControl.x,
            y: rect.midY + (rect.midY - upperControl.y)
        )

        var path = Path()
        path.move(to: tipToTop)
        path.addQuadCurve(to: topFromTip, control: upperControl)
        path.addQuadCurve(to: topToNotch, control: topWing)
        path.addLine(to: notchFromTop)
        path.addQuadCurve(to: notchToBottom, control: notch)
        path.addLine(to: bottomFromNotch)
        path.addQuadCurve(to: bottomToTip, control: bottomWing)
        path.addQuadCurve(to: tipFromBottom, control: lowerControl)
        path.addQuadCurve(to: tipToTop, control: tip)
        path.closeSubpath()
        return path
    }
}

private struct SettingsBackRow: View {
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let shape = RadiusRole.control.shape
        Button(action: action) {
            HStack(spacing: 0) {
                SettingsBackMark()
                    .fill(isHovered ? Palette.ink1 : Palette.ink2)
                    .frame(width: 8.4, height: 9.7)
                    .offset(x: (!reduceMotion && isHovered) ? -1.5 : 0)
                    .padding(.leading, 7.0)
                    .frame(width: 20, alignment: .leading)
                    .accessibilityHidden(true)

                Text("Overview")
                    .font(isHovered ? SettingsType.navStrong : SettingsType.navRegular)
                    .foregroundStyle(isHovered ? Palette.ink1 : Palette.ink2)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 30)
            .background {
                shape.fill(isHovered ? Palette.ink1.opacity(0.06) : .clear)
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .keyboardShortcut(.escape, modifiers: [])
        .help(Text("Back to the overview (Esc)"))
    }
}

private struct SettingsNavigationButton: View {
    let section: SettingsSection
    let index: Int
    @Binding var selection: SettingsSection
    @Binding var hoveredIndex: Int?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isSelected: Bool { selection == section }
    private var isHovered: Bool { hoveredIndex == index }
    private var hoverDistance: Int? { hoveredIndex.map { abs($0 - index) } }

    private var tickScale: CGFloat {
        guard let distance = hoverDistance else { return 0 }
        if reduceMotion {
            return distance == 0 ? 1 : 0
        }
        switch distance {
        case 0: return 1.0
        case 1: return 0.55
        case 2: return 0.28
        default: return 0
        }
    }

    private var tickOpacity: Double {
        guard let distance = hoverDistance else { return 0 }
        if reduceMotion {
            return distance == 0 ? 0.55 : 0
        }
        switch distance {
        case 0: return 0.65
        case 1: return 0.30
        case 2: return 0.14
        default: return 0
        }
    }

    private var neighborScale: CGFloat {
        guard !reduceMotion, let distance = hoverDistance else { return 1 }
        switch distance {
        case 0: return 1.018
        case 1: return 1.008
        default: return 1
        }
    }

    private var neighborOffset: CGFloat {
        guard !reduceMotion, let distance = hoverDistance else { return 0 }
        switch distance {
        case 0: return 2.0
        case 1: return 0.8
        default: return 0
        }
    }

    private var backgroundFill: Color {
        if isSelected {
            return Palette.ink1.opacity(contrast == .increased ? 0.18 : 0.12)
        }
        if isHovered {
            return Palette.ink1.opacity(0.05)
        }
        return .clear
    }

    private var foregroundColor: Color {
        if isSelected || isHovered {
            return Palette.ink1
        }
        return Palette.ink1.opacity(0.88)
    }

    var body: some View {
        let shape = RadiusRole.control.shape
        Button {
            selection = section
        } label: {
            HStack(spacing: 0) {
                Text(section.title)
                    .lineLimit(1)
                    .scaleEffect(neighborScale, anchor: .leading)
                    .offset(x: neighborOffset)
                Spacer(minLength: 0)
            }
            .font(isSelected || isHovered ? SettingsType.navStrong : SettingsType.navRegular)
            .foregroundStyle(foregroundColor)
            .padding(.leading, 20)
            .padding(.trailing, 8)
            .frame(height: 28)
            .background {
                shape.fill(backgroundFill)
            }
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Palette.ink1.opacity(tickOpacity))
                    .frame(width: 8, height: 2)
                    .scaleEffect(x: tickScale, y: 1, anchor: .leading)
                    .padding(.leading, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : .spring(duration: 0.22, bounce: 0.15), value: hoveredIndex)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if hovering {
                hoveredIndex = index
            } else if hoveredIndex == index {
                hoveredIndex = nil
            }
        }
        .accessibilityLabel(Text(section.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Liquid Glass controls

struct GlassToggleStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let spring: Animation? = reduceMotion ? nil : .spring(duration: 0.24, bounce: 0.15)
        let shape = RadiusRole.card.shape
        Button {
            if let spring {
                withAnimation(spring) {
                    configuration.isOn.toggle()
                }
            } else {
                configuration.isOn.toggle()
            }
        } label: {
            toggleTrack(configuration: configuration, shape: shape)
                .contentShape(shape)
                .animation(spring, value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation {
            Toggle(configuration)
                .toggleStyle(.switch)
        }
    }

    private func toggleTrack(configuration: Configuration, shape: RoundedRectangle) -> some View {
        ZStack(alignment: configuration.isOn ? .trailing : .leading) {
            track(isOn: configuration.isOn, shape: shape)
            knob(isOn: configuration.isOn, shape: shape)
                .padding(3)
        }
        .frame(width: 40, height: 24)
    }

    private func track(isOn: Bool, shape: RoundedRectangle) -> some View {
        ZStack {
            if reduceTransparency {
                shape
                    .fill(Palette.barTrack)
                    .overlay {
                        shape.strokeBorder(Palette.hairline, lineWidth: 1)
                    }
                    .opacity(isOn ? 0 : 1)
            } else {
                shape
                    .fill(Palette.barTrack)
                    .themedGlass(.regular, in: shape)
                    .opacity(isOn ? 0 : 1)
            }
            shape
                .fill(Palette.roleAccent)
                .overlay {
                    shape.strokeBorder(Palette.hairline, lineWidth: ThemeChrome.ruleWidth)
                }
                .opacity(isOn ? 1 : 0)
        }
    }

    @ViewBuilder
    private func knob(isOn: Bool, shape: RoundedRectangle) -> some View {
        let base = shape
            .fill(isOn ? Palette.onAccent : Palette.ink2.opacity(reduceTransparency ? 1 : 0.85))
            .frame(width: 18, height: 18)
        if reduceTransparency {
            base.overlay {
                shape.strokeBorder(Palette.hairline, lineWidth: ThemeChrome.ruleWidth)
            }
        } else {
            base.themedGlass(.regular.interactive(), in: shape)
        }
    }
}

private struct GlassMenuPicker<SelectionValue: Hashable, CurrentLabel: View, Options: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: SelectionValue
    let currentLabel: CurrentLabel
    let options: Options

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled

    init(
        _ title: LocalizedStringKey,
        selection: Binding<SelectionValue>,
        @ViewBuilder currentLabel: () -> CurrentLabel,
        @ViewBuilder options: () -> Options
    ) {
        self.title = title
        self._selection = selection
        self.currentLabel = currentLabel()
        self.options = options()
    }

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                options
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                currentLabel
                    .font(SettingsType.control)
                    .foregroundStyle(Palette.ink1)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Palette.ink2)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .modifier(SettingsActionPillSurface(reduceTransparency: reduceTransparency))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: true, vertical: false)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(Text(title))
    }
}

// MARK: - Shared group captions & rows

private struct SettingsGroupCaption<Trailing: View>: View {
    let title: LocalizedStringKey
    let trailing: Trailing

    init(
        title: LocalizedStringKey,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            Text(title)
                .font(SettingsType.sectionHeader)
                .foregroundStyle(Palette.ink2)
                .accessibilityAddTraits(.isHeader)

            if Trailing.self != EmptyView.self {
                Spacer(minLength: 12)
                trailing
            }
        }
        .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
    }
}

private extension SettingsGroupCaption where Trailing == EmptyView {
    init(title: LocalizedStringKey) {
        self.init(title: title) {
            EmptyView()
        }
    }
}

private struct SettingsRowsGroup<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group(subviews: content) { subviews in
                ForEach(subviews) { subview in
                    subview
                        .padding(.leading, SettingsMetrics.cardLeading)
                        .padding(.trailing, SettingsMetrics.cardTrailing)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .settingsCard(reduceTransparency: reduceTransparency, isDark: colorScheme == .dark)
    }
}

private struct SettingsScanActionPill: View {
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isSpinning = false
    @State private var windowVisible = true

    private var isRefreshing: Bool {
        refreshCoordinator?.isRefreshing == true
    }

    private var shouldSpin: Bool {
        isRefreshing && !reduceMotion && windowVisible
    }

    var body: some View {
        Button {
            Task { await refreshCoordinator?.refresh(userInitiated: true) }
        } label: {
            HStack(spacing: 6) {
                if isRefreshing && reduceMotion && windowVisible {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Palette.roleAccent)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.ink2)
                        .rotationEffect(.degrees(isSpinning ? 360 : 0))
                        .animation(
                            isSpinning
                                ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                                : (windowVisible ? .default : .linear(duration: 0)),
                            value: isSpinning
                        )
                        .accessibilityHidden(true)
                }

                Text(isRefreshing ? "Scanning…" : "Scan now")
                    .font(SettingsType.control)
                    .foregroundStyle(Palette.ink1)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .modifier(SettingsActionPillSurface(reduceTransparency: reduceTransparency))
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .disabled(refreshCoordinator == nil || isRefreshing)
        .opacity(refreshCoordinator == nil ? 0.45 : 1)
        .accessibilityLabel(Text(isRefreshing ? "Scanning…" : "Scan now"))
        .background {
            WindowVisibilityProbe { visible in
                windowVisible = visible
            }
        }
        .onChange(of: shouldSpin, initial: true) { _, spinning in
            isSpinning = spinning
        }
        .onDisappear {
            isSpinning = false
        }
    }
}

private struct SettingsActionPillSurface: ViewModifier {
    let reduceTransparency: Bool

    func body(content: Content) -> some View {
        let shape = RadiusRole.card.shape
        if reduceTransparency {
            content
                .background { shape.fill(Palette.cardSurface) }
                .overlay { shape.strokeBorder(Palette.hairline, lineWidth: 1) }
                .contentShape(shape)
        } else {
            content
                .themedGlass(.regular.interactive(), in: shape)
                .contentShape(shape)
        }
    }
}

private struct SettingsControlRow<Accessory: View>: View {
    let title: LocalizedStringKey
    var help: LocalizedStringKey?
    var showsTitle = true
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                if showsTitle {
                    Text(title)
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.ink1)
                }
                if let help {
                    Text(help)
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityHidden(true)
            Spacer(minLength: 12)
            if let help {
                accessory
                    .accessibilityLabel(Text(title))
                    .accessibilityHint(Text(help))
            } else {
                accessory
                    .accessibilityLabel(Text(title))
            }
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }
}

// MARK: - Formatting & Shared Controls

@MainActor
private enum SettingsFormatting {
    static let relativeFormatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()

    static func relativeString(for date: Date, relativeTo now: Date = .now, locale: Locale) -> String {
        relativeFormatter.locale = locale
        return relativeFormatter.localizedString(for: min(date, now), relativeTo: now)
    }
}

private struct SettingsSecondaryButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled

    init(_ title: LocalizedStringKey, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(SettingsType.control)
                .foregroundStyle(Palette.ink1)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .modifier(SettingsActionPillSurface(reduceTransparency: reduceTransparency))
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .opacity(isEnabled ? 1 : 0.45)
    }
}

// MARK: - General

private struct GeneralSettingsTab: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var model
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?
    @Environment(\.locale) private var locale

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Appearance")

                SettingsRowsGroup {
                    SettingsControlRow(title: "Theme") {
                        GlassMenuPicker("Theme", selection: $settings.theme) {
                            switch settings.theme {
                            case .liquidGlass:
                                Text("Liquid Glass")
                            case .field:
                                Text("Field")
                            }
                        } options: {
                            Text("Liquid Glass").tag(AppTheme.liquidGlass)
                            Text("Field").tag(AppTheme.field)
                        }
                    }

                    SettingsControlRow(title: "Light or dark") {
                        GlassMenuPicker("Light or dark", selection: $settings.appearance) {
                            Text(settings.appearance.title)
                        } options: {
                            ForEach(AppAppearance.allCases) { appearance in
                                Text(appearance.title).tag(appearance)
                            }
                        }
                    }

                    SettingsControlRow(title: "App icon") {
                        AppIconPicker(selection: $settings.appIconChoice, currentTheme: settings.theme)
                    }

                    if settings.theme == .liquidGlass {
                        SettingsControlRow(title: "View") {
                            LiquidViewPicker(selection: $settings.liquidView)
                        }

                        SettingsControlRow(title: "Interface transparency", help: "How much shows through the window") {
                            InterfaceTransparencySlider(value: $settings.interfaceTransparency)
                        }
                    }

                    SettingsControlRow(title: "Language") {
                        GlassMenuPicker("Language", selection: $settings.language) {
                            Text(settings.language.title)
                        } options: {
                            ForEach(AppLanguage.allCases) { language in
                                Text(language.title).tag(language)
                            }
                        }
                    }

                    if settings.languageChangedThisSession {
                        HStack(spacing: 16) {
                            Text("Some text changes language after relaunch.")
                                .font(SettingsType.rowDetail)
                                .foregroundStyle(Palette.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 12)
                            SettingsSecondaryButton("Relaunch") { settings.relaunch() }
                        }
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                        .frame(minHeight: SettingsMetrics.rowMinHeight)
                    }

                    SettingsControlRow(title: "Number units") {
                        GlassMenuPicker("Number units", selection: $settings.numberUnits) {
                            settings.numberUnits.title
                        } options: {
                            ForEach(NumberUnits.allCases) { unit in
                                unit.title.tag(unit)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Data collection")

                SettingsRowsGroup {
                    SettingsControlRow(title: "Launch at login") {
                        Toggle("Launch at login", isOn: $settings.launchAtLogin)
                            .labelsHidden()
                            .toggleStyle(GlassToggleStyle())
                            .accessibilityLabel(Text("Launch at login"))
                    }

                    if let error = settings.launchAtLoginError {
                        Text(error)
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(SourceHealth.State.failed.dotColor)
                            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                            .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
                    }

                    if settings.launchAtLoginNeedsApproval {
                        HStack(spacing: 16) {
                            Text("Allow Token Taken in System Settings › Login Items to finish.")
                                .font(SettingsType.rowDetail)
                                .foregroundStyle(Palette.ink2)
                            Spacer(minLength: 12)
                            SettingsSecondaryButton("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                        }
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                        .frame(minHeight: SettingsMetrics.rowMinHeight)
                    }


                    VisibleMinuteTimeline(paused: model.lastUpdated == nil || refreshCoordinator?.isRefreshing == true) { now in
                        HStack(spacing: 16) {
                            Text("Last updated")
                                .font(SettingsType.rowTitle)
                                .foregroundStyle(Palette.ink1)
                            Spacer(minLength: 12)
                            lastUpdatedText(now: now)
                                .font(SettingsType.rowValue)
                                .foregroundStyle(Palette.ink2)
                        }
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                        .frame(minHeight: SettingsMetrics.rowMinHeight)
                        .accessibilityElement(children: .combine)
                    }

                    if let error = model.storageError {
                        Text(error)
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(SourceHealth.State.failed.dotColor)
                            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                            .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
                    }
                }
            }
        }
        .onAppear {
            settings.refreshLaunchAtLoginStatus()
        }
    }

    private func lastUpdatedText(now: Date) -> Text {
        if refreshCoordinator?.isRefreshing == true {
            return Text("Updating…")
        }
        if let lastScan = model.lastUpdated {
            if now.timeIntervalSince(lastScan) < 60 {
                return Text("Updated · just now")
            }
            let relative = SettingsFormatting.relativeString(
                for: lastScan,
                relativeTo: now,
                locale: settings.language.locale ?? locale
            )
            return Text("Updated · \(relative)")
        }
        return Text("Not updated yet")
    }
}

private struct AppIconPicker: View {
    @Binding var selection: AppIconChoice
    let currentTheme: AppTheme

    @FocusState private var focusedChoice: AppIconChoice?
    @State private var hoveredChoice: AppIconChoice?

    var body: some View {
        HStack(alignment: .top, spacing: SettingsVisualTileMetrics.spacing) {
            ForEach(AppIconChoice.allCases) { choice in
                optionButton(choice)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("App icon"))
    }

    private func optionButton(_ choice: AppIconChoice) -> some View {
        let isSelected = selection == choice
        let isHovered = hoveredChoice == choice

        return SettingsVisualTile(
            title: choice.title,
            isSelected: isSelected,
            isHovered: isHovered,
            action: { selection = choice }
        ) {
            ZStack {
                Image(nsImage: ThemeAppIcon.previewImage(for: choice, theme: currentTheme))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 38, height: 38)
                    .accessibilityHidden(true)

                if choice == .automatic {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                        .frame(width: 16, height: 16)
                        .background {
                            Circle()
                                .fill(Palette.settingsInputFill)
                                .overlay {
                                    Circle().strokeBorder(Palette.hairline, lineWidth: 0.5)
                                }
                        }
                        .padding(4)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onHover { hovering in
            if hovering {
                hoveredChoice = choice
            } else if hoveredChoice == choice {
                hoveredChoice = nil
            }
        }
        .focused($focusedChoice, equals: choice)
        .onKeyPress(.leftArrow) {
            moveSelection(by: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            moveSelection(by: 1)
            return .handled
        }
        .accessibilityLabel(Text(choice.title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func moveSelection(by offset: Int) {
        let choices = AppIconChoice.allCases
        guard let index = choices.firstIndex(of: selection) else { return }
        let next = choices[min(max(index + offset, 0), choices.count - 1)]
        selection = next
        focusedChoice = next
    }
}

private struct InterfaceTransparencySlider: View {
    @Binding var value: Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var reduceTransparencyHelp: LocalizedStringKey {
        "Reduce Transparency is on in System Settings."
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .help(reduceTransparency ? Text(reduceTransparencyHelp) : Text("Solid"))
                .accessibilityHidden(true)
            Slider(value: $value, in: 0...1)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
                .disabled(reduceTransparency)
                .help(reduceTransparency ? String(localized: "Reduce Transparency is on in System Settings.") : "")
                .accessibilityLabel(Text("Interface transparency"))
                .accessibilityHint(
                    reduceTransparency
                        ? Text(reduceTransparencyHelp)
                        : Text("How much shows through the window")
                )
            Image(systemName: "circle.dotted")
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink2)
                .help(reduceTransparency ? Text(reduceTransparencyHelp) : Text("Transparent"))
                .accessibilityHidden(true)
            Text(value, format: .percent.precision(.fractionLength(0)))
                .font(ThemeFont.make(12, numeric: true))
                .foregroundStyle(Palette.ink2)
                .frame(width: 44, alignment: .trailing)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Sources

private struct SourceLedgerEntry: Identifiable {
    let source: SourceInfo
    let health: SourceHealth

    var id: String { source.id }
}

private struct SourcesSettingsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsNotInstalled = false
    @State private var localMonthBySource: [String: Int64] = [:]
    @State private var detectedOnDiskSourceIDs: Set<String> = []
    @State private var localMonthReloadTask: Task<Void, Never>?
    @State private var localMonthReloadGeneration: UInt64 = 0
    @State private var detectedSourcesTask: Task<Set<String>, Never>?
    @State private var detectedSourcesGeneration: UInt64 = 0

    /// Account-scoped sources have no local log folder, so they never enter the installed/not-installed ledger.
    private nonisolated static let accountSourceIDs = SourceCatalog.accountSourceIDs

    private nonisolated static let dataLocations = [
        "claude": [".claude"],
        "codex": [".codex"],
        "zcode": [".zcode/cli/db/db.sqlite"],
        "omp": [".omp"],
        "pi": [".pi"],
        "kimi": [".kimi"],
        "grok": [".grok"],
        "opencode": [".local/share/opencode", ".config/opencode"],
        "gemini": [".gemini"],
        "factory": [".factory"],
        "devin": [".local/share/devin", "Library/Application Support/Devin"],
        "antigravity": [".gemini/antigravity-cli", ".gemini/antigravity"],
        "dsh": [".dsh"],
        "fx": [".fx"],
        "mcode": [".minimax/v2/sessions"],
        "deepseek-cli": [".deepseek/sessions"],
        "cursor": ["Library/Application Support/Cursor/User/globalStorage/state.vscdb"],
    ]

    var body: some View {
        @Bindable var settings = settings
        let ledger = makeLedger()
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Installed harnesses") {
                    SettingsScanActionPill()
                }

                SettingsRowsGroup {
                    if ledger.installed.isEmpty {
                        Text("No installed harnesses found")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(Palette.ink3)
                            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                            .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
                    } else {
                        VisibleMinuteTimeline { now in
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(ledger.installed) { item in
                                    sourceRow(item, now: now)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    if !ledger.notInstalled.isEmpty {
                        notInstalledRow(ledger.notInstalled)
                    }
                }
            }

            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Account harnesses")

                SettingsRowsGroup {
                    cursorAccountRow(isOn: $settings.cursorAccountCollection)
                }
            }

            if let override = settings.tokscalePathOverride, !override.isEmpty {
                VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                    SettingsGroupCaption(title: "Advanced")

                    SettingsRowsGroup {
                        SettingsControlRow(title: "tokscale path override") {
                            HStack(spacing: 10) {
                                Text(verbatim: override)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Palette.ink2)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)
                                    .help(override)

                                SettingsSecondaryButton("Reset") {
                                    settings.tokscalePathOverride = nil
                                    refreshCoordinator?.updateEngineStatus()
                                }
                            }
                            .accessibilityElement(children: .contain)
                        }
                    }
                }
            }

            Text("Harnesses are identified automatically from local logs; no manual setup is needed.")
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: showsNotInstalled)
        .onAppear(perform: reloadSourcesState)
        .onChange(of: model.lastUpdated) { _, _ in reloadSourcesState() }
        .onChange(of: refreshCoordinator?.isRefreshing) { _, refreshing in
            if refreshing == false {
                reloadSourcesState()
            }
        }
        .onDisappear {
            localMonthReloadTask?.cancel()
            localMonthReloadTask = nil
            detectedSourcesTask?.cancel()
            detectedSourcesTask = nil
        }
    }

    private func reloadSourcesState() {
        reloadLocalMonthUsage()
        reloadDetectedSources()
    }

    private func reloadDetectedSources() {
        detectedSourcesGeneration &+= 1
        let generation = detectedSourcesGeneration
        detectedSourcesTask?.cancel()
        let task = Task.detached(priority: .userInitiated) {
            SourcesSettingsTab.detectOnDiskSourceIDs()
        }
        detectedSourcesTask = task
        Task { @MainActor in
            let detected = await task.value
            guard !task.isCancelled, detectedSourcesGeneration == generation else { return }
            detectedOnDiskSourceIDs = detected
        }
    }

    private nonisolated static func detectOnDiskSourceIDs() -> Set<String> {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        var detected = Set<String>()
        for source in SourceCatalog.all where !accountSourceIDs.contains(source.id) {
            if Task.isCancelled { return detected }
            let exists = dataLocations[source.id, default: []].contains { path in
                fileManager.fileExists(atPath: home.appendingPathComponent(path).path)
            }
            if exists {
                detected.insert(source.id)
            }
        }
        return detected
    }

    private func reloadLocalMonthUsage() {
        localMonthReloadGeneration &+= 1
        let generation = localMonthReloadGeneration
        localMonthReloadTask?.cancel()
        localMonthReloadTask = nil

        if let store = refreshCoordinator?.store {
            localMonthReloadTask = Task { @MainActor in
                let nextMap = await Task.detached(priority: .userInitiated) { () -> [String: Int64]? in
                    guard let summary = try? UsageAggregator(store: store).summary(for: .month) else {
                        return nil
                    }
                    return Dictionary(
                        summary.bySource.map { ($0.id, $0.counts.total) },
                        uniquingKeysWith: { first, _ in first }
                    )
                }.value
                guard !Task.isCancelled, localMonthReloadGeneration == generation else { return }
                localMonthBySource = nextMap ?? [:]
            }
            return
        }
        if refreshCoordinator == nil, model.storageError == nil, model.period == .month {
            localMonthBySource = Dictionary(
                model.summary.bySource.map { ($0.id, $0.counts.total) },
                uniquingKeysWith: { first, _ in first }
            )
        } else {
            localMonthBySource = [:]
        }
    }

    private func makeLedger() -> (installed: [SourceLedgerEntry], notInstalled: [SourceInfo]) {
        let healthByID = Dictionary(
            (refreshCoordinator?.health ?? []).map { ($0.sourceID, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var installed: [(order: Int, entry: SourceLedgerEntry)] = []
        var notInstalled: [SourceInfo] = []

        for (index, source) in SourceCatalog.all.enumerated() {
            if Self.accountSourceIDs.contains(source.id) { continue }
            if let health = healthByID[source.id] {
                if health.state == .notInstalled {
                    notInstalled.append(source)
                } else {
                    installed.append((index, SourceLedgerEntry(source: source, health: health)))
                }
            } else if detectedOnDiskSourceIDs.contains(source.id) {
                installed.append((index, SourceLedgerEntry(
                    source: source,
                    health: SourceHealth(sourceID: source.id, state: .stale)
                )))
            } else {
                notInstalled.append(source)
            }
        }

        let sortedInstalled = installed.sorted { lhs, rhs in
            let leftTokens = localMonthBySource[lhs.entry.id] ?? 0
            let rightTokens = localMonthBySource[rhs.entry.id] ?? 0
            if leftTokens != rightTokens {
                return leftTokens > rightTokens
            }
            return lhs.order < rhs.order
        }.map(\.entry)

        return (sortedInstalled, notInstalled)
    }

    private func visibleErrorMessage(for health: SourceHealth) -> String? {
        guard health.state == .failed || health.state == .unavailable,
              let raw = health.errorMessage else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return CollectionRunner.sanitizeErrorMessage(trimmed)
    }

    private func sourceRow(_ entry: SourceLedgerEntry, now: Date) -> some View {
        let health = entry.health.markingStale(now: now)
        let monthTokens = localMonthBySource[entry.id] ?? 0
        let errorMessage = visibleErrorMessage(for: health)
        let showsSkippedInfo = health.state == .ok && health.skippedRecords > 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                HStack(spacing: 9) {
                    SourceIcon(sourceID: entry.source.id, name: entry.source.name, size: 22)
                    Text(verbatim: entry.source.name)
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.ink1)
                        .lineLimit(1)
                }
                .frame(width: 176, alignment: .leading)

                Group {
                    if monthTokens > 0 {
                        Text("\(TokenFormat.short(monthTokens)) tokens")
                            .font(SettingsType.rowValue)
                            .foregroundStyle(Palette.ink2)
                    } else {
                        Text("No usage this month")
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(Palette.ink3)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        SourceHealthLabel(state: health.state)
                        if showsSkippedInfo {
                            DataHoverPopover(width: 280) {
                                Image(systemName: "info.circle")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Palette.ink3)
                                    .contentShape(Rectangle())
                            } content: {
                                PartialDataHelp(reasons: [.sourceSkipped])
                            }
                            .accessibilityLabel(Text("Collection details"))
                        }
                    }
                    Text(verbatim: health.lastSuccess.map { formattedDate($0, now: now) } ?? "—")
                        .font(ThemeFont.make(12, numeric: true))
                        .foregroundStyle(Palette.ink3)
                        .lineLimit(1)
                }
                .frame(width: 200, alignment: .trailing)
            }

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(health.state == .failed ? SourceHealth.State.failed.dotColor : Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
        .accessibilityElement(children: showsSkippedInfo ? .contain : .combine)
        .help(errorMessage ?? "")
    }

    /// Cursor has no local log folder to detect: it reads Cursor's own sign-in and the account's export.
    private func cursorAccountRow(isOn: Binding<Bool>) -> some View {
        let source = SourceCatalog.info(for: "cursor")
        let rawHealth = refreshCoordinator?.health.first(where: { $0.sourceID == source.id })
        let errorMessage = rawHealth.flatMap { visibleErrorMessage(for: $0) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                HStack(spacing: 9) {
                    SourceIcon(sourceID: source.id, name: source.name, size: 22)
                    Text(verbatim: source.name)
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.ink1)
                        .lineLimit(1)
                }

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    Group {
                        if isOn.wrappedValue {
                            if let rawHealth {
                                VisibleMinuteTimeline { now in
                                    let health = rawHealth.markingStale(now: now)
                                    HStack(spacing: 8) {
                                        SourceHealthLabel(state: health.state)
                                        Text(verbatim: health.lastSuccess.map { formattedDate($0, now: now) } ?? "—")
                                            .font(ThemeFont.make(12, numeric: true))
                                            .foregroundStyle(Palette.ink3)
                                    }
                                }
                            } else {
                                Text("Not collected yet")
                                    .font(SettingsType.caption)
                                    .foregroundStyle(Palette.ink3)
                            }
                        } else {
                            Text("Off")
                                .font(SettingsType.caption)
                                .foregroundStyle(Palette.ink3)
                        }
                    }
                    .lineLimit(1)

                    Toggle("Cursor account usage", isOn: isOn)
                        .labelsHidden()
                        .toggleStyle(GlassToggleStyle())
                        .accessibilityLabel(Text("Cursor account usage"))
                }
            }

            Text("Reads Cursor.app's sign-in on this Mac and downloads this account's usage export from cursor.com. Cursor CLI merged into Grok Build 2.x and is counted under Grok.")
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)

            if isOn.wrappedValue, let errorMessage {
                Text(verbatim: errorMessage)
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(rawHealth?.state == .failed ? SourceHealth.State.failed.dotColor : Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
        .help(errorMessage ?? "")
    }

    private func notInstalledRow(_ sources: [SourceInfo]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                showsNotInstalled.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.ink3)
                        .rotationEffect(.degrees(showsNotInstalled ? 90 : 0))
                        .frame(width: 12)
                        .accessibilityHidden(true)

                    Text("Not installed (\(sources.count))")
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.ink1)
                        .monospacedDigit()

                    Spacer(minLength: 12)

                    if !showsNotInstalled {
                        Text(verbatim: sources.map(\.name).joined(separator: " · "))
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(Palette.ink3)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                .frame(minHeight: SettingsMetrics.rowMinHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onKeyPress(.leftArrow) {
                guard showsNotInstalled else { return .ignored }
                showsNotInstalled = false
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !showsNotInstalled else { return .ignored }
                showsNotInstalled = true
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Not installed (\(sources.count))"))
            .accessibilityValue(showsNotInstalled ? Text("Expanded") : Text("Collapsed"))

            if showsNotInstalled {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 10, alignment: .leading), count: 3),
                    alignment: .leading,
                    spacing: 10
                ) {
                    ForEach(sources) { source in
                        HStack(spacing: 8) {
                            SourceIcon(sourceID: source.id, name: source.name, size: 20)
                                .opacity(0.65)
                            Text(verbatim: source.name)
                                .font(SettingsType.rowDetail)
                                .foregroundStyle(Palette.ink2)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.bottom, 10)
            }
        }
    }

    private func formattedDate(_ date: Date, now: Date) -> String {
        if Calendar.current.isDate(date, inSameDayAs: now) {
            return Self.timeFormatter.string(from: date)
        }
        return Self.dateFormatter.string(from: date)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .none
        return formatter
    }()
}

private struct SourceHealthLabel: View {
    let state: SourceHealth.State

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(state.dotColor)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(state.ledgerTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.9)
        }
        .font(ThemeFont.make(12, weight: state.fontWeight))
        .foregroundStyle(state.textColor)
        .accessibilityElement(children: .combine)
    }
}

private extension SourceHealth.State {
    var ledgerTitle: LocalizedStringKey {
        switch self {
        case .ok: "Normal"
        case .stale: "Pending refresh"
        case .unavailable: "Temporarily unavailable"
        case .failed: "Read failed"
        case .notInstalled: "Not installed"
        }
    }

    var fontWeight: Font.Weight {
        switch self {
        case .unavailable, .failed:
            .medium
        case .ok, .stale, .notInstalled:
            .regular
        }
    }

    var dotColor: Color {
        switch self {
        case .ok, .stale, .notInstalled:
            Palette.ink3
        case .unavailable:
            Palette.healthWarn
        case .failed:
            Palette.healthFailed
        }
    }

    var textColor: Color {
        switch self {
        case .ok:
            Palette.ink2
        case .unavailable:
            Palette.healthWarn
        case .stale, .notInstalled:
            Palette.ink3
        case .failed:
            Palette.healthFailed
        }
    }
}

// MARK: - Sync

private struct SyncSettingsTab: View {
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var model
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?
    @Environment(\.locale) private var locale
    @State private var iCloudRootAvailable = true
    @State private var isEditingS3 = false
    @State private var draftPreset: S3ProviderPreset = .cloudflareR2
    @State private var draftEndpoint = ""
    @State private var draftRegion = ""
    @State private var draftBucket = ""
    @State private var draftPrefix = S3SyncConfig.defaultObjectPrefix
    @State private var draftAddressingStyle: S3AddressingStyle = S3ProviderPreset.cloudflareR2.defaultAddressingStyle
    @State private var draftAccessKeyID = ""
    @State private var draftSecretAccessKey = ""
    @State private var isProbingS3 = false
    @State private var s3FormError: String?
    @State private var didCopySyncKey = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var isShowingQRPopover = false
    @State private var probeTask: Task<Void, Never>?
    @State private var iCloudCheckTask: Task<Bool, Never>?
    @State private var iCloudCheckGeneration: UInt64 = 0

    private var syncMethodHelp: LocalizedStringKey? {
        switch settings.syncMode {
        case .off:
            nil
        case .iCloud:
            "Only aggregate token counts and a random device ID are stored in iCloud Drive."
        case .s3:
            "Only aggregate token counts and a random device ID are stored in your S3 bucket."
        }
    }

    private var mobileReportHelp: LocalizedStringKey {
        if settings.syncMode == .s3 {
            return "The aggregate report is written to your S3 bucket so the iPhone app can read it directly. The iPhone app never collects on its own."
        }
        return "Only the aggregate report is written. The iPhone app reads it and never collects on its own."
    }

    private var presetBinding: Binding<S3ProviderPreset> {
        Binding(
            get: { draftPreset },
            set: { newValue in
                draftPreset = newValue
                draftAddressingStyle = newValue.defaultAddressingStyle
                if newValue != .custom {
                    draftRegion = ""
                }
                s3FormError = nil
            }
        )
    }

    private var draftS3Config: S3SyncConfig {
        S3SyncConfig(
            preset: draftPreset,
            endpoint: draftEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            region: draftPreset == .custom ? draftRegion.trimmingCharacters(in: .whitespacesAndNewlines) : "",
            bucket: draftBucket.trimmingCharacters(in: .whitespacesAndNewlines),
            prefix: draftPrefix.trimmingCharacters(in: .whitespacesAndNewlines),
            addressingStyle: draftPreset == .custom ? draftAddressingStyle : draftPreset.defaultAddressingStyle,
            accessKeyID: draftAccessKeyID.trimmingCharacters(in: .whitespacesAndNewlines),
            secretAccessKey: draftSecretAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Sync")

                SettingsRowsGroup {
                    SettingsControlRow(title: "Sync method", help: syncMethodHelp) {
                        GlassMenuPicker("Sync method", selection: $settings.syncMode) {
                            Text(syncModeTitle(settings.syncMode))
                        } options: {
                            Text("Off").tag(SyncMode.off)
                            Text("iCloud Drive").tag(SyncMode.iCloud)
                            Text("S3 object storage").tag(SyncMode.s3)
                        }
                    }

                    if settings.syncMode == .iCloud {
                        if refreshCoordinator?.iCloudAvailable == false || !iCloudRootAvailable {
                            syncWarningRow(Text("iCloud Drive is not available on this Mac."))
                        } else if refreshCoordinator?.syncFailed == true {
                            syncWarningRow(Text("Unavailable"))
                        }
                    } else if settings.syncMode == .s3 {
                        if let config = settings.s3Config, !isEditingS3 {
                            s3SummaryRow(config)
                            s3PairingRow(config)
                        } else {
                            s3QuickPairRow
                            s3ProviderRow
                            s3FieldRow("Endpoint") {
                                TextField(
                                    "",
                                    text: $draftEndpoint,
                                    prompt: Text(verbatim: draftPreset.endpointPlaceholder)
                                )
                                .labelsHidden()
                                .accessibilityLabel(Text("Endpoint"))
                            }
                            s3FieldRow("Bucket") {
                                TextField(
                                    "",
                                    text: $draftBucket,
                                    prompt: Text("Bucket name")
                                )
                                .labelsHidden()
                                .accessibilityLabel(Text("Bucket"))
                            }
                            s3FieldRow("Path prefix") {
                                TextField(
                                    "",
                                    text: $draftPrefix,
                                    prompt: Text("Leave empty for bucket root")
                                )
                                .labelsHidden()
                                .accessibilityLabel(Text("Path prefix"))
                            }
                            s3FieldRow("Access Key ID") {
                                TextField(
                                    "",
                                    text: $draftAccessKeyID,
                                    prompt: Text("Access Key ID")
                                )
                                .labelsHidden()
                                .accessibilityLabel(Text("Access Key ID"))
                            }
                            s3FieldRow("Secret Access Key") {
                                SecureField(
                                    "",
                                    text: $draftSecretAccessKey,
                                    prompt: Text("Secret Access Key")
                                )
                                .labelsHidden()
                                .accessibilityLabel(Text("Secret Access Key"))
                            }
                            if draftPreset == .custom {
                                s3FieldRow("Region") {
                                    TextField(
                                        "",
                                        text: $draftRegion,
                                        prompt: Text(verbatim: "us-east-1")
                                    )
                                    .labelsHidden()
                                    .accessibilityLabel(Text("Region"))
                                }
                                SettingsControlRow(title: "Addressing style") {
                                    GlassMenuPicker("Addressing style", selection: $draftAddressingStyle) {
                                        Text(addressingStyleTitle(draftAddressingStyle))
                                    } options: {
                                        Text("Path-style").tag(S3AddressingStyle.path)
                                        Text("Virtual-hosted").tag(S3AddressingStyle.virtualHosted)
                                    }
                                    .disabled(isProbingS3)
                                }
                            }
                            s3FormFooterRow
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Sync to iPhone")

                SettingsRowsGroup {
                    SettingsControlRow(
                        title: "Sync to iPhone",
                        help: mobileReportHelp,
                        showsTitle: false
                    ) {
                        Toggle("Sync to iPhone", isOn: $settings.mobileReportEnabled)
                            .labelsHidden()
                            .toggleStyle(GlassToggleStyle())
                            .accessibilityLabel(Text("Sync to iPhone"))
                    }

                    if settings.mobileReportEnabled {
                        let mobileStatus = refreshCoordinator?.mobileReportStatus ?? .disabled
                        let isPublished: Bool = if case .published = mobileStatus { true } else { false }
                        VisibleMinuteTimeline(paused: !isPublished) { now in
                            mobileReportStatusRow(mobileStatus, now: now)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Devices")

                if !settings.syncEnabled {
                    SettingsRowsGroup {
                        Text("Turn on sync to see your other Macs here.")
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(Palette.ink2)
                            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                            .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
                    }
                } else if model.remoteDevices.isEmpty {
                    SettingsRowsGroup {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("No other Macs yet")
                                .font(SettingsType.rowTitle)
                                .foregroundStyle(Palette.ink2)
                            Group {
                                if settings.syncMode == .s3 {
                                    Text("Other Macs appear here once Token Taken runs on them using the same S3 bucket.")
                                } else {
                                    Text("Other Macs appear here once Token Taken runs on them with iCloud sync on and the same Apple ID.")
                                }
                            }
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(Palette.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                        .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
                    }
                } else {
                    VisibleMinuteTimeline { now in
                        SettingsRowsGroup {
                            ForEach(model.remoteDevices, id: \.deviceID) { device in
                                remoteRow(device, now: now)
                            }
                        }
                    }
                }

                if settings.syncEnabled, !model.remoteDevices.isEmpty {
                    Group {
                        if settings.syncMode == .s3 {
                            Text("Missing a Mac? Check that it is connected to the same S3 bucket.")
                        } else {
                            Text("Missing a Mac? Check that it uses the same Apple ID and has iCloud sync on.")
                        }
                    }
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onAppear(perform: refreshICloudRootAvailability)
        .onChange(of: model.lastUpdated) { _, _ in refreshICloudRootAvailability() }
        .onChange(of: refreshCoordinator?.isRefreshing) { _, refreshing in
            if refreshing == false {
                refreshICloudRootAvailability()
            }
        }
        .onChange(of: settings.syncMode) { _, newMode in
            refreshICloudRootAvailability()
            if newMode != .s3 {
                probeTask?.cancel()
                probeTask = nil
                isProbingS3 = false
                isEditingS3 = false
                s3FormError = nil
                isShowingQRPopover = false
            }
        }
        .onDisappear {
            probeTask?.cancel()
            probeTask = nil
            copyResetTask?.cancel()
            copyResetTask = nil
            iCloudCheckTask?.cancel()
            iCloudCheckTask = nil
        }
    }

    // MARK: - S3 rows

    private var s3QuickPairRow: some View {
        SettingsControlRow(
            title: "Already set up on another Mac?",
            help: "Paste a Sync Key from your other Mac to fill and connect automatically."
        ) {
            SettingsSecondaryButton("Paste Sync Key") {
                pasteSyncKeyAndConnect()
            }
            .disabled(isProbingS3)
        }
    }

    private var s3ProviderRow: some View {
        SettingsControlRow(title: "Provider") {
            GlassMenuPicker("Provider", selection: presetBinding) {
                Text(presetMenuTitle(draftPreset))
            } options: {
                Text("Cloudflare R2 (Recommended)").tag(S3ProviderPreset.cloudflareR2)
                Text("Aliyun OSS").tag(S3ProviderPreset.aliyunOSS)
                Text("Tencent COS").tag(S3ProviderPreset.tencentCOS)
                Text("Backblaze B2").tag(S3ProviderPreset.backblazeB2)
                Text("Custom S3").tag(S3ProviderPreset.custom)
            }
            .disabled(isProbingS3)
        }
    }

    private func s3FieldRow<Field: View>(
        _ label: LocalizedStringKey,
        @ViewBuilder field: () -> Field
    ) -> some View {
        HStack(spacing: 16) {
            Text(label)
                .font(SettingsType.rowTitle)
                .foregroundStyle(Palette.ink1)
                .frame(width: 140, alignment: .leading)
                .accessibilityHidden(true)

            field()
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Palette.ink1)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .frame(maxWidth: .infinity)
                .background {
                    RadiusRole.control.shape.fill(Palette.settingsInputFill)
                }
                .overlay {
                    RadiusRole.control.shape.strokeBorder(Palette.hairline, lineWidth: 1)
                }
                .disabled(isProbingS3)
        }
        .padding(.vertical, 9)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }

    private var s3FormFooterRow: some View {
        let canVerify = !isProbingS3 && draftS3Config.isComplete
        return HStack(spacing: 12) {
            if isProbingS3 {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Palette.roleAccent)
                    Text("Verifying connection…")
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.ink2)
                }
            } else if let s3FormError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.healthWarn)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(verbatim: s3FormError)
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.healthWarn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                if settings.s3Config != nil {
                    SettingsSecondaryButton("Cancel") {
                        probeTask?.cancel()
                        probeTask = nil
                        isProbingS3 = false
                        s3FormError = nil
                        isEditingS3 = false
                    }
                }

                Button("Verify & Enable") {
                    verifyAndSave(draftS3Config)
                }
                .buttonStyle(SettingsProminentButtonStyle())
                .disabled(!canVerify)
                .opacity(canVerify ? 1 : 0.45)
            }
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }

    private func s3SummaryRow(_ config: S3SyncConfig) -> some View {
        let hasError = refreshCoordinator?.syncFailed == true
        let isRefreshing = refreshCoordinator?.isRefreshing == true
        let statusTitle: LocalizedStringKey = hasError ? "Connection failed" : (isRefreshing ? "Syncing…" : "Connected")
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(presetShortTitle(config.preset))
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.ink1)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(hasError ? Palette.healthWarn : (isRefreshing ? Palette.healthScan : Palette.healthOK))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(statusTitle)
                            .font(ThemeFont.make(12, weight: .medium))
                            .foregroundStyle(hasError ? Palette.healthWarn : Palette.ink2)
                    }
                }

                Text(verbatim: config.displaySummary)
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if let s3FormError {
                    Text(verbatim: s3FormError)
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.healthWarn)
                        .fixedSize(horizontal: false, vertical: true)
                } else if hasError {
                    Text(verbatim: refreshCoordinator?.syncErrorSummary ?? String(localized: "Could not connect to S3 bucket"))
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.healthWarn)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                SettingsSecondaryButton("Edit…") {
                    beginEditingS3(from: config)
                }

                SettingsSecondaryButton("Disconnect") {
                    disconnectS3()
                }
            }
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }

    private func s3PairingRow(_ config: S3SyncConfig) -> some View {
        SettingsControlRow(
            title: "Pair another Mac or iPhone",
            help: "Copy the Sync Key for another Mac, or scan the QR code with Token Taken on iPhone."
        ) {
            HStack(spacing: 8) {
                SettingsSecondaryButton(didCopySyncKey ? "Copied" : "Copy Sync Key") {
                    copySyncKey(for: config)
                }

                SettingsSecondaryButton("Show QR Code") {
                    isShowingQRPopover = true
                }
                .anchoredPopover(isPresented: $isShowingQRPopover, arrowEdge: .bottom, width: 242) {
                    S3SyncQRPopover(syncKey: try? config.encodedSyncKey())
                }
            }
        }
    }

    private func syncWarningRow(_ text: Text) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Palette.healthWarn)
                .accessibilityHidden(true)
            text
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.healthWarn)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
    }

    // MARK: - S3 actions & labels

    private func beginEditingS3(from config: S3SyncConfig) {
        draftPreset = config.preset
        draftEndpoint = config.endpoint
        draftRegion = config.region
        draftBucket = config.bucket
        draftPrefix = config.prefix
        draftAddressingStyle = config.addressingStyle
        draftAccessKeyID = config.accessKeyID
        draftSecretAccessKey = config.secretAccessKey
        s3FormError = nil
        isEditingS3 = true
    }

    private func disconnectS3() {
        probeTask?.cancel()
        probeTask = nil
        isProbingS3 = false
        isShowingQRPopover = false
        s3FormError = nil
        do {
            try settings.clearS3Config()
            isEditingS3 = false
        } catch {
            s3FormError = String(localized: "Could not remove saved S3 credentials.")
        }
    }

    private func pasteSyncKeyAndConnect() {
        let raw = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else {
            s3FormError = String(localized: "Clipboard is empty.")
            return
        }
        guard let config = try? S3SyncConfig.decodeSyncKey(raw), config.isComplete else {
            s3FormError = String(localized: "Clipboard does not contain a valid Sync Key.")
            return
        }
        draftPreset = config.preset
        draftEndpoint = config.endpoint
        draftRegion = config.region
        draftBucket = config.bucket
        draftPrefix = config.prefix
        draftAddressingStyle = config.addressingStyle
        draftAccessKeyID = config.accessKeyID
        draftSecretAccessKey = config.secretAccessKey
        verifyAndSave(config)
    }

    private func verifyAndSave(_ config: S3SyncConfig) {
        guard config.isComplete else {
            s3FormError = String(localized: "Fill in all required S3 fields.")
            return
        }
        probeTask?.cancel()
        isProbingS3 = true
        s3FormError = nil
        probeTask = Task { @MainActor in
            defer { isProbingS3 = false }
            do {
                let client = S3ObjectClient(config: config)
                try await client.probeConnection()
                guard !Task.isCancelled else { return }
                try settings.saveS3Config(config)
                isEditingS3 = false
                s3FormError = nil
                Task { await refreshCoordinator?.refresh(userInitiated: true) }
            } catch is CancellationError {
                return
            } catch let error as S3ClientError {
                s3FormError = error.userFacingSummary
            } catch {
                s3FormError = String(localized: "Could not connect to S3 bucket")
            }
        }
    }

    private func copySyncKey(for config: S3SyncConfig) {
        guard let key = try? config.encodedSyncKey() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key, forType: .string)
        didCopySyncKey = true
        copyResetTask?.cancel()
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            didCopySyncKey = false
        }
    }

    private func syncModeTitle(_ mode: SyncMode) -> LocalizedStringKey {
        switch mode {
        case .off: "Off"
        case .iCloud: "iCloud Drive"
        case .s3: "S3 object storage"
        }
    }

    private func presetMenuTitle(_ preset: S3ProviderPreset) -> LocalizedStringKey {
        switch preset {
        case .cloudflareR2: "Cloudflare R2 (Recommended)"
        case .aliyunOSS: "Aliyun OSS"
        case .tencentCOS: "Tencent COS"
        case .backblazeB2: "Backblaze B2"
        case .custom: "Custom S3"
        }
    }

    private func presetShortTitle(_ preset: S3ProviderPreset) -> LocalizedStringKey {
        switch preset {
        case .cloudflareR2: "Cloudflare R2"
        case .aliyunOSS: "Aliyun OSS"
        case .tencentCOS: "Tencent COS"
        case .backblazeB2: "Backblaze B2"
        case .custom: "Custom S3"
        }
    }

    private func addressingStyleTitle(_ style: S3AddressingStyle) -> LocalizedStringKey {
        switch style {
        case .path: "Path-style"
        case .virtualHosted: "Virtual-hosted"
        }
    }

    private func refreshICloudRootAvailability() {
        iCloudCheckGeneration &+= 1
        let generation = iCloudCheckGeneration
        iCloudCheckTask?.cancel()
        let task = Task.detached(priority: .utility) {
            ICloudSync.defaultRoot != nil
        }
        iCloudCheckTask = task
        Task { @MainActor in
            let available = await task.value
            guard !task.isCancelled, iCloudCheckGeneration == generation else { return }
            iCloudRootAvailable = available
        }
    }

    private func remoteRow(_ device: RemoteDeviceStatus, now: Date) -> some View {
        let isAccount = model.deviceKind(for: device.deviceID) == .account
        let state = device.presentationState(now: now)
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    (device.displayName == device.deviceID ? Text("Unknown Mac") : Text(verbatim: device.displayName))
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.ink1)
                    // An account published from this Mac is one account counted once, not another Mac.
                    if isAccount {
                        AccountBadge()
                    }
                }
                if let lastWrite = device.lastWrite {
                    Group {
                        if now.timeIntervalSince(lastWrite) < 60 {
                            Text("Last synced just now")
                        } else {
                            let relative = SettingsFormatting.relativeString(
                                for: lastWrite,
                                relativeTo: now,
                                locale: settings.language.locale ?? locale
                            )
                            Text("Last synced \(relative)")
                        }
                    }
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.ink2)
                    .monospacedDigit()
                }
            }
            Spacer(minLength: 12)
            RemoteStatusLabel(state: state, reasons: device.partialReasons)
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
        .accessibilityElement(children: state == .partial || state == .stale ? .contain : .combine)
    }

    @ViewBuilder
    private func mobileReportStatusRow(_ status: MobileReportPublishStatus, now: Date) -> some View {
        switch status {
        case .unavailable:
            if settings.syncMode == .s3 {
                statusLine(Text("Configure S3 sync above to publish to your bucket"), isWarning: true)
            } else if refreshCoordinator?.iCloudSignedIn == false {
                statusLine(Text("Sign in to iCloud on this Mac to publish"), isWarning: true)
            } else {
                // Debug builds ship empty entitlements, so no container exists and nothing can be published.
                statusLine(Text("iCloud container unavailable in this build"), isWarning: true)
            }
        case .failed(let message):
            if settings.syncMode == .s3, !message.isEmpty {
                statusLine(Text("Publish failed · \(message)"), isWarning: true)
            } else {
                statusLine(Text("Publish failed"), isWarning: true)
            }
        case .published(let date):
            let relative = SettingsFormatting.relativeString(
                for: date,
                relativeTo: now,
                locale: settings.language.locale ?? locale
            )
            statusLine(Text("Last published \(relative)"), isWarning: false)
        case .disabled:
            statusLine(Text("Not published yet"), isWarning: false)
        }
    }

    private func statusLine(_ text: Text, isWarning: Bool) -> some View {
        HStack(spacing: 6) {
            if isWarning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.healthWarn)
                    .accessibilityHidden(true)
            }
            text
                .font(SettingsType.rowDetail)
                .foregroundStyle(isWarning ? Palette.healthWarn : Palette.ink2)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct S3SyncQRPopover: View {
    let syncKey: String?

    var body: some View {
        VStack(spacing: 12) {
            if let syncKey, let qrImage = Self.makeQRImage(for: syncKey) {
                Image(nsImage: qrImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 180, height: 180)
                    .padding(14)
                    .background {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.white)
                    }
                    .accessibilityLabel(Text("Sync Key QR Code"))
            } else {
                Text("Could not generate QR code.")
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.healthWarn)
                    .frame(width: 180, height: 180)
            }

            Text("Scan with Token Taken on iPhone, or copy the Sync Key to paste on another Mac.")
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.ink2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 210)
        }
        .padding(16)
    }

    private static let ciContext = CIContext()

    private static func makeQRImage(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let outputImage = filter.outputImage else { return nil }
        let scale = max(1, ceil(360 / max(outputImage.extent.width, 1)))
        let transformed = outputImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cgImage = ciContext.createCGImage(transformed, from: transformed.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: 180, height: 180))
    }
}

private struct AccountBadge: View {
    var body: some View {
        let shape = RadiusRole.badge.shape
        Text("Account")
            .font(ThemeFont.make(12, weight: .medium))
            .foregroundStyle(Palette.ink2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background {
                shape.fill(Palette.barTrack)
            }
            .overlay {
                shape.strokeBorder(Palette.hairline, lineWidth: ThemeChrome.ruleWidth)
            }
            .fixedSize()
    }
}

private struct RemoteStatusLabel: View {
    let state: RemoteDeviceStatus.State
    let reasons: Set<RemoteDeviceStatus.PartialReason>

    var body: some View {
        switch state {
        case .ok:
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle")
                    .font(.system(size: 11.5, weight: .regular))
                    .accessibilityHidden(true)
                Text("Synced")
            }
            .font(ThemeFont.make(12, weight: .regular))
            .foregroundStyle(Palette.ink2)
            .accessibilityElement(children: .combine)
        case .stale:
            DataHoverPopover(width: 280) {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 11.5))
                        .accessibilityHidden(true)
                    Text("Synced")
                }
                .font(ThemeFont.make(12, weight: .regular))
                .foregroundStyle(Palette.ink3)
                .contentShape(Rectangle())
            } content: {
                DeviceSyncAgeHelp()
            }
            .accessibilityLabel(Text("Synced"))
        case .partial:
            let hasOnlyMinorGaps = !reasons.isEmpty && reasons.subtracting([.hourlyUnavailable, .sourceSkipped]).isEmpty
            let labelKey: LocalizedStringKey = hasOnlyMinorGaps ? "Synced" : "Partially synced"
            DataHoverPopover(width: 280) {
                HStack(spacing: 4) {
                    Text(labelKey)
                    Image(systemName: "info.circle")
                        .font(.system(size: 11.5))
                        .accessibilityHidden(true)
                }
                .font(ThemeFont.make(12, weight: .regular))
                .foregroundStyle(Palette.ink3)
                .contentShape(Rectangle())
            } content: {
                PartialDataHelp(reasons: reasons)
            }
            .accessibilityLabel(Text(labelKey))
        case .unavailable:
            HStack(spacing: 5) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Unavailable")
            }
            .font(ThemeFont.make(12, weight: .semibold))
            .foregroundStyle(Palette.healthFailed)
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - About

private struct BundledAboutResources: Sendable {
    let changelogText: String?
    let thirdPartyNoticesURL: URL?
}

private final class BundledAboutResourcesCache: @unchecked Sendable {
    static let shared = BundledAboutResourcesCache()

    private let lock = NSLock()
    private var cached: BundledAboutResources?

    nonisolated func cachedValue() -> BundledAboutResources? {
        lock.lock()
        defer { lock.unlock() }
        return cached
    }

    nonisolated func loadIfNeeded() -> BundledAboutResources {
        if let existing = cachedValue() {
            return existing
        }
        let changelogText: String? = if let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md") {
            try? String(contentsOf: url, encoding: .utf8)
        } else {
            nil
        }
        let noticesURL = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
        let loaded = BundledAboutResources(
            changelogText: changelogText,
            thirdPartyNoticesURL: noticesURL
        )
        lock.lock()
        defer { lock.unlock() }
        if let existing = cached {
            return existing
        }
        cached = loaded
        return loaded
    }
}

private struct AboutSettingsTab: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MainWindowRouter.self) private var router
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var cliStatus: CLIInstaller.Status = .notInstalled
    @State private var bundledChangelogText: String? = BundledAboutResourcesCache.shared.cachedValue()?.changelogText
    @State private var thirdPartyNoticesURL: URL? = BundledAboutResourcesCache.shared.cachedValue()?.thirdPartyNoticesURL
    @State private var installationMessage: String?
    @State private var installationFailed = false
    @State private var isWhatsNewExpanded = false
    @State private var cliStatusTask: Task<CLIInstaller.Status, Never>?
    @State private var cliStatusGeneration: UInt64 = 0
    @State private var bundledResourcesTask: Task<BundledAboutResources, Never>?

    private static let releasesURL = TokenTakenUpdates.releasesPageURL

    private static var systemPreferredLanguages: [String] {
        if let global = CFPreferencesCopyValue(
            "AppleLanguages" as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? [String], !global.isEmpty {
            return global
        }
        return Locale.preferredLanguages
    }

    private var updateChecker: UpdateChecker { TokenTakenUpdates.shared.checker }
    private var appUpdater: AppUpdater { TokenTakenUpdates.shared.updater }

    private var activeLanguageCode: String {
        switch settings.language {
        case .english:
            return "en"
        case .simplifiedChinese:
            return "zh-Hans"
        case .system:
            if settings.languageChangedThisSession {
                let preferred = Self.systemPreferredLanguages
                if let matched = Bundle.preferredLocalizations(
                    from: Bundle.main.localizations,
                    forPreferences: preferred
                ).first, !matched.isEmpty {
                    return matched
                }
                if let first = preferred.first, !first.isEmpty {
                    return first
                }
            }
            if let preferred = Bundle.main.preferredLocalizations.first, !preferred.isEmpty {
                return preferred
            }
            return Self.systemPreferredLanguages.first ?? "en"
        }
    }

    private var activeLocale: Locale {
        settings.language.locale ?? Locale(identifier: activeLanguageCode)
    }

    private var installedVersionText: String {
        if let release = updateChecker.currentVersion?.releaseVersionString {
            return release
        }
        let releaseVersion = (Bundle.main.object(forInfoDictionaryKey: "TokenTakenReleaseVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let releaseVersion, !releaseVersion.isEmpty, !releaseVersion.hasPrefix("$(") {
            return releaseVersion
        }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    private var fallbackVersion: String {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(installedVersionText) (\(build))"
    }

    private var versionText: String {
        updateChecker.currentVersion?.description ?? fallbackVersion
    }

    private var activeAvailableUpdate: AvailableUpdate? {
        switch (appUpdater.phase, updateChecker.state) {
        case (.ready(let ready), .available(let available)) where available.version > ready.version:
            return available
        case (.ready(let ready), _):
            return ready
        case (_, .available(let available)):
            return available
        default:
            return nil
        }
    }

    private var isUpdaterBusy: Bool {
        switch appUpdater.phase {
        case .downloading, .verifying, .installing:
            true
        case .idle, .ready, .failed:
            false
        }
    }

    private var isUpdaterFailed: Bool {
        if case .failed = appUpdater.phase { return true }
        return false
    }

    private func noticeMatchesInstalledVersion(_ notice: UpdateNotice) -> Bool {
        ReleaseNotesDigest.matchesInstalledVersion(
            notice.version,
            installed: updateChecker.currentVersion,
            fallbackVersionText: installedVersionText
        )
    }

    private var matchingJustUpdatedNotice: UpdateNotice? {
        guard let notice = appUpdater.justUpdated,
              noticeMatchesInstalledVersion(notice) else {
            return nil
        }
        return notice
    }

    private var persistedInstalledNotes: String? {
        if let stored = appUpdater.installedReleaseNotes,
           noticeMatchesInstalledVersion(stored),
           !stored.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return stored.notes
        }
        if let notice = matchingJustUpdatedNotice,
           !notice.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return notice.notes
        }
        return nil
    }

    private var currentVersionNotes: String {
        ReleaseNotesDigest.resolvedNotes(
            remoteNotes: persistedInstalledNotes,
            bundledChangelog: bundledChangelogText,
            versionText: installedVersionText,
            languageCode: activeLanguageCode
        ) ?? ""
    }

    private var availableUpdateNotes: String {
        ReleaseNotesDigest.selectedNotes(
            activeAvailableUpdate?.feed.notes,
            languageCode: activeLanguageCode
        ) ?? ""
    }

    var body: some View {
        @Bindable var settings = settings
        let availableUpdate = activeAvailableUpdate
        let currentNotes = currentVersionNotes
        let hasCurrentNotes = !currentNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let currentDigest = hasCurrentNotes ? ReleaseNotesDigest.parse(currentNotes) : ReleaseNotesDigest.parse("")
        let availableNotes = availableUpdate != nil ? availableUpdateNotes : ""
        let hasAvailableNotes = availableUpdate != nil && !availableNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let availableDigest = hasAvailableNotes ? ReleaseNotesDigest.parse(availableNotes) : ReleaseNotesDigest.parse("")

        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 14) {
                Image(nsImage: ThemeAppIcon.activeImage(choice: settings.appIconChoice, theme: settings.theme))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: "Token Taken")
                        .font(ThemeFont.make(16, weight: .semibold))
                        .foregroundStyle(Palette.ink1)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Local Agent token usage")
                            .font(ThemeFont.make(13, weight: .regular))
                            .foregroundStyle(Palette.ink2)
                        Text(verbatim: "·")
                            .font(ThemeFont.make(13, weight: .regular))
                            .foregroundStyle(Palette.ink3)
                            .accessibilityHidden(true)
                        Text(verbatim: versionText)
                            .font(ThemeFont.make(13, weight: .regular, numeric: true))
                            .foregroundStyle(Palette.ink2)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)

            // Card A: Standalone dismissible post-update banner independent of notes or newer updates.
            if let notice = matchingJustUpdatedNotice {
                justUpdatedBannerCard(notice: notice, digest: currentDigest, hasNotes: hasCurrentNotes)
            }

            // Card B: Standalone release notes card for an incoming available update.
            if let update = availableUpdate, hasAvailableNotes {
                availableUpdateNotesCard(update: update, notes: availableNotes, digest: availableDigest)
            }

            VStack(alignment: .leading, spacing: 10) {
                SettingsRowsGroup {
                    updateRow
                    if hasCurrentNotes {
                        whatsNewRow(notes: currentNotes, digest: currentDigest)
                    }
                    updateChannelRow
                    SettingsControlRow(
                        title: "Keep Token Taken up to date automatically",
                        help: "Checks for new versions every few hours and installs them quietly when you are not using the app. Turn off to check only when you click Check for Updates."
                    ) {
                        Toggle("Keep Token Taken up to date automatically", isOn: $settings.autoUpdateEnabled)
                            .labelsHidden()
                            .toggleStyle(GlassToggleStyle())
                            .accessibilityLabel(Text("Keep Token Taken up to date automatically"))
                    }
                }

                Text(UpdateChannel.comparisonFootnoteKey)
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            SettingsRowsGroup {
                AboutValueRow(label: "License", value: Text(verbatim: "MIT"))
                AboutValueRow(label: "Acknowledgements", value: Text(verbatim: "tokscale, TokenTracker, Token Monitor"))
                SettingsControlRow(title: "Open-source licenses") {
                    HStack(spacing: 0) {
                        secondaryActionButton("Third-party notices") {
                            if let thirdPartyNoticesURL {
                                NSWorkspace.shared.open(thirdPartyNoticesURL)
                            }
                        }
                        .disabled(thirdPartyNoticesURL == nil)
                    }
                    .accessibilityElement(children: .contain)
                }
                AboutValueRow(label: "Privacy", value: Text("Read-only local Agent logs, no content uploads, no telemetry"))
            }

            SettingsRowsGroup {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Command-Line Tool")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(Palette.ink1)
                        cliStatusLabel
                    }
                    Spacer(minLength: 12)
                    HStack(spacing: 8) {
                        secondaryActionButton("Install", action: install)
                        secondaryActionButton("Uninstall", action: uninstall)
                            .disabled(cliStatus == .notInstalled)
                    }
                }
                .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                .frame(minHeight: SettingsMetrics.rowMinHeight)

                if let installationMessage {
                    Text(installationMessage)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(installationFailed ? SourceHealth.State.failed.dotColor : Palette.ink2)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                        .frame(maxWidth: .infinity, minHeight: SettingsMetrics.rowMinHeight, alignment: .leading)
                }
            }
        }
        .onAppear {
            refreshCLIStatus()
            loadBundledResources()
            consumeExpandWhatsNewIfNeeded()
        }
        .onChange(of: router.expandWhatsNewOnAppear) { _, shouldExpand in
            if shouldExpand {
                consumeExpandWhatsNewIfNeeded()
            }
        }
        .onDisappear {
            cliStatusTask?.cancel()
            cliStatusTask = nil
            bundledResourcesTask?.cancel()
            bundledResourcesTask = nil
        }
    }

    private func consumeExpandWhatsNewIfNeeded() {
        guard router.expandWhatsNewOnAppear else { return }
        isWhatsNewExpanded = true
        router.expandWhatsNewOnAppear = false
    }

    private func justUpdatedBannerCard(
        notice: UpdateNotice,
        digest: ReleaseNotesDigest,
        hasNotes: Bool
    ) -> some View {
        let summary = hasNotes ? categorySummary(for: digest, locale: activeLocale) : nil
        return SettingsRowsGroup {
            HStack(spacing: 12) {
                ZStack {
                    RadiusRole.control.shape
                        .fill(Palette.settingsTileFill(highlighted: false))
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Palette.roleAccent)
                }
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Updated to \(notice.version)")
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.ink1)
                        .monospacedDigit()
                    if let summary {
                        Text(verbatim: summary)
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 12)

                HStack(spacing: 6) {
                    if hasNotes {
                        SettingsSecondaryButton("about.whatsNew.view") {
                            let expand = {
                                appUpdater.dismissJustUpdated()
                                isWhatsNewExpanded = true
                            }
                            if reduceMotion {
                                expand()
                            } else {
                                withAnimation(.easeInOut(duration: 0.18), expand)
                            }
                        }
                    }

                    Button {
                        appUpdater.dismissJustUpdated()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.ink2)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(Text("Dismiss"))
                    .accessibilityLabel(Text("Dismiss"))
                }
            }
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            .frame(minHeight: SettingsMetrics.rowMinHeight)
        }
    }

    private func availableUpdateNotesCard(
        update: AvailableUpdate,
        notes: String,
        digest: ReleaseNotesDigest
    ) -> some View {
        let summary = categorySummary(for: digest, locale: activeLocale)
        return SettingsRowsGroup {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("What's New in \(update.version.description)")
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.ink1)
                        .monospacedDigit()
                    if let summary {
                        Text(verbatim: summary)
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(Palette.ink2)
                    }
                }

                Spacer(minLength: 12)

                releaseNotesExternalLink("Release notes")
            }
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            .frame(minHeight: SettingsMetrics.rowMinHeight)

            Group {
                if digest.isStructuredOnly {
                    ReleaseNotesDigestView(digest: digest)
                } else {
                    fallbackReleaseNotes(notes)
                }
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func whatsNewRow(notes: String, digest: ReleaseNotesDigest) -> some View {
        let summary = categorySummary(for: digest, locale: activeLocale)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if reduceMotion {
                    isWhatsNewExpanded.toggle()
                } else {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isWhatsNewExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("What's New in \(installedVersionText)")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(Palette.ink1)
                            .monospacedDigit()
                        if let summary {
                            Text(verbatim: summary)
                                .font(SettingsType.rowDetail)
                                .foregroundStyle(Palette.ink2)
                        }
                    }

                    Spacer(minLength: 12)

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.ink3)
                        .rotationEffect(.degrees(isWhatsNewExpanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isWhatsNewExpanded)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                .frame(minHeight: SettingsMetrics.rowMinHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onKeyPress(.leftArrow) {
                guard isWhatsNewExpanded else { return .ignored }
                isWhatsNewExpanded = false
                return .handled
            }
            .onKeyPress(.rightArrow) {
                guard !isWhatsNewExpanded else { return .ignored }
                isWhatsNewExpanded = true
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("What's New in \(installedVersionText)"))
            .accessibilityValue(isWhatsNewExpanded ? Text("Expanded") : Text("Collapsed"))

            if isWhatsNewExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    if digest.isStructuredOnly {
                        ReleaseNotesDigestView(digest: digest)
                    } else {
                        fallbackReleaseNotes(notes)
                    }

                    releaseNotesExternalLink("All release notes")
                }
                .padding(.top, 2)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func releaseNotesExternalLink(_ title: LocalizedStringKey) -> some View {
        Link(destination: Self.releasesURL) {
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10.5, weight: .semibold))
                    .accessibilityHidden(true)
            }
            .font(SettingsType.rowDetail)
            .foregroundStyle(Palette.roleAccent)
        }
        .buttonStyle(.plain)
    }

    private func categorySummary(for digest: ReleaseNotesDigest, locale: Locale) -> String? {
        guard digest.isStructuredOnly else { return nil }
        var parts: [String] = []
        let newFeatures = digest.count(for: .newFeatures)
        if newFeatures > 0 {
            parts.append(
                newFeatures == 1
                    ? String(localized: "1 new feature", locale: locale)
                    : String(localized: "\(newFeatures) new features", locale: locale)
            )
        }
        let refinements = digest.count(for: .refinements)
        if refinements > 0 {
            parts.append(
                refinements == 1
                    ? String(localized: "1 refinement", locale: locale)
                    : String(localized: "\(refinements) refinements", locale: locale)
            )
        }
        let bugFixes = digest.count(for: .bugFixes)
        if bugFixes > 0 {
            parts.append(
                bugFixes == 1
                    ? String(localized: "1 fix", locale: locale)
                    : String(localized: "\(bugFixes) fixes", locale: locale)
            )
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var cliStatusLabel: some View {
        switch cliStatus {
        case .installed(let url):
            Text("Installed at \(url.path)")
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.ink2)
                .lineLimit(2)
                .truncationMode(.middle)
        case .broken(let url):
            HStack(spacing: 5) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .accessibilityHidden(true)
                Text("Broken link at \(url.path) — reinstall or uninstall to fix")
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .font(SettingsType.rowDetail)
            .foregroundStyle(Palette.healthWarn)
        case .notInstalled:
            Text("Not installed · Use token-taken in Terminal")
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.ink2)
        }
    }

    private var channelDetailText: String {
        settings.updateChannel.detail(
            runningVersion: updateChecker.currentVersion,
            locale: activeLocale
        )
    }

    private var updateChannelRow: some View {
        @Bindable var settings = settings
        let detailText = channelDetailText
        return HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Update channel")
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(Palette.ink1)
                Text(verbatim: detailText)
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityHidden(true)

            Spacer(minLength: 12)

            GlassMenuPicker("Update channel", selection: $settings.updateChannel) {
                Text(settings.updateChannel.titleKey)
            } options: {
                ForEach(UpdateChannel.allCases) { channel in
                    Text(channel.titleKey).tag(channel)
                }
            }
            .disabled(appUpdater.phase == .installing)
            .accessibilityLabel(Text("Update channel"))
            .accessibilityHint(Text(verbatim: detailText))
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }

    private var updateRow: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Version")
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(Palette.ink1)
                updateStateLabel
            }

            Spacer(minLength: 12)

            HStack(spacing: 8) {
                if case .ready(let ready) = appUpdater.phase {
                    if case .available(let update) = updateChecker.state,
                       update.version > ready.version,
                       !settings.autoUpdateEnabled {
                        secondaryActionButton("Update") {
                            appUpdater.prepare(update)
                        }
                    }
                    prominentActionButton("Restart to Update") {
                        appUpdater.installNowAndRelaunch()
                    }
                } else if case .available(let update) = updateChecker.state,
                          !settings.autoUpdateEnabled || isUpdaterFailed,
                          !isUpdaterBusy {
                    secondaryActionButton("Update") {
                        appUpdater.prepare(update)
                    }
                }

                secondaryActionButton("Check for Updates") {
                    Task { await updateChecker.checkNow() }
                }
                .disabled(updateChecker.isChecking || updateChecker.state == .unsupported || isUpdaterBusy)
            }
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
    }

    @ViewBuilder
    private var updateStateLabel: some View {
        if updateChecker.state == .checking {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(Palette.roleAccent)
                Text(verbatim: updateChecker.state.localizedMessage(locale: activeLocale) ?? "")
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.ink2)
            }
        } else {
            switch appUpdater.phase {
            case .downloading(let fraction):
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: appUpdater.phase.localizedMessage(locale: activeLocale) ?? "")
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.ink2)
                    ProgressView(value: min(max(fraction, 0), 1))
                        .controlSize(.small)
                        .tint(Palette.roleAccent)
                        .frame(maxWidth: 180)
                }
            case .verifying:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Palette.roleAccent)
                    Text(verbatim: appUpdater.phase.localizedMessage(locale: activeLocale) ?? "")
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.ink2)
                }
            case .installing:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Palette.roleAccent)
                    Text(verbatim: appUpdater.phase.localizedMessage(locale: activeLocale) ?? "")
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.ink2)
                }
            case .ready:
                Text(verbatim: appUpdater.phase.localizedMessage(locale: activeLocale) ?? "")
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.roleAccent)
                    .monospacedDigit()
            case .failed(let error):
                Text(verbatim: error.localizedMessage(locale: activeLocale))
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(SourceHealth.State.failed.dotColor)
                    .fixedSize(horizontal: false, vertical: true)
            case .idle:
                checkerStateLabel
            }
        }
    }

    @ViewBuilder
    private var checkerStateLabel: some View {
        switch updateChecker.state {
        case .idle, .checking:
            EmptyView()
        case .upToDate:
            VisibleMinuteTimeline(paused: updateChecker.lastCheckedAt == nil) { now in
                Group {
                    if let lastCheckedAt = updateChecker.lastCheckedAt {
                        if now.timeIntervalSince(lastCheckedAt) < 60 {
                            Text("Up to date · checked just now")
                        } else {
                            let relative = SettingsFormatting.relativeString(
                                for: lastCheckedAt,
                                relativeTo: now,
                                locale: activeLocale
                            )
                            Text("Up to date · checked \(relative)")
                        }
                    } else {
                        Text(verbatim: updateChecker.state.localizedMessage(locale: activeLocale) ?? "")
                    }
                }
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.ink2)
                .monospacedDigit()
            }
        case .available:
            Text(verbatim: updateChecker.state.localizedMessage(locale: activeLocale) ?? "")
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.roleAccent)
                .monospacedDigit()
        case .pendingDigest:
            Text(verbatim: updateChecker.state.localizedMessage(locale: activeLocale) ?? "")
                .font(SettingsType.rowDetail)
                .foregroundStyle(SourceHealth.State.failed.dotColor)
                .fixedSize(horizontal: false, vertical: true)
        case .failed(let error):
            Text(verbatim: error.localizedMessage(locale: activeLocale))
                .font(SettingsType.rowDetail)
                .foregroundStyle(SourceHealth.State.failed.dotColor)
                .fixedSize(horizontal: false, vertical: true)
        case .unsupported:
            Text(verbatim: updateChecker.state.localizedMessage(locale: activeLocale) ?? "")
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func fallbackReleaseNotes(_ notes: String) -> some View {
        var lines = notes.split(separator: "\n", omittingEmptySubsequences: false)
        if let heading = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
           lines[heading].trimmingCharacters(in: .whitespaces).hasPrefix("## Token Taken ") {
            lines.remove(at: heading)
        }
        while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty {
            lines.removeFirst()
        }

        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                let text = line.trimmingCharacters(in: .whitespaces)
                if text.hasPrefix("#### ") {
                    inlineReleaseText(String(text.dropFirst(5)))
                        .font(SettingsType.releaseHeading)
                        .foregroundStyle(Palette.ink1)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if text.hasPrefix("### ") {
                    inlineReleaseText(String(text.dropFirst(4)))
                        .font(SettingsType.releaseHeading)
                        .foregroundStyle(Palette.ink1)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if text.hasPrefix("## ") {
                    inlineReleaseText(String(text.dropFirst(3)))
                        .font(SettingsType.releaseHeading)
                        .foregroundStyle(Palette.ink1)
                        .padding(.top, index == 0 ? 0 : 6)
                } else if let bullet = fallbackBulletText(from: text) {
                    HStack(alignment: .top, spacing: 8) {
                        Circle()
                            .fill(Palette.ink3)
                            .frame(width: 4, height: 4)
                            .padding(.top, 7)
                            .accessibilityHidden(true)
                        inlineReleaseText(bullet)
                            .lineSpacing(3.5)
                    }
                } else if text.isEmpty {
                    Color.clear.frame(height: 4)
                } else {
                    inlineReleaseText(text)
                        .lineSpacing(3.5)
                }
            }
        }
        .font(SettingsType.releaseBody)
        .foregroundStyle(Palette.ink2)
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

    private func inlineReleaseText(_ source: String) -> Text {
        let attributed = (try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        )) ?? AttributedString(source)
        return Text(attributed)
    }

    private func secondaryActionButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        SettingsSecondaryButton(title, action: action)
    }

    private func prominentActionButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(SettingsProminentButtonStyle())
    }

    private func refreshCLIStatus() {
        cliStatusGeneration &+= 1
        let generation = cliStatusGeneration
        cliStatusTask?.cancel()
        let task = Task.detached(priority: .utility) {
            CLIInstaller.detectStatus()
        }
        cliStatusTask = task
        Task { @MainActor in
            let detected = await task.value
            guard !task.isCancelled, cliStatusGeneration == generation else { return }
            cliStatus = detected
        }
    }

    private func loadBundledResources() {
        if let cached = BundledAboutResourcesCache.shared.cachedValue() {
            bundledChangelogText = cached.changelogText
            thirdPartyNoticesURL = cached.thirdPartyNoticesURL
            return
        }
        bundledResourcesTask?.cancel()
        let task = Task.detached(priority: .utility) {
            BundledAboutResourcesCache.shared.loadIfNeeded()
        }
        bundledResourcesTask = task
        Task { @MainActor in
            let resources = await task.value
            guard !task.isCancelled else { return }
            bundledChangelogText = resources.changelogText
            thirdPartyNoticesURL = resources.thirdPartyNoticesURL
        }
    }

    private func install() {
        do {
            if let result = try CLIInstaller.install() {
                if let exportLine = result.exportPATHLine {
                    installationMessage = String(
                        localized: "Installed at \(result.destination.path)\nThis folder is not in PATH. Add to your shell profile:\n\(exportLine)"
                    )
                } else {
                    installationMessage = String(localized: "Installed at \(result.destination.path)")
                }
                installationFailed = false
                refreshCLIStatus()
            }
        } catch {
            installationMessage = error.localizedDescription
            installationFailed = true
            refreshCLIStatus()
        }
    }

    private func uninstall() {
        do {
            switch cliStatus {
            case .installed(let url), .broken(let url):
                if try CLIInstaller.uninstall(at: url) {
                    installationMessage = String(localized: "Removed \(url.path)")
                    installationFailed = false
                }
            case .notInstalled:
                break
            }
            refreshCLIStatus()
        } catch {
            installationMessage = error.localizedDescription
            installationFailed = true
            refreshCLIStatus()
        }
    }
}

private struct ReleaseNotesDigestView: View {
    let digest: ReleaseNotesDigest

    private static let categoryOrder: [ReleaseNoteCategory] = [
        .newFeatures,
        .refinements,
        .bugFixes,
    ]

    var body: some View {
        let visibleCategories = Self.categoryOrder.filter { !digest.bullets(for: $0).isEmpty }
        VStack(alignment: .leading, spacing: 14) {
            ForEach(visibleCategories, id: \.self) { category in
                let bullets = digest.bullets(for: category)
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(dotColor(for: category))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)

                        Text(titleKey(for: category))
                            .font(SettingsType.releaseHeading)
                            .foregroundStyle(Palette.ink1)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(bullets.enumerated()), id: \.offset) { _, bullet in
                            HStack(alignment: .top, spacing: 8) {
                                Circle()
                                    .fill(Palette.ink3)
                                    .frame(width: 4, height: 4)
                                    .padding(.top, 7)
                                    .accessibilityHidden(true)

                                inlineMarkdownText(bullet)
                                    .font(SettingsType.releaseBody)
                                    .foregroundStyle(Palette.ink2)
                                    .lineSpacing(3.5)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    .padding(.leading, 2)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func dotColor(for category: ReleaseNoteCategory) -> Color {
        switch category {
        case .newFeatures:
            Palette.roleAccent
        case .refinements:
            Palette.ink2
        case .bugFixes:
            Palette.healthOK
        }
    }

    private func titleKey(for category: ReleaseNoteCategory) -> LocalizedStringKey {
        switch category {
        case .newFeatures:
            "New features"
        case .refinements:
            "Refinements"
        case .bugFixes:
            "Bug fixes"
        }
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

private struct SettingsProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RadiusRole.control.shape
        configuration.label
            .font(SettingsType.control)
            .foregroundStyle(Palette.onAccent)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(
                shape.fill(Palette.roleAccent.opacity(configuration.isPressed ? 0.85 : 1))
            )
            .contentShape(shape)
    }
}

private struct AboutValueRow: View {
    let label: LocalizedStringKey
    let value: Text

    var body: some View {
        HStack(spacing: 16) {
            Text(label)
                .font(SettingsType.rowTitle)
                .foregroundStyle(Palette.ink1)
            Spacer(minLength: 12)
            value
                .font(SettingsType.rowValue)
                .foregroundStyle(Palette.ink2)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(minHeight: SettingsMetrics.rowMinHeight)
        .accessibilityElement(children: .combine)
    }
}
