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
    static var sectionHeader: Font { ThemeFont.make(16, weight: .semibold) }
    static var rowTitle: Font { ThemeFont.make(14, weight: .regular) }
    static var rowValue: Font { ThemeFont.make(13, weight: .regular, numeric: true) }
    static var rowDetail: Font { ThemeFont.make(12, weight: .regular) }
    static var control: Font { ThemeFont.make(13.5, weight: .medium) }
    static var caption: Font { ThemeFont.make(11, weight: .regular) }
}

private enum SettingsMetrics {
    static let sectionSpacing: CGFloat = 44
    static let sectionHeaderSpacing: CGFloat = 14
    static let rowLeading: CGFloat = 16
    static let rowTrailing: CGFloat = 10
    static let rowVerticalPadding: CGFloat = 11
    static let pageTopPadding: CGFloat = 56
    static let navCornerRadius: CGFloat = 7
    static let navRowHeight: CGFloat = 28
    static let navRowSpacing: CGFloat = 1
    static let navPitch: CGFloat = navRowHeight + navRowSpacing
    static let tickHeight: CGFloat = 2
    static let minorTickHeight: CGFloat = 1.5
}

/// The selected settings section on the themed window base; the tray carries the section list.
struct SettingsView: View {
    @Environment(MainWindowRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            sectionContent
                .frame(maxWidth: 680, alignment: .topLeading)
                .padding(.top, router.settingsSection == .hushwood ? 20 : SettingsMetrics.pageTopPadding)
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
        case .hushwood:
            HushwoodStudioPage()
        }
    }
}

