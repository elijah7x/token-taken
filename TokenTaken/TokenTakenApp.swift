import AppKit
import AppUpdateKit
import Darwin
import Foundation
import TokenTakenKit

#if DEBUG
struct SyntheticLaunchOptions {
    static let current: SyntheticLaunchOptions? = {
        let arguments = Set(CommandLine.arguments)
        let flags = [
            "-synthetic",
            "-synthetic-partial",
            "-synthetic-lens",
            "-synthetic-dark",
            "-synthetic-zh",
            "-synthetic-field",
            "-synthetic-settings",
            "-synthetic-settings-sources",
            "-synthetic-settings-sync",
            "-synthetic-settings-about",
            "-synthetic-menubar",
        ]
        guard flags.contains(where: arguments.contains) else { return nil }
        let section: SettingsSection = if arguments.contains("-synthetic-settings-sources") {
            .sources
        } else if arguments.contains("-synthetic-settings-sync") {
            .sync
        } else if arguments.contains("-synthetic-settings-about") {
            .about
        } else {
            .general
        }
        let opensSettings = arguments.contains("-synthetic-settings")
            || arguments.contains("-synthetic-settings-sources")
            || arguments.contains("-synthetic-settings-sync")
            || arguments.contains("-synthetic-settings-about")
        return SyntheticLaunchOptions(
            partial: arguments.contains("-synthetic-partial"),
            lens: arguments.contains("-synthetic-lens"),
            dark: arguments.contains("-synthetic-dark"),
            simplifiedChinese: arguments.contains("-synthetic-zh"),
            field: arguments.contains("-synthetic-field"),
            settings: opensSettings,
            settingsSection: section,
            menuBar: arguments.contains("-synthetic-menubar")
        )
    }()

    let partial: Bool
    let lens: Bool
    let dark: Bool
    let simplifiedChinese: Bool
    let field: Bool
    let settings: Bool
    let settingsSection: SettingsSection
    let menuBar: Bool

    var remoteDevices: [RemoteDeviceStatus] {
        guard partial else { return [] }
        return [
            RemoteDeviceStatus(
                deviceID: "studio",
                displayName: "Mac Studio",
                lastWrite: Date.now.addingTimeInterval(-5 * 60),
                state: .partial,
                partialReasons: [.hourlyUnavailable]
            ),
            RemoteDeviceStatus(
                deviceID: "mini",
                displayName: "Mac mini",
                lastWrite: Date.now.addingTimeInterval(-3 * 86_400),
                state: .stale
            ),
        ]
    }

    func isolateProcessPaths() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("TokenTakenSynthetic-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        let support = root.appendingPathComponent("Application Support", isDirectory: true)
        let sync = root.appendingPathComponent("Sync", isDirectory: true)
        try? FileManager.default.createDirectory(at: sync, withIntermediateDirectories: true)
        setenv("TOKEN_TAKEN_SUPPORT_DIR", support.path, 1)
        setenv("TOKEN_TAKEN_SYNC_ROOT", sync.path, 1)
    }

    func makeDefaults() -> UserDefaults {
        let suiteName = "io.github.elijah7x.TokenTaken.synthetic.debug"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            fatalError("Could not create the synthetic defaults suite.")
        }
        defaults.removePersistentDomain(forName: suiteName)
        defaults.setPersistentDomain([
            "theme": field ? AppTheme.field.rawValue : AppTheme.liquidGlass.rawValue,
            "appIconChoice": AppIconChoice.liquidGlass.rawValue,
            "liquidView": lens ? LiquidView.lens.rawValue : LiquidView.confluence.rawValue,
            "appearance": dark ? AppAppearance.dark.rawValue : AppAppearance.light.rawValue,
            "appLanguage": simplifiedChinese ? AppLanguage.simplifiedChinese.rawValue : AppLanguage.english.rawValue,
            "numberUnits": NumberUnits.automatic.rawValue,
            "syncEnabled": partial,
            "autoUpdateEnabled": false,
            "updateChannel": UpdateChannel.stable.rawValue,
        ], forName: suiteName)
        return defaults
    }
}
#endif

