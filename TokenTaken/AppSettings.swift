import AppKit
import AppUpdateKit
import Foundation
import Observation
import ServiceManagement
import SwiftUI
import TokenTakenKit

enum AppTheme: String, CaseIterable {
    case liquidGlass = "liquid-glass"
    case field = "sketchbook"
}

enum LiquidView: String, CaseIterable, Identifiable {
    case confluence
    case lens

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .confluence: "Confluence"
        case .lens: "Lens"
        }
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case system
    case english
    case simplifiedChinese

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .system: "Follow System"
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        }
    }

    var locale: Locale? {
        guard let languageCode else { return nil }
        return Locale(identifier: languageCode)
    }

    fileprivate var languageCode: String? {
        switch self {
        case .system: nil
        case .english: "en"
        case .simplifiedChinese: "zh-Hans"
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .system: "Follow System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var next: AppAppearance {
        switch self {
        case .system: .light
        case .light: .dark
        case .dark: .system
        }
    }

    /// nil follows the system.
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum NumberUnits: String, CaseIterable, Identifiable {
    case automatic
    case international
    case chinese

    var id: Self { self }

    var title: Text {
        switch self {
        case .automatic: Text("Automatic")
        case .international: Text(verbatim: "K · M · B")
        case .chinese: Text(verbatim: "万 · 亿")
        }
    }
}

@Observable
@MainActor
final class AppSettings {
    static let defaultInterfaceTransparency = 0.15

    var theme: AppTheme {
        didSet {
            guard theme != oldValue else { return }
            defaults.set(theme.rawValue, forKey: Keys.theme)
            ThemeRuntime.isField = theme == .field
            applyAppearance()
            if appIconChoice == .automatic {
                ThemeAppIcon.apply(choice: appIconChoice, theme: theme, defaults: defaults)
            }
            formatRevision &+= 1
        }
    }

    var appIconChoice: AppIconChoice {
        didSet {
            guard appIconChoice != oldValue else { return }
            defaults.set(appIconChoice.rawValue, forKey: Keys.appIconChoice)
            ThemeAppIcon.apply(choice: appIconChoice, theme: theme, defaults: defaults)
        }
    }

    var liquidView: LiquidView {
        didSet {
            guard liquidView != oldValue else { return }
            defaults.set(liquidView.rawValue, forKey: Keys.liquidView)
        }
    }

    var interfaceTransparency: Double {
        didSet {
            guard interfaceTransparency != oldValue else { return }
            defaults.set(interfaceTransparency, forKey: Keys.interfaceTransparency)
        }
    }

    var appearance: AppAppearance {
        didSet {
            guard appearance != oldValue else { return }
            defaults.set(appearance.rawValue, forKey: Keys.appearance)
            applyAppearance()
        }
    }

    /// Applies the chosen appearance to every window and the menu bar panel.
    func applyAppearance() {
        NSApp?.appearance = appearance.nsAppearance
    }

    var language: AppLanguage {
        didSet {
            guard language != oldValue else { return }
            defaults.set(language.rawValue, forKey: Keys.language)
            if let code = language.languageCode {
                defaults.set([code], forKey: Keys.appleLanguages)
            } else {
                defaults.removeObject(forKey: Keys.appleLanguages)
            }
            languageChangedThisSession = true
            applyUnitStyle(bumpRevision: true)
            onLanguageChange?()
        }
    }

    var numberUnits: NumberUnits {
        didSet {
            guard numberUnits != oldValue else { return }
            defaults.set(numberUnits.rawValue, forKey: Keys.numberUnits)
            applyUnitStyle(bumpRevision: true)
        }
    }

    private(set) var formatRevision = 0
    private(set) var languageChangedThisSession = false

    var effectiveUnitStyle: TokenFormat.UnitStyle {
        switch numberUnits {
        case .international:
            return .international
        case .chinese:
            return .chinese
        case .automatic:
            let effectiveLanguage = language.languageCode ?? Self.systemPreferredLanguageCode
            return effectiveLanguage.lowercased().hasPrefix("zh") ? .chinese : .international
        }
    }

    var tokscalePathOverride: String? {
        didSet {
            guard tokscalePathOverride != oldValue else { return }
            defaults.set(tokscalePathOverride, forKey: Keys.tokscalePathOverride)
        }
    }

    var syncMode: SyncMode {
        didSet {
            guard syncMode != oldValue else { return }
            defaults.set(syncMode.storedPreferenceValue, forKey: Keys.syncMode)
            defaults.set(syncMode != .off, forKey: Keys.syncEnabled)
            if !(isUpdatingS3Config && onSyncConfigChange != nil) {
                onSyncEnabledChange?()
            }
        }
    }

    var syncEnabled: Bool {
        get { syncMode != .off }
        set { syncMode = newValue ? (s3Config != nil && syncMode == .s3 ? .s3 : .iCloud) : .off }
    }

    private(set) var s3Config: S3SyncConfig?

    func saveS3Config(_ config: S3SyncConfig) throws {
        try S3CredentialStore.save(config)
        s3Config = config
        isUpdatingS3Config = true
        syncMode = .s3
        isUpdatingS3Config = false
        onSyncConfigChange?()
    }

    func clearS3Config() throws {
        try S3CredentialStore.remove()
        s3Config = nil
        if syncMode == .s3 {
            isUpdatingS3Config = true
            syncMode = .off
            isUpdatingS3Config = false
        }
        onSyncConfigChange?()
    }

    /// Opt-in: Cursor usage only exists behind the account's own sign-in on cursor.com.
    var cursorAccountCollection: Bool {
        didSet {
            guard cursorAccountCollection != oldValue else { return }
            defaults.set(cursorAccountCollection, forKey: Keys.cursorAccountCollection)
            onCursorAccountCollectionChange?()
        }
    }

    /// Publication of this Mac's usage report for the iPhone app follows active Sync (ADR-0011).
    var mobileReportEnabled: Bool { syncMode != .off }

    /// One-time migration flag: set on launch when the legacy standalone `mobileReportEnabled`
    /// preference was true while Sync is off, so startup deletes any stale iCloud mobile report.
    @ObservationIgnored private(set) var needsLegacyICloudMobileReportCleanup = false

    func clearLegacyICloudMobileReportCleanup() {
        needsLegacyICloudMobileReportCleanup = false
        defaults.removeObject(forKey: Keys.mobileReportEnabled)
    }

    /// Automatic background update checks and quiet installation when idle.
    var autoUpdateEnabled: Bool {
        didSet {
            guard autoUpdateEnabled != oldValue else { return }
            defaults.set(autoUpdateEnabled, forKey: Keys.autoUpdateEnabled)
            onAutoUpdateEnabledChange?(autoUpdateEnabled)
        }
    }

    var updateChannel: UpdateChannel {
        didSet {
            guard updateChannel != oldValue else { return }
            defaults.set(updateChannel.rawValue, forKey: Keys.updateChannel)
            onUpdateChannelChange?(updateChannel)
        }
    }

    func relaunch() {
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, error in
            guard error == nil else { return }
            Task { @MainActor in
                NSApplication.shared.terminate(nil)
            }
        }
    }

    /// Mirrors the system login item, which the user can change in System Settings at any time.
    var launchAtLogin: Bool {
        get { launchAtLoginStatus == .enabled || launchAtLoginStatus == .requiresApproval }
        set {
            do {
                if newValue {
                    try SMAppService.mainApp.register()
                } else {
                    try SMAppService.mainApp.unregister()
                }
                launchAtLoginError = nil
            } catch {
                launchAtLoginError = error.localizedDescription
            }
            refreshLaunchAtLoginStatus()
        }
    }

    var launchAtLoginNeedsApproval: Bool { launchAtLoginStatus == .requiresApproval }

    func refreshLaunchAtLoginStatus() {
        launchAtLoginStatus = SMAppService.mainApp.status
    }

    private(set) var launchAtLoginError: String?

    private var launchAtLoginStatus: SMAppService.Status
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var isUpdatingS3Config = false
    @ObservationIgnored var onSyncEnabledChange: (() -> Void)?
    @ObservationIgnored var onSyncConfigChange: (() -> Void)?
    @ObservationIgnored var onCursorAccountCollectionChange: (() -> Void)?
    @ObservationIgnored var onAutoUpdateEnabledChange: ((Bool) -> Void)?
    @ObservationIgnored var onUpdateChannelChange: ((UpdateChannel) -> Void)?
    @ObservationIgnored var onLanguageChange: (() -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.removeObject(forKey: Keys.refreshIntervalMinutes)
        defaults.register(defaults: [
            Keys.theme: AppTheme.liquidGlass.rawValue,
            Keys.appIconChoice: AppIconChoice.liquidGlass.rawValue,
            Keys.liquidView: LiquidView.confluence.rawValue,
            Keys.appearance: AppAppearance.system.rawValue,
            Keys.interfaceTransparency: Self.defaultInterfaceTransparency,
            Keys.language: AppLanguage.system.rawValue,
            Keys.numberUnits: NumberUnits.automatic.rawValue,
            Keys.syncEnabled: false,
            Keys.cursorAccountCollection: false,
            Keys.autoUpdateEnabled: true,
        ])

        appearance = AppAppearance(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        let rawTheme = defaults.string(forKey: Keys.theme)
        let storedTheme: AppTheme
        if let rawTheme, let parsedTheme = AppTheme(rawValue: rawTheme) {
            storedTheme = parsedTheme
        } else {
            storedTheme = .liquidGlass
            if let rawTheme, !rawTheme.isEmpty {
                defaults.set(storedTheme.rawValue, forKey: Keys.theme)
            }
        }
        theme = storedTheme

        let rawIconChoice = defaults.string(forKey: Keys.appIconChoice)
        let storedIconChoice: AppIconChoice
        if let rawIconChoice, let parsedIconChoice = AppIconChoice(rawValue: rawIconChoice) {
            storedIconChoice = parsedIconChoice
        } else {
            storedIconChoice = .liquidGlass
            if let rawIconChoice, !rawIconChoice.isEmpty {
                defaults.set(storedIconChoice.rawValue, forKey: Keys.appIconChoice)
            }
        }
        appIconChoice = storedIconChoice
        liquidView = LiquidView(rawValue: defaults.string(forKey: Keys.liquidView) ?? "") ?? .confluence
        ThemeRuntime.isField = storedTheme == .field
        interfaceTransparency = defaults.object(forKey: Keys.interfaceTransparency) as? Double ?? Self.defaultInterfaceTransparency
        language = AppLanguage(rawValue: defaults.string(forKey: Keys.language) ?? "") ?? .system
        numberUnits = NumberUnits(rawValue: defaults.string(forKey: Keys.numberUnits) ?? "") ?? .automatic
        tokscalePathOverride = defaults.string(forKey: Keys.tokscalePathOverride)
        let initialSyncMode: SyncMode
        if let storedSyncMode = SyncMode.parseStored(defaults.string(forKey: Keys.syncMode)) {
            initialSyncMode = storedSyncMode
        } else {
            initialSyncMode = defaults.bool(forKey: Keys.syncEnabled) ? .iCloud : .off
        }
        syncMode = initialSyncMode
        #if DEBUG
        let isSyntheticLaunch = SyntheticLaunchOptions.current != nil
        #else
        let isSyntheticLaunch = false
        #endif
        s3Config = isSyntheticLaunch ? nil : S3CredentialStore.load()
        cursorAccountCollection = defaults.bool(forKey: Keys.cursorAccountCollection)
        let hadLegacyMobileReport = defaults.bool(forKey: Keys.mobileReportEnabled)
        if initialSyncMode == .off && hadLegacyMobileReport {
            needsLegacyICloudMobileReportCleanup = true
        } else {
            needsLegacyICloudMobileReportCleanup = false
            if defaults.object(forKey: Keys.mobileReportEnabled) != nil {
                defaults.removeObject(forKey: Keys.mobileReportEnabled)
            }
        }
        autoUpdateEnabled = defaults.bool(forKey: Keys.autoUpdateEnabled)
        let defaultUpdateChannel = UpdateChecker.bundleAppVersion(
            .main,
            releaseVersionInfoKey: TokenTakenUpdates.releaseVersionInfoKey
        )?.channel ?? .stable
        updateChannel = UpdateChannel.resolved(
            from: defaults.string(forKey: Keys.updateChannel),
            fallback: defaultUpdateChannel
        )
        launchAtLoginStatus = SMAppService.mainApp.status
        applyUnitStyle(bumpRevision: false)
        // NSApp is not up yet while the app's state is built; apply once launch finishes so a session
        // that only opens the menu bar panel still gets the chosen appearance, app icon, and legacy icon cleanup.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            applyAppearance()
            ThemeAppIcon.apply(choice: appIconChoice, theme: theme, defaults: defaults)
        }
    }

    private func applyUnitStyle(bumpRevision: Bool) {
        TokenFormat.unitStyle = effectiveUnitStyle
        if bumpRevision {
            formatRevision &+= 1
        }
    }

    private static var systemPreferredLanguageCode: String {
        if let global = CFPreferencesCopyValue(
            Keys.appleLanguages as CFString,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        ) as? [String], let first = global.first, !first.isEmpty {
            return first
        }
        return Locale.preferredLanguages.first ?? Locale.current.identifier
    }

    private enum Keys {
        static let theme = "theme"
        static let appIconChoice = "appIconChoice"
        static let liquidView = "liquidView"
        static let appearance = "appearance"
        static let interfaceTransparency = "interfaceTransparency"
        static let language = "appLanguage"
        static let numberUnits = "numberUnits"
        static let appleLanguages = "AppleLanguages"
        static let refreshIntervalMinutes = "refreshIntervalMinutes"
        static let tokscalePathOverride = "tokscalePathOverride"
        static let syncMode = "syncMode"
        static let syncEnabled = "syncEnabled"
        static let cursorAccountCollection = "cursorAccountCollection"
        static let mobileReportEnabled = "mobileReportEnabled"
        static let autoUpdateEnabled = "autoUpdateEnabled"
        static let updateChannel = TokenTakenUpdates.defaultsKeys.channel
    }
}
