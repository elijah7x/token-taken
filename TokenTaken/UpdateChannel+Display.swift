import Foundation
import SwiftUI
import TokenTakenKit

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
            String(localized: "Official releases only. Recommended for everyday use.", locale: locale)
        case .preview:
            String(localized: "Early builds of upcoming releases, plus newer Stable releases when available.", locale: locale)
        case .beta:
            String(localized: "Fastest, least stable builds with experimental features that may not reach the next Stable release. Also receives newer Preview and Stable releases.", locale: locale)
        }
    }

    func detail(runningVersion: AppVersion?, locale: Locale) -> String {
        var text = summary(locale: locale)
        if let runningVersion, let runningChannel = runningVersion.channel, !includes(runningChannel) {
            text += " " + String(
                localized: "Currently running \(runningVersion.releaseVersionString). Token Taken won't downgrade and will switch once a newer \(localizedTitle(locale: locale)) release arrives.",
                locale: locale
            )
        }
        return text
    }

    static var comparisonFootnoteKey: LocalizedStringKey {
        "Channels progress from Stable to Preview to Beta. Preview tests upcoming changes ahead of release. Beta moves faster and is least stable: its experimental features may stay out of the next Stable release, or graduate through Preview first. Every channel still updates whenever a newer Stable release is available."
    }
}