@main
@MainActor
enum TokenTakenMain {
    static func main() {
        let application = NSApplication.shared
        #if DEBUG
        if SyntheticLaunchOptions.current?.menuBar == true {
            application.setActivationPolicy(.accessory)
        }
        #endif
        let delegate = AppDelegate()
        application.delegate = delegate
        withExtendedLifetime(delegate) {
            application.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var settings: AppSettings?
    private var model: AppModel?
    private var router: MainWindowRouter?
    private var refreshCoordinator: RefreshCoordinator?
    private var storelessMobileReportCoordinator: StorelessMobileReportRemovalCoordinator?
    private var mainWindowCoordinator: MainWindowCoordinator?
    private var menuBarController: MenuBarController?
    private var startupLoadTask: Task<Void, Never>?
    private var didStartUpdater = false
    #if DEBUG
    private var isSynthetic = false
    #endif
    private nonisolated(unsafe) var dayChangedObserver: NSObjectProtocol?

    deinit {
        if let dayChangedObserver {
            NotificationCenter.default.removeObserver(dayChangedObserver)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG
        if let synthetic = SyntheticLaunchOptions.current {
            launchSynthetic(synthetic)
            return
        }
        #endif

        let settings = AppSettings()
        let model = AppModel(settings: settings)
        let router = MainWindowRouter()
        let mainWindowCoordinator = MainWindowCoordinator(
            settings: settings,
            model: model,
            router: router,
            refreshCoordinator: nil
        )
        router.presentMainWindow = { [weak mainWindowCoordinator] in
            mainWindowCoordinator?.presentWindow()
        }
        let menuBarController = MenuBarController(
            settings: settings,
            model: model,
            router: router,
            refreshCoordinator: nil
        )

        self.settings = settings
        self.model = model
        self.router = router
        self.mainWindowCoordinator = mainWindowCoordinator
        self.menuBarController = menuBarController

        installMainMenu()
        settings.onLanguageChange = { [weak self] in
            self?.installMainMenu()
        }
        settings.onShowMenuBarItemChange = { [weak self] show in
            guard let self else { return }
            if show {
                self.menuBarController?.install()
                // The window was closed while hidden, so the Dock icon was kept; return to menu-bar-only.
                if self.mainWindowCoordinator?.isWindowVisible != true {
                    NSApp.setActivationPolicy(.accessory)
                }
            } else {
                self.menuBarController?.teardown()
                if self.mainWindowCoordinator?.isWindowVisible != true {
                    self.mainWindowCoordinator?.presentWindow()
                }
            }
        }
        settings.applyAppearance()
        ThemeAppIcon.apply(choice: settings.appIconChoice, theme: settings.theme)

        if settings.showMenuBarItem {
            menuBarController.install()
        }
        mainWindowCoordinator.presentWindow()

        installDayChangedObserverIfNeeded()
        startUpdaterIfNeeded(settings: settings)
        startInitialStoreLoad(settings: settings, model: model)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        #if DEBUG
        guard !isSynthetic else { return }
        #endif
        refreshCoordinator?.refreshRemotesIfNeeded()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag || mainWindowCoordinator?.isWindowVisible != true {
            menuBarController?.dismissPanel()
            mainWindowCoordinator?.presentWindow()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        startupLoadTask?.cancel()
        startupLoadTask = nil
        storelessMobileReportCoordinator?.stop()
        storelessMobileReportCoordinator = nil
        if let dayChangedObserver {
            NotificationCenter.default.removeObserver(dayChangedObserver)
            self.dayChangedObserver = nil
        }
        menuBarController?.teardown()
        #if DEBUG
        guard !isSynthetic else { return }
        #endif
        _ = TokenTakenUpdates.shared.updater.installStagedOnQuit()
    }

    // MARK: - Startup Helpers

    #if DEBUG
    private func launchSynthetic(_ synthetic: SyntheticLaunchOptions) {
        isSynthetic = true
        synthetic.isolateProcessPaths()

        let settings = AppSettings(defaults: synthetic.makeDefaults())
        let model = AppModel(
            store: SyntheticUsageStore(),
            syntheticRemoteDevices: synthetic.remoteDevices
        )
        let router = MainWindowRouter()
        if synthetic.settings {
            router.route = .settings
            router.settingsSection = synthetic.settingsSection
        }
        let mainWindowCoordinator = MainWindowCoordinator(
            settings: settings,
            model: model,
            router: router,
            refreshCoordinator: nil
        )
        router.presentMainWindow = { [weak mainWindowCoordinator] in
            mainWindowCoordinator?.presentWindow()
        }
        let menuBarController = MenuBarController(
            settings: settings,
            model: model,
            router: router,
            refreshCoordinator: nil
        )

        self.settings = settings
        self.model = model
        self.router = router
        self.mainWindowCoordinator = mainWindowCoordinator
        self.menuBarController = menuBarController

        installMainMenu()
        settings.onLanguageChange = { [weak self] in
            self?.installMainMenu()
        }
        settings.applyAppearance()
        menuBarController.install()

        if synthetic.menuBar {
            NSApp.setActivationPolicy(.accessory)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak menuBarController] in
                menuBarController?.presentPanelForTesting()
            }
        } else {
            mainWindowCoordinator.presentWindow()
        }
    }
    #endif

    private func startInitialStoreLoad(settings: AppSettings, model: AppModel) {
        let databaseURL = AppPaths.databaseLocation
        let tracker = StartupSettingsTracker(settings: settings)
        let initialPeriod = model.period

        startupLoadTask = Task { @MainActor [weak self, weak model] in
            let result = await Task.detached(priority: .userInitiated) {
                Result {
                    try AppModel.openInitialState(
                        databaseURL: databaseURL,
                        settingsSnapshotSyncEnabled: tracker.initialSyncEnabled,
                        syncMode: tracker.initialSyncMode,
                        s3Config: tracker.initialS3Config,
                        period: initialPeriod
                    )
                }
            }.value

            guard let self, let model, !Task.isCancelled else { return }
            switch result {
            case .success(let initial):
                let coordinator = RefreshCoordinator(
                    settings: settings,
                    store: initial.store,
                    initialHealth: initial.health
                )
                coordinator.onChange = { [weak model] in
                    model?.refresh()
                }
                coordinator.onMobileReportRemovalFailureChange = { [weak model] failure in
                    model?.setMobileReportRemovalFailure(failure)
                }
                self.refreshCoordinator = coordinator
                model.applyInitialLoadedStore(
                    initial.store,
                    snapshot: initial.snapshot,
                    coordinator: coordinator
                )
                if settings.syncEnabled != tracker.initialSyncEnabled
                    || settings.syncMode != tracker.initialSyncMode
                    || settings.s3Config != tracker.initialS3Config
                {
                    model.refresh()
                }
                self.mainWindowCoordinator?.updateRefreshCoordinator(coordinator)
                self.menuBarController?.updateRefreshCoordinator(coordinator)
                coordinator.reconcileStartupMobileReportState(
                    observedConfigurations: tracker.observedSyncConfigurations
                )
                coordinator.start()
            case .failure:
                self.storelessMobileReportCoordinator = StorelessMobileReportRemovalCoordinator(
                    settings: settings,
                    model: model,
                    observedConfigurations: tracker.observedSyncConfigurations,
                    persistsToDisk: true
                )
                model.applyStorageError(String(localized: "Could not open the local usage store."))
            }
        }
    }

    private func installDayChangedObserverIfNeeded() {
        guard dayChangedObserver == nil else { return }
        dayChangedObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.model?.refresh()
            }
        }
    }

