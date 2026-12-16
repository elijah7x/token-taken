import AppKit
import Observation
import SwiftUI
import TokenTakenKit

@Observable
@MainActor
final class MainWindowRouter {
    enum Route: Equatable { case dashboard, settings }

    var route: Route = .dashboard
    var settingsSection: SettingsSection = .general
    var expandWhatsNewOnAppear = false
    @ObservationIgnored var presentMainWindow: (() -> Void)?

    /// Shows the dashboard inside the main window.
    func openDashboard(using openWindow: OpenWindowAction? = nil) {
        route = .dashboard
        if let presentMainWindow {
            presentMainWindow()
        } else {
            openWindow?(id: MainWindowView.windowID)
            NSApplication.shared.activate()
        }
    }

    /// Shows Settings inside the main window, at the section that explains `issues` when present.
    func openSettings(
        for issues: AppModel.DataIssues? = nil,
        syncIssue: Bool = false,
        using openWindow: OpenWindowAction? = nil
    ) {
        if let issues {
            let onlySync = issues.count == 0 && (issues.devices > 0 || syncIssue)
            settingsSection = onlySync ? .sync : .sources
        } else if syncIssue {
            settingsSection = .sync
        }
        route = .settings
        if let presentMainWindow {
            presentMainWindow()
        } else {
            openWindow?(id: MainWindowView.windowID)
            NSApplication.shared.activate()
        }
    }

    /// Shows Settings › About and requests expanding the What's New section on appear.
    func openWhatsNew(using openWindow: OpenWindowAction? = nil) {
        settingsSection = .about
        expandWhatsNewOnAppear = true
        openSettings(using: openWindow)
    }
}

enum SettingsSection: CaseIterable, Hashable, Identifiable {
    case general
    case sources
    case sync
    case about

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .general: "General"
        case .sources: "Harnesses"
        case .sync: "Sync"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .sources: "tray"
        case .sync: "icloud"
        case .about: "info.circle"
        }
    }
}

/// The left tray holds window controls and summary data; the dashboard or Settings sits on the themed base.
struct MainWindowView: View {
    static let windowID = "main"

    private struct CollapsedBreakdownKey: Hashable {
        let theme: AppTheme
        let dimension: BreakdownDimension
        let visibleCollapsedCount: Int
        let hasFooter: Bool
        let hasSecondaryLine: Bool
    }

    private struct BreakdownHeightSample: Equatable {
        let key: CollapsedBreakdownKey
        let expanded: Bool
        let height: CGFloat
    }

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(MainWindowRouter.self) private var router
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimension: BreakdownDimension = .sources
    @State private var isPresentingShare = false
    @State private var highlight: String?
    @State private var showsAllModels = false
    @State private var showsAllSources = false
    @State private var switchRowHeight: CGFloat = 52
    @State private var collapsedBreakdownHeights: [CollapsedBreakdownKey: CGFloat] = [:]
    @State private var dashboardScrollChrome = DashboardScrollChrome()
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    private var isFirstLaunchCollecting: Bool {
        model.isEmpty && refreshCoordinator?.isRefreshing == true
    }

