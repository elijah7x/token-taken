import AppKit
import AppUpdateKit
import Observation
import QuartzCore
import SwiftUI
import TokenTakenKit

@Observable
@MainActor
private final class MenuBarHostState {
    var refreshCoordinator: RefreshCoordinator?

    init(refreshCoordinator: RefreshCoordinator?) {
        self.refreshCoordinator = refreshCoordinator
    }
}

@MainActor
private struct MenuBarMeasuredContentView: View {
    let settings: AppSettings
    let model: AppModel
    let router: MainWindowRouter
    let hostState: MenuBarHostState
    let onDismiss: () -> Void

    var body: some View {
        let locale = settings.language.locale ?? .autoupdatingCurrent
        let content = MenuBarContent(isPanelVisible: true, onDismiss: onDismiss)
            .id(settings.formatRevision)
            .fixedSize(horizontal: false, vertical: true)
            .environment(settings)
            .environment(model)
            .environment(router)
            .environment(\.locale, locale)
            .fontDesign(settings.theme == .field ? .serif : .default)

        if let refreshCoordinator = hostState.refreshCoordinator {
            content.environment(refreshCoordinator)
        } else {
            content
        }
    }
}

@MainActor
private struct MenuBarHostedRootView: View {
    let settings: AppSettings
    let model: AppModel
    let router: MainWindowRouter
    let hostState: MenuBarHostState
    let onDismiss: () -> Void
    let onHeightChange: (CGFloat) -> Void