    private func startUpdaterIfNeeded(settings: AppSettings) {
        guard !didStartUpdater else { return }
        didStartUpdater = true

        let updates = TokenTakenUpdates.shared
        updates.bind(settings: settings)
        updates.updater.consumeLaunchMarker()
        updates.updater.canInstallSilently = { [weak self] in
            guard let self else { return false }
            if self.refreshCoordinator?.isRefreshing == true {
                return false
            }
            if self.menuBarController?.isPanelVisible == true {
                return false
            }
            if self.mainWindowCoordinator?.isWindowVisible == true {
                return false
            }
            if NSApp.modalWindow != nil {
                return false
            }
            if NSApp.isActive, NSApp.keyWindow != nil {
                return false
            }
            return true
        }
        settings.onAutoUpdateEnabledChange = { enabled in
            updates.updater.automaticUpdatePreferenceChanged(enabled: enabled)
        }
        settings.onUpdateChannelChange = { newChannel in
            updates.checker.channelChanged(to: newChannel)
        }
        updates.checker.start(
            automatic: { settings.autoUpdateEnabled },
            channel: settings.updateChannel
        )
    }

    // MARK: - Native Main Menu & Actions

    private func menuLocalized(_ key: String.LocalizationValue, locale: Locale) -> String {
        String(localized: key, locale: locale)
    }