    var body: some View {
        HStack(spacing: 0) {
            Tray(isFirstLaunchCollecting: isFirstLaunchCollecting)
                .frame(width: 268)
                .padding(ThemeChrome.trayInset)

            Group {
                switch router.route {
                case .dashboard:
                    dashboard
                case .settings:
                    SettingsView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { WindowBackdrop(theme: settings.theme, transparency: settings.interfaceTransparency) }
        .ignoresSafeArea(.container, edges: .top)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: router.route)
        .sheet(isPresented: $isPresentingShare) {
            ShareExportSheet(dimension: dimension)
        }
        .fontDesign(settings.theme == .field ? .serif : nil)
        .onAppear {
            settings.applyAppearance()
            ThemeAppIcon.apply(choice: settings.appIconChoice, theme: settings.theme)
        }
        .onChange(of: colorScheme) {
            ThemeAppIcon.apply(choice: settings.appIconChoice, theme: settings.theme)
        }
        .onChange(of: dimension) {
            highlight = nil
        }
        .onChange(of: settings.theme) {
            dashboardScrollChrome.reset()
        }
        .onChange(of: router.route) {
            dashboardScrollChrome.reset()
        }
    }

    private var effectiveSwitchRowHeight: CGFloat {
        switchRowHeight > 0 ? switchRowHeight : 52
    }

    private var dimensionSwitchRow: some View {
        DimensionSwitchRow(
            period: model.period,
            summary: model.summary,
            dimension: $dimension,
            isPresentingShare: $isPresentingShare
        )
        .padding(.horizontal, 28)
        .padding(.top, 18)
        .padding(.bottom, 6)
    }

    private var pinnedDimensionSwitchRow: some View {
        dimensionSwitchRow
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { newHeight in
                if newHeight > 0 {
                    switchRowHeight = newHeight
                }
            }
    }

    private var activeBreakdownItems: [Breakdown] {
        dimension == .sources ? model.summary.bySource : model.summary.byModel
    }

    private var isBreakdownExpandedBinding: Binding<Bool> {
        switch dimension {
        case .models: $showsAllModels
        case .sources: $showsAllSources
        }
    }

    private var isBreakdownOverflowExpanded: Bool {
        let count = activeBreakdownItems.count
        return isBreakdownExpandedBinding.wrappedValue && count > BreakdownCard.foldLimit(forCount: count)
    }

    private var hasSecondaryBreakdownLine: Bool {
        dimension == .models && model.summary.bySource.filter { $0.counts.total > 0 }.count == 1
    }

    private var collapsedBreakdownKey: CollapsedBreakdownKey {
        let count = activeBreakdownItems.count
        let limit = BreakdownCard.foldLimit(forCount: count)
        return CollapsedBreakdownKey(
            theme: settings.theme,
            dimension: dimension,
            visibleCollapsedCount: min(count, limit),
            hasFooter: count > limit,
            hasSecondaryLine: hasSecondaryBreakdownLine
        )
    }

    private var estimatedCollapsedBreakdownHeight: CGFloat {
        let count = activeBreakdownItems.count
        let limit = BreakdownCard.foldLimit(forCount: count)
        return count == 0
            ? 88
            : CGFloat(min(count, limit)) * (hasSecondaryBreakdownLine ? 52 : 44)
                + (count > limit ? 28 : 0)
                + 48
    }

    private func nonFieldHeroHeight(for viewportHeight: CGFloat) -> CGFloat {
        max(
            220,
            floor(
                viewportHeight
                    - effectiveSwitchRowHeight
                    - (collapsedBreakdownHeights[collapsedBreakdownKey] ?? estimatedCollapsedBreakdownHeight)
            )
        )
    }

    private var highlightBinding: Binding<String?> {
        settings.theme == .liquidGlass ? .constant(nil) : $highlight
    }

    private var breakdownCard: some View {
        let fieldCrops: [String: FieldCrop] = settings.theme == .field
            ? FieldCrop.assign(activeBreakdownItems.filter { $0.counts.total > 0 })
            : [:]
        return BreakdownCard(
            summary: model.summary,
            dimension: dimension,
            isExpanded: isBreakdownExpandedBinding,
            highlight: highlightBinding,
            itemSubtitles: fieldCrops.mapValues { $0.label(locale: locale) },
            itemColors: fieldCrops.mapValues(\.color)
        )
    }

    @ViewBuilder
    private var dashboard: some View {
        if isFirstLaunchCollecting {
            FirstLaunchCollectingCard()
                .padding(28)
        } else if model.isEmpty {
            DashboardEmptyStateCard {
                router.settingsSection = (model.storageError == nil && model.readError == nil) ? .sources : .general
                router.openSettings()
            }
            .padding(28)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                // On macOS 26 the scroll view's AppKit frame reaches up under the title bar area and swallows
                // clicks on anything stacked above it; overlaying the switch row above the masked scroll view
                // keeps controls responsive while scrolled content dissolves into the window backdrop.
                if settings.theme == .field {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            FieldLandscapeView(items: activeBreakdownItems, highlight: $highlight)
                            FieldCompositionStrip(counts: model.summary.total)
                                .padding(.top, 14)
                            breakdownCard
                                .padding(.top, 20)
                        }
                        .padding(.horizontal, 28)
                        .padding(.top, effectiveSwitchRowHeight + 8)
                        .padding(.bottom, 24)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .onScrollGeometryChange(for: CGFloat.self) {
                        max(0, $0.contentOffset.y + $0.contentInsets.top)
                    } action: { _, travel in
                        dashboardScrollChrome.update(travel: travel)
                    }
                    .scrollEdgeEffectHidden(true, for: .top)
                    .mask {
                        DashboardEdgeFadeMask(model: dashboardScrollChrome, headerHeight: effectiveSwitchRowHeight)
                    }
                    .overlay(alignment: .top) { pinnedDimensionSwitchRow }
                } else {
                    GeometryReader { proxy in
                        let heroHeight = nonFieldHeroHeight(for: proxy.size.height)
                        let currentKey = collapsedBreakdownKey
                        let currentExpanded = isBreakdownOverflowExpanded
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                if settings.liquidView == .lens {
                                    LensView(
                                        buckets: model.lensBuckets,
                                        dimension: dimension,
                                        period: model.period
                                    )
                                    .padding(.horizontal, 28)
                                    .padding(.top, 4)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: heroHeight)
                                } else {
                                    ConfluenceView(summary: model.summary, dimension: dimension)
                                        .padding(.horizontal, 8)
                                        .frame(maxWidth: .infinity)
                                        .frame(height: heroHeight)
                                }

                                breakdownCard
                                    .padding(.horizontal, 28)
                                    .padding(.top, 24)
                                    .padding(.bottom, 24)
                                    .onGeometryChange(for: BreakdownHeightSample.self) { geometry in
                                        BreakdownHeightSample(
                                            key: currentKey,
                                            expanded: currentExpanded,
                                            height: geometry.size.height
                                        )
                                    } action: { sample in
                                        if !sample.expanded, sample.height > 0 {
                                            collapsedBreakdownHeights[sample.key] = sample.height
                                        }
                                    }
                            }
                            .padding(.top, effectiveSwitchRowHeight)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .onScrollGeometryChange(for: CGFloat.self) {
                            max(0, $0.contentOffset.y + $0.contentInsets.top)
                        } action: { _, travel in
                            dashboardScrollChrome.update(travel: travel)
                        }
                        .scrollEdgeEffectHidden(true, for: .top)
                        .mask {
                            DashboardEdgeFadeMask(model: dashboardScrollChrome, headerHeight: effectiveSwitchRowHeight)
                        }
                        .overlay(alignment: .top) { pinnedDimensionSwitchRow }
                    }
                }
            }
        }
    }
}

/// Scroll progress for the floating dashboard switch row. Only `DashboardEdgeFadeMask` observes
/// `progress`, so scrolling never re-renders `MainWindowView`, charts, or the breakdown list.
@MainActor
@Observable
private final class DashboardScrollChrome {
    private static let startOffset: CGFloat = 4
    private static let endOffset: CGFloat = 36
    private static let progressQuantum: CGFloat = 0.04

    private(set) var progress: CGFloat = 0

    func update(travel: CGFloat) {
        let raw = (travel - Self.startOffset) / (Self.endOffset - Self.startOffset)
        let clamped = min(max(raw, 0), 1)
        let quantized = min(max((clamped / Self.progressQuantum).rounded() * Self.progressQuantum, 0), 1)
        if quantized != progress {
            progress = quantized
        }
    }

    func reset() {
        if progress != 0 {
            progress = 0
        }
    }
}

/// Masks away the top of the dashboard scroll view as content travels beneath the floating switch row,
/// letting scrolled content dissolve into the window backdrop instead of painting an opaque bar over it.
private struct DashboardEdgeFadeMask: View {
    let model: DashboardScrollChrome
    let headerHeight: CGFloat

    private var veilHeight: CGFloat {
        headerHeight + 22
    }

    private var fadeGradient: LinearGradient {
        let clearEnd = min(max((headerHeight * 0.62) / veilHeight, 0), 0.78)
        return LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .clear, location: clearEnd),
                .init(color: .black.opacity(0.45), location: 0.78),
                .init(color: .black, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    var body: some View {
        let progress = Double(model.progress)
        VStack(spacing: 0) {
            ZStack {
                fadeGradient
                Color.black.opacity(1 - progress)
            }
            .frame(height: veilHeight)
            Color.black
        }
    }
}

private struct DimensionSwitchRow: View {
    let period: Period
    let summary: UsageSummary
    @Binding var dimension: BreakdownDimension
    @Binding var isPresentingShare: Bool

    @Namespace private var switchNamespace
    @FocusState private var focusedDimension: BreakdownDimension?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.locale) private var locale

    var body: some View {
        HStack(spacing: 12) {
            Group {
                switch ThemeKind.current {
                case .field:
                    HStack(spacing: 12) {
                        segment(.sources, label: "Harnesses")
                        segment(.models, label: "Models")
                    }
                case .liquidGlass:
                    GlassEffectContainer(spacing: 0) {
                        HStack(spacing: 2) {
                            segment(.sources, label: "Harnesses")
                            segment(.models, label: "Models")
                        }
                        .padding(2)
                    }
                    .background { Capsule().fill(Palette.barTrack) }
                    .overlay { Capsule().strokeBorder(Palette.hairline, lineWidth: reduceTransparency ? 1 : ThemeChrome.ruleWidth) }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Breakdown view"))

            Spacer(minLength: 12)

            periodLabel
                .font(ThemeFont.role(.title))
                .foregroundStyle(Palette.ink2)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)

            Spacer(minLength: 12)

            Button {
                isPresentingShare = true
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink2)
                    .frame(width: 28, height: 28)
                    .modifier(RoundGlassControlSurface(reduceTransparency: reduceTransparency))
            }
            .buttonStyle(FieldPlainButtonStyle())
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .help(Text("Share"))
            .accessibilityLabel(Text("Share"))
        }
    }