    var body: some View {
        ScrollView(.vertical) {
            MenuBarMeasuredContentView(
                settings: settings,
                model: model,
                router: router,
                hostState: hostState,
                onDismiss: onDismiss
            )
            .onGeometryChange(for: CGFloat.self, of: \.size.height) { newHeight in
                if newHeight > 0 {
                    onHeightChange(newHeight)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.automatic)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

@MainActor
final class MenuBarController: NSObject {
    private static let panelWidth: CGFloat = 332
    private static let screenEdgeMargin: CGFloat = 8
    private static let statusTitleFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    private let settings: AppSettings
    private let model: AppModel
    private let router: MainWindowRouter
    private let hostState: MenuBarHostState

    private var statusItem: NSStatusItem?
    private var panel: MenuBarPanel?
    private var hostingView: NSHostingView<MenuBarHostedRootView>?
    private var lastAppliedTitle: String?
    private var isTornDown = false
    private var isPresentingPanel = false
    private var statusObservationGeneration: UInt64 = 0
    private var panelObservationGeneration: UInt64 = 0

    private var globalMouseMonitor: Any?
    private var localMouseMonitor: Any?
    private var localKeyMonitor: Any?
    private var workspaceActivationObserver: NSObjectProtocol?
    private var screenParametersObserver: NSObjectProtocol?

    init(
        settings: AppSettings,
        model: AppModel,
        router: MainWindowRouter,
        refreshCoordinator: RefreshCoordinator? = nil
    ) {
        self.settings = settings
        self.model = model
        self.router = router
        self.hostState = MenuBarHostState(refreshCoordinator: refreshCoordinator)
        super.init()
    }

    var isPanelVisible: Bool {
        panel?.isVisible ?? false
    }

    func updateRefreshCoordinator(_ coordinator: RefreshCoordinator?) {
        hostState.refreshCoordinator = coordinator
    }

    func install() {
        guard statusItem == nil else { return }
        isTornDown = false

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let glyph = NSImage(named: "MenuBarGlyph") {
                let template = (glyph.copy() as? NSImage) ?? glyph
                template.isTemplate = true
                button.image = template
            }
            button.imagePosition = .imageLeading
            button.font = Self.statusTitleFont
            button.setAccessibilityLabel(String(localized: "Token Taken"))
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
        }
        statusItem = item

        let prewarmed = MenuBarPanel()
        prewarmed.appearance = settings.appearance.nsAppearance
        prewarmed.onCancelOperation = { [weak self] in
            self?.dismissPanel()
        }
        panel = prewarmed

        syncStatusItemAndAppearance()
        startObservingStatusItem()
    }

    func teardown() {
        isTornDown = true
        statusObservationGeneration &+= 1
        dismissPanel()

        panel?.onCancelOperation = nil
        panel = nil

        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        lastAppliedTitle = nil
    }

    func dismissPanel() {
        panelObservationGeneration &+= 1
        removeTransientDismissListeners()

        if let panel, panel.isVisible {
            panel.orderOut(nil)
        }
        if let hostingView {
            hostingView.removeFromSuperview()
            self.hostingView = nil
        }
    }

    #if DEBUG
    func presentPanelForTesting() {
        if statusItem == nil {
            install()
        }
        guard let panel else { return }
        if panel.isVisible {
            syncVisiblePanelHeight(animated: false)
            panel.orderFrontRegardless()
            panel.makeKey()
            return
        }
        openPanel(panel)
    }
    #endif

    // MARK: - Status Item Observation

    private func startObservingStatusItem() {
        statusObservationGeneration &+= 1
        let generation = statusObservationGeneration
        registerStatusObservation(generation: generation)
    }

    private func registerStatusObservation(generation: UInt64) {
        guard !isTornDown, statusObservationGeneration == generation else { return }
        withObservationTracking {
            _ = model.todaySummary.total.total
            _ = settings.formatRevision
            _ = settings.appearance
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isTornDown, self.statusObservationGeneration == generation else { return }
                self.syncStatusItemAndAppearance()
                self.registerStatusObservation(generation: generation)
            }
        }
    }

    private func syncStatusItemAndAppearance() {
        panel?.appearance = settings.appearance.nsAppearance

        guard let button = statusItem?.button else { return }
        let formatted = " " + TokenFormat.short(model.todaySummary.total.total)
        guard formatted != lastAppliedTitle else { return }
        lastAppliedTitle = formatted
        button.font = Self.statusTitleFont
        button.title = formatted
    }

    // MARK: - Panel Presentation (Zero Disk / SQLite I/O)

    @objc private func handleStatusItemClick(_ sender: AnyObject?) {
        guard let panel else { return }
        if panel.isVisible {
            dismissPanel()
        } else {
            openPanel(panel)
        }
    }

    private func openPanel(_ panel: MenuBarPanel) {
        isPresentingPanel = true
        defer { isPresentingPanel = false }

        panel.appearance = settings.appearance.nsAppearance

        if let existing = hostingView {
            existing.removeFromSuperview()
            hostingView = nil
        }

        let rootView = MenuBarHostedRootView(
            settings: settings,
            model: model,
            router: router,
            hostState: hostState,
            onDismiss: { [weak self] in
                self?.dismissPanel()
            },
            onHeightChange: { [weak self] newHeight in
                Task { @MainActor [weak self] in
                    self?.applyDynamicContentHeight(newHeight)
                }
            }
        )

        let fittedHeight = measureNaturalContentHeight(appearance: panel.appearance)
        let hosting = NSHostingView(rootView: rootView)
        hosting.appearance = panel.appearance
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        hosting.frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: fittedHeight)
        panel.visualEffectView.addSubview(hosting)
        hostingView = hosting

        let (origin, clampedHeight) = computeAnchorOriginAndHeight(desiredHeight: fittedHeight)

        panel.present(at: origin, height: clampedHeight)
        hosting.frame = panel.visualEffectView.bounds
        panel.visualEffectView.layoutSubtreeIfNeeded()
        panel.invalidateShadow()

        panel.orderFrontRegardless()
        panel.makeKey()

        installTransientDismissListeners()
        startObservingVisiblePanelState()
        hostState.refreshCoordinator?.refreshRemotesIfNeeded()
    }

    private func startObservingVisiblePanelState() {
        panelObservationGeneration &+= 1
        let generation = panelObservationGeneration
        registerVisiblePanelObservation(generation: generation)
    }

    private func registerVisiblePanelObservation(generation: UInt64) {
        guard !isTornDown,
              panelObservationGeneration == generation,
              panel?.isVisible == true
        else {
            return
        }

        withObservationTracking {
            _ = model.todaySummary
            _ = settings.theme
            _ = settings.formatRevision
            _ = hostState.refreshCoordinator
            _ = TokenTakenUpdates.shared.updater.justUpdated
            _ = TokenTakenUpdates.shared.updater.phase
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      !self.isTornDown,
                      self.panelObservationGeneration == generation,
                      self.panel?.isVisible == true
                else {
                    return
                }
                self.syncVisiblePanelHeight(animated: true)
                self.registerVisiblePanelObservation(generation: generation)
            }
        }
    }

