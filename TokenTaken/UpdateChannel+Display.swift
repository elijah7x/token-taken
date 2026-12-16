import AppUpdateKit
import Foundation
import SwiftUI

extension UpdateChannel {
    var titleKey: LocalizedStringKey {
        switch self {
        case .stable: "Stable"
        case .preview: "Preview"
        case .beta: "Beta"
        }
    }

    func localizedTitle(locale: Locale) -> String {
        switch self {
        case .stable:
            String(localized: "Stable", locale: locale)
        case .preview:
            String(localized: "Preview", locale: locale)
        case .beta:
            String(localized: "Beta", locale: locale)
        }
    }

    func summary(locale: Locale) -> String {
        switch self {
        case .stable:
            String(localized: "Official releases only.", locale: locale)
        case .preview:
            String(localized: "Early builds of upcoming releases, plus Stable.", locale: locale)
        case .beta:
            String(localized: "Experimental builds, plus Preview and Stable.", locale: locale)
        }
    }

    func detail(runningVersion: AppVersion?, locale: Locale) -> String {
        var text = summary(locale: locale)
        if let runningVersion, let runningChannel = runningVersion.channel, !includes(runningChannel) {
            text += " " + String(
                localized: "Currently running \(runningVersion.releaseVersionString); switches on the next newer \(localizedTitle(locale: locale)) release.",
                locale: locale
            )
        }
        return text
    }
}