    @ViewBuilder
    private var periodLabel: some View {
        let start = summary.start
        switch period {
        case .day:
            Text("Today · \(start.formatted(.dateTime.locale(locale).month(.abbreviated).day()))")
        case .week:
            let today = Calendar.current.date(byAdding: .day, value: -1, to: summary.end) ?? start
            if Calendar.current.isDate(start, inSameDayAs: today) || today <= start {
                Text("This week · \(start.formatted(.dateTime.locale(locale).month(.abbreviated).day()))")
            } else {
                Text("This week · \(start.formatted(.dateTime.locale(locale).month(.abbreviated).day()))–\(today.formatted(.dateTime.locale(locale).month(.abbreviated).day()))")
            }
        case .month:
            Text(verbatim: start.formatted(.dateTime.locale(locale).year().month(.wide)))
        case .year:
            Text(verbatim: start.formatted(.dateTime.locale(locale).year()))
        case .all:
            Text("All time · since \(start.formatted(.dateTime.locale(locale).year().month(.abbreviated).day()))")
        }
    }

    private func segment(_ target: BreakdownDimension, label: LocalizedStringKey) -> some View {
        let isSelected = dimension == target
        return Button {
            select(target)
        } label: {
            Text(label)
                .font(ThemeFont.make(12, weight: isSelected ? .semibold : .medium, numeric: true))
                .foregroundStyle(isSelected ? Palette.ink1 : Palette.ink2)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minHeight: 24)
                .padding(.horizontal, 12)
                .modifier(DimensionSegmentSurface(
                    isSelected: isSelected,
                    isFocused: focusedDimension == target,
                    reduceTransparency: reduceTransparency,
                    namespace: switchNamespace
                ))
        }
        .buttonStyle(FieldPlainButtonStyle())
        .focused($focusedDimension, equals: target)
        .onKeyPress(.leftArrow) {
            select(.sources)
            focusedDimension = .sources
            return .handled
        }
        .onKeyPress(.rightArrow) {
            select(.models)
            focusedDimension = .models
            return .handled
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func select(_ target: BreakdownDimension) {
        // No window-wide animation: animating the whole dashboard re-ran layout and pointer hit-testing on every
        // frame and froze the main thread for 1-1.7 s per switch with a real mouse. The charts animate themselves.
        dimension = target
    }
}

private struct DimensionSegmentSurface: ViewModifier {
    let isSelected: Bool
    let isFocused: Bool
    let reduceTransparency: Bool
    let namespace: Namespace.ID

    @State private var isHovered = false
    @Environment(\.fieldControlPressed) private var isPressed

    func body(content: Content) -> some View {
        switch ThemeKind.current {
        case .field:
            content
                .background { Capsule().fill(FieldPalette.panel.opacity(isHovered || isPressed ? (isPressed ? 0.95 : 0.7) : 0)) }
                .overlay(alignment: .bottom) {
                    FieldFurrow()
                        .stroke(Palette.roleAccent, style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                        .frame(height: 5)
                        .padding(.horizontal, 8)
                        .opacity(isSelected ? 1 : 0)
                }
                .overlay {
                    if isFocused {
                        Capsule().strokeBorder(Palette.roleAccent, lineWidth: 1.5)
                    }
                }
                .contentShape(Capsule())
                .onHover { isHovered = $0 }
        case .liquidGlass:
            if !isSelected {
                content
                    .contentShape(Capsule())
            } else if reduceTransparency {
                content
                    .background { Capsule().fill(Palette.cardSurface) }
                    .overlay { Capsule().strokeBorder(Palette.hairline, lineWidth: 1) }
                    .contentShape(Capsule())
            } else {
                content
                    .themedGlass(.regular.interactive(), in: .capsule)
                    .glassEffectID("breakdownDimension", in: namespace)
                    .contentShape(Capsule())
            }
        }
    }
}

// MARK: - Tray

/// The themed tray: window controls, period selection, total and cost, then devices and sync.
/// In Settings it carries the section list instead.
private struct Tray: View {
    let isFirstLaunchCollecting: Bool

    @Environment(AppModel.self) private var model
    @Environment(MainWindowRouter.self) private var router
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RadiusRole.tray.shape
        let isSettings = router.route == .settings
        VStack(alignment: .leading, spacing: 0) {
            // Clear band for the traffic lights (24..38pt from window top inside the 8pt tray + 8pt top padding).
            // In Settings, 8 + 8 + 22 = 38pt clears the buttons flush so SettingsSidebar's 16pt top padding matches Tivano (54pt).
            Color.clear.frame(height: isSettings ? 22 : 46)

            switch router.route {
            case .dashboard:
                Group {
                    if ThemeKind.current == .liquidGlass {
                        PeriodSlider()
                    } else {
                        ThemedPeriodPicker()
                    }
                }
                .padding(.top, 20)

                SummaryRail(summary: model.summary, isCollecting: isFirstLaunchCollecting)
                    .padding(.top, 32)
                    .padding(.horizontal, 4)

                Spacer(minLength: 20)

                TrayDevices(summary: model.summary, isCollecting: isFirstLaunchCollecting)
                    .padding(.horizontal, 4)

                if ThemeKind.current != .field {
                    Rectangle().fill(Palette.hairline).frame(height: ThemeChrome.ruleWidth)
                        .padding(.vertical, 12)
                }

                TrayFooter(isFirstLaunchCollecting: isFirstLaunchCollecting)
                    .padding(.top, ThemeKind.current == .field ? 20 : 0)
            case .settings:
                SettingsSidebar()
            }
        }
        .padding(.horizontal, isSettings ? 10 : 20)
        .padding(.top, 8)
        .padding(.bottom, 14)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { shape.fill(ThemeKind.current == .field ? FieldPalette.panel : Palette.traySurface) }
        .overlay {
            if ThemeKind.current != .field {
                shape.strokeBorder(Palette.trayRim, lineWidth: ThemeChrome.ruleWidth)
            }
        }
        .shadow(
            color: .black.opacity(ThemeKind.current == .field || ThemeChrome.trayInset == 0 || reduceTransparency ? 0 : (scheme == .dark ? 0.30 : 0.07)),
            radius: 14,
            x: 0,
            y: 4
        )
    }
}

/// Collection/sync mode on the left, refresh and Settings on the right.
private struct TrayFooter: View {
    let isFirstLaunchCollecting: Bool

    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(MainWindowRouter.self) private var router
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?