    private func measureNaturalContentHeight(appearance: NSAppearance?) -> CGFloat {
        let measured = MenuBarMeasuredContentView(
            settings: settings,
            model: model,
            router: router,
            hostState: hostState,
            onDismiss: {}
        )
        let probe = NSHostingView(rootView: measured)
        probe.appearance = appearance
        probe.frame = NSRect(x: 0, y: 0, width: Self.panelWidth, height: MenuBarPanel.initialHeight)
        probe.layoutSubtreeIfNeeded()
        return max(MenuBarPanel.minHeight, probe.fittingSize.height.rounded(.up))
    }

    private func syncVisiblePanelHeight(animated: Bool) {
        guard let panel, panel.isVisible, hostingView != nil else { return }
        let desiredHeight = measureNaturalContentHeight(appearance: panel.appearance)
        panel.updateHeightKeepingTopEdge(desiredHeight, animated: animated)
    }

    private func applyDynamicContentHeight(_ measuredHeight: CGFloat) {
        guard let panel, panel.isVisible, hostingView != nil else { return }
        let desiredHeight = max(MenuBarPanel.minHeight, measuredHeight.rounded(.up))
        panel.updateHeightKeepingTopEdge(desiredHeight, animated: true)
    }

    private func computeAnchorOriginAndHeight(desiredHeight: CGFloat) -> (NSPoint, CGFloat) {
        let panelWidth = Self.panelWidth

        if let button = statusItem?.button,
           let buttonWindow = button.window,
           buttonWindow.frame.width > 0
        {
            let buttonRectInWindow = button.convert(button.bounds, to: nil)
            let buttonScreenRect = buttonWindow.convertToScreen(buttonRectInWindow)
            if buttonScreenRect.width > 0,
               buttonScreenRect.height > 0,
               buttonScreenRect.minX != 0 || buttonScreenRect.minY != 0
            {
                let targetScreen = NSScreen.screens.first(where: {
                    $0.frame.contains(NSPoint(x: buttonScreenRect.midX, y: buttonScreenRect.midY))
                }) ?? buttonWindow.screen ?? NSScreen.main ?? NSScreen.screens.first

                let visibleFrame = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                let idealX = buttonScreenRect.midX - (panelWidth / 2.0)
                let minX = visibleFrame.minX + Self.screenEdgeMargin
                let maxX = max(minX, visibleFrame.maxX - panelWidth - Self.screenEdgeMargin)
                let clampedX = min(max(idealX, minX), maxX)

                let topEdgeY = min(buttonScreenRect.minY - 6.0, visibleFrame.maxY - 4.0)
                let maxAvailableHeight = max(
                    MenuBarPanel.minHeight,
                    (topEdgeY - (visibleFrame.minY + Self.screenEdgeMargin)).rounded(.down)
                )
                let clampedHeight = min(desiredHeight.rounded(.up), maxAvailableHeight)
                let clampedY = max(visibleFrame.minY + Self.screenEdgeMargin, topEdgeY - clampedHeight)

                return (NSPoint(x: clampedX, y: clampedY), clampedHeight)
            }
        }

        let fallbackScreen = NSScreen.main ?? NSScreen.screens.first
        let visibleFrame = fallbackScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let topEdgeY = visibleFrame.maxY - 6.0
        let maxAvailableHeight = max(
            MenuBarPanel.minHeight,
            (topEdgeY - (visibleFrame.minY + Self.screenEdgeMargin)).rounded(.down)
        )
        let clampedHeight = min(desiredHeight.rounded(.up), maxAvailableHeight)
        let originX = max(
            visibleFrame.minX + Self.screenEdgeMargin,
            visibleFrame.maxX - panelWidth - 12.0
        )
        let originY = max(visibleFrame.minY + Self.screenEdgeMargin, topEdgeY - clampedHeight)
        return (NSPoint(x: originX, y: originY), clampedHeight)
    }

