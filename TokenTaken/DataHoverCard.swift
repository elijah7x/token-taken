import AppKit
import Observation
import SwiftUI
import TokenTakenKit

/// Minute-granularity clock that unmounts its `TimelineView` whenever paused or while its hosting
/// window is hidden, minimised, ordered out, or fully occluded, keeping idle wakeups at zero.
struct VisibleMinuteTimeline<Content: View>: View {
    private let paused: Bool
    private let content: (Date) -> Content

    @State private var isWindowVisible = true

    init(
        paused: Bool = false,
        @ViewBuilder content: @escaping (Date) -> Content
    ) {
        self.paused = paused
        self.content = content
    }

    var body: some View {
        Group {
            if !paused && isWindowVisible {
                TimelineView(.everyMinute) { context in
                    content(context.date)
                }
            } else {
                content(Date.now)
            }
        }
        .background {
            WindowVisibilityProbe { isWindowVisible = $0 }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func anchoredPopover<PopoverContent: View>(
        isPresented: Binding<Bool>,
        arrowEdge: Edge = .bottom,
        width: CGFloat? = nil,
        @ViewBuilder content: @escaping () -> PopoverContent
    ) -> some View {
        modifier(
            AnchoredPopoverModifier(
                isPresented: isPresented,
                arrowEdge: arrowEdge,
                width: width,
                closesOnAnchorClick: true,
                popoverContent: content
            )
        )
    }

    @ViewBuilder
    fileprivate func optionalEnvironment<T: AnyObject & Observable>(_ object: T?) -> some View {
        if let object {
            environment(object)
        } else {
            self
        }
    }
}

struct DataHoverCard<Content: View>: View {
    private let width: CGFloat
    private let showsSurface: Bool
    private let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(width: CGFloat = 280, showsSurface: Bool = true, @ViewBuilder content: () -> Content) {
        self.width = width
        self.showsSurface = showsSurface
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        let card = content
            .padding(12)
            .frame(width: width, alignment: .leading)

        if showsSurface {
            card.tooltipSurface(reduceTransparency: reduceTransparency)
        } else {
            card
        }
    }
}

struct DataHoverPopover<Label: View, Content: View>: View {
    private let width: CGFloat
    private let arrowEdge: Edge
    private let label: Label
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPresented = false
    @State private var isPinned = false
    @State private var labelHovered = false
    @State private var popoverHovered = false
    @State private var hoverTask: Task<Void, Never>?

    init(
        width: CGFloat = 280,
        arrowEdge: Edge = .bottom,
        @ViewBuilder label: () -> Label,
        @ViewBuilder content: () -> Content
    ) {
        self.width = width
        self.arrowEdge = arrowEdge
        self.label = label()
        self.content = content()
    }

    var body: some View {
        Button(action: togglePinned) {
            label
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            labelHovered = hovering
            updateHover()
        }
        .onExitCommand(perform: dismiss)
        .modifier(
            AnchoredPopoverModifier(
                isPresented: presentation,
                arrowEdge: arrowEdge,
                width: width,
                closesOnAnchorClick: isPinned
            ) {
                DataHoverCard(width: width, showsSurface: false) {
                    content
                }
                .contentShape(Rectangle())
                .background {
                    PopoverHoverTracker { hovering in
                        popoverHovered = hovering
                        updateHover()
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
                .onExitCommand(perform: dismiss)
            }
        )
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            dismiss()
        }
        .onDisappear(perform: dismiss)
        .transaction { transaction in
            transaction.disablesAnimations = reduceMotion
        }
    }

    private var presentation: Binding<Bool> {
        Binding {
            isPresented
        } set: { presented in
            if presented {
                isPresented = true
            } else {
                dismiss()
            }
        }
    }

    private func updateHover() {
        cancelHoverTask()

        let shouldPresent = labelHovered || popoverHovered
        if shouldPresent {
            isPresented = true
            return
        }
        guard isPresented, !isPinned else { return }

        hoverTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            hoverTask = nil
            guard !labelHovered, !popoverHovered, !isPinned else { return }
            isPresented = false
        }
    }

    private func togglePinned() {
        if isPresented, isPinned {
            dismiss()
        } else {
            cancelHoverTask()
            isPinned = true
            isPresented = true
        }
    }

    private func dismiss() {
        cancelHoverTask()
        labelHovered = false
        popoverHovered = false
        isPinned = false
        isPresented = false
    }

    private func cancelHoverTask() {
        hoverTask?.cancel()
        hoverTask = nil
    }
}

// MARK: - Native AppKit NSPopover anchoring

private struct AnchoredPopoverModifier<PopoverContent: View>: ViewModifier {
    @Binding var isPresented: Bool
    let arrowEdge: Edge
    let width: CGFloat?
    let closesOnAnchorClick: Bool
    let popoverContent: () -> PopoverContent

    @Environment(AppSettings.self) private var settings: AppSettings?
    @Environment(AppModel.self) private var model: AppModel?
    @Environment(MainWindowRouter.self) private var router: MainWindowRouter?
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var coordinator = AnchoredPopoverCoordinator()

    private var isFieldTheme: Bool {
        settings.map { $0.theme == .field } ?? ThemeRuntime.isField
    }

    private var targetAppearance: NSAppearance? {
        settings?.appearance.nsAppearance
    }

    func body(content: Content) -> some View {
        content
            .background {
                PopoverAnchorRepresentable(
                    coordinator: coordinator,
                    arrowEdge: arrowEdge,
                    width: width,
                    isFieldTheme: isFieldTheme,
                    reduceMotion: reduceMotion,
                    closesOnAnchorClick: closesOnAnchorClick,
                    targetAppearance: targetAppearance,
                    onDismiss: handleDismiss,
                    makeContent: makeConfiguredContent
                )
                .allowsHitTesting(false)
                .focusable(false)
                .accessibilityHidden(true)
            }
            .onChange(of: isPresented, initial: true) { _, presented in
                syncCoordinatorConfiguration()
                if presented {
                    if coordinator.isReopenFromClosingClick() {
                        isPresented = false
                        return
                    }
                    coordinator.present()
                } else {
                    coordinator.close()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
                if isPresented || coordinator.isShown {
                    coordinator.close()
                    if isPresented {
                        isPresented = false
                    }
                }
            }
            .onDisappear {
                coordinator.close()
                if isPresented {
                    isPresented = false
                }
            }
    }

    private func syncCoordinatorConfiguration() {
        coordinator.arrowEdge = arrowEdge
        coordinator.width = width
        coordinator.isFieldTheme = isFieldTheme
        coordinator.reduceMotion = reduceMotion
        coordinator.closesOnAnchorClick = closesOnAnchorClick
        coordinator.targetAppearance = targetAppearance
        coordinator.onDismiss = handleDismiss
        coordinator.makeContent = makeConfiguredContent
    }

    private func handleDismiss() {
        if isPresented {
            isPresented = false
        }
    }

    private func makeConfiguredContent() -> AnyView {
        let isField = isFieldTheme
        let resolvedLocale = settings?.language.locale ?? locale
        let root = popoverContent()
            .optionalEnvironment(settings)
            .optionalEnvironment(model)
            .optionalEnvironment(router)
            .optionalEnvironment(refreshCoordinator)
            .environment(\.locale, resolvedLocale)
            .fontDesign(isField ? .serif : .default)
            .transaction { transaction in
                if reduceMotion {
                    transaction.disablesAnimations = true
                }
            }
        return AnyView(root)
    }
}

private struct PopoverAnchorRepresentable: NSViewRepresentable {
    let coordinator: AnchoredPopoverCoordinator
    let arrowEdge: Edge
    let width: CGFloat?
    let isFieldTheme: Bool
    let reduceMotion: Bool
    let closesOnAnchorClick: Bool
    let targetAppearance: NSAppearance?
    let onDismiss: @MainActor () -> Void
    let makeContent: @MainActor () -> AnyView

    func makeCoordinator() -> AnchoredPopoverCoordinator {
        coordinator
    }

    func makeNSView(context: Context) -> PopoverAnchorView {
        let view = PopoverAnchorView(frame: .zero)
        context.coordinator.anchorView = view
        applyConfiguration(to: context.coordinator)
        view.onWindowOrBoundsReady = { [weak coordinator = context.coordinator] in
            coordinator?.presentPendingIfPossible()
        }
        return view
    }

    func updateNSView(_ nsView: PopoverAnchorView, context: Context) {
        context.coordinator.anchorView = nsView
        applyConfiguration(to: context.coordinator)
        if context.coordinator.isShown {
            context.coordinator.refreshOpenContent()
        }
    }

    static func dismantleNSView(_ nsView: PopoverAnchorView, coordinator: AnchoredPopoverCoordinator) {
        nsView.hasPendingPresentation = false
        nsView.onWindowOrBoundsReady = nil
        coordinator.forceCloseAndTeardown()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: PopoverAnchorView,
        context: Context
    ) -> CGSize {
        CGSize(
            width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0,
            height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 0
        )
    }

    private func applyConfiguration(to coordinator: AnchoredPopoverCoordinator) {
        coordinator.arrowEdge = arrowEdge
        coordinator.width = width
        coordinator.isFieldTheme = isFieldTheme
        coordinator.reduceMotion = reduceMotion
        coordinator.closesOnAnchorClick = closesOnAnchorClick
        coordinator.targetAppearance = targetAppearance
        coordinator.onDismiss = onDismiss
        coordinator.makeContent = makeContent
    }
}

private final class PopoverAnchorView: NSView {
    var hasPendingPresentation = false
    var onWindowOrBoundsReady: (@MainActor () -> Void)?

    override var acceptsFirstResponder: Bool { false }
    override var canBecomeKeyView: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        focusRingType = .none
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        notifyIfReady()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        notifyIfReady()
    }

    private func notifyIfReady() {
        guard hasPendingPresentation, window != nil, !bounds.isEmpty, let onWindowOrBoundsReady else { return }
        Task { @MainActor in
            onWindowOrBoundsReady()
        }
    }
}

@MainActor
private final class AnchoredPopoverCoordinator: NSObject, NSPopoverDelegate {
    weak var anchorView: PopoverAnchorView?
    var arrowEdge: Edge = .bottom
    var width: CGFloat?
    var isFieldTheme = false
    var reduceMotion = false
    var closesOnAnchorClick = true
    var targetAppearance: NSAppearance?
    var onDismiss: (@MainActor () -> Void)?
    var makeContent: (@MainActor () -> AnyView)?

    private var popover: NSPopover?
    private var hostingController: NSHostingController<AnyView>?
    private var fixedSize: NSSize?
    private var fixedScrolls = false
    private var wantsPresentation = false {
        didSet {
            anchorView?.hasPendingPresentation = wantsPresentation && !isShown
        }
    }
    private var closingPress: (windowID: ObjectIdentifier, timestamp: TimeInterval)?
    private var lastAnchorRectInWindow: NSRect?
    private weak var lastWindow: NSWindow?
    private var pendingShowTask: Task<Void, Never>?
    private nonisolated(unsafe) var resignActiveObserver: NSObjectProtocol?
    private nonisolated(unsafe) var escapeMonitor: Any?

    var isShown: Bool {
        popover?.isShown == true
    }

    deinit {
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
        }
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
        }
    }