    private func installMainMenu() {
        let locale = settings?.language.locale ?? .autoupdatingCurrent
        let mainMenu = NSMenu()

        // Application Menu
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "Token Taken")

        let aboutItem = NSMenuItem(
            title: menuLocalized("About Token Taken", locale: locale),
            action: #selector(handleOpenAbout(_:)),
            keyEquivalent: ""
        )
        aboutItem.target = self
        appMenu.addItem(aboutItem)

        let checkForUpdatesItem = NSMenuItem(
            title: menuLocalized("Check for Updates…", locale: locale),
            action: #selector(handleCheckForUpdates(_:)),
            keyEquivalent: ""
        )
        checkForUpdatesItem.target = self
        appMenu.addItem(checkForUpdatesItem)

        appMenu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: menuLocalized("Settings…", locale: locale),
            action: #selector(handleOpenSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)

        appMenu.addItem(.separator())

        let servicesItem = NSMenuItem(
            title: menuLocalized("Services", locale: locale),
            action: nil,
            keyEquivalent: ""
        )
        let servicesMenu = NSMenu(title: menuLocalized("Services", locale: locale))
        servicesItem.submenu = servicesMenu
        appMenu.addItem(servicesItem)
        NSApp.servicesMenu = servicesMenu

        appMenu.addItem(.separator())

        let hideItem = NSMenuItem(
            title: menuLocalized("Hide Token Taken", locale: locale),
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        hideItem.target = NSApp
        appMenu.addItem(hideItem)

        let hideOthersItem = NSMenuItem(
            title: menuLocalized("Hide Others", locale: locale),
            action: #selector(NSApplication.hideOtherApplications(_:)),
            keyEquivalent: "h"
        )
        hideOthersItem.keyEquivalentModifierMask = [.command, .option]
        hideOthersItem.target = NSApp
        appMenu.addItem(hideOthersItem)

        let showAllItem = NSMenuItem(
            title: menuLocalized("Show All", locale: locale),
            action: #selector(NSApplication.unhideAllApplications(_:)),
            keyEquivalent: ""
        )
        showAllItem.target = NSApp
        appMenu.addItem(showAllItem)

        appMenu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: menuLocalized("Quit Token Taken", locale: locale),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = NSApp
        appMenu.addItem(quitItem)

        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        // File Menu
        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: menuLocalized("File", locale: locale))

        let refreshItem = NSMenuItem(
            title: menuLocalized("Refresh Now", locale: locale),
            action: #selector(handleRefreshNow(_:)),
            keyEquivalent: "r"
        )
        refreshItem.target = self
        fileMenu.addItem(refreshItem)

        fileMenu.addItem(.separator())

