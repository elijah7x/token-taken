import AppKit
import Darwin
import Observation
import SwiftUI

@Observable
@MainActor
private final class MainWindowHostState {
    var refreshCoordinator: RefreshCoordinator?

    init(refreshCoordinator: RefreshCoordinator?) {
        self.refreshCoordinator = refreshCoordinator
    }
}

@MainActor
private struct MainWindowRootContainer: View {
    let settings: AppSettings
    let model: AppModel
    let router: MainWindowRouter
    let hostState: MainWindowHostState

    var body: some View {
        let locale = settings.language.locale ?? .autoupdatingCurrent
        let content = MainWindowView()
            .id(settings.formatRevision)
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
final class MainWindowCoordinator: NSObject, NSWindowDelegate {
    private static let minContentSize = NSSize(width: 900, height: 620)
    private static let defaultContentSize = NSSize(width: 1100, height: 720)
    private static let frameAutosaveName = "TokenTakenMainWindow"

    private let settings: AppSettings
    private let model: AppModel
    private let router: MainWindowRouter
    private let hostState: MainWindowHostState

    private var window: NSWindow?
    private var hostingController: NSHostingController<MainWindowRootContainer>?
    private var activationTask: Task<Void, Never>?
    private var pressureReliefTask: Task<Void, Never>?

    init(
        settings: AppSettings,
        model: AppModel,
        router: MainWindowRouter,
        refreshCoordinator: RefreshCoordinator? = nil
    ) {
        self.settings = settings
        self.model = model
        self.router = router
        self.hostState = MainWindowHostState(refreshCoordinator: refreshCoordinator)
        super.init()
    }

    var refreshCoordinator: RefreshCoordinator? {
        hostState.refreshCoordinator
    }

    var isWindowVisible: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    func updateRefreshCoordinator(_ coordinator: RefreshCoordinator?) {
        hostState.refreshCoordinator = coordinator
    }

    func presentWindow() {
        pressureReliefTask?.cancel()
        pressureReliefTask = nil

        NSApp.setActivationPolicy(.regular)

        if let existingWindow = window {
            activateAndOrderFront(existingWindow)
            return
        }

        let createdWindow = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultContentSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        createdWindow.identifier = NSUserInterfaceItemIdentifier(MainWindowView.windowID)
        createdWindow.isReleasedWhenClosed = false
        createdWindow.tabbingMode = .disallowed
        createdWindow.isMovableByWindowBackground = true
        createdWindow.title = "Token Taken"
        createdWindow.titleVisibility = .hidden
        createdWindow.titlebarAppearsTransparent = true

        let toolbar = NSToolbar(identifier: "TokenTakenMainWindow")
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        createdWindow.toolbar = toolbar
        createdWindow.toolbarStyle = .unified
        createdWindow.titlebarSeparatorStyle = .none

        let rootView = MainWindowRootContainer(
            settings: settings,
            model: model,
            router: router,
            hostState: hostState
        )
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = []
        controller.safeAreaRegions = []

        createdWindow.contentViewController = controller
        createdWindow.contentMinSize = Self.minContentSize
        createdWindow.minSize = Self.minContentSize
        createdWindow.setContentSize(Self.defaultContentSize)
        createdWindow.delegate = self
        createdWindow.center()

        var shouldAutosaveFrame = true
        #if DEBUG
        if SyntheticLaunchOptions.current != nil {
            shouldAutosaveFrame = false
        }
        #endif
        if shouldAutosaveFrame {
            _ = createdWindow.setFrameAutosaveName(Self.frameAutosaveName)
            let restoredContentSize = createdWindow.contentRect(forFrameRect: createdWindow.frame).size
            if restoredContentSize.width < Self.minContentSize.width
                || restoredContentSize.height < Self.minContentSize.height
                || createdWindow.frame.width < Self.minContentSize.width
                || createdWindow.frame.height < Self.minContentSize.height
            {
                createdWindow.setContentSize(
                    NSSize(
                        width: max(restoredContentSize.width, Self.defaultContentSize.width),
                        height: max(restoredContentSize.height, Self.defaultContentSize.height)
                    )
                )
                createdWindow.center()
            }
        }

        hostingController = controller
        window = createdWindow

        activateAndOrderFront(createdWindow)
    }

    func closeWindowIfOpen() {
        activationTask?.cancel()
        activationTask = nil
        pressureReliefTask?.cancel()
        pressureReliefTask = nil
        window?.close()
    }

    private func activateAndOrderFront(_ targetWindow: NSWindow) {
        activationTask?.cancel()
        activationTask = nil

        if targetWindow.isMiniaturized {
            targetWindow.deminiaturize(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
        targetWindow.makeKeyAndOrderFront(nil)
        hostState.refreshCoordinator?.refreshRemotesIfNeeded()

        activationTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard !Task.isCancelled, let self, let activeWindow = self.window else { return }
            if activeWindow.isMiniaturized {
                activeWindow.deminiaturize(nil)
            }
            NSApp.activate(ignoringOtherApps: true)
            activeWindow.makeKeyAndOrderFront(nil)
            self.activationTask = nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow,
              closingWindow === window
        else {
            return
        }

        activationTask?.cancel()
        activationTask = nil

        closingWindow.delegate = nil
        closingWindow.toolbar?.delegate = nil
        closingWindow.toolbar = nil
        closingWindow.contentViewController = nil
        closingWindow.contentView = nil

        hostingController = nil
        window = nil

        if settings.showMenuBarItem {
            NSApp.setActivationPolicy(.accessory)
        }

        pressureReliefTask?.cancel()
        pressureReliefTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self, self.window == nil else { return }
            DispatchQueue.global(qos: .utility).async {
                malloc_zone_pressure_relief(nil, 0)
            }
        }
    }
}