    func present() {
        wantsPresentation = true
        pendingShowTask?.cancel()
        pendingShowTask = nil

        if isShown {
            refreshOpenContent()
            return
        }
        presentIfReady(remainingAttempts: 6)
    }

    func presentPendingIfPossible() {
        guard wantsPresentation, !isShown else { return }
        guard let anchorView, anchorView.window != nil, !anchorView.bounds.isEmpty else { return }
        pendingShowTask?.cancel()
        pendingShowTask = nil
        showNow()
    }

    func refreshOpenContent() {
        guard let popover, popover.isShown, let hostingController, let makeContent else { return }
        popover.animates = !reduceMotion
        let desiredAppearance = targetAppearance ?? anchorView?.window?.appearance
        if popover.appearance != desiredAppearance {
            popover.appearance = desiredAppearance
        }
        let size = fixedSize ?? popover.contentSize
        hostingController.rootView = wrappedRoot(for: makeContent(), size: size, scrolls: fixedScrolls)
    }

    func isReopenFromClosingClick() -> Bool {
        guard let press = closingPress else { return false }
        closingPress = nil
        guard let event = NSApp.currentEvent,
              event.type == .leftMouseDown || event.type == .leftMouseUp,
              let window = event.window,
              ObjectIdentifier(window) == press.windowID,
              event.timestamp >= press.timestamp,
              event.timestamp - press.timestamp < 1.0,
              let rect = currentAnchorRect(in: window)
        else {
            return false
        }
        return rect.contains(event.locationInWindow)
    }