    // MARK: - Transient Event & Notification Monitors

    private func installTransientDismissListeners() {
        removeTransientDismissListeners()

        globalMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            let targetWindowNumber = event.windowNumber
            let screenPoint = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleExternalClick(at: screenPoint, windowNumber: targetWindowNumber)
            }
        }

        localMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            let targetWindowNumber = event.windowNumber
            let eventWindow = event.window
            let screenPoint = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                if targetWindowNumber == panel.windowNumber
                    || eventWindow === panel
                    || eventWindow?.parent === panel
                {
                    return
                }
                if self.isAnchorStatusItemClick(windowNumber: targetWindowNumber, screenPoint: screenPoint) {
                    return
                }
                self.dismissPanel()
            }
            return event
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let didDismiss: Bool = MainActor.assumeIsolated {
                guard let self, self.panel?.isVisible == true else { return false }
                self.dismissPanel()
                return true
            }
            return didDismiss ? nil : event
        }

        workspaceActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            if let activatedApp = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                if activatedApp == NSRunningApplication.current {
                    return
                }
                if let appBundleID = activatedApp.bundleIdentifier,
                   let mainBundleID = Bundle.main.bundleIdentifier,
                   appBundleID == mainBundleID
                {
                    return
                }
            }
            Task { @MainActor [weak self] in
                self?.dismissPanel()
            }
        }

        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismissPanel()
            }
        }
    }

    private func removeTransientDismissListeners() {
        if let globalMouseMonitor {
            NSEvent.removeMonitor(globalMouseMonitor)
            self.globalMouseMonitor = nil
        }
        if let localMouseMonitor {
            NSEvent.removeMonitor(localMouseMonitor)
            self.localMouseMonitor = nil
        }
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
        if let workspaceActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceActivationObserver)
            self.workspaceActivationObserver = nil
        }
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
    }

    private func handleExternalClick(at screenPoint: NSPoint, windowNumber: Int) {
        guard let panel, panel.isVisible else { return }
        if (panel.windowNumber > 0 && windowNumber == panel.windowNumber)
            || panel.frame.contains(screenPoint)
            || isAnchorStatusItemClick(windowNumber: windowNumber, screenPoint: screenPoint)
        {
            return
        }
        dismissPanel()
    }

    private func isAnchorStatusItemClick(windowNumber: Int, screenPoint: NSPoint) -> Bool {
        if let anchorWindowNumber = statusItem?.button?.window?.windowNumber,
           anchorWindowNumber > 0,
           windowNumber == anchorWindowNumber
        {
            return true
        }
        guard let button = statusItem?.button, let buttonWindow = button.window else {
            return false
        }
        let rectInWindow = button.convert(button.bounds, to: nil)
        let rectOnScreen = buttonWindow.convertToScreen(rectInWindow)
        return rectOnScreen.insetBy(dx: -2, dy: -2).contains(screenPoint)
    }
}

// MARK: - Prewarmed Non-Activating Frosted Panel

@MainActor
private final class MenuBarPanel: NSPanel {
    static let panelWidth: CGFloat = 332
    static let cornerRadius: CGFloat = 16
    static let initialHeight: CGFloat = 280
    static let minHeight: CGFloat = 120

    let visualEffectView: MenuBarVisualEffectView
    var onCancelOperation: (() -> Void)?

    private var targetHeight: CGFloat = MenuBarPanel.initialHeight

    init() {
        let contentRect = NSRect(x: 0, y: 0, width: Self.panelWidth, height: Self.initialHeight)
        let effectView = MenuBarVisualEffectView(frame: contentRect, cornerRadius: Self.cornerRadius)
        self.visualEffectView = effectView

        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovable = false
        isMovableByWindowBackground = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        effectView.autoresizingMask = [.width, .height]
        contentView = effectView
    }

    override var canBecomeKey: Bool {
        true
    }

    override var canBecomeMain: Bool {
        false
    }