        fileMenu.addItem(
            withTitle: menuLocalized("Close Window", locale: locale),
            action: #selector(NSWindow.performClose(_:)),
            keyEquivalent: "w"
        )

        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        // Edit Menu
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: menuLocalized("Edit", locale: locale))
        editMenu.addItem(
            withTitle: menuLocalized("Undo", locale: locale),
            action: Selector(("undo:")),
            keyEquivalent: "z"
        )
        let redoItem = NSMenuItem(
            title: menuLocalized("Redo", locale: locale),
            action: Selector(("redo:")),
            keyEquivalent: "z"
        )
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(
            withTitle: menuLocalized("Cut", locale: locale),
            action: #selector(NSText.cut(_:)),
            keyEquivalent: "x"
        )
        editMenu.addItem(
            withTitle: menuLocalized("Copy", locale: locale),
            action: #selector(NSText.copy(_:)),
            keyEquivalent: "c"
        )
        editMenu.addItem(
            withTitle: menuLocalized("Paste", locale: locale),
            action: #selector(NSText.paste(_:)),
            keyEquivalent: "v"
        )
        editMenu.addItem(
            withTitle: menuLocalized("Select All", locale: locale),
            action: #selector(NSText.selectAll(_:)),
            keyEquivalent: "a"
        )
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        // Window Menu
        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: menuLocalized("Window", locale: locale))
        windowMenu.addItem(
            withTitle: menuLocalized("Minimize", locale: locale),
            action: #selector(NSWindow.performMiniaturize(_:)),
            keyEquivalent: "m"
        )
        windowMenu.addItem(
            withTitle: menuLocalized("Zoom", locale: locale),
            action: #selector(NSWindow.performZoom(_:)),
            keyEquivalent: ""
        )
        windowMenu.addItem(.separator())
        let bringAllToFrontItem = NSMenuItem(
            title: menuLocalized("Bring All to Front", locale: locale),
            action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: ""
        )
        bringAllToFrontItem.target = NSApp
        windowMenu.addItem(bringAllToFrontItem)
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(handleRefreshNow(_:)):
            return refreshCoordinator != nil && refreshCoordinator?.isRefreshing == false
        case #selector(handleCheckForUpdates(_:)):
            #if DEBUG
            if isSynthetic { return false }
            #endif
            return true
        case #selector(handleOpenAbout(_:)), #selector(handleOpenSettings(_:)):
            return router != nil
        default:
            return true
        }
    }

    @objc private func handleOpenAbout(_ sender: Any?) {
        menuBarController?.dismissPanel()
        router?.settingsSection = .about
        router?.openSettings()
    }

    @objc private func handleCheckForUpdates(_ sender: Any?) {
        menuBarController?.dismissPanel()
        router?.settingsSection = .about
        router?.openSettings()
        #if DEBUG
        guard !isSynthetic else { return }
        #endif
        Task { await TokenTakenUpdates.shared.checker.checkNow() }
    }

    @objc private func handleOpenSettings(_ sender: Any?) {
        menuBarController?.dismissPanel()
        router?.openSettings()
    }

    @objc private func handleRefreshNow(_ sender: Any?) {
        guard let refreshCoordinator, !refreshCoordinator.isRefreshing else { return }
        Task { await refreshCoordinator.refresh(userInitiated: true) }
    }
}

@MainActor
private final class StartupSettingsTracker {
    let initialSyncEnabled: Bool
    let initialSyncMode: SyncMode
    let initialS3Config: S3SyncConfig?
    private(set) var observedSyncConfigurations: [(mode: SyncMode, s3Config: S3SyncConfig?)]

    init(settings: AppSettings) {
        initialSyncEnabled = settings.syncEnabled
        initialSyncMode = settings.syncMode
        initialS3Config = settings.s3Config
        observedSyncConfigurations = [(settings.syncMode, settings.s3Config)]

        settings.onSyncEnabledChange = { [weak self, weak settings] in
            guard let self, let settings else { return }
            self.observedSyncConfigurations.append((settings.syncMode, settings.s3Config))
        }
        settings.onSyncConfigChange = { [weak self, weak settings] in
            guard let self, let settings else { return }
            self.observedSyncConfigurations.append((settings.syncMode, settings.s3Config))
        }
    }
}
