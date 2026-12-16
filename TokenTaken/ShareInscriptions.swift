import Foundation
import TokenTakenKit

enum ShareInscriptions {
    static let maxLength = 96

    private static let legacyAutomaticID = "legacy.automatic"

    static func periodPhrase(for period: Period, locale: Locale) -> String {
        if locale.language.languageCode == .chinese {
            switch period {
            case .day: "今天"
            case .week: "这周"
            case .month: "这个月"
            case .year: "今年"
            case .all: "这一阵"
            }
        } else {
            switch period {
            case .day: "today"
            case .week: "this week"
            case .month: "this month"
            case .year: "this year"
            case .all: "lately"
            }
        }
    }

    static func makeContext(
        data: ShareCardData,
        dimension: BreakdownDimension,
        theme: AppTheme
    ) -> ShareCopyContext {
        let rankedItems = data.rankedItems(dimension: dimension)
            .map { ShareCopyItem(id: $0.id, name: $0.name, tokens: $0.counts.total) }

        return ShareCopyContext(
            period: data.summary.period,
            start: data.summary.start,
            totalTokens: data.counts.total,
            outputTokens: data.counts.output,
            cacheReadTokens: data.counts.cacheRead,
            reasoningTokens: data.counts.reasoning,
            isSingleItemScope: data.isSingleItemScope,
            isFieldTheme: theme == .field,
            rankedItems: rankedItems,
            activeSourceCount: data.activeSourceCount,
            activeModelCount: data.activeModelCount
        )
    }

    static func template(for key: String, locale: Locale) -> String? {
        let resolved: String
        if key.hasPrefix("share.copy.") {
            resolved = String(
                localized: String.LocalizationValue(key),
                table: "ShareInscriptions",
                locale: locale
            )
        } else {
            resolved = String(localized: String.LocalizationValue(key), locale: locale)
        }
        guard resolved != key,
              !resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }
        return resolved
    }

    static func selectFootnote(
        for data: ShareCardData,
        dimension: BreakdownDimension,
        theme: AppTheme,
        seed: UInt64,
        recentIDs: [String] = [],
        excludingID: String? = nil,
        allowEmptyUsage: Bool = false,
        locale: Locale = .autoupdatingCurrent
    ) -> (id: String, text: String)? {
        guard allowEmptyUsage || data.counts.total > 0 else { return nil }
        let context = makeContext(data: data, dimension: dimension, theme: theme)
        let periodText = periodPhrase(for: context.period, locale: locale)

        if let selection = ShareCopyEngine.select(
            for: context,
            seed: seed,
            recentIDs: recentIDs,
            excludingID: excludingID,
            periodText: periodText
        ),
           let templateText = template(for: selection.entry.id, locale: locale)
        {
            let rendered = ShareCopyEngine.render(
                template: templateText,
                substitutions: selection.substitutions
            )
            if !rendered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return (id: selection.entry.id, text: rendered)
            }
        }

        if let fallback = legacyAutomaticFootnote(for: data, locale: locale) {
            return (id: legacyAutomaticID, text: fallback)
        }
        return nil
    }

    static func random(
        for data: ShareCardData,
        dimension: BreakdownDimension,
        theme: AppTheme,
        locale: Locale = .autoupdatingCurrent,
        excludingID: String? = nil,
        excludingText: String? = nil
    ) -> (id: String, text: String)? {
        let history = ShareCopyRecentHistory.shared
        var recent = history.recentIDs()
        var currentExcludingID = excludingID
        var picked: (id: String, text: String)?

        for _ in 0..<6 {
            let seed = history.nextSeed()
            guard let candidate = selectFootnote(
                for: data,
                dimension: dimension,
                theme: theme,
                seed: seed,
                recentIDs: recent,
                excludingID: currentExcludingID,
                allowEmptyUsage: true,
                locale: locale
            ) else {
                break
            }

            let text = (theme == .field && candidate.text.count > maxLength)
                ? String(candidate.text.prefix(maxLength))
                : candidate.text
            picked = (id: candidate.id, text: text)

            if let excludingText, !excludingText.isEmpty, text == excludingText {
                if candidate.id != legacyAutomaticID {
                    recent.append(candidate.id)
                    currentExcludingID = candidate.id
                    continue
                }
            }
            break
        }

        if let picked, picked.id != legacyAutomaticID {
            history.record(picked.id)
        }
        return picked
    }

    private static func legacyAutomaticFootnote(for data: ShareCardData, locale: Locale) -> String? {
        automaticFootnote(
            period: data.summary.period,
            start: data.summary.start,
            rankedItems: data.resolvedScopedSummary.bySource,
            locale: locale
        )
    }

    static func automaticFootnote(
        period: Period,
        start: Date,
        rankedItems: [Breakdown],
        locale: Locale = .autoupdatingCurrent
    ) -> String? {
        let items = rankedItems
            .filter { $0.counts.total > 0 }
            .sorted { $0.counts.total > $1.counts.total }
        guard let leader = items.first else { return nil }
        let leaders = items.prefix { $0.counts.total == leader.counts.total }

        let name = leader.name.isEmpty ? leader.id : leader.name
        let names = leaders.count == 1 ? nil : leaderNames(for: Array(leaders), locale: locale)

        switch period {
        case .day:
            if let names {
                return String(localized: "In today’s token story, \(names) share the lead.", locale: locale)
            }
            return String(localized: "In today’s token story, \(name) takes the lead.", locale: locale)
        case .week:
            if let names {
                return String(localized: "In this week’s token story, \(names) share the lead.", locale: locale)
            }
            return String(localized: "In this week’s token story, \(name) takes the lead.", locale: locale)
        case .month:
            let month: String
            if locale.language.languageCode == .chinese {
                month = "\(Calendar.current.component(.month, from: start)) 月"
            } else {
                month = start.formatted(.dateTime.locale(locale).month(.wide))
            }
            if let names {
                return String(localized: "In this \(month)’s token story, \(names) share the lead.", locale: locale)
            }
            return String(localized: "In this \(month)’s token story, \(name) takes the lead.", locale: locale)
        case .year:
            let year = String(Calendar.current.component(.year, from: start))
            if let names {
                return String(localized: "In the \(year) token story, \(names) share the lead.", locale: locale)
            }
            return String(localized: "In the \(year) token story, \(name) takes the lead.", locale: locale)
        case .all:
            if let names {
                return String(localized: "Across your whole token story, \(names) share the lead.", locale: locale)
            }
            return String(localized: "Across your whole token story, \(name) takes the lead.", locale: locale)
        }
    }

    private static func leaderNames(for leaders: [Breakdown], locale: Locale) -> String {
        let names = leaders.map { $0.name.isEmpty ? $0.id : $0.name }
        if names.count == 2 {
            return String(localized: "\(names[0]) and \(names[1])", locale: locale)
        }

        let pair = String(localized: "\(names[0]), \(names[1])", locale: locale)
        let remaining = names.count - 2
        if remaining == 1 {
            return String(localized: "\(pair) and one other", locale: locale)
        }
        return String(localized: "\(pair) and \(remaining) others", locale: locale)
    }
}