    func close() {
        wantsPresentation = false
        pendingShowTask?.cancel()
        pendingShowTask = nil
        closingPress = nil
        removeActiveMonitors()
        if let closingPopover = popover {
            hostingController?.rootView = AnyView(EmptyView())
            hostingController = nil
            popover = nil
            fixedSize = nil
            fixedScrolls = false
            closingPopover.delegate = nil
            if closingPopover.isShown {
                closingPopover.performClose(nil)
            }
        }
    }

    func forceCloseAndTeardown() {
        wantsPresentation = false
        pendingShowTask?.cancel()
        pendingShowTask = nil
        closingPress = nil
        removeActiveMonitors()
        if let closingPopover = popover {
            hostingController?.rootView = AnyView(EmptyView())
            hostingController = nil
            popover = nil
            fixedSize = nil
            fixedScrolls = false
            closingPopover.delegate = nil
            closingPopover.animates = false
            if closingPopover.isShown {
                closingPopover.performClose(nil)
            }
            closingPopover.contentViewController = nil
        }
        anchorView = nil
    }

    func popoverShouldClose(_ popover: NSPopover) -> Bool {
        guard popover === self.popover else { return true }
        if !closesOnAnchorClick,
           let event = NSApp.currentEvent,
           event.type == .leftMouseDown,
           let window = event.window,
           let rect = currentAnchorRect(in: window),
           rect.contains(event.locationInWindow) {
            return false
        }
        return true
    }