/// Settings section list shown in the tray, with a way back to the dashboard.
struct SettingsSidebar: View {
    @Environment(MainWindowRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focusedSection: SettingsSection?
    @State private var hoveredIndex: Int?

    private var sections: [SettingsSection] { SettingsSection.menuSections }

    var body: some View {
        @Bindable var router = router
        VStack(alignment: .leading, spacing: 0) {
            SettingsBackRow {
                router.route = .dashboard
            }

            ZStack(alignment: .topLeading) {
                VStack(spacing: SettingsMetrics.navRowSpacing) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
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

                tickRail
                    .opacity(hoveredIndex == nil ? 0 : 1)
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: hoveredIndex)
            .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: router.settingsSection)
            .padding(.top, 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Settings"))

            Spacer(minLength: 16)

            SettingsHushwoodFooterButton(isSelected: router.settingsSection == .hushwood) {
                router.settingsSection = .hushwood
            }
            .focused($focusedSection, equals: .hushwood)
            .onKeyPress(.upArrow) {
                moveSelection(by: -1)
                return .handled
            }
        }
        .padding(.top, 16)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .onAppear { focusedSection = router.settingsSection }
    }

    private var tickRail: some View {
        let rowHeight = SettingsMetrics.navRowHeight
        let pitch = SettingsMetrics.navPitch
        return ZStack(alignment: .topLeading) {
            ForEach(Array(sections.enumerated()), id: \.element.id) { index, section in
                let isSelected = router.settingsSection == section
                let distance = hoveredIndex.map { abs($0 - index) }
                let isHovered = distance == 0
                let width: CGFloat = if isSelected {
                    14
                } else if isHovered {
                    11
                } else if distance == 1 {
                    9
                } else {
                    5.5
                }
                let fillColor: Color = if isSelected {
                    Palette.roleAccent
                } else if isHovered {
                    Palette.settingsPrimaryText.opacity(0.95)
                } else if distance == 1 {
                    Palette.settingsPrimaryText.opacity(0.52)
                } else {
                    Palette.settingsPrimaryText.opacity(0.28)
                }

                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(fillColor)
                    .frame(width: width, height: SettingsMetrics.tickHeight)
                    .offset(y: CGFloat(index) * pitch + (rowHeight - SettingsMetrics.tickHeight) / 2)

                if index < sections.count - 1 {
                    RoundedRectangle(cornerRadius: 0.75, style: .continuous)
                        .fill(Palette.settingsPrimaryText.opacity(0.16))
                        .frame(width: 3, height: SettingsMetrics.minorTickHeight)
                        .offset(
                            y: CGFloat(index) * pitch
                                + rowHeight
                                + (SettingsMetrics.navRowSpacing - SettingsMetrics.minorTickHeight) / 2
                        )
                }
            }
        }
        .padding(.leading, 2)
        .accessibilityHidden(true)
    }

    private func moveSelection(by offset: Int) {
        let sections = SettingsSection.menuSections
        guard !sections.isEmpty else { return }
        if let index = sections.firstIndex(of: router.settingsSection) {
            let newIndex = min(max(index + offset, 0), sections.count - 1)
            router.settingsSection = sections[newIndex]
            focusedSection = router.settingsSection
        } else if offset < 0, let last = sections.last {
            router.settingsSection = last
            focusedSection = last
        }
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
        let shape = RoundedRectangle(cornerRadius: SettingsMetrics.navCornerRadius, style: .continuous)
        Button(action: action) {
            HStack(spacing: 0) {
                SettingsBackMark()
                    .fill(isHovered ? Palette.settingsPrimaryText : Palette.settingsSecondaryText)
                    .frame(width: 7.8, height: 9.0)
                    .offset(x: (!reduceMotion && isHovered) ? -1.5 : 0)
                    .padding(.leading, 7.5)
                    .frame(width: 20, alignment: .leading)
                    .accessibilityHidden(true)

                Text("Overview")
                    .font(SettingsType.navStrong)
                    .foregroundStyle(isHovered ? Palette.settingsPrimaryText : Palette.settingsSecondaryText)
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.trailing, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 30)
            .background {
                shape.fill(isHovered ? Palette.settingsOverlay(0.06) : .clear)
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

    private var neighborScale: CGFloat {
        guard !reduceMotion, let distance = hoverDistance else { return 1 }
        switch distance {
        case 0: return 1.06
        case 1: return 1.02
        default: return 1
        }
    }

    private var neighborOffset: CGFloat {
        guard !reduceMotion, let distance = hoverDistance else { return 0 }
        switch distance {
        case 0: return 3.0
        case 1: return 1.0
        default: return 0
        }
    }

    private var backgroundFill: Color {
        if isSelected {
            return Palette.settingsOverlay(contrast == .increased ? 0.18 : 0.12)
        }
        if isHovered {
            return Palette.settingsOverlay(0.05)
        }
        return .clear
    }

    private var foregroundColor: Color {
        if isSelected || isHovered {
            return Palette.settingsPrimaryText
        }
        return Palette.settingsPrimaryText.opacity(0.88)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: SettingsMetrics.navCornerRadius, style: .continuous)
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
            .frame(height: SettingsMetrics.navRowHeight)
            .background {
                shape.fill(backgroundFill)
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: hoveredIndex)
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
            .fill(isOn ? Palette.onAccent : Palette.settingsSecondaryText.opacity(reduceTransparency ? 1 : 0.85))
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
                    .foregroundStyle(Palette.settingsPrimaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(Palette.settingsSecondaryText)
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
                .foregroundStyle(Palette.settingsSecondaryText)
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

private struct SettingsRowDivider: View {
    var body: some View {
        Divider()
            .padding(.leading, SettingsMetrics.rowLeading)
    }
}

private struct SettingsRowsGroup<Content: View>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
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
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .rotationEffect(.degrees(isSpinning ? 360 : 0))
                        .animation(
                            isSpinning
                                ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                                : (windowVisible ? .default : .linear(duration: 0)),
                            value: isSpinning
                        )
                        .accessibilityHidden(true)
                }

                Text(isRefreshing ? "Scanning…" : "Scan Now")
                    .font(SettingsType.control)
                    .foregroundStyle(Palette.settingsPrimaryText)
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
        .accessibilityLabel(Text(isRefreshing ? "Scanning…" : "Scan Now"))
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

private struct SettingsCapsuleSurface: ViewModifier {
    let reduceTransparency: Bool
    var interactive = false

    func body(content: Content) -> some View {
        let shape = Capsule(style: .continuous)
        if reduceTransparency {
            content
                .background { shape.fill(Palette.cardSurface) }
                .overlay { shape.strokeBorder(Palette.hairline, lineWidth: 1) }
                .contentShape(shape)
        } else {
            content
                .themedGlass(interactive ? .regular.interactive() : .regular, in: shape)
                .contentShape(shape)
        }
    }
}

private struct SettingsControlRow<Accessory: View>: View {
    let title: LocalizedStringKey
    var help: LocalizedStringKey?
    var showsTitle = true
    var appliesAccessoryAccessibility = true
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                if showsTitle {
                    Text(title)
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.settingsPrimaryText)
                }
                if let help {
                    Text(help)
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityHidden(true)
            Spacer(minLength: 12)
            if !appliesAccessoryAccessibility {
                accessory
            } else if let help {
                accessory
                    .accessibilityLabel(Text(title))
                    .accessibilityHint(Text(help))
            } else {
                accessory
                    .accessibilityLabel(Text(title))
            }
        }
        .padding(.leading, SettingsMetrics.rowLeading)
        .padding(.trailing, SettingsMetrics.rowTrailing)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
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
                .foregroundStyle(Palette.settingsPrimaryText)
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
    @State private var cliStatus: CLIInstaller.Status = .notInstalled
    @State private var installationMessage: String?
    @State private var installationFailed = false
    @State private var cliStatusTask: Task<CLIInstaller.Status, Never>?
    @State private var cliStatusGeneration: UInt64 = 0

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Language")

                SettingsRowsGroup {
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
                        SettingsRowDivider()

                        HStack(alignment: .center, spacing: 16) {
                            Text("Some text changes language after relaunch.")
                                .font(SettingsType.rowDetail)
                                .foregroundStyle(Palette.settingsSecondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 12)
                            SettingsSecondaryButton("Relaunch") { settings.relaunch() }
                        }
                        .padding(.leading, SettingsMetrics.rowLeading)
                        .padding(.trailing, SettingsMetrics.rowTrailing)
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                    }

                    SettingsRowDivider()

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

                    if settings.theme == .liquidGlass {
                        SettingsRowDivider()

                        SettingsControlRow(title: "View") {
                            LiquidViewPicker(selection: $settings.liquidView)
                        }

                        SettingsRowDivider()

                        SettingsControlRow(
                            title: "Transparency",
                            help: "How much shows through the window",
                            appliesAccessoryAccessibility: false
                        ) {
                            InterfaceTransparencySlider(value: $settings.interfaceTransparency)
                        }
                    }

                    SettingsRowDivider()

                    SettingsControlRow(
                        title: "Light or dark",
                        help: settings.appearance.title,
                        appliesAccessoryAccessibility: false
                    ) {
                        AppearanceSplitCircleButton(mode: $settings.appearance)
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
                        SettingsRowDivider()

                        Text(error)
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(SourceHealth.State.failed.dotColor)
                            .padding(.leading, SettingsMetrics.rowLeading)
                            .padding(.trailing, SettingsMetrics.rowTrailing)
                            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if settings.launchAtLoginNeedsApproval {
                        SettingsRowDivider()

                        HStack(alignment: .center, spacing: 16) {
                            Text("Allow Token Taken in System Settings › Login Items to finish.")
                                .font(SettingsType.rowDetail)
                                .foregroundStyle(Palette.settingsSecondaryText)
                            Spacer(minLength: 12)
                            SettingsSecondaryButton("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                        }
                        .padding(.leading, SettingsMetrics.rowLeading)
                        .padding(.trailing, SettingsMetrics.rowTrailing)
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                    }

                    SettingsRowDivider()

                    SettingsControlRow(
                        title: "Show in menu bar",
                        help: "When off, Token Taken stays in the Dock instead."
                    ) {
                        Toggle("Show in menu bar", isOn: $settings.showMenuBarItem)
                            .labelsHidden()
                            .toggleStyle(GlassToggleStyle())
                            .accessibilityLabel(Text("Show in menu bar"))
                    }

                    SettingsRowDivider()

                    VisibleMinuteTimeline(paused: model.lastUpdated == nil || refreshCoordinator?.isRefreshing == true) { now in
                        HStack(alignment: .center, spacing: 16) {
                            Text("Last updated")
                                .font(SettingsType.rowTitle)
                                .foregroundStyle(Palette.settingsPrimaryText)
                            Spacer(minLength: 12)
                            lastUpdatedText(now: now)
                                .font(SettingsType.rowValue)
                                .foregroundStyle(Palette.settingsSecondaryText)
                        }
                        .padding(.leading, SettingsMetrics.rowLeading)
                        .padding(.trailing, SettingsMetrics.rowTrailing)
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                        .accessibilityElement(children: .combine)
                    }

                    if let error = model.storageError {
                        SettingsRowDivider()

                        Text(error)
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(SourceHealth.State.failed.dotColor)
                            .padding(.leading, SettingsMetrics.rowLeading)
                            .padding(.trailing, SettingsMetrics.rowTrailing)
                            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }

            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Command-Line Tool")

                SettingsRowsGroup {
                    HStack(alignment: .center, spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "token-taken")
                                .font(SettingsType.rowTitle)
                                .foregroundStyle(Palette.settingsPrimaryText)
                            cliStatusLabel
                        }
                        Spacer(minLength: 12)
                        HStack(spacing: 8) {
                            SettingsSecondaryButton("Install", action: installCLI)
                            SettingsSecondaryButton("Uninstall", action: uninstallCLI)
                                .disabled(cliStatus == .notInstalled)
                        }
                    }
                    .padding(.leading, SettingsMetrics.rowLeading)
                    .padding(.trailing, SettingsMetrics.rowTrailing)
                    .padding(.vertical, SettingsMetrics.rowVerticalPadding)

                    if let installationMessage {
                        SettingsRowDivider()

                        Text(installationMessage)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(installationFailed ? SourceHealth.State.failed.dotColor : Palette.settingsSecondaryText)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, SettingsMetrics.rowLeading)
                            .padding(.trailing, SettingsMetrics.rowTrailing)
                            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .onAppear {
            settings.refreshLaunchAtLoginStatus()
            refreshCLIStatus()
        }
        .onDisappear {
            cliStatusTask?.cancel()
            cliStatusTask = nil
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

    @ViewBuilder
    private var cliStatusLabel: some View {
        switch cliStatus {
        case .installed(let url):
            Text("Installed at \(url.path)")
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.settingsSecondaryText)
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
                .foregroundStyle(Palette.settingsSecondaryText)
        }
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

    private func installCLI() {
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

    private func uninstallCLI() {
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

private struct AppearanceSplitCircleButton: View {
    @Binding var mode: AppAppearance

    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    private static let lightSwatch = Color(hex: "#FFFFFF")
    private static let darkSwatch = Color(hex: "#1E1E20")

    private var leftHalf: Color {
        switch mode {
        case .system, .light: Self.lightSwatch
        case .dark: Self.darkSwatch
        }
    }

    private var rightHalf: Color {
        switch mode {
        case .system, .dark: Self.darkSwatch
        case .light: Self.lightSwatch
        }
    }

    var body: some View {
        let shape = Circle()
        let usesSolidSurface = settings.theme == .field || reduceTransparency
        Button {
            if reduceMotion {
                mode = mode.next
            } else {
                withAnimation(.snappy(duration: 0.2)) {
                    mode = mode.next
                }
            }
        } label: {
            let core = HStack(spacing: 0) {
                leftHalf
                rightHalf
            }
            .frame(width: 16, height: 16)
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(0.22), lineWidth: 0.5)
            }
            .opacity(isHovering ? 1.0 : 0.92)
            .frame(width: 28, height: 28)

            if usesSolidSurface {
                core
                    .background { shape.fill(Palette.cardSurface) }
                    .overlay { shape.strokeBorder(Palette.hairline, lineWidth: 1) }
                    .contentShape(shape)
            } else {
                core
                    .themedGlass(.regular.interactive(), in: shape)
                    .contentShape(shape)
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            if reduceMotion {
                isHovering = hovering
            } else {
                withAnimation(.easeOut(duration: 0.1)) {
                    isHovering = hovering
                }
            }
        }
        .help(Text(mode.title))
        .accessibilityLabel(Text("Light or dark"))
        .accessibilityValue(Text(mode.title))
        .accessibilityHint(Text("Cycles Follow System, Light, and Dark"))
    }
}

private struct InterfaceTransparencySlider: View {
    @Binding var value: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var reduceTransparencyHelp: LocalizedStringKey {
        "Reduce Transparency is on in System Settings."
    }

    private var opacity: Double {
        min(max(1 - value, 0), 1)
    }

    private var stockOpacity: Double {
        1 - AppSettings.defaultInterfaceTransparency
    }

    private var opacityBinding: Binding<Double> {
        Binding(
            get: { opacity },
            set: { value = min(max(1 - $0, 0), 1) }
        )
    }

    private var isOffStock: Bool {
        !reduceTransparency && abs(opacity - stockOpacity) >= 0.005
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "circle.dotted")
                .font(.system(size: 12))
                .foregroundStyle(Palette.settingsSecondaryText)
                .help(reduceTransparency ? Text(reduceTransparencyHelp) : Text("Transparent"))
                .accessibilityHidden(true)
            Slider(value: opacityBinding, in: 0...1)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 140)
                .disabled(reduceTransparency)
                .help(reduceTransparency ? String(localized: "Reduce Transparency is on in System Settings.") : "")
                .accessibilityLabel(Text("Window opacity"))
                .accessibilityValue(Text(opacity, format: .percent.precision(.fractionLength(0))))
                .accessibilityHint(
                    reduceTransparency
                        ? Text(reduceTransparencyHelp)
                        : Text("Higher values make the window more solid")
                )
            Image(systemName: "circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Palette.settingsSecondaryText)
                .help(reduceTransparency ? Text(reduceTransparencyHelp) : Text("Solid"))
                .accessibilityHidden(true)
        }
        .overlay(alignment: .leading) {
            if isOffStock {
                Button {
                    if reduceMotion {
                        value = AppSettings.defaultInterfaceTransparency
                    } else {
                        withAnimation(.snappy(duration: 0.2)) {
                            value = AppSettings.defaultInterfaceTransparency
                        }
                    }
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Back to the stock look"))
                .accessibilityLabel(Text("Back to the stock look"))
                .offset(x: -28)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 6)))
            }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isOffStock)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Sources

private struct SourceLedgerEntry: Identifiable {
    let source: SourceInfo
    let memberHealths: [SourceHealth]
    let infoNote: LocalizedStringKey?

    var id: String { source.id }

    func resolvedHealth(now: Date) -> SourceHealth {
        let resolved = memberHealths.map { $0.markingStale(now: now) }
        if resolved.count == 1, resolved[0].sourceID == source.id {
            return resolved[0]
        }
        guard !resolved.isEmpty else {
            return SourceHealth(sourceID: source.id, state: .notInstalled)
        }
        let worstSeverity = resolved.map { Self.severity(of: $0.state) }.max() ?? 0
        let worstMembers = resolved.filter { Self.severity(of: $0.state) == worstSeverity }
        let worstState = worstMembers.first?.state ?? .ok
        let errorMessage = worstMembers
            .compactMap { member -> String? in
                guard let trimmed = member.errorMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !trimmed.isEmpty else {
                    return nil
                }
                return member.errorMessage
            }
            .first
        return SourceHealth(
            sourceID: source.id,
            lastAttempt: resolved.compactMap(\.lastAttempt).max(),
            lastSuccess: resolved.compactMap(\.lastSuccess).max(),
            recordCount: resolved.reduce(0) { $0 + $1.recordCount },
            errorMessage: errorMessage,
            skippedRecords: resolved.reduce(0) { $0 + $1.skippedRecords },
            state: worstState
        )
    }

    private static func severity(of state: SourceHealth.State) -> Int {
        switch state {
        case .failed: 3
        case .unavailable: 2
        case .stale: 1
        case .ok: 0
        case .notInstalled: -1
        }
    }
}

private struct SourcesSettingsTab: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsNotInstalled = false
    @State private var localMonthBySource: [String: Int64] = [:]
    @State private var detectedOnDiskSourceIDs: Set<String> = []
    @State private var localMonthReloadTask: Task<Void, Never>?
    @State private var localMonthReloadGeneration: UInt64 = 0
    @State private var detectedSourcesTask: Task<Set<String>, Never>?
    @State private var detectedSourcesGeneration: UInt64 = 0

    /// Account-scoped sources have no local usage log directory; their state comes from collection health.
    private nonisolated static let accountSourceIDs = SourceCatalog.accountSourceIDs

    private static let harnessGridColumns = [GridItem(.adaptive(minimum: 176), spacing: 12)]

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
    ]

    private var activeLocale: Locale {
        settings.language.locale ?? locale
    }

    var body: some View {
        let ledger = makeLedger()
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Installed data sources")

                SettingsRowsGroup {
                    VisibleMinuteTimeline { now in
                        VStack(alignment: .leading, spacing: 0) {
                            installedSummaryRow(installed: ledger.installed, now: now)

                            if !ledger.installed.isEmpty {
                                SettingsRowDivider()

                                LazyVGrid(
                                    columns: Self.harnessGridColumns,
                                    alignment: .leading,
                                    spacing: 6
                                ) {
                                    ForEach(ledger.installed) { entry in
                                        let health = entry.resolvedHealth(now: now)
                                        InstalledHarnessTile(
                                            entry: entry,
                                            health: health,
                                            monthTokens: localMonthBySource[entry.id] ?? 0,
                                            now: now,
                                            locale: activeLocale,
                                            errorMessage: visibleErrorMessage(for: health)
                                        )
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 10)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if !ledger.notInstalled.isEmpty {
                        SettingsRowDivider()
                        notInstalledRow(ledger.notInstalled)
                    }
                }

                Text("Data sources are detected automatically from local logs.")
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.settingsSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }

            if let override = settings.tokscalePathOverride, !override.isEmpty {
                VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                    SettingsGroupCaption(title: "Advanced")

                    SettingsRowsGroup {
                        SettingsControlRow(title: "tokscale path override") {
                            HStack(spacing: 10) {
                                Text(verbatim: override)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(Palette.settingsSecondaryText)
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

    private func installedSummaryRow(installed: [SourceLedgerEntry], now: Date) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Group {
                    if installed.isEmpty {
                        Text("No installed data sources found")
                    } else if installed.count == 1 {
                        Text("1 data source")
                    } else {
                        Text("\(installed.count) data sources")
                    }
                }
                .font(SettingsType.rowTitle)
                .foregroundStyle(Palette.settingsPrimaryText)
                .monospacedDigit()

                Text(verbatim: scanSummaryDetail(installed: installed, now: now))
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.settingsSecondaryText)
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 12)

            SettingsScanActionPill()
        }
        .padding(.leading, SettingsMetrics.rowLeading)
        .padding(.trailing, SettingsMetrics.rowTrailing)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
    }

    private func scanSummaryDetail(installed: [SourceLedgerEntry], now: Date) -> String {
        let base: String
        if let lastScan = model.lastUpdated {
            if now.timeIntervalSince(lastScan) < 60 {
                base = String(localized: "Last scanned just now", locale: activeLocale)
            } else {
                let relative = SettingsFormatting.relativeString(
                    for: lastScan,
                    relativeTo: now,
                    locale: activeLocale
                )
                base = String(localized: "Last scanned \(relative)", locale: activeLocale)
            }
        } else {
            base = String(localized: "Waiting for first scan", locale: activeLocale)
        }

        var failedCount = 0
        var unavailableCount = 0
        var staleCount = 0
        for entry in installed {
            switch entry.resolvedHealth(now: now).state {
            case .failed:
                failedCount += 1
            case .unavailable:
                unavailableCount += 1
            case .stale:
                staleCount += 1
            case .ok, .notInstalled:
                break
            }
        }

        var parts = [base]
        if failedCount > 0 {
            parts.append(String(localized: "\(failedCount) failed", locale: activeLocale))
        }
        if unavailableCount > 0 {
            parts.append(String(localized: "\(unavailableCount) unavailable", locale: activeLocale))
        }
        if staleCount > 0 {
            parts.append(String(localized: "\(staleCount) stale", locale: activeLocale))
        }
        return parts.joined(separator: " · ")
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
                    guard let summary = try? UsageAggregator(store: store, sourceGrouping: .presentation).summary(for: .month) else {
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
            (refreshCoordinator?.health ?? []).map { ($0.sourceID, Self.normalizedPresentationHealth($0)) },
            uniquingKeysWith: { first, _ in first }
        )
        var installed: [(order: Int, entry: SourceLedgerEntry)] = []
        var notInstalled: [SourceInfo] = []

        for (index, rawSource) in SourceCatalog.all.enumerated() {
            if SourcePresentation.isAliased(rawSource.id) { continue }
            let presentationName = SourcePresentation.displayName(for: rawSource.id, fallback: rawSource.name)
            let source = presentationName == rawSource.name
                ? rawSource
                : SourceInfo(id: rawSource.id, name: presentationName, colorHex: rawSource.colorHex)
            let memberIDs = SourcePresentation.orderedMemberIDs(for: source.id)
            var activeMemberHealths: [SourceHealth] = []
            for memberID in memberIDs {
                if let health = healthByID[memberID] {
                    if health.state != .notInstalled {
                        activeMemberHealths.append(health)
                    }
                } else if detectedOnDiskSourceIDs.contains(memberID) {
                    activeMemberHealths.append(SourceHealth(sourceID: memberID, state: .stale))
                }
            }
            if activeMemberHealths.isEmpty {
                notInstalled.append(source)
            } else {
                let infoNote: LocalizedStringKey? = memberIDs.count > 1
                    ? "Grok Build includes usage formerly shown as Cursor, read from this Mac's sign-in and deduplicated across your Macs."
                    : nil
                installed.append((index, SourceLedgerEntry(
                    source: source,
                    memberHealths: activeMemberHealths,
                    infoNote: infoNote
                )))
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

    private nonisolated static func normalizedPresentationHealth(_ health: SourceHealth) -> SourceHealth {
        if accountSourceIDs.contains(health.sourceID),
           health.state == .unavailable,
           health.recordCount == 0,
           health.lastSuccess == nil {
            var copy = health
            copy.state = .notInstalled
            copy.errorMessage = nil
            return copy
        }
        return health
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

    private func notInstalledRow(_ sources: [SourceInfo]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                showsNotInstalled.toggle()
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    Text("Not installed (\(sources.count))")
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.settingsPrimaryText)
                        .monospacedDigit()

                    Spacer(minLength: 12)

                    if !showsNotInstalled {
                        Text(verbatim: sources.map(\.name).joined(separator: " · "))
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(Palette.settingsTertiaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.settingsTertiaryText)
                        .rotationEffect(.degrees(showsNotInstalled ? 90 : 0))
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                }
                .padding(.leading, SettingsMetrics.rowLeading)
                .padding(.trailing, SettingsMetrics.rowTrailing)
                .padding(.vertical, SettingsMetrics.rowVerticalPadding)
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
                    columns: Self.harnessGridColumns,
                    alignment: .leading,
                    spacing: 6
                ) {
                    ForEach(sources) { source in
                        NotInstalledHarnessTile(source: source)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.top, 2)
                .padding(.bottom, 10)
            }
        }
    }
}

private struct InstalledHarnessTile: View {
    let entry: SourceLedgerEntry
    let health: SourceHealth
    let monthTokens: Int64
    let now: Date
    let locale: Locale
    let errorMessage: String?

    @State private var isHovered = false

    private var isUnhealthy: Bool {
        health.state == .failed || health.state == .unavailable || health.state == .stale
    }

    private var hasSkippedRecords: Bool {
        health.state == .ok && health.skippedRecords > 0
    }

    private var isDimmedIdle: Bool {
        !isUnhealthy && !hasSkippedRecords && monthTokens == 0
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        DataHoverPopover(width: 280) {
            HStack(spacing: 8) {
                SourceIcon(sourceID: entry.source.id, name: entry.source.name, size: 20)

                Text(verbatim: entry.source.name)
                    .font(ThemeFont.make(13, weight: .regular))
                    .foregroundStyle(isDimmedIdle ? Palette.settingsSecondaryText : Palette.settingsPrimaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 6)

                trailingIndicator
            }
            .opacity(isDimmedIdle ? 0.7 : 1.0)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
            .background {
                shape.fill(isHovered ? Palette.settingsOverlay(0.06) : .clear)
            }
            .contentShape(shape)
            .onHover { isHovered = $0 }
        } content: {
            popoverContent
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: entry.source.name))
        .accessibilityValue(Text(verbatim: accessibilityValueText))
        .accessibilityHint(Text("Press to show data source details"))
    }

    @ViewBuilder
    private var trailingIndicator: some View {
        switch health.state {
        case .failed:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.healthFailed)
                .accessibilityHidden(true)
        case .unavailable:
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.healthWarn)
                .accessibilityHidden(true)
        case .stale:
            Image(systemName: "clock")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(Palette.settingsTertiaryText)
                .accessibilityHidden(true)
        case .ok where health.skippedRecords > 0:
            Image(systemName: "info.circle")
                .font(.system(size: 12.5, weight: .regular))
                .foregroundStyle(Palette.settingsTertiaryText)
                .accessibilityHidden(true)
        case .ok where monthTokens > 0:
            Text(verbatim: TokenFormat.short(monthTokens))
                .font(ThemeFont.make(12, weight: .regular, numeric: true))
                .foregroundStyle(Palette.settingsSecondaryText)
                .lineLimit(1)
        case .ok, .notInstalled:
            EmptyView()
        }
    }

    private var popoverContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: entry.source.name)
                .font(ThemeFont.make(13, weight: .semibold))
                .foregroundStyle(Palette.settingsPrimaryText)

            if let infoNote = entry.infoNote {
                Text(infoNote)
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.settingsSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Group {
                if monthTokens > 0 {
                    Text("\(monthTokens.formatted(.number.locale(locale))) tokens")
                        .font(ThemeFont.make(12, weight: .regular, numeric: true))
                        .foregroundStyle(Palette.settingsSecondaryText)
                } else {
                    Text("No activity this month")
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.settingsSecondaryText)
                }
            }

            HStack(spacing: 8) {
                SourceHealthLabel(state: health.state)

                Group {
                    if let lastSuccess = health.lastSuccess {
                        if now.timeIntervalSince(lastSuccess) < 60 {
                            Text("Last synced just now")
                        } else {
                            let relative = SettingsFormatting.relativeString(
                                for: lastSuccess,
                                relativeTo: now,
                                locale: locale
                            )
                            Text("Last synced \(relative)")
                        }
                    } else {
                        Text("Waiting for first scan")
                    }
                }
                .font(SettingsType.rowDetail)
                .foregroundStyle(Palette.settingsTertiaryText)
                .monospacedDigit()
            }

            if hasSkippedRecords {
                PartialDataHelp(reasons: [.sourceSkipped])
            }

            if let errorMessage {
                Text(verbatim: errorMessage)
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(health.state == .failed ? Palette.healthFailed : Palette.healthWarn)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accessibilityValueText: String {
        let usagePart: String = if monthTokens > 0 {
            String(localized: "\(TokenFormat.spoken(monthTokens)) tokens", locale: locale)
        } else {
            String(localized: "No activity this month", locale: locale)
        }
        let statusPart = health.state.localizedTitle(locale: locale)
        return "\(usagePart), \(statusPart)"
    }
}

private struct NotInstalledHarnessTile: View {
    let source: SourceInfo
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        DataHoverPopover(width: 220) {
            HStack(spacing: 8) {
                SourceIcon(sourceID: source.id, name: source.name, size: 20)

                Text(verbatim: source.name)
                    .font(ThemeFont.make(13, weight: .regular))
                    .foregroundStyle(Palette.settingsPrimaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)
            }
            .opacity(0.45)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
            .background {
                shape.fill(isHovered ? Palette.settingsOverlay(0.06) : .clear)
            }
            .contentShape(shape)
            .onHover { isHovered = $0 }
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: source.name)
                    .font(ThemeFont.make(13, weight: .semibold))
                    .foregroundStyle(Palette.settingsPrimaryText)
                Text("Not installed")
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.settingsSecondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: source.name))
        .accessibilityValue(Text("Not installed"))
        .accessibilityHint(Text("Press to show data source details"))
    }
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

    func localizedTitle(locale: Locale) -> String {
        switch self {
        case .ok: String(localized: "Normal", locale: locale)
        case .stale: String(localized: "Pending refresh", locale: locale)
        case .unavailable: String(localized: "Temporarily unavailable", locale: locale)
        case .failed: String(localized: "Read failed", locale: locale)
        case .notInstalled: String(localized: "Not installed", locale: locale)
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
            Palette.settingsTertiaryText
        case .unavailable:
            Palette.healthWarn
        case .failed:
            Palette.healthFailed
        }
    }

    var textColor: Color {
        switch self {
        case .ok:
            Palette.settingsSecondaryText
        case .unavailable:
            Palette.healthWarn
        case .stale, .notInstalled:
            Palette.settingsTertiaryText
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSyncDetailsExpanded = false
    @State private var iCloudRootAvailable = true
    @State private var hasCheckedICloudRoot = false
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

    private struct CollapsedSyncSummary {
        enum Tone {
            case connected
            case pending
            case warning
        }

        let text: String
        let tone: Tone
    }

    private var activeLocale: Locale {
        settings.language.locale ?? locale
    }

    private var activeRemovalFailure: MobileReportRemovalFailure? {
        refreshCoordinator?.mobileReportRemovalFailure ?? model.mobileReportRemovalFailure
    }

    private var hasMobileReportRemovalFailure: Bool {
        activeRemovalFailure != nil
    }

    private var isSyncConfigured: Bool {
        switch settings.syncMode {
        case .off:
            false
        case .iCloud:
            true
        case .s3:
            settings.s3Config?.isComplete == true
        }
    }

    private var hasActiveSyncIssue: Bool {
        let mobileStatus = refreshCoordinator?.mobileReportStatus ?? .disabled
        let mobileFailed: Bool = if case .failed = mobileStatus { true } else { false }
        let mobileUnavailable: Bool = if case .unavailable = mobileStatus { true } else { false }
        switch settings.syncMode {
        case .off:
            return false
        case .iCloud:
            let iCloudUnavailable = refreshCoordinator?.iCloudAvailable == false || !iCloudRootAvailable
            return iCloudUnavailable || refreshCoordinator?.syncFailed == true || mobileFailed || mobileUnavailable
        case .s3:
            return refreshCoordinator?.syncFailed == true || s3FormError != nil || mobileFailed || mobileUnavailable
        }
    }

    private var shouldAutoExpandSyncDetails: Bool {
        guard settings.syncMode != .off else { return false }
        return !isSyncConfigured || isEditingS3 || hasActiveSyncIssue || hasMobileReportRemovalFailure
    }

    private var showsSyncDetails: Bool {
        if settings.syncMode != .off {
            return isSyncDetailsExpanded
        }
        return hasMobileReportRemovalFailure
    }

    private var syncRevealAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)
    }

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

    private var collapsedSyncSummary: CollapsedSyncSummary? {
        guard settings.syncMode != .off else { return nil }
        let mobileStatus = refreshCoordinator?.mobileReportStatus ?? .disabled
        let isMobilePublished: Bool = if case .published = mobileStatus { true } else { false }
        let isMobileFailed: Bool = if case .failed = mobileStatus { true } else { false }
        let isMobileUnavailable: Bool = if case .unavailable = mobileStatus { true } else { false }
        let hasRemovalIssue = hasMobileReportRemovalFailure
        let isRefreshing = refreshCoordinator?.isRefreshing == true
        let isConnectionConfirmed = refreshCoordinator?.hasConfirmedSyncConnection == true

        switch settings.syncMode {
        case .off:
            return nil

        case .iCloud:
            var parts = [String(localized: "iCloud Drive", locale: activeLocale)]
            let iCloudUnavailable = refreshCoordinator?.iCloudAvailable == false || (hasCheckedICloudRoot && !iCloudRootAvailable)
            let syncFailed = refreshCoordinator?.syncFailed == true
            let notSignedIn = isMobileUnavailable && refreshCoordinator?.iCloudSignedIn == false
            let tone: CollapsedSyncSummary.Tone
            if iCloudUnavailable || syncFailed || notSignedIn {
                parts.append(String(localized: "Unavailable", locale: activeLocale))
                tone = .warning
            } else if isMobileFailed {
                parts.append(String(localized: "Publish failed", locale: activeLocale))
                tone = .warning
            } else if isMobileUnavailable {
                if isRefreshing {
                    parts.append(String(localized: "Syncing…", locale: activeLocale))
                } else if isConnectionConfirmed && hasCheckedICloudRoot {
                    parts.append(String(localized: "Connected", locale: activeLocale))
                } else {
                    parts.append(String(localized: "Waiting to sync", locale: activeLocale))
                }
                parts.append(String(localized: "iPhone report unavailable", locale: activeLocale))
                tone = .warning
            } else if isRefreshing {
                parts.append(String(localized: "Syncing…", locale: activeLocale))
                tone = hasRemovalIssue ? .warning : .pending
            } else if isConnectionConfirmed && hasCheckedICloudRoot {
                parts.append(String(localized: "Connected", locale: activeLocale))
                tone = hasRemovalIssue ? .warning : .connected
            } else {
                parts.append(String(localized: "Waiting to sync", locale: activeLocale))
                tone = hasRemovalIssue ? .warning : .pending
            }
            if isMobilePublished {
                parts.append(String(localized: "iPhone report published", locale: activeLocale))
            }
            return CollapsedSyncSummary(text: parts.joined(separator: " · "), tone: tone)

        case .s3:
            guard let config = settings.s3Config, config.isComplete else {
                return CollapsedSyncSummary(
                    text: String(localized: "S3 sync is not configured on this Mac.", locale: activeLocale),
                    tone: .warning
                )
            }
            var parts: [String] = []
            let providerName = presetShortTitleString(config.preset)
            if config.preset == .custom {
                let summary = config.displaySummary
                parts.append(summary.isEmpty ? providerName : summary)
            } else if !config.bucket.isEmpty {
                parts.append("\(providerName) · \(config.bucket)")
            } else if !config.endpointHost.isEmpty {
                parts.append("\(providerName) · \(config.endpointHost)")
            } else {
                parts.append(providerName)
            }

            let syncFailed = refreshCoordinator?.syncFailed == true
            let hasFormError = s3FormError != nil
            let tone: CollapsedSyncSummary.Tone
            if syncFailed || hasFormError {
                parts.append(String(localized: "Connection failed", locale: activeLocale))
                tone = .warning
            } else if isMobileFailed {
                if isConnectionConfirmed {
                    parts.append(String(localized: "Connected", locale: activeLocale))
                }
                parts.append(String(localized: "Publish failed", locale: activeLocale))
                tone = .warning
            } else if isMobileUnavailable {
                if isConnectionConfirmed {
                    parts.append(String(localized: "Connected", locale: activeLocale))
                }
                parts.append(String(localized: "iPhone report unavailable", locale: activeLocale))
                tone = .warning
            } else if isRefreshing {
                parts.append(String(localized: "Syncing…", locale: activeLocale))
                tone = hasRemovalIssue ? .warning : .pending
            } else if isConnectionConfirmed {
                parts.append(String(localized: "Connected", locale: activeLocale))
                tone = hasRemovalIssue ? .warning : .connected
            } else {
                parts.append(String(localized: "Waiting to sync", locale: activeLocale))
                tone = hasRemovalIssue ? .warning : .pending
            }
            if isMobilePublished {
                parts.append(String(localized: "iPhone report published", locale: activeLocale))
            }
            return CollapsedSyncSummary(text: parts.joined(separator: " · "), tone: tone)
        }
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
        VStack(alignment: .leading, spacing: SettingsMetrics.sectionSpacing) {
            VStack(alignment: .leading, spacing: SettingsMetrics.sectionHeaderSpacing) {
                SettingsGroupCaption(title: "Sync")

                SettingsRowsGroup {
                    syncParentRow

                    SyncDetailsReveal(isExpanded: showsSyncDetails) {
                        if settings.syncMode == .iCloud {
                            if refreshCoordinator?.iCloudAvailable == false || !iCloudRootAvailable {
                                SettingsRowDivider()
                                syncWarningRow(Text("iCloud Drive is not available on this Mac."))
                            } else if refreshCoordinator?.syncFailed == true {
                                SettingsRowDivider()
                                syncWarningRow(Text("Unavailable"))
                            }

                            SettingsRowDivider()
                            iPhoneSyncStatusRow(for: .iCloud)
                        } else if settings.syncMode == .s3 {
                            if let config = settings.s3Config, !isEditingS3 {
                                SettingsRowDivider()
                                s3SummaryRow(config)
                                SettingsRowDivider()
                                s3PairingRow(config)
                            } else {
                                SettingsRowDivider()
                                s3QuickPairRow
                                SettingsRowDivider()
                                s3ProviderRow
                                SettingsRowDivider()
                                s3FieldRow("Endpoint") {
                                    TextField(
                                        "",
                                        text: $draftEndpoint,
                                        prompt: Text(verbatim: draftPreset.endpointPlaceholder)
                                    )
                                    .labelsHidden()
                                    .accessibilityLabel(Text("Endpoint"))
                                }
                                SettingsRowDivider()
                                s3FieldRow("Bucket") {
                                    TextField(
                                        "",
                                        text: $draftBucket,
                                        prompt: Text("Bucket name")
                                    )
                                    .labelsHidden()
                                    .accessibilityLabel(Text("Bucket"))
                                }
                                SettingsRowDivider()
                                s3FieldRow("Path prefix") {
                                    TextField(
                                        "",
                                        text: $draftPrefix,
                                        prompt: Text("Leave empty for bucket root")
                                    )
                                    .labelsHidden()
                                    .accessibilityLabel(Text("Path prefix"))
                                }
                                SettingsRowDivider()
                                s3FieldRow("Access Key ID") {
                                    TextField(
                                        "",
                                        text: $draftAccessKeyID,
                                        prompt: Text("Access Key ID")
                                    )
                                    .labelsHidden()
                                    .accessibilityLabel(Text("Access Key ID"))
                                }
                                SettingsRowDivider()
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
                                    SettingsRowDivider()
                                    s3FieldRow("Region") {
                                        TextField(
                                            "",
                                            text: $draftRegion,
                                            prompt: Text(verbatim: "us-east-1")
                                        )
                                        .labelsHidden()
                                        .accessibilityLabel(Text("Region"))
                                    }
                                    SettingsRowDivider()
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
                                SettingsRowDivider()
                                s3FormFooterRow
                            }

                            SettingsRowDivider()
                            iPhoneSyncStatusRow(for: .s3)
                        }

                        if let removalFailure = activeRemovalFailure {
                            SettingsRowDivider()
                            mobileReportRemovalFailureRow(removalFailure)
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
                            .foregroundStyle(Palette.settingsSecondaryText)
                            .padding(.leading, SettingsMetrics.rowLeading)
                            .padding(.trailing, SettingsMetrics.rowTrailing)
                            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if model.remoteMacs.isEmpty {
                    SettingsRowsGroup {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No other Macs yet")
                                .font(SettingsType.rowTitle)
                                .foregroundStyle(Palette.settingsSecondaryText)
                            Group {
                                if settings.syncMode == .s3 {
                                    Text("Other Macs appear here once Token Taken runs on them using the same S3 bucket.")
                                } else {
                                    Text("Other Macs appear here once Token Taken runs on them with iCloud sync on and the same Apple ID.")
                                }
                            }
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(Palette.settingsSecondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.leading, SettingsMetrics.rowLeading)
                        .padding(.trailing, SettingsMetrics.rowTrailing)
                        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    VisibleMinuteTimeline { now in
                        SettingsRowsGroup {
                            ForEach(Array(model.remoteMacs.enumerated()), id: \.element.deviceID) { index, device in
                                if index > 0 {
                                    SettingsRowDivider()
                                }
                                remoteRow(device, now: now)
                            }
                        }
                    }
                }

                if settings.syncEnabled, !model.remoteMacs.isEmpty {
                    Group {
                        if settings.syncMode == .s3 {
                            Text("Missing a Mac? Check that it is connected to the same S3 bucket.")
                        } else {
                            Text("Missing a Mac? Check that it uses the same Apple ID and has iCloud sync on.")
                        }
                    }
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.settingsSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                }
            }
        }
        .onAppear {
            refreshICloudRootAvailability()
            setSyncDetailsExpanded(shouldAutoExpandSyncDetails, animated: false)
        }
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
            setSyncDetailsExpanded(shouldAutoExpandSyncDetails)
        }
        .onChange(of: isSyncConfigured) { _, configured in
            if settings.syncMode != .off && !configured {
                setSyncDetailsExpanded(true)
            }
        }
        .onChange(of: isEditingS3) { _, editing in
            if editing {
                setSyncDetailsExpanded(true)
            }
        }
        .onChange(of: hasActiveSyncIssue) { _, hasIssue in
            if hasIssue {
                setSyncDetailsExpanded(true)
            }
        }
        .onChange(of: hasMobileReportRemovalFailure) { _, hasFailure in
            if hasFailure {
                setSyncDetailsExpanded(true)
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

    private var syncParentRow: some View {
        @Bindable var settings = settings
        let isCollapsible = settings.syncMode != .off
        let showSummary = isCollapsible && !isSyncDetailsExpanded
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Sync method")
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(Palette.settingsPrimaryText)

                if showSummary, let summary = collapsedSyncSummary {
                    let dotColor: Color = switch summary.tone {
                    case .connected:
                        Palette.healthOK
                    case .pending:
                        refreshCoordinator?.isRefreshing == true ? Palette.healthScan : Palette.ink3.opacity(0.6)
                    case .warning:
                        Palette.healthWarn
                    }
                    HStack(alignment: .center, spacing: 6) {
                        Circle()
                            .fill(dotColor)
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(verbatim: summary.text)
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(summary.tone == .warning ? Palette.healthWarn : Palette.settingsSecondaryText)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else if let help = syncMethodHelp {
                    Text(help)
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                if isCollapsible {
                    toggleSyncDetails()
                }
            }
            .accessibilityElement(children: .combine)

            HStack(spacing: 6) {
                GlassMenuPicker("Sync method", selection: $settings.syncMode) {
                    Text(syncModeTitle(settings.syncMode))
                } options: {
                    Text("Off").tag(SyncMode.off)
                    Text("iCloud Drive").tag(SyncMode.iCloud)
                    Text("S3 object storage").tag(SyncMode.s3)
                }

                if isCollapsible {
                    SyncDisclosureButton(
                        isExpanded: isSyncDetailsExpanded,
                        action: toggleSyncDetails
                    )
                }
            }
        }
        .padding(.leading, SettingsMetrics.rowLeading)
        .padding(.trailing, SettingsMetrics.rowTrailing)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
    }

    private func setSyncDetailsExpanded(_ expanded: Bool, animated: Bool = true) {
        guard isSyncDetailsExpanded != expanded else { return }
        if !expanded {
            isShowingQRPopover = false
        }
        if animated, let animation = syncRevealAnimation {
            withAnimation(animation) {
                isSyncDetailsExpanded = expanded
            }
        } else {
            isSyncDetailsExpanded = expanded
        }
    }

    private func toggleSyncDetails() {
        guard settings.syncMode != .off else { return }
        setSyncDetailsExpanded(!isSyncDetailsExpanded)
    }

    // MARK: - iPhone sync status row

    private func iPhoneSyncStatusRow(for mode: SyncMode) -> some View {
        let mobileStatus = refreshCoordinator?.mobileReportStatus ?? .disabled
        let isPublished: Bool = if case .published = mobileStatus { true } else { false }
        let descriptionKey: LocalizedStringKey = mode == .s3
            ? "Aggregate reports are automatically published to your S3 bucket for Token Taken on iPhone."
            : "Aggregate reports are automatically published to iCloud for Token Taken on iPhone."

        return VisibleMinuteTimeline(paused: !isPublished) { now in
            VStack(alignment: .leading, spacing: 3) {
                Text("iPhone sync")
                    .font(SettingsType.rowTitle)
                    .foregroundStyle(Palette.settingsPrimaryText)
                Text(descriptionKey)
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.settingsSecondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                mobileReportStatusInline(mobileStatus, mode: mode, now: now)
            }
            .padding(.leading, SettingsMetrics.rowLeading)
            .padding(.trailing, SettingsMetrics.rowTrailing)
            .padding(.vertical, SettingsMetrics.rowVerticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder
    private func mobileReportStatusInline(
        _ status: MobileReportPublishStatus,
        mode: SyncMode,
        now: Date
    ) -> some View {
        switch status {
        case .unavailable:
            if mode == .s3 {
                inlineStatusText(Text("Configure S3 sync above to publish to your bucket"), isWarning: true)
            } else if refreshCoordinator?.iCloudSignedIn == false {
                inlineStatusText(Text("Sign in to iCloud on this Mac to publish"), isWarning: true)
            } else {
                // Debug builds ship empty entitlements, so no container exists and nothing can be published.
                inlineStatusText(Text("iCloud container unavailable in this build"), isWarning: true)
            }
        case .failed(let message):
            if mode == .s3, !message.isEmpty {
                inlineStatusText(Text("Publish failed · \(message)"), isWarning: true)
            } else {
                inlineStatusText(Text("Publish failed"), isWarning: true)
            }
        case .published(let date):
            if now.timeIntervalSince(date) < 60 {
                inlineStatusText(Text("Last published just now"), isWarning: false)
            } else {
                let relative = SettingsFormatting.relativeString(
                    for: date,
                    relativeTo: now,
                    locale: settings.language.locale ?? locale
                )
                inlineStatusText(Text("Last published \(relative)"), isWarning: false)
            }
        case .disabled:
            inlineStatusText(Text("Not published yet"), isWarning: false)
        }
    }

    private func inlineStatusText(_ text: Text, isWarning: Bool) -> some View {
        HStack(spacing: 6) {
            if isWarning {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Palette.healthWarn)
                    .accessibilityHidden(true)
            }
            text
                .font(SettingsType.rowDetail)
                .foregroundStyle(isWarning ? Palette.healthWarn : Palette.settingsTertiaryText)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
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
        HStack(alignment: .center, spacing: 16) {
            Text(label)
                .font(SettingsType.rowTitle)
                .foregroundStyle(Palette.settingsPrimaryText)
                .frame(width: 140, alignment: .leading)
                .accessibilityHidden(true)

            field()
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Palette.settingsPrimaryText)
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
        .padding(.leading, SettingsMetrics.rowLeading)
        .padding(.trailing, SettingsMetrics.rowTrailing)
        .padding(.vertical, 9)
    }

    private var s3FormFooterRow: some View {
        let canVerify = !isProbingS3 && draftS3Config.isComplete
        return HStack(alignment: .center, spacing: 12) {
            if isProbingS3 {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Palette.roleAccent)
                    Text("Verifying connection…")
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.settingsSecondaryText)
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
        .padding(.leading, SettingsMetrics.rowLeading)
        .padding(.trailing, SettingsMetrics.rowTrailing)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
    }

    private func s3SummaryRow(_ config: S3SyncConfig) -> some View {
        let hasError = refreshCoordinator?.syncFailed == true
        let isRefreshing = refreshCoordinator?.isRefreshing == true
        let statusTitle: LocalizedStringKey = hasError ? "Connection failed" : (isRefreshing ? "Syncing…" : "Connected")
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(presetShortTitle(config.preset))
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.settingsPrimaryText)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(hasError ? Palette.healthWarn : (isRefreshing ? Palette.healthScan : Palette.healthOK))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                        Text(statusTitle)
                            .font(ThemeFont.make(12, weight: .medium))
                            .foregroundStyle(hasError ? Palette.healthWarn : Palette.settingsSecondaryText)
                    }
                }

                Text(verbatim: config.displaySummary)
                    .font(SettingsType.rowDetail)
                    .foregroundStyle(Palette.settingsSecondaryText)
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
        .padding(.leading, SettingsMetrics.rowLeading)
        .padding(.trailing, SettingsMetrics.rowTrailing)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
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
        .padding(.leading, SettingsMetrics.rowLeading)
        .padding(.trailing, SettingsMetrics.rowTrailing)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func presetShortTitleString(_ preset: S3ProviderPreset) -> String {
        switch preset {
        case .cloudflareR2: String(localized: "Cloudflare R2", locale: activeLocale)
        case .aliyunOSS: String(localized: "Aliyun OSS", locale: activeLocale)
        case .tencentCOS: String(localized: "Tencent COS", locale: activeLocale)
        case .backblazeB2: String(localized: "Backblaze B2", locale: activeLocale)
        case .custom: String(localized: "Custom S3", locale: activeLocale)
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
            hasCheckedICloudRoot = true
        }
    }

    private func remoteRow(_ device: RemoteDeviceStatus, now: Date) -> some View {
        let isAccount = model.deviceKind(for: device.deviceID) == .account
        let state = device.presentationState(now: now)
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    (device.displayName == device.deviceID ? Text("Unknown Mac") : Text(verbatim: device.displayName))
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.settingsPrimaryText)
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
                    .foregroundStyle(Palette.settingsSecondaryText)
                    .monospacedDigit()
                }
            }
            Spacer(minLength: 12)
            RemoteStatusLabel(state: state, reasons: device.partialReasons)
        }
        .padding(.leading, SettingsMetrics.rowLeading)
        .padding(.trailing, SettingsMetrics.rowTrailing)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .accessibilityElement(children: state == .partial || state == .stale ? .contain : .combine)
    }

    @ViewBuilder
    private func mobileReportRemovalFailureRow(_ failure: MobileReportRemovalFailure) -> some View {
        switch failure {
        case .iCloudUnavailable:
            statusLine(Text("Could not remove the iPhone report · iCloud is unavailable"), isWarning: true)
        case .failed(let message):
            if message.isEmpty {
                statusLine(Text("Could not remove the iPhone report"), isWarning: true)
            } else {
                statusLine(Text("Could not remove the iPhone report · \(message)"), isWarning: true)
            }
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
                .foregroundStyle(isWarning ? Palette.healthWarn : Palette.settingsSecondaryText)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.leading, SettingsMetrics.rowLeading)
        .padding(.trailing, SettingsMetrics.rowTrailing)
        .padding(.vertical, SettingsMetrics.rowVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct SyncDisclosureButton: View {
    let isExpanded: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isHovered ? Palette.settingsPrimaryText : Palette.settingsSecondaryText)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .animation(
                    reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.82),
                    value: isExpanded
                )
                .frame(width: 28, height: 28)
                .background {
                    shape.fill(isHovered ? Palette.settingsOverlay(0.07) : .clear)
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(Text(isExpanded ? "Hide sync details" : "Show sync details"))
        .accessibilityLabel(Text(isExpanded ? "Hide sync details" : "Show sync details"))
    }
}

private struct SyncDetailsReveal<Content: View>: View {
    let isExpanded: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isExpanded {
                VStack(alignment: .leading, spacing: 0) {
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(
                    reduceMotion
                        ? .opacity
                        : .opacity.combined(with: .move(edge: .top))
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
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
                .foregroundStyle(Palette.settingsSecondaryText)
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
            .foregroundStyle(Palette.settingsSecondaryText)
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
            .foregroundStyle(Palette.settingsSecondaryText)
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
                .foregroundStyle(Palette.settingsTertiaryText)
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
                .foregroundStyle(Palette.settingsTertiaryText)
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

private enum AboutVersionHelper {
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

    @MainActor
    static func activeLanguageCode(for settings: AppSettings) -> String {
        switch settings.language {
        case .english:
            return "en"
        case .simplifiedChinese:
            return "zh-Hans"
        case .system:
            if settings.languageChangedThisSession {
                let preferred = systemPreferredLanguages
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
            return systemPreferredLanguages.first ?? "en"
        }
    }

    @MainActor
    static func activeLocale(for settings: AppSettings) -> Locale {
        settings.language.locale ?? Locale(identifier: activeLanguageCode(for: settings))
    }

    @MainActor
    static func installedVersionText(checker: UpdateChecker) -> String {
        if let release = checker.currentVersion?.releaseVersionString {
            return release
        }
        let releaseVersion = (Bundle.main.object(forInfoDictionaryKey: "TokenTakenReleaseVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let releaseVersion, !releaseVersion.isEmpty, !releaseVersion.hasPrefix("$(") {
            return releaseVersion
        }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
    }

    @MainActor
    static func installedBuildText(checker: UpdateChecker) -> String {
        if let current = checker.currentVersion {
            return String(current.build)
        }
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }
}

private struct BundledAboutResources: Sendable {
    let changelogText: String?
    let thirdPartyNoticesText: String?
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
        let thirdPartyNoticesText: String? = if let url = Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md") {
            try? String(contentsOf: url, encoding: .utf8)
        } else {
            nil
        }
        let loaded = BundledAboutResources(
            changelogText: changelogText,
            thirdPartyNoticesText: thirdPartyNoticesText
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

private struct ThirdPartyNoticesSheet: View {
    let noticesText: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                Text("Third-party notices")
                    .font(SettingsType.sectionHeader)
                    .foregroundStyle(Palette.settingsPrimaryText)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 12)

                SettingsSecondaryButton("Close") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .help(Text("Close (Esc)"))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ThirdPartyNoticesTextView(text: noticesText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 620, height: 480)
        .background(Palette.solid)
    }
}

private struct ThirdPartyNoticesTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.isRichText = false
            textView.importsGraphics = false
            textView.drawsBackground = false
            textView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
            textView.textColor = NSColor.secondaryLabelColor
            textView.textContainerInset = NSSize(width: 18, height: 14)
            textView.textContainer?.lineFragmentPadding = 0
            textView.string = text
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.string != text {
            textView.string = text
        }
    }
}

// MARK: - AboutTab (Colophon)

private struct AboutSettingsTab: View {
    @Environment(AppSettings.self) private var settings
    @Environment(MainWindowRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTotemHovering = false
    @State private var isReleaseNotesExpanded = false
    @State private var showingInstalledNotes = false
    @State private var isPreferencesExpanded = false
    @State private var isLicensePrivacyExpanded = false
    @State private var thirdPartyNoticesText: String? = BundledAboutResourcesCache.shared.cachedValue()?.thirdPartyNoticesText
    @State private var isShowingThirdPartyNotices = false
    @State private var bundledChangelogText: String? = BundledAboutResourcesCache.shared.cachedValue()?.changelogText
    @State private var bundledResourcesTask: Task<BundledAboutResources, Never>?

    private static let releasesURL = TokenTakenUpdates.releasesPageURL

    private var updateChecker: UpdateChecker { TokenTakenUpdates.shared.checker }
    private var appUpdater: AppUpdater { TokenTakenUpdates.shared.updater }

    private var activeLanguageCode: String {
        AboutVersionHelper.activeLanguageCode(for: settings)
    }

    private var activeLocale: Locale {
        AboutVersionHelper.activeLocale(for: settings)
    }

    private var installedVersionText: String {
        AboutVersionHelper.installedVersionText(checker: updateChecker)
    }

    private var installedBuildText: String {
        AboutVersionHelper.installedBuildText(checker: updateChecker)
    }

    private var toggleAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.84)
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

    private var readyUpdate: AvailableUpdate? {
        guard case .ready(let ready) = appUpdater.phase else { return nil }
        return ready
    }

    private var newerAvailableUpdate: AvailableUpdate? {
        guard case .available(let available) = updateChecker.state else { return nil }
        if let ready = readyUpdate, available.version <= ready.version {
            return nil
        }
        return available
    }

    private var isUpdaterBusy: Bool {
        switch appUpdater.phase {
        case .downloading, .verifying, .installing:
            true
        case .idle, .ready, .failed:
            false
        }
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

    private var isDisplayingInstalledNotes: Bool {
        let hasCurrent = !currentVersionNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAvailable = activeAvailableUpdate != nil
            && !availableUpdateNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasCurrent && (!hasAvailable || showingInstalledNotes)
    }

    var body: some View {
        let availableUpdate = activeAvailableUpdate
        let currentNotes = currentVersionNotes
        let hasCurrentNotes = !currentNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let currentDigest = hasCurrentNotes ? ReleaseNotesDigest.parse(currentNotes) : ReleaseNotesDigest(sections: [])
        let availableNotes = availableUpdate != nil ? availableUpdateNotes : ""
        let hasAvailableNotes = availableUpdate != nil && !availableNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let availableDigest = hasAvailableNotes ? ReleaseNotesDigest.parse(availableNotes) : ReleaseNotesDigest(sections: [])

        VStack(alignment: .leading, spacing: 0) {
            colophonHeaderSection

            VStack(alignment: .leading, spacing: 10) {
                if hasCurrentNotes || hasAvailableNotes {
                    releaseNotesTray(
                        availableUpdate: availableUpdate,
                        currentNotes: currentNotes,
                        hasCurrentNotes: hasCurrentNotes,
                        currentDigest: currentDigest,
                        availableNotes: availableNotes,
                        hasAvailableNotes: hasAvailableNotes,
                        availableDigest: availableDigest
                    )
                }

                updatePreferencesTray

                licensePrivacyTray
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .sheet(isPresented: $isShowingThirdPartyNotices) {
            ThirdPartyNoticesSheet(noticesText: thirdPartyNoticesText ?? "")
        }
        .onAppear {
            loadBundledResources()
            if router.expandWhatsNewOnAppear {
                showingInstalledNotes = true
                isReleaseNotesExpanded = true
                router.expandWhatsNewOnAppear = false
            } else if activeAvailableUpdate != nil || matchingJustUpdatedNotice != nil {
                isReleaseNotesExpanded = true
            }
        }
        .onChange(of: router.expandWhatsNewOnAppear) { _, shouldExpand in
            guard shouldExpand else { return }
            if let toggleAnimation {
                withAnimation(toggleAnimation) {
                    showingInstalledNotes = true
                    isReleaseNotesExpanded = true
                }
            } else {
                showingInstalledNotes = true
                isReleaseNotesExpanded = true
            }
            router.expandWhatsNewOnAppear = false
        }
        .onChange(of: activeAvailableUpdate?.version) { _, version in
            if version != nil {
                if let toggleAnimation {
                    withAnimation(toggleAnimation) {
                        isReleaseNotesExpanded = true
                    }
                } else {
                    isReleaseNotesExpanded = true
                }
            } else {
                showingInstalledNotes = false
            }
        }
        .onDisappear {
            bundledResourcesTask?.cancel()
            bundledResourcesTask = nil
            if isReleaseNotesExpanded && isDisplayingInstalledNotes && matchingJustUpdatedNotice != nil {
                appUpdater.dismissJustUpdated()
            }
        }
    }

    // MARK: - Layer 1: Cardless Colophon Identity & Unified Live Update Header

    private var colophonHeaderSection: some View {
        HStack(alignment: .center, spacing: 16) {
            ColophonTotem(
                monochromeAsset: "FamilyTotemTokenTaken",
                colorAsset: "FamilyTotemTokenTakenGlaze",
                size: 58,
                isHovering: isTotemHovering
            )
            .onHover { hovering in
                guard isTotemHovering != hovering else { return }
                isTotemHovering = hovering
            }

            VStack(alignment: .leading, spacing: 5) {
                identityTitleRow
                liveStatusLine
            }

            Spacer(minLength: 12)

            actionSlot
        }
        .padding(.bottom, 22)
    }

    private var identityTitleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: "Token Taken")
                .font(ThemeFont.make(20, weight: .semibold))
                .foregroundStyle(Palette.settingsPrimaryText)
            Text(verbatim: installedVersionText)
                .font(ThemeFont.make(14, weight: .regular, numeric: true))
                .monospacedDigit()
                .foregroundStyle(Palette.settingsSecondaryText)
            Text(verbatim: "(\(installedBuildText))")
                .font(ThemeFont.make(13, weight: .regular, numeric: true))
                .monospacedDigit()
                .foregroundStyle(Palette.settingsTertiaryText)
            if settings.updateChannel != .stable {
                Text(verbatim: "·")
                    .font(ThemeFont.make(13, weight: .regular))
                    .foregroundStyle(Palette.settingsTertiaryText)
                    .accessibilityHidden(true)
                Text(settings.updateChannel.titleKey)
                    .font(ThemeFont.make(13, weight: .regular))
                    .foregroundStyle(Palette.settingsTertiaryText)
            }
        }
        .lineLimit(1)
    }

    @ViewBuilder
    private var liveStatusLine: some View {
        Group {
            if case .downloading(let fraction) = appUpdater.phase {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: appUpdater.phase.localizedMessage(locale: activeLocale)
                        ?? String(localized: "Downloading update…", locale: activeLocale))
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .lineLimit(1)
                    AboutSlimProgressBar(fraction: fraction)
                        .frame(maxWidth: 180)
                }
            } else if appUpdater.phase == .verifying || appUpdater.phase == .installing {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Palette.roleAccent)
                    Text(verbatim: appUpdater.phase.localizedMessage(locale: activeLocale) ?? "")
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .lineLimit(1)
                }
            } else if let ready = readyUpdate, newerAvailableUpdate == nil {
                statusDotLine(
                    color: Palette.healthOK,
                    text: String(localized: "Version \(ready.version.description) is ready to install", locale: activeLocale)
                )
            } else if updateChecker.state == .checking {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Palette.roleAccent)
                    Text("Checking for updates…")
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .lineLimit(1)
                }
            } else if case .failed(let error) = appUpdater.phase {
                statusDotLine(
                    color: Palette.healthFailed,
                    text: error.localizedMessage(locale: activeLocale),
                    lineLimit: 2
                )
            } else if case .failed(let error) = updateChecker.state {
                statusDotLine(
                    color: Palette.healthFailed,
                    text: error.localizedMessage(locale: activeLocale),
                    lineLimit: 2
                )
            } else if case .pendingDigest = updateChecker.state {
                statusDotLine(
                    color: Palette.healthWarn,
                    text: updateChecker.state.localizedMessage(locale: activeLocale) ?? "",
                    lineLimit: 2
                )
            } else if let update = activeAvailableUpdate {
                statusDotLine(
                    color: Palette.roleAccent,
                    text: availableUpdateStatusText(for: update)
                )
            } else if updateChecker.state == .unsupported {
                Text(verbatim: updateChecker.state.localizedMessage(locale: activeLocale)
                    ?? String(localized: "Updates are disabled in development builds", locale: activeLocale))
                    .foregroundStyle(Palette.settingsSecondaryText)
                    .lineLimit(1)
            } else if let notice = matchingJustUpdatedNotice {
                statusDotLine(
                    color: Palette.healthOK,
                    text: String(localized: "Updated to \(notice.version)", locale: activeLocale)
                )
            } else if updateChecker.state == .upToDate {
                if let lastCheckedAt = updateChecker.lastCheckedAt {
                    VisibleMinuteTimeline(paused: false) { now in
                        let checkedText = checkedRelativeText(for: lastCheckedAt, relativeTo: now)
                        let upToDate = String(localized: "Up to date", locale: activeLocale)
                        Text(verbatim: "\(upToDate) · \(checkedText)")
                            .foregroundStyle(Palette.settingsSecondaryText)
                            .lineLimit(1)
                    }
                } else {
                    Text("Up to date")
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .lineLimit(1)
                }
            } else if let lastCheckedAt = updateChecker.lastCheckedAt {
                VisibleMinuteTimeline(paused: false) { now in
                    Text(verbatim: checkedRelativeText(for: lastCheckedAt, relativeTo: now))
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .lineLimit(1)
                }
            } else {
                Text("Not checked yet")
                    .foregroundStyle(Palette.settingsSecondaryText)
                    .lineLimit(1)
            }
        }
        .font(ThemeFont.make(13, weight: .regular, numeric: true))
        .monospacedDigit()
    }

    private func checkedRelativeText(for lastCheckedAt: Date, relativeTo now: Date) -> String {
        if now.timeIntervalSince(lastCheckedAt) < 60 {
            return String(localized: "Checked just now", locale: activeLocale)
        }
        let relative = SettingsFormatting.relativeString(
            for: lastCheckedAt,
            relativeTo: now,
            locale: activeLocale
        )
        return String(localized: "Checked \(relative)", locale: activeLocale)
    }

    private func statusDotLine(color: Color, text: String, lineLimit: Int = 1) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6.5, height: 6.5)
                .offset(y: -1)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .foregroundStyle(Palette.settingsSecondaryText)
                .lineLimit(lineLimit)
                .fixedSize(horizontal: false, vertical: lineLimit > 1)
        }
    }

    private func availableUpdateStatusText(for update: AvailableUpdate) -> String {
        var parts = [
            String(localized: "Version \(update.version.description) available", locale: activeLocale),
        ]
        if update.feed.size > 0 {
            parts.append(ByteCountFormatStyle(style: .file, locale: activeLocale).format(update.feed.size))
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var actionSlot: some View {
        if let ready = readyUpdate, let newer = newerAvailableUpdate {
            HStack(spacing: 8) {
                AboutActionCapsuleButton("Restart now", isProminent: false) {
                    appUpdater.installNowAndRelaunch()
                }
                .help(Text(verbatim: String(
                    localized: "Installs Token Taken \(ready.version.releaseVersionString) and relaunches",
                    locale: activeLocale
                )))
                AboutActionCapsuleButton("Download update", isProminent: true) {
                    appUpdater.prepare(newer)
                }
                .help(Text(verbatim: String(
                    localized: "Downloads Token Taken \(newer.version.releaseVersionString)",
                    locale: activeLocale
                )))
            }
        } else if let ready = readyUpdate {
            HStack(spacing: 8) {
                AboutRecheckIconButton(
                    isChecking: updateChecker.isChecking,
                    isDisabled: updateChecker.state == .unsupported || isUpdaterBusy
                ) {
                    Task { await updateChecker.checkNow() }
                }
                AboutActionCapsuleButton("Restart now", isProminent: true) {
                    appUpdater.installNowAndRelaunch()
                }
                .help(Text(verbatim: String(
                    localized: "Installs Token Taken \(ready.version.releaseVersionString) and relaunches",
                    locale: activeLocale
                )))
            }
        } else if let update = newerAvailableUpdate, !isUpdaterBusy {
            HStack(spacing: 8) {
                AboutRecheckIconButton(
                    isChecking: updateChecker.isChecking,
                    isDisabled: updateChecker.state == .unsupported || isUpdaterBusy
                ) {
                    Task { await updateChecker.checkNow() }
                }
                AboutActionCapsuleButton("Download update", isProminent: true) {
                    appUpdater.prepare(update)
                }
                .help(Text(verbatim: String(
                    localized: "Downloads Token Taken \(update.version.releaseVersionString)",
                    locale: activeLocale
                )))
            }
        } else if case .downloading(let fraction) = appUpdater.phase {
            let clamped = min(max(fraction, 0), 1)
            let format = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(0)).locale(activeLocale)
            Text(verbatim: clamped.formatted(format))
                .font(ThemeFont.make(13, weight: .medium, numeric: true))
                .monospacedDigit()
                .foregroundStyle(Palette.settingsSecondaryText)
                .frame(height: 29)
        } else if appUpdater.phase == .verifying || appUpdater.phase == .installing {
            AboutActionCapsuleButton(
                appUpdater.phase == .verifying ? "Verifying update…" : "Installing update…",
                isProminent: false,
                isDisabled: true
            ) {}
        } else {
            AboutActionCapsuleButton(
                updateChecker.isChecking ? "Checking…" : "Check for updates",
                isProminent: false,
                isDisabled: updateChecker.isChecking || updateChecker.state == .unsupported || isUpdaterBusy
            ) {
                Task { await updateChecker.checkNow() }
            }
        }
    }

    // MARK: - Layer 2A: Release Notes Tray

    @ViewBuilder
    private func releaseNotesTray(
        availableUpdate: AvailableUpdate?,
        currentNotes: String,
        hasCurrentNotes: Bool,
        currentDigest: ReleaseNotesDigest,
        availableNotes: String,
        hasAvailableNotes: Bool,
        availableDigest: ReleaseNotesDigest
    ) -> some View {
        let canSwitchNotes = hasAvailableNotes && hasCurrentNotes
        let displayingIncoming = hasAvailableNotes && (!showingInstalledNotes || !hasCurrentNotes)
        let activeNotes = displayingIncoming ? availableNotes : currentNotes
        let activeDigest = displayingIncoming ? availableDigest : currentDigest
        let title: String = if displayingIncoming, let update = availableUpdate {
            String(localized: "What's new in \(update.version.description)", locale: activeLocale)
        } else if matchingJustUpdatedNotice != nil {
            String(localized: "New in \(installedVersionText)", locale: activeLocale)
        } else {
            String(localized: "What's new in \(installedVersionText)", locale: activeLocale)
        }
        let summary = categorySummary(for: activeDigest, locale: activeLocale) ?? ""

        ColophonMistDisclosureTray(
            title: title,
            summary: summary,
            isExpanded: isReleaseNotesExpanded
        ) {
            let willCollapse = isReleaseNotesExpanded
            if let toggleAnimation {
                withAnimation(toggleAnimation) {
                    isReleaseNotesExpanded.toggle()
                }
            } else {
                isReleaseNotesExpanded.toggle()
            }
            if willCollapse && !displayingIncoming && hasCurrentNotes && matchingJustUpdatedNotice != nil {
                appUpdater.dismissJustUpdated()
            }
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                ColophonReleaseNotesStreamView(
                    digest: activeDigest,
                    fallbackNotes: activeNotes,
                    locale: activeLocale
                )

                HStack(alignment: .center, spacing: 12) {
                    if displayingIncoming, let update = availableUpdate {
                        Text(verbatim: verificationSummary(for: update))
                            .font(SettingsType.caption)
                            .foregroundStyle(Palette.settingsTertiaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 12)

                    HStack(spacing: 14) {
                        if canSwitchNotes, let update = availableUpdate {
                            Button {
                                let leavingInstalled = !displayingIncoming
                                if let toggleAnimation {
                                    withAnimation(toggleAnimation) {
                                        showingInstalledNotes.toggle()
                                    }
                                } else {
                                    showingInstalledNotes.toggle()
                                }
                                if leavingInstalled && hasCurrentNotes && matchingJustUpdatedNotice != nil {
                                    appUpdater.dismissJustUpdated()
                                }
                            } label: {
                                Text(verbatim: displayingIncoming
                                    ? String(localized: "View \(installedVersionText) notes", locale: activeLocale)
                                    : String(localized: "Back to \(update.version.description)", locale: activeLocale)
                                )
                                .font(ThemeFont.make(13, weight: .medium))
                                .foregroundStyle(Palette.roleAccent)
                                .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            .pointerStyle(.link)
                        }

                        ColophonCircleGoLink(
                            displayingIncoming ? "Release notes" : "All release notes",
                            destination: Self.releasesURL,
                            help: "View all releases on GitHub"
                        )
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func verificationSummary(for update: AvailableUpdate) -> String {
        let isReady: Bool = if case .ready(let ready) = appUpdater.phase {
            ready.version == update.version
        } else {
            false
        }
        let status = isReady
            ? String(localized: "Signature & SHA-256 verified", locale: activeLocale)
            : String(localized: "Signed disk image · Signature & SHA-256 checked on install", locale: activeLocale)
        guard update.feed.size > 0 else { return status }
        let formattedSize = ByteCountFormatStyle(style: .file, locale: activeLocale).format(update.feed.size)
        return "\(status) · \(formattedSize)"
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

    // MARK: - Layer 2B: Update Preferences Tray

    private var channelDetailText: String {
        settings.updateChannel.detail(
            runningVersion: updateChecker.currentVersion,
            locale: activeLocale
        )
    }

    private var updatePreferencesTray: some View {
        @Bindable var settings = settings
        let autoSummary = settings.autoUpdateEnabled
            ? String(localized: "Automatic updates", locale: activeLocale)
            : String(localized: "Manual updates", locale: activeLocale)
        let channelTitle = settings.updateChannel.localizedTitle(locale: activeLocale)
        let summary = "\(autoSummary) · \(channelTitle)"
        let autoDetailKey: LocalizedStringKey = settings.autoUpdateEnabled
            ? "Checks for new versions and downloads updates in the background."
            : "Automatic background checks and downloads are off; you can still check manually anytime."

        return ColophonMistDisclosureTray(
            title: String(localized: "Update preferences", locale: activeLocale),
            summary: summary,
            isExpanded: isPreferencesExpanded
        ) {
            if let toggleAnimation {
                withAnimation(toggleAnimation) {
                    isPreferencesExpanded.toggle()
                }
            } else {
                isPreferencesExpanded.toggle()
            }
        } content: {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automatically update")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(Palette.settingsPrimaryText)
                        Text(autoDetailKey)
                            .font(SettingsType.rowDetail)
                            .foregroundStyle(Palette.settingsSecondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityHidden(true)

                    Spacer(minLength: 12)

                    Toggle("Automatically update", isOn: $settings.autoUpdateEnabled)
                        .labelsHidden()
                        .toggleStyle(GlassToggleStyle())
                        .accessibilityLabel(Text("Automatically update"))
                        .accessibilityHint(Text(autoDetailKey))
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 12) {
                        Text("Update channel")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(Palette.settingsPrimaryText)
                        Spacer(minLength: 12)
                        UpdateChannelSegmentControl(selection: $settings.updateChannel)
                            .disabled(appUpdater.phase == .installing)
                            .accessibilityLabel(Text("Update channel"))
                            .accessibilityHint(Text(verbatim: channelDetailText))
                    }
                    Text(verbatim: channelDetailText)
                        .font(SettingsType.rowDetail)
                        .foregroundStyle(Palette.settingsSecondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 2)
        }
    }

    // MARK: - Layer 2C: License & Privacy Tray

    private var licensePrivacyTray: some View {
        ColophonMistDisclosureTray(
            title: String(localized: "License & Privacy", locale: activeLocale),
            summary: String(localized: "MIT · Local read-only", locale: activeLocale),
            isExpanded: isLicensePrivacyExpanded
        ) {
            if let toggleAnimation {
                withAnimation(toggleAnimation) {
                    isLicensePrivacyExpanded.toggle()
                }
            } else {
                isLicensePrivacyExpanded.toggle()
            }
        } content: {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    licenseRow(label: "License", value: "MIT")
                    licenseRow(label: "Acknowledgements", value: "tokscale, TokenTracker, Token Monitor")

                    HStack(alignment: .center, spacing: 16) {
                        Text("Open-source licenses")
                            .font(SettingsType.rowTitle)
                            .foregroundStyle(Palette.settingsPrimaryText)
                        Spacer(minLength: 12)
                        SettingsSecondaryButton("Third-party notices") {
                            isShowingThirdPartyNotices = true
                        }
                        .disabled(thirdPartyNoticesText == nil)
                    }
                    .frame(minHeight: 28)
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("Privacy")
                        .font(SettingsType.rowTitle)
                        .foregroundStyle(Palette.settingsPrimaryText)
                        .accessibilityAddTraits(.isHeader)

                    VStack(alignment: .leading, spacing: 6) {
                        privacyBullet(
                            title: "Local logs",
                            detail: "Read-only on this Mac; existing logs are never modified or deleted."
                        )
                        privacyBullet(
                            title: "Content & credentials",
                            detail: "Prompts, responses, paths, and project names stay local; S3 credentials transfer only when you copy a Sync Key or scan a pairing QR code."
                        )
                        privacyBullet(
                            title: "Telemetry",
                            detail: "No analytics, crash uploads, or tracking."
                        )
                        privacyBullet(
                            title: "Optional sync",
                            detail: "Stores only aggregate counts by harness and model, device name and random ID, timestamps, time zone, and sync status in your own iCloud or S3."
                        )
                    }
                }
            }
        }
    }

    private func licenseRow(label: LocalizedStringKey, value: String) -> some View {
        HStack(alignment: .center, spacing: 16) {
            Text(label)
                .font(SettingsType.rowTitle)
                .foregroundStyle(Palette.settingsPrimaryText)
            Spacer(minLength: 12)
            Text(verbatim: value)
                .font(SettingsType.rowValue)
                .foregroundStyle(Palette.settingsSecondaryText)
                .multilineTextAlignment(.trailing)
        }
        .frame(minHeight: 28)
        .accessibilityElement(children: .combine)
    }

    private func privacyBullet(
        title: String.LocalizationValue,
        detail: String.LocalizationValue
    ) -> some View {
        let titleText = String(localized: title, locale: activeLocale)
        let leadText = String(localized: "\(titleText): ", locale: activeLocale)
        let detailText = String(localized: detail, locale: activeLocale)
        let leadSegment = Text(verbatim: leadText)
            .font(ThemeFont.make(12, weight: .medium))
            .foregroundStyle(Palette.settingsPrimaryText)
        let detailSegment = Text(verbatim: detailText)
            .font(SettingsType.rowDetail)
            .foregroundStyle(Palette.settingsSecondaryText)

        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text("·")
                .font(ThemeFont.make(12, weight: .semibold))
                .foregroundStyle(Palette.settingsTertiaryText)
                .accessibilityHidden(true)
            Text("\(leadSegment)\(detailSegment)")
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Bundled Resources

    private func loadBundledResources() {
        if let cached = BundledAboutResourcesCache.shared.cachedValue() {
            bundledChangelogText = cached.changelogText
            thirdPartyNoticesText = cached.thirdPartyNoticesText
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
            thirdPartyNoticesText = resources.thirdPartyNoticesText
        }
    }
}

private struct AboutSlimProgressBar: View {
    let fraction: Double

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let clamped = min(max(fraction, 0), 1)
        let percentFormat = FloatingPointFormatStyle<Double>.Percent.percent.precision(.fractionLength(0))
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Palette.barTrack)
                if clamped > 0 {
                    Capsule(style: .continuous)
                        .fill(Palette.roleAccent)
                        .frame(width: max(3, width * CGFloat(clamped)))
                        .animation(reduceMotion ? nil : .linear(duration: 0.08), value: clamped)
                }
            }
        }
        .frame(height: 3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Downloading update…"))
        .accessibilityValue(Text(verbatim: clamped.formatted(percentFormat)))
    }
}

private struct AboutActionCapsuleButton: View {
    let title: LocalizedStringKey
    let isProminent: Bool
    var isDisabled = false
    let action: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovering = false

    init(
        _ title: LocalizedStringKey,
        isProminent: Bool,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.isProminent = isProminent
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        let shape = Capsule(style: .continuous)
        Button(action: action) {
            let label = Text(title)
                .font(ThemeFont.make(13, weight: .medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(
                    isProminent
                        ? Palette.onAccent
                        : Palette.settingsPrimaryText.opacity(isHovering && !isDisabled ? 1 : 0.92)
                )
                .padding(.horizontal, isProminent ? 14 : 13)
                .frame(height: 29)

            if isProminent {
                label
                    .background {
                        shape.fill(Palette.roleAccent.opacity(isHovering && !isDisabled ? 0.90 : 1))
                    }
                    .contentShape(shape)
            } else {
                label
                    .modifier(SettingsCapsuleSurface(
                        reduceTransparency: reduceTransparency,
                        interactive: !isDisabled
                    ))
            }
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
    }
}

private struct AboutRecheckIconButton: View {
    let isChecking: Bool
    var isDisabled = false
    let action: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Group {
                if isChecking {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Palette.roleAccent)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(isHovering ? Palette.settingsPrimaryText : Palette.settingsSecondaryText)
                }
            }
            .frame(width: 29, height: 29)
            .modifier(SettingsCapsuleSurface(
                reduceTransparency: reduceTransparency,
                interactive: !isChecking && !isDisabled
            ))
        }
        .buttonStyle(.plain)
        .disabled(isChecking || isDisabled)
        .opacity(isChecking || isDisabled ? 0.45 : 1)
        .onHover { hovering in
            guard isHovering != hovering else { return }
            isHovering = hovering
        }
        .help(Text(isChecking ? "Checking…" : "Check for updates"))
        .accessibilityLabel(Text(isChecking ? "Checking…" : "Check for updates"))
    }
}

private struct UpdateChannelSegmentControl: View {
    @Binding var selection: UpdateChannel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.isEnabled) private var isEnabled
    @Namespace private var segmentNamespace

    private var usesSolidPill: Bool {
        ThemeKind.current == .field || reduceTransparency
    }

    private var activeFill: Color {
        if usesSolidPill {
            return Palette.cardSurface
        }
        return colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.92)
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(UpdateChannel.allCases) { channel in
                let isSelected = selection == channel
                Button {
                    guard selection != channel else { return }
                    if reduceMotion {
                        selection = channel
                    } else {
                        withAnimation(.snappy(duration: 0.2)) {
                            selection = channel
                        }
                    }
                } label: {
                    Text(channel.titleKey)
                        .font(ThemeFont.make(13, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? Palette.settingsPrimaryText : Palette.settingsSecondaryText)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(activeFill)
                                    .shadow(
                                        color: colorScheme == .dark || usesSolidPill ? .clear : Color.black.opacity(0.08),
                                        radius: 2,
                                        x: 0,
                                        y: 1
                                    )
                                    .overlay {
                                        if usesSolidPill {
                                            Capsule(style: .continuous)
                                                .strokeBorder(Palette.hairline, lineWidth: ThemeChrome.ruleWidth)
                                        }
                                    }
                                    .matchedGeometryEffect(id: "updateChannelActiveSegment", in: segmentNamespace)
                            }
                        }
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2.5)
        .background {
            Capsule(style: .continuous)
                .fill(Palette.barTrack)
        }
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityElement(children: .contain)
    }
}

private struct SettingsProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let shape = RadiusRole.card.shape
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