    override func cancelOperation(_ sender: Any?) {
        onCancelOperation?()
    }

    func present(at origin: NSPoint, height: CGFloat) {
        let clampedHeight = max(Self.minHeight, height).rounded(.up)
        targetHeight = clampedHeight
        let nextFrame = NSRect(
            x: origin.x.rounded(.toNearestOrAwayFromZero),
            y: origin.y.rounded(.toNearestOrAwayFromZero),
            width: Self.panelWidth,
            height: clampedHeight
        )
        setFrame(nextFrame, display: false, animate: false)
    }

    func updateHeightKeepingTopEdge(_ newHeight: CGFloat, animated: Bool) {
        let roundedHeight = max(Self.minHeight, newHeight.rounded(.up))
        let currentFrame = frame
        let topY = currentFrame.maxY

        let visibleFrame = (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
        let clampedHeight: CGFloat
        let newOriginY: CGFloat
        if let visibleFrame {
            let maxAvailableHeight = max(Self.minHeight, (topY - visibleFrame.minY - 8).rounded(.down))
            clampedHeight = min(roundedHeight, maxAvailableHeight)
            newOriginY = max(visibleFrame.minY + 8, topY - clampedHeight)
        } else {
            clampedHeight = roundedHeight
            newOriginY = topY - clampedHeight
        }

        let targetOriginY = newOriginY.rounded(.toNearestOrAwayFromZero)
        guard abs(targetHeight - clampedHeight) > 0.5 || abs(currentFrame.minY - targetOriginY) > 0.5 else {
            return
        }
        targetHeight = clampedHeight

        let updatedFrame = NSRect(
            x: currentFrame.minX,
            y: targetOriginY,
            width: Self.panelWidth,
            height: clampedHeight
        )

        if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.animator().setFrame(updatedFrame, display: true)
            } completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.visualEffectView.layoutSubtreeIfNeeded()
                    self?.invalidateShadow()
                }
            }
        } else {
            setFrame(updatedFrame, display: true, animate: false)
            visualEffectView.layoutSubtreeIfNeeded()
            invalidateShadow()
        }
    }
}

@MainActor
private final class MenuBarVisualEffectView: NSVisualEffectView {
    private static var cornerMaskCache: [Int: NSImage] = [:]
    private let cornerRadiusValue: CGFloat
    private var lastAppliedIsDark: Bool?

    init(frame frameRect: NSRect, cornerRadius: CGFloat) {
        self.cornerRadiusValue = cornerRadius
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        maskImage = Self.makeCornerMaskImage(cornerRadius: cornerRadius)
        wantsLayer = true
        applyAppearanceStyling()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceStyling()
    }

    private func applyAppearanceStyling() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        guard lastAppliedIsDark != isDark else { return }
        lastAppliedIsDark = isDark
        effectiveAppearance.performAsCurrentDrawingAppearance {
            guard let layer else { return }
            layer.cornerRadius = cornerRadiusValue
            layer.cornerCurve = .continuous
            layer.masksToBounds = true
            layer.borderWidth = 0.5
            let borderColor = isDark
                ? NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 0.14)
                : NSColor(srgbRed: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0, alpha: 0.12)
            layer.borderColor = borderColor.cgColor
        }
    }

    private static func makeCornerMaskImage(cornerRadius: CGFloat) -> NSImage {
        let cacheKey = Int((cornerRadius * 10.0).rounded())
        if let cached = cornerMaskCache[cacheKey] {
            return cached
        }
        let cap = ceil(cornerRadius * CALayer.cornerCurveExpansionFactor(.continuous)) + 1.0
        let edge = (cap * 2.0) + 2.0
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            context.clear(rect)
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            let maskLayer = CALayer()
            maskLayer.frame = CGRect(origin: .zero, size: rect.size)
            maskLayer.backgroundColor = NSColor.black.cgColor
            maskLayer.cornerRadius = cornerRadius
            maskLayer.cornerCurve = .continuous
            maskLayer.render(in: context)
            context.restoreGState()
            return true
        }
        image.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        image.resizingMode = .stretch
        image.isTemplate = false
        cornerMaskCache[cacheKey] = image
        return image
    }
}