    func popoverWillClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        if let event = NSApp.currentEvent,
           event.type == .leftMouseDown,
           let window = event.window,
           let rect = currentAnchorRect(in: window),
           rect.contains(event.locationInWindow) {
            closingPress = (ObjectIdentifier(window), event.timestamp)
        } else {
            closingPress = nil
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard (notification.object as? NSPopover) === popover else { return }
        wantsPresentation = false
        if NSEvent.pressedMouseButtons & 1 == 0 {
            closingPress = nil
        }
        teardownPopover()
        let onDismiss = self.onDismiss
        Task { @MainActor in
            onDismiss?()
        }
    }

    private func presentIfReady(remainingAttempts: Int) {
        guard wantsPresentation, !isShown else { return }
        if let anchorView, anchorView.window != nil, !anchorView.bounds.isEmpty {
            showNow()
            return
        }
        guard remainingAttempts > 0 else {
            wantsPresentation = false
            let onDismiss = self.onDismiss
            Task { @MainActor in
                onDismiss?()
            }
            return
        }
        pendingShowTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, let self else { return }
            self.presentIfReady(remainingAttempts: remainingAttempts - 1)
        }
    }

    private func showNow() {
        guard wantsPresentation, !isShown else { return }
        guard let anchorView,
              let window = anchorView.window,
              !anchorView.bounds.isEmpty,
              let makeContent
        else {
            wantsPresentation = false
            let onDismiss = self.onDismiss
            Task { @MainActor in
                onDismiss?()
            }
            return
        }

        let rawContent = makeContent()
        let measured = measureSize(of: rawContent, in: window)
        fixedSize = measured.size
        fixedScrolls = measured.scrolls

        let host = NSHostingController(
            rootView: wrappedRoot(for: rawContent, size: measured.size, scrolls: measured.scrolls)
        )
        host.sizingOptions = []

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !reduceMotion
        popover.appearance = targetAppearance ?? window.appearance
        popover.contentViewController = host
        popover.contentSize = measured.size
        popover.delegate = self

        hostingController = host
        self.popover = popover
        anchorView.hasPendingPresentation = false
        closingPress = nil
        lastWindow = window
        lastAnchorRectInWindow = anchorView.convert(anchorView.bounds, to: nil)
        installActiveMonitors()

        let preferredEdge = Self.preferredRectEdge(for: arrowEdge, in: anchorView)
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: preferredEdge)
    }

    private func measureSize(of content: AnyView, in window: NSWindow) -> (size: NSSize, scrolls: Bool) {
        let effectiveAppearance = targetAppearance ?? window.effectiveAppearance

        let resolvedWidth: CGFloat
        if let width, width > 0 {
            resolvedWidth = width.rounded(.up)
        } else {
            let naturalHost = NSHostingView(rootView: content)
            naturalHost.appearance = effectiveAppearance
            let naturalFitting = naturalHost.fittingSize
            resolvedWidth = (naturalFitting.width > 0 ? naturalFitting.width : 280).rounded(.up)
        }

        let widthConstrained = AnyView(
            content
                .frame(width: resolvedWidth, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        )
        let heightHost = NSHostingView(rootView: widthConstrained)
        heightHost.appearance = effectiveAppearance
        let rawHeight = heightHost.fittingSize.height.rounded(.up)
        let measuredHeight = rawHeight > 0 ? rawHeight : 80

        var clampedHeight = measuredHeight
        if let visibleHeight = (window.screen ?? NSScreen.main)?.visibleFrame.height, visibleHeight > 0 {
            clampedHeight = min(clampedHeight, (visibleHeight * 0.8).rounded(.down))
        }

        return (
            size: NSSize(width: resolvedWidth, height: clampedHeight),
            scrolls: measuredHeight > clampedHeight
        )
    }

    private func wrappedRoot(for content: AnyView, size: NSSize, scrolls: Bool) -> AnyView {
        let isField = isFieldTheme
        let constrained = content
            .frame(width: size.width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        if scrolls {
            return AnyView(
                ScrollView {
                    constrained
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .background {
                    if isField {
                        Palette.cardSurface
                    }
                }
            )
        }
        return AnyView(
            constrained
                .frame(width: size.width, height: size.height, alignment: .topLeading)
                .clipped()
                .background {
                    if isField {
                        Palette.cardSurface
                    }
                }
        )
    }

    private func currentAnchorRect(in window: NSWindow) -> NSRect? {
        if let anchorView, anchorView.window === window {
            return anchorView.convert(anchorView.bounds, to: nil)
        }
        if lastWindow === window {
            return lastAnchorRectInWindow
        }
        return nil
    }

    private func installActiveMonitors() {
        removeActiveMonitors()
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.close()
                self.onDismiss?()
            }
        }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty
            else {
                return event
            }
            let consumed = MainActor.assumeIsolated { () -> Bool in
                guard let self, self.isShown else { return false }
                self.close()
                let onDismiss = self.onDismiss
                Task { @MainActor in
                    onDismiss?()
                }
                return true
            }
            return consumed ? nil : event
        }
    }

    private func removeActiveMonitors() {
        if let resignActiveObserver {
            NotificationCenter.default.removeObserver(resignActiveObserver)
            self.resignActiveObserver = nil
        }
        if let escapeMonitor {
            NSEvent.removeMonitor(escapeMonitor)
            self.escapeMonitor = nil
        }
    }

    private func teardownPopover() {
        removeActiveMonitors()
        hostingController?.rootView = AnyView(EmptyView())
        hostingController = nil
        popover?.contentViewController = nil
        popover?.delegate = nil
        popover = nil
        fixedSize = nil
        fixedScrolls = false
    }

    private static func preferredRectEdge(for edge: Edge, in view: NSView) -> NSRectEdge {
        switch edge {
        case .top:
            view.isFlipped ? .minY : .maxY
        case .bottom:
            view.isFlipped ? .maxY : .minY
        case .leading:
            view.userInterfaceLayoutDirection == .rightToLeft ? .maxX : .minX
        case .trailing:
            view.userInterfaceLayoutDirection == .rightToLeft ? .minX : .maxX
        }
    }
}