    var body: some View {
        HStack(spacing: 6) {
            VisibleMinuteTimeline { now in
                modeIndicator(now: now)
            }
            Spacer(minLength: 4)
            RefreshNowButton(refreshCoordinator: refreshCoordinator)
            TraySettingsButton()
        }
    }

    private var syncModeLabel: LocalizedStringKey {
        switch settings.syncMode {
        case .off: "Local only"
        case .iCloud: "iCloud sync"
        case .s3: "S3 sync"
        }
    }

    @ViewBuilder
    private func syncModeIcon(color: Color) -> some View {
        switch settings.syncMode {
        case .off:
            Image(systemName: "laptopcomputer")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(color)
                .accessibilityHidden(true)
        case .iCloud:
            Image(systemName: "icloud")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(color)
                .accessibilityHidden(true)
        case .s3:
            S3CloudGlyph()
                .stroke(
                    color,
                    style: StrokeStyle(lineWidth: S3CloudGlyph.pen, lineCap: .round, lineJoin: .round)
                )
                .frame(width: S3CloudGlyph.width, height: S3CloudGlyph.height)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func modeIndicator(now: Date) -> some View {
        if settings.syncMode == .off {
            HStack(spacing: 6) {
                syncModeIcon(color: Palette.ink3)
                Text(syncModeLabel)
                    .font(ThemeFont.role(.caption))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        } else {
            let isRefreshing = isFirstLaunchCollecting || refreshCoordinator?.isRefreshing == true
            let hasSevereWarning = !isRefreshing && hasSevereSyncIssue(now: now)
            let hasSoftWarning = !isRefreshing && !hasSevereWarning && hasSoftSyncIssue(now: now)
            if hasSevereWarning {
                Button {
                    router.openSettings(syncIssue: true)
                } label: {
                    HStack(spacing: 6) {
                        syncModeIcon(color: Palette.healthWarn)
                        Text(syncModeLabel)
                            .font(ThemeFont.role(.sectionHeader))
                            .foregroundStyle(Palette.healthWarn)
                            .lineLimit(1)
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Palette.healthWarn)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(syncWarningTooltip)
                .accessibilityLabel(Text(syncModeLabel))
                .accessibilityValue(Text(syncWarningAccessibilityValue(now: now)))
                .accessibilityHint(Text("Opens Settings"))
            } else if hasSoftWarning {
                DataHoverPopover(width: 280) {
                    HStack(spacing: 5) {
                        syncModeIcon(color: Palette.ink3)
                        Text(syncModeLabel)
                            .font(ThemeFont.role(.caption))
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(1)
                        Image(systemName: "info.circle")
                            .font(.system(size: 10))
                            .foregroundStyle(Palette.ink3)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                } content: {
                    PartialDataHelp(
                        reasons: model.aggregatedPartialReasons(now: now),
                        actionTitle: "Sync settings…"
                    ) {
                        router.openSettings(syncIssue: true)
                    }
                }
                .accessibilityLabel(Text(syncModeLabel))
                .accessibilityValue(Text(syncWarningAccessibilityValue(now: now)))
            } else {
                HStack(spacing: 6) {
                    syncModeIcon(color: Palette.ink3)
                    Text(syncModeLabel)
                        .font(ThemeFont.role(.caption))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                    Circle()
                        .fill(isRefreshing ? Palette.healthScan : Palette.healthOK)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(syncModeLabel))
                .accessibilityValue(Text(isRefreshing ? "Updating…" : "Synced"))
            }
        }
    }

    private func hasSevereSyncIssue(now: Date) -> Bool {
        switch settings.syncMode {
        case .off:
            return false
        case .iCloud:
            if refreshCoordinator?.iCloudAvailable == false || refreshCoordinator?.syncFailed == true || ICloudSync.defaultRoot == nil {
                return true
            }
        case .s3:
            if settings.s3Config?.isComplete != true
                || refreshCoordinator?.syncBackendAvailable == false
                || refreshCoordinator?.syncFailed == true {
                return true
            }
        }
        if model.dataIssues(now: now).unavailableDevices > 0 {
            return true
        }
        return model.remoteDevices.contains { $0.presentationState(now: now) == .unavailable }
    }

    private func hasSoftSyncIssue(now: Date) -> Bool {
        guard settings.syncMode != .off else { return false }
        let issues = model.dataIssues(now: now)
        return issues.partialDevices > 0 || model.remoteDevices.contains { $0.presentationState(now: now) == .partial }
    }

    private var syncWarningTooltip: String {
        switch settings.syncMode {
        case .off:
            return ""
        case .iCloud:
            if refreshCoordinator?.iCloudAvailable == false || ICloudSync.defaultRoot == nil {
                return String(localized: "iCloud Drive is not available on this Mac.")
            }
            return model.statusTooltip(refreshCoordinator: refreshCoordinator)
        case .s3:
            if settings.s3Config?.isComplete != true || refreshCoordinator?.syncBackendAvailable == false {
                return String(localized: "S3 sync is not configured on this Mac.")
            }
            if let summary = refreshCoordinator?.syncErrorSummary, !summary.isEmpty {
                return summary
            }
            let tooltip = model.statusTooltip(refreshCoordinator: refreshCoordinator)
            if !tooltip.isEmpty {
                return tooltip
            }
            return String(localized: "Could not connect to S3 bucket")
        }
    }

    private func syncWarningAccessibilityValue(now: Date) -> LocalizedStringKey {
        let backendUnavailable: Bool = switch settings.syncMode {
        case .off:
            false
        case .iCloud:
            refreshCoordinator?.iCloudAvailable == false || ICloudSync.defaultRoot == nil
        case .s3:
            settings.s3Config?.isComplete != true || refreshCoordinator?.syncBackendAvailable == false
        }
        if backendUnavailable
            || refreshCoordinator?.syncFailed == true
            || model.remoteDevices.contains(where: { $0.presentationState(now: now) == .unavailable }) {
            return "Unavailable"
        }
        if model.remoteDevices.contains(where: { $0.presentationState(now: now) == .partial }) {
            return "Partially synced"
        }
        return "Synced"
    }
}

/// Windswept tangent-arc cloud glyph sized to optically match SF Symbols `icloud` at 11.5 pt medium.
private struct S3CloudGlyph: Shape {
    static let width: CGFloat = 15.8
    static let height: CGFloat = 10.6
    static let pen: CGFloat = 1.15
    static let floorY = pen / 2
    static let mid = width / 2

    static func scale(_ rect: CGRect) -> CGFloat {
        min(rect.width / width, rect.height / height)
    }

    static func lineWidth(in rect: CGRect) -> CGFloat {
        pen * scale(rect)
    }

    func path(in rect: CGRect) -> Path {
        guard rect.width > 0, rect.height > 0 else { return Path() }
        return Path(Self.wind(in: rect, yDown: true))
    }

    private static func fit(_ path: CGPath, _ rect: CGRect, _ down: Bool) -> CGPath {
        let s = scale(rect)
        let sy = down ? -s : s
        var t = CGAffineTransform(
            a: s, b: 0, c: 0, d: sy,
            tx: rect.midX - mid * s,
            ty: rect.midY - height * sy / 2
        )
        return path.copy(using: &t) ?? path
    }

    private struct Circle {
        let c: CGPoint
        let r: CGFloat

        init(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
            c = CGPoint(x: x, y: y)
            r = radius
        }

        func angle(to other: Circle) -> CGFloat {
            atan2(other.c.y - c.y, other.c.x - c.x)
        }

        func point(_ a: CGFloat) -> CGPoint {
            CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
        }

        func arc(_ p: CGMutablePath, _ start: CGFloat, _ end: CGFloat, cw: Bool = true) {
            if p.isEmpty { p.move(to: point(start)) }
            p.addArc(center: c, radius: r, startAngle: start, endAngle: end, clockwise: cw)
        }

        // The upper intersection of the two expanded circles is the center
        // of a reverse arc. Each radius through it gives an exact contact normal.
        func shoulder(to b: Circle, radius f: CGFloat) -> Circle {
            let dx = b.c.x - c.x, dy = b.c.y - c.y
            let d = hypot(dx, dy)
            let u = r + f, v = b.r + f
            let a = (u * u - v * v + d * d) / (2 * d)
            let h = sqrt(u * u - a * a)
            return Circle(
                c.x + (dx * a - dy * h) / d,
                c.y + (dy * a + dx * h) / d,
                f
            )
        }
    }

    private static let bottom = -CGFloat.pi / 2

    private static func crest(
        _ p: CGMutablePath,
        _ left: Circle,
        _ dome: Circle,
        _ right: Circle,
        from start: CGFloat = bottom,
        to end: CGFloat = bottom,
        fillet: CGFloat = 0.85
    ) {
        let a = left.shoulder(to: dome, radius: fillet)
        let b = dome.shoulder(to: right, radius: fillet)
        left.arc(p, start, left.angle(to: a))
        a.arc(p, a.angle(to: left), a.angle(to: dome), cw: false)
        dome.arc(p, dome.angle(to: a), dome.angle(to: b))
        b.arc(p, b.angle(to: dome), b.angle(to: right), cw: false)
        right.arc(p, right.angle(to: b), end)
    }

    private static func wind(in rect: CGRect, yDown: Bool = true) -> CGPath {
        let p = CGMutablePath()
        let l = Circle(3.55, 3.55, 3.55 - floorY)
        let r = Circle(12.52, 3.28, 3.28 - floorY)
        let entry = bottom + 0.63
        let tip = l.point(entry)
        p.move(to: CGPoint(x: tip.x - 2.18 * sin(entry), y: tip.y + 2.18 * cos(entry)))
        p.addLine(to: tip)
        crest(p, l, Circle(8.87, 5.79, height - floorY - 5.79), r, from: entry)
        p.addLine(to: CGPoint(x: 8.05, y: floorY))
        return fit(p, rect, yDown)
    }
}

private struct TraySettingsButton: View {
    @Environment(MainWindowRouter.self) private var router
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Button {
            router.openSettings()
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ink2)
                .frame(width: 28, height: 28)
                .modifier(RoundGlassControlSurface(reduceTransparency: reduceTransparency))
        }
        .buttonStyle(FieldPlainButtonStyle())
        .help(Text("Settings (⌘,)"))
        .accessibilityLabel(Text("Settings"))
    }
}

struct RefreshNowButton: View {
    let refreshCoordinator: RefreshCoordinator?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isSpinning = false
    @State private var isWindowVisible = true

    private var isRefreshing: Bool {
        refreshCoordinator?.isRefreshing == true
    }

    private var showsUpdatingText: Bool {
        isRefreshing && reduceMotion
    }

    private var shouldSpin: Bool {
        isRefreshing && !reduceMotion && isWindowVisible
    }

    var body: some View {
        Button {
            Task { await refreshCoordinator?.refresh(userInitiated: true) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .medium))
                    .rotationEffect(.degrees(isSpinning ? 360 : 0))
                    .animation(
                        isSpinning
                            ? .linear(duration: 0.9).repeatForever(autoreverses: false)
                            : (isWindowVisible && !reduceMotion ? .default : nil),
                        value: isSpinning
                    )
                    .accessibilityHidden(true)
                if showsUpdatingText {
                    Text("Updating…")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .font(ThemeFont.role(.control))
            .foregroundStyle(Palette.ink2)
            .padding(.horizontal, showsUpdatingText ? 8 : 0)
            .frame(width: showsUpdatingText ? nil : 28, height: 28)
            .modifier(RoundGlassControlSurface(reduceTransparency: reduceTransparency, isCapsule: showsUpdatingText))
        }
        .buttonStyle(FieldPlainButtonStyle())
        .disabled(refreshCoordinator == nil || isRefreshing)
        .opacity(refreshCoordinator == nil ? 0.45 : 1)
        .help(Text(isRefreshing ? "Updating…" : "Refresh now"))
        .accessibilityLabel(Text(isRefreshing ? "Updating…" : "Refresh now"))
        .background {
            WindowVisibilityProbe { isWindowVisible = $0 }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onChange(of: shouldSpin, initial: true) { _, spinning in
            isSpinning = spinning
        }
        .onDisappear {
            isSpinning = false
        }
    }
}

private struct RoundGlassControlSurface: ViewModifier {
    let reduceTransparency: Bool
    var isCapsule = false

    @State private var isHovered = false
    @Environment(\.fieldControlPressed) private var isPressed

    func body(content: Content) -> some View {
        switch ThemeKind.current {
        case .field:
            let opacity = isHovered || isPressed ? (isPressed ? 0.95 : 0.7) : 0
            if isCapsule {
                content
                    .background { Capsule().fill(FieldPalette.panel.opacity(opacity)) }
                    .contentShape(Capsule())
                    .onHover { isHovered = $0 }
            } else {
                content
                    .background { Circle().fill(FieldPalette.panel.opacity(opacity)) }
                    .contentShape(Circle())
                    .onHover { isHovered = $0 }
            }
        case .liquidGlass:
            if reduceTransparency {
                if isCapsule {
                    content
                        .background { Capsule().fill(Palette.cardSurface) }
                        .overlay { Capsule().strokeBorder(Palette.hairline, lineWidth: 1) }
                        .contentShape(Capsule())
                } else {
                    content
                        .background { Circle().fill(Palette.cardSurface) }
                        .overlay { Circle().strokeBorder(Palette.hairline, lineWidth: 1) }
                        .contentShape(Circle())
                }
            } else if isCapsule {
                content
                    .background { Capsule().fill(isHovered ? Palette.barTrack : .clear) }
                    .contentShape(Capsule())
                    .onHover { isHovered = $0 }
            } else {
                content
                    .background { Circle().fill(isHovered ? Palette.barTrack : .clear) }
                    .contentShape(Circle())
                    .onHover { isHovered = $0 }
            }
        }
    }
}

// MARK: - First-launch collecting & empty states

private struct FirstLaunchCollectingCard: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    private var collectingSubtitle: LocalizedStringKey {
        if settings.theme == .liquidGlass && settings.liquidView == .confluence {
            return "Reading supported agent logs in read-only mode. Your Confluence chart will appear automatically when finished."
        }
        return "Reading supported agent logs in read-only mode. Your usage overview will appear automatically when finished."
    }

    @ViewBuilder
    var body: some View {
        let content = VStack(spacing: 16) {
            CollectingVesselGlyph()
                .frame(width: 56, height: 72)
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("Collecting Token usage on this Mac for the first time")
                    .font(ThemeFont.role(.title, size: 17))
                    .foregroundStyle(Palette.ink1)
                    .multilineTextAlignment(.center)

                Text(collectingSubtitle)
                    .font(ThemeFont.role(.body))
                    .foregroundStyle(Palette.ink2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ProgressView()
                .progressViewStyle(.linear)
                .tint(Palette.healthScan)
                .frame(maxWidth: 320)
                .accessibilityLabel(Text("Collecting for the first time"))

            Text("Everything is computed offline on this Mac; logs are never modified or uploaded.")
                .font(ThemeFont.role(.caption))
                .foregroundStyle(Palette.ink3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(28)
        .frame(maxWidth: 480)
        if settings.theme == .field {
            content
        } else {
            content.atmosphereCard(reduceTransparency: reduceTransparency, isDark: scheme == .dark)
        }
    }
}

private struct CollectingVesselGlyph: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if ThemeRuntime.isField {
            fieldBody
        } else {
            liquidBody
        }
    }

    private var fieldBody: some View {
        let colors = FieldColors.cached(isDark: scheme == .dark)
        return Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
            let clip = Path(roundedRect: rect, cornerRadius: 12, style: .continuous)
            context.clip(to: clip)

            var mound = Path()
            let groundY = rect.maxY - 14
            mound.move(to: CGPoint(x: rect.minX, y: rect.maxY))
            mound.addLine(to: CGPoint(x: rect.minX, y: groundY + 4))
            mound.addQuadCurve(
                to: CGPoint(x: rect.maxX, y: groundY + 4),
                control: CGPoint(x: rect.midX, y: groundY - 6)
            )
            mound.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            mound.closeSubpath()
            context.fill(mound, with: .color(colors.soil.color))

            let base = CGPoint(x: rect.midX, y: groundY + 1)
            let top = CGPoint(x: rect.midX, y: rect.minY + 20)
            var stem = Path()
            stem.move(to: base)
            stem.addQuadCurve(to: top, control: CGPoint(x: rect.midX - 2, y: (base.y + top.y) / 2))
            context.stroke(
                stem,
                with: .color(colors.stem.color),
                style: StrokeStyle(lineWidth: 2, lineCap: .round)
            )

            var leftLeaf = Path()
            leftLeaf.move(to: CGPoint(x: rect.midX - 0.5, y: top.y + 10))
            leftLeaf.addCurve(
                to: CGPoint(x: rect.midX - 15, y: top.y - 2),
                control1: CGPoint(x: rect.midX - 10, y: top.y + 10),
                control2: CGPoint(x: rect.midX - 16, y: top.y + 4)
            )
            leftLeaf.addCurve(
                to: CGPoint(x: rect.midX - 0.5, y: top.y + 10),
                control1: CGPoint(x: rect.midX - 9, y: top.y - 4),
                control2: CGPoint(x: rect.midX - 2, y: top.y + 2)
            )
            leftLeaf.closeSubpath()
            context.fill(leftLeaf, with: .color(colors.hedge.color))

            var rightLeaf = Path()
            rightLeaf.move(to: CGPoint(x: rect.midX + 0.5, y: top.y + 6))
            rightLeaf.addCurve(
                to: CGPoint(x: rect.midX + 14, y: top.y - 6),
                control1: CGPoint(x: rect.midX + 9, y: top.y + 5),
                control2: CGPoint(x: rect.midX + 15, y: top.y)
            )
            rightLeaf.addCurve(
                to: CGPoint(x: rect.midX + 0.5, y: top.y + 6),
                control1: CGPoint(x: rect.midX + 8, y: top.y - 7),
                control2: CGPoint(x: rect.midX + 2, y: top.y - 1)
            )
            rightLeaf.closeSubpath()
            context.fill(rightLeaf, with: .color(colors.hedge.mix(colors.crops[FieldCrop.tea.rawValue], 0.5).color))
        }
    }

    @ViewBuilder
    private var liquidBody: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        ZStack {
            Canvas { context, size in
                let rect = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
                let clip = Path(roundedRect: rect, cornerRadius: 16, style: .continuous)
                context.clip(to: clip)

                context.fill(
                    Path(rect),
                    with: .color(Palette.barTrack)
                )

                let waterTop = rect.minY + rect.height * 0.44
                var water = Path()
                water.move(to: CGPoint(x: rect.minX, y: waterTop))
                water.addQuadCurve(
                    to: CGPoint(x: rect.maxX, y: waterTop),
                    control: CGPoint(x: rect.midX, y: waterTop + 5)
                )
                water.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                water.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                water.closeSubpath()
                context.fill(water, with: .color(Palette.healthScan.opacity(scheme == .dark ? 0.34 : 0.24)))

                var meniscus = Path()
                meniscus.move(to: CGPoint(x: rect.minX + 1, y: waterTop))
                meniscus.addQuadCurve(
                    to: CGPoint(x: rect.maxX - 1, y: waterTop),
                    control: CGPoint(x: rect.midX, y: waterTop + 5)
                )
                context.stroke(
                    meniscus,
                    with: .color(.white.opacity(scheme == .dark ? 0.45 : 0.85)),
                    lineWidth: 1.6
                )

                let drop1 = CGRect(x: rect.midX - 2.5, y: rect.minY + 12, width: 5, height: 5)
                let drop2 = CGRect(x: rect.midX - 8, y: rect.minY + 21, width: 4, height: 4)
                context.fill(Path(ellipseIn: drop1), with: .color(Palette.color(forSource: "codex").opacity(0.72)))
                context.fill(Path(ellipseIn: drop2), with: .color(Palette.color(forSource: "zcode").opacity(0.72)))

                let caustic = CGRect(x: rect.minX + 5, y: rect.minY + 6, width: 4, height: rect.height - 12)
                context.fill(
                    Path(roundedRect: caustic, cornerRadius: 2),
                    with: .color(.white.opacity(scheme == .dark ? 0.16 : 0.52))
                )
            }

            if !reduceTransparency {
                Color.clear
                    .padding(4)
                    .themedGlass(.regular, in: .rect(cornerRadius: 16))
                    .opacity(0.35)
            }

            shape
                .strokeBorder(Palette.hairline, lineWidth: 1)
                .padding(4)
        }
    }
}

private struct DashboardEmptyStateCard: View {
    let openSettings: () -> Void

    @Environment(AppModel.self) private var model
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var scheme

    private var emptyContent: (symbol: String, color: Color, title: LocalizedStringKey, detail: Text) {
        if let error = model.storageError ?? model.readError {
            return (
                "exclamationmark.triangle",
                Palette.healthWarn,
                "Storage unavailable",
                Text(error)
            )
        }
        if let refreshCoordinator {
            switch refreshCoordinator.engineStatus {
            case .found:
                break
            case .missing:
                return (
                    "exclamationmark.triangle",
                    Palette.healthWarn,
                    "Collection engine not found",
                    Text("Token Taken could not find the collection engine on this Mac. Reinstall the app or use Scan now in Settings › Harnesses for native harnesses, or turn on iCloud sync.")
                )
            case .invalidOverride:
                return (
                    "exclamationmark.triangle",
                    Palette.healthWarn,
                    "Invalid engine override",
                    Text("The custom collection engine path is invalid or not executable. Fix or clear the override, or turn on iCloud sync to view usage from other Macs.")
                )
            }
        }
        return (
            ThemeKind.current == .field ? "leaf" : "drop",
            ThemeKind.current == .field ? FieldPalette.hedge : Palette.ink2,
            "No usage collected yet",
            Text("Token Taken reads supported agent logs on this Mac. Use Scan now in Settings › Harnesses, or turn on iCloud sync to view usage from other Macs.")
        )
    }

    @ViewBuilder
    var body: some View {
        let content = emptyContent
        let stateContent = VStack(spacing: 16) {
            Image(systemName: content.symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(content.color)
                .frame(width: 48, height: 48)
                .background {
                    if ThemeKind.current != .field {
                        RadiusRole.inner.shape
                            .fill(Palette.barTrack)
                    }
                }
                .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text(content.title)
                    .font(ThemeFont.role(.title, size: 17))
                    .foregroundStyle(Palette.ink1)
                    .multilineTextAlignment(.center)

                content.detail
                    .font(ThemeFont.role(.body))
                    .foregroundStyle(Palette.ink2)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if reduceTransparency && ThemeKind.current == .liquidGlass {
                Button("Open Settings…", action: openSettings)
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            } else {
                Button("Open Settings…", action: openSettings)
                    .themedGlassButton()
                    .controlSize(.regular)
            }
        }
        .padding(28)
        .frame(maxWidth: 460)
        if ThemeKind.current == .field {
            stateContent
        } else {
            stateContent.atmosphereCard(reduceTransparency: reduceTransparency, isDark: scheme == .dark)
        }
    }
}

// MARK: - AppModel status helpers

extension AppModel {
    static let statusIssueDotColor = Palette.healthWarn
    static let statusIssueTextColor = Palette.healthWarn

    var hasStatusIssue: Bool {
        hasSevereStatusIssue || dataIssues.stale > 0 || dataIssues.notablePartialDevices > 0
    }

    var statusIssueNote: LocalizedStringKey? {
        guard hasStatusIssue else { return nil }
        let issues = dataIssues
        let severeSources = issues.failed + issues.unavailable
        if severeSources > 0 {
            return severeSources == 1 ? "1 harness unavailable" : "\(severeSources) harnesses unavailable"
        }
        if issues.stale > 0 {
            return issues.stale == 1 ? "1 harness pending refresh" : "\(issues.stale) harnesses pending refresh"
        }
        if let remoteNote = issues.remoteIssueNote {
            return remoteNote
        }
        if hasSyncBackendIssue {
            return "sync unavailable"
        }
        return nil
    }

    func statusTooltip(refreshCoordinator: RefreshCoordinator?) -> String {
        guard hasStatusIssue else { return "" }
        var lines: [String] = []
        if let refreshCoordinator {
            switch refreshCoordinator.engineStatus {
            case .found:
                break
            case .missing:
                lines.append(String(localized: "Collection engine not found"))
            case .invalidOverride:
                lines.append(String(localized: "Invalid engine override"))
            }
        }
        let health = refreshCoordinator?.health.map { $0.markingStale() } ?? []
        for entry in health {
            let state: String? = switch entry.state {
            case .ok:
                nil
            case .unavailable:
                String(localized: "Unavailable")
            case .failed:
                String(localized: "Failed")
            case .stale:
                String(localized: "Pending refresh")
            case .notInstalled:
                nil
            }
            if let state {
                let name = SourceCatalog.info(for: entry.sourceID).name
                lines.append(String(localized: "\(name): \(state)"))
            }
        }
        for device in remoteDevices {
            let state: String? = switch device.presentationState() {
            case .ok, .stale:
                nil
            case .partial:
                device.hasOnlyMinorPartialGaps ? nil : String(localized: "Partially synced")
            case .unavailable:
                String(localized: "Unavailable")
            }
            if let state {
                lines.append(String(localized: "\(device.displayName): \(state)"))
            }
        }
        if lines.isEmpty, let syncError = refreshCoordinator?.syncErrorSummary, !syncError.isEmpty {
            lines.append(syncError)
        }
        if lines.isEmpty, let error = storageError ?? readError {
            lines.append(error)
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Liquid fill period selector

/// Five-detent liquid-filled selector whose leading meniscus replaces a separate thumb.
private struct PeriodSlider: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private let periods = Period.allCases
    private let controlWidth: CGFloat = 224
    private let trackHeight: CGFloat = 8
    private let trackTop: CGFloat = 6
    private let horizontalInset: CGFloat = 10

    @State private var dragProgress: Double?
    @State private var stretchAmount: CGFloat = 0
    @State private var settleTask: Task<Void, Never>?

    private var selectedIndex: Int {
        periods.firstIndex(of: model.period) ?? 0
    }

    private var currentProgress: Double {
        dragProgress ?? Double(selectedIndex)
    }

    private var activePeriod: Period {
        let index = min(max(Int(currentProgress.rounded()), 0), periods.count - 1)
        return periods[index]
    }

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let span = width - horizontalInset * 2
            let step = span / CGFloat(max(periods.count - 1, 1))
            let centerY = trackTop + trackHeight / 2
            let liquidX = horizontalInset + CGFloat(currentProgress) * step
            let fillWidth = liquidX + 2

            ZStack {
                PeriodGroove(isDark: scheme == .dark)
                    .frame(width: width, height: trackHeight)
                    .position(x: width / 2, y: centerY)

                LiquidPeriodFill(reduceMotion: reduceMotion)
                    .frame(width: fillWidth, height: trackHeight)
                    .position(x: fillWidth / 2, y: centerY)

                ForEach(Array(periods.enumerated()), id: \.element.id) { index, _ in
                    let detentX = horizontalInset + CGFloat(index) * step
                    let isWet = detentX < liquidX - 5
                    Circle()
                        .fill(isWet ? Color.white.opacity(0.85) : Palette.ink3.opacity(0.5))
                        .frame(width: 3, height: 3)
                        .scaleEffect(isWet ? 0.8 : 1)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isWet)
                        .position(x: detentX, y: centerY)
                }

                LiquidMeniscusHead()
                    .frame(width: 16, height: 14)
                    .scaleEffect(
                        x: reduceMotion ? 1 : (1 + 0.35 * stretchAmount),
                        y: reduceMotion ? 1 : (1 - 0.15 * stretchAmount)
                    )
                    .position(x: liquidX, y: centerY)

                ForEach(Array(periods.enumerated()), id: \.element.id) { index, period in
                    let isSelected = activePeriod == period
                    Text(period.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundStyle(isSelected ? Palette.ink1 : Palette.ink3)
                        .lineLimit(1)
                        .fixedSize()
                        .scaleEffect(isSelected ? 1.14 : 1)
                        .frame(minWidth: 36, minHeight: 20)
                        .animation(
                            reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.62),
                            value: activePeriod
                        )
                        .position(x: horizontalInset + CGFloat(index) * step, y: 30)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        settleTask?.cancel()
                        guard abs(value.translation.width) > 1.5 else { return }
                        let clampedX = min(max(value.location.x, horizontalInset), horizontalInset + span)
                        dragProgress = Double((clampedX - horizontalInset) / step)
                        if !reduceMotion {
                            let velocityRatio = min(abs(value.velocity.width) / 650, 1)
                            withAnimation(.interactiveSpring(response: 0.14, dampingFraction: 0.78)) {
                                stretchAmount = velocityRatio
                            }
                        }
                    }
                    .onEnded { value in
                        let clampedX = min(max(value.location.x, horizontalInset), horizontalInset + span)
                        let rawProgress = Double((clampedX - horizontalInset) / step)
                        let targetIndex = min(max(Int(rawProgress.rounded()), 0), periods.count - 1)
                        let target = periods[targetIndex]
                        let wasDragged = dragProgress != nil

                        if wasDragged {
                            let settle: Animation? = reduceMotion
                                ? nil
                                : .spring(response: 0.42, dampingFraction: 0.62)
                            withAnimation(settle) {
                                dragProgress = nil
                                stretchAmount = 0
                                model.period = target
                            }
                        } else {
                            select(target)
                        }
                    }
            )
        }
        .frame(width: controlWidth, height: 42)
        // Focusable only with system keyboard navigation on, so launch shows no focus ring.
        .focusable(interactions: .activate)
        .onKeyPress(.leftArrow) {
            moveSelection(by: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            moveSelection(by: 1)
            return .handled
        }
        .onDisappear {
            settleTask?.cancel()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Usage period"))
        .accessibilityValue(Text(model.period.title))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                moveSelection(by: 1)
            case .decrement:
                moveSelection(by: -1)
            @unknown default:
                break
            }
        }
        .background {
            HStack(spacing: 0) {
                ForEach(periods) { period in
                    Button(period.title) {
                        select(period)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(period.shortcutKey, modifiers: .command)
                    .focusable(false)
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func select(_ period: Period) {
        guard period != model.period else { return }
        let oldIndex = selectedIndex
        let newIndex = periods.firstIndex(of: period) ?? oldIndex
        let distance = abs(newIndex - oldIndex)

        settleTask?.cancel()
        if reduceMotion {
            stretchAmount = 0
            model.period = period
            return
        }

        let peakStretch = min(1.0, 0.55 + 0.15 * CGFloat(distance))
        withAnimation(.easeOut(duration: 0.10)) {
            stretchAmount = peakStretch
        }
        withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
            model.period = period
        }
        settleTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(105))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                stretchAmount = 0
            }
        }
    }

    private func moveSelection(by offset: Int) {
        let newIndex = min(max(selectedIndex + offset, 0), periods.count - 1)
        select(periods[newIndex])
    }
}

private struct PeriodGroove: View {
    let isDark: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        shape
            .fill(isDark ? Color.black.opacity(0.30) : Palette.barTrack)
            .overlay {
                shape
                    .stroke(
                        isDark ? Color.black.opacity(0.45) : Color(hex: "#0F172A").opacity(0.14),
                        lineWidth: 1
                    )
                    .blur(radius: 0.75)
                    .offset(y: 0.5)
                    .mask(shape)
            }
            .shadow(
                color: isDark ? Color.white.opacity(0.06) : Color.white.opacity(0.9),
                radius: 0,
                y: 1
            )
    }
}

private struct LiquidPeriodFill: View {
    let reduceMotion: Bool

    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.controlActiveState) private var controlActiveState
    @State private var windowVisible = true

    /// The sheen only needs redrawing while the window is on screen and key.
    private var sheenActive: Bool { appearsActive && controlActiveState == .key && windowVisible }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        shape
            .fill(
                LinearGradient(
                    gradient: Gradient(stops: [
                        .init(color: Color(hex: "#7CC8F2").opacity(0.55), location: 0),
                        .init(color: Color(hex: "#7CC8F2"), location: 0.45),
                        .init(color: Color(hex: "#3A9BE0"), location: 1),
                    ]),
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(Color.white.opacity(0.55))
                    .frame(height: 1)
                    .padding(.horizontal, 2)
            }
            .overlay(alignment: .leading) {
                if !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !sheenActive)) { context in
                        let phase = context.date.timeIntervalSinceReferenceDate
                            .truncatingRemainder(dividingBy: 3.6) / 3.6
                        let easedPhase = phase * phase * (3 - 2 * phase)
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [.clear, Color.white.opacity(0.45), .clear],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: 60, height: 8)
                            .offset(x: CGFloat(-60 + 320 * easedPhase))
                    }
                }
            }
            .background { WindowVisibilityProbe { windowVisible = $0 } }
            .clipShape(shape)
            .shadow(color: Color(hex: "#7CC8F2").opacity(0.35), radius: 5)
    }
}

private struct LiquidMeniscusHead: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(
                RadialGradient(
                    gradient: Gradient(stops: [
                        .init(color: Color(hex: "#E6F6FF"), location: 0),
                        .init(color: Color(hex: "#E6F6FF"), location: 0.12),
                        .init(color: Color(hex: "#7CC8F2"), location: 0.45),
                        .init(color: Color(hex: "#3A9BE0"), location: 1),
                    ]),
                    center: UnitPoint(x: 0.38, y: 0.30),
                    startRadius: 0,
                    endRadius: 9
                )
            )
            .shadow(color: Color(hex: "#3A9BE0").opacity(0.45), radius: 2, y: 1)
    }
}

extension Period {
    var shortcutKey: KeyEquivalent {
        switch self {
        case .day: "1"
        case .week: "2"
        case .month: "3"
        case .year: "4"
        case .all: "5"
        }
    }
}