private struct PopoverHoverTracker: NSViewRepresentable {
    let onHoverChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> PopoverHoverTrackingNSView {
        let view = PopoverHoverTrackingNSView(frame: .zero)
        view.onHoverChange = onHoverChange
        return view
    }

    func updateNSView(_ nsView: PopoverHoverTrackingNSView, context: Context) {
        nsView.onHoverChange = onHoverChange
    }

    static func dismantleNSView(_ nsView: PopoverHoverTrackingNSView, coordinator: ()) {
        nsView.teardown()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: PopoverHoverTrackingNSView,
        context: Context
    ) -> CGSize {
        CGSize(
            width: proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 0,
            height: proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 0
        )
    }
}

private final class PopoverHoverTrackingNSView: NSView {
    var onHoverChange: (@MainActor (Bool) -> Void)?
    private var trackingArea: NSTrackingArea?
    private var isInside = false

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            isInside = false
        }
    }

    func teardown() {
        onHoverChange = nil
        isInside = false
        if let trackingArea {
            removeTrackingArea(trackingArea)
            self.trackingArea = nil
        }
    }

    override func mouseEntered(with event: NSEvent) {
        guard !isInside else { return }
        isInside = true
        onHoverChange?(true)
    }

    override func mouseExited(with event: NSEvent) {
        guard isInside else { return }
        isInside = false
        onHoverChange?(false)
    }
}

struct DeviceSyncAgeHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("All usage up to the last sync is included.")
            Text("Newer activity syncs automatically the next time Token Taken runs on that Mac.")
                .foregroundStyle(Palette.ink3)
        }
        .font(ThemeFont.role(.caption))
        .foregroundStyle(Palette.ink2)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct PartialDataHelp: View {
    let reasons: Set<RemoteDeviceStatus.PartialReason>
    var actionTitle: LocalizedStringKey? = nil
    var action: (() -> Void)? = nil

    init(
        reasons: Set<RemoteDeviceStatus.PartialReason> = [],
        actionTitle: LocalizedStringKey? = nil,
        action: (() -> Void)? = nil
    ) {
        self.reasons = reasons
        self.actionTitle = actionTitle
        self.action = action
    }

    private var hasOnlyMinorGaps: Bool {
        !reasons.isEmpty && reasons.subtracting([.hourlyUnavailable, .sourceSkipped, .deviceStale]).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if reasons.isEmpty {
                Text("One or more harnesses on that Mac haven't refreshed recently.")
            } else {
                if reasons.contains(.dailyUnavailable) {
                    Text("Daily history files for this Mac are still syncing or couldn't be read; recent hourly usage is shown.")
                } else if reasons.contains(.hourlyUnavailable) {
                    Text("Only the recent hourly breakdown is missing; daily totals are fully synced.")
                }
                if reasons.contains(.accountPending) {
                    Text("Account usage files are still syncing or couldn't be read, so that account's history isn't included yet.")
                }
                if reasons.contains(.deviceStale) {
                    Text("All usage up to the last sync is included; newer activity syncs automatically when Token Taken next runs on that Mac.")
                }
                if reasons.contains(.sourceSkipped) {
                    Text("Some harnesses skipped a few unreadable log lines; valid sessions are counted.")
                }
                if reasons.contains(.sourceStaleOrUnavailable) {
                    Text("One or more harnesses on that Mac haven't refreshed recently.")
                }
            }

            Text(
                hasOnlyMinorGaps
                    ? "Core token usage is counted; impact on totals is typically minimal."
                    : "Totals reflect currently readable data and update when sync or harness collection completes."
            )
            .foregroundStyle(Palette.ink3)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.roleAccent)
                    .contentShape(Rectangle())
            }
        }
        .font(ThemeFont.role(.caption))
        .foregroundStyle(Palette.ink2)
        .fixedSize(horizontal: false, vertical: true)
    }
}
