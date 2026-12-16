import Foundation

public enum ShareCopyCategory: String, CaseIterable, Sendable {
    case workplace
    case physical
    case devHumor
    case understated
    case fieldPoetic
}

public enum ShareCopyRule: String, CaseIterable, Sendable {
    case physicalGeneral
    case physicalHeavy
    case physicalMassive
    case physicalContextWear
    case workplaceContrast
    case workplaceSoloAny
    case workplaceSoloSkewed
    case workplaceRivals
    case workplaceEnsembleSources
    case workplaceEnsembleModels
    case devGeneral
    case devBigScale
    case devReasoning
    case understatedGeneral
    case understatedPeriod
    case fieldPoetic
}

public struct ShareCopyItem: Equatable, Sendable {
    public let id: String
    public let name: String
    public let tokens: Int64

    public init(id: String, name: String, tokens: Int64) {
        self.id = id
        self.name = name
        self.tokens = tokens
    }
}

public struct ShareCopyContext: Equatable, Sendable {
    public let period: Period
    public let start: Date
    public let totalTokens: Int64
    public let outputTokens: Int64
    public let cacheReadTokens: Int64
    public let reasoningTokens: Int64
    public let isSingleItemScope: Bool
    public let isFieldTheme: Bool
    public let rankedItems: [ShareCopyItem]
    public let activeSourceCount: Int
    public let activeModelCount: Int

    public init(
        period: Period,
        start: Date,
        totalTokens: Int64,
        outputTokens: Int64 = 0,
        cacheReadTokens: Int64 = 0,
        reasoningTokens: Int64 = 0,
        isSingleItemScope: Bool = false,
        isFieldTheme: Bool = false,
        rankedItems: [ShareCopyItem] = [],
        activeSourceCount: Int = 0,
        activeModelCount: Int = 0
    ) {
        self.period = period
        self.start = start
        self.totalTokens = totalTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.reasoningTokens = reasoningTokens
        self.isSingleItemScope = isSingleItemScope
        self.isFieldTheme = isFieldTheme
        self.rankedItems = rankedItems
        self.activeSourceCount = activeSourceCount
        self.activeModelCount = activeModelCount
    }
}

public struct ShareCopyEntry: Equatable, Hashable, Sendable {
    public let id: String
    public let category: ShareCopyCategory
    public let rule: ShareCopyRule
    public let weight: Double
    public let requiredPlaceholders: Set<String>

    public init(
        id: String,
        category: ShareCopyCategory,
        rule: ShareCopyRule,
        weight: Double = 1.0,
        requiredPlaceholders: Set<String> = []
    ) {
        self.id = id
        self.category = category
        self.rule = rule
        self.weight = weight
        self.requiredPlaceholders = requiredPlaceholders
    }
}

public struct ShareCopySelection: Equatable, Sendable {
    public let entry: ShareCopyEntry
    public let substitutions: [String: String]

    public init(entry: ShareCopyEntry, substitutions: [String: String]) {
        self.entry = entry
        self.substitutions = substitutions
    }
}

public enum ShareCopyCatalog {
    public static let fieldPoeticEntries: [ShareCopyEntry] = (1...8).map { index in
        ShareCopyEntry(
            id: "share.inscription.field.\(index)",
            category: .fieldPoetic,
            rule: .fieldPoetic,
            weight: 1.0,
            requiredPlaceholders: []
        )
    }

    // MARK: - Smart Copy Manifest

    public static let smartEntries: [ShareCopyEntry] = [
        ShareCopyEntry(id: "share.copy.physical.general.01", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.02", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.03", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.04", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.05", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.06", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.07", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.08", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.09", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.10", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.11", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.12", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.13", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.14", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.15", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.16", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.17", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.general.18", category: .physical, rule: .physicalGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.01", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.02", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.03", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.04", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.05", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.06", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.07", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.08", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.09", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.10", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.11", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.12", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.13", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.14", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.heavy.15", category: .physical, rule: .physicalHeavy, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.massive.01", category: .physical, rule: .physicalMassive, weight: 1.6, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.massive.02", category: .physical, rule: .physicalMassive, weight: 1.6, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.massive.03", category: .physical, rule: .physicalMassive, weight: 1.6, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.massive.04", category: .physical, rule: .physicalMassive, weight: 1.6, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.massive.05", category: .physical, rule: .physicalMassive, weight: 1.6, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.massive.06", category: .physical, rule: .physicalMassive, weight: 1.6, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.massive.07", category: .physical, rule: .physicalMassive, weight: 1.6, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.context.01", category: .physical, rule: .physicalContextWear, weight: 1.5, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.context.02", category: .physical, rule: .physicalContextWear, weight: 1.5, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.context.03", category: .physical, rule: .physicalContextWear, weight: 1.5, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.context.04", category: .physical, rule: .physicalContextWear, weight: 1.5, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.context.05", category: .physical, rule: .physicalContextWear, weight: 1.5, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.context.06", category: .physical, rule: .physicalContextWear, weight: 1.5, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.context.07", category: .physical, rule: .physicalContextWear, weight: 1.5, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.physical.context.08", category: .physical, rule: .physicalContextWear, weight: 1.5, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.workplace.contrast.01", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.02", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.03", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.04", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.05", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.06", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.07", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.08", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.09", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.10", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.11", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.12", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.13", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.14", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.15", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.contrast.16", category: .workplace, rule: .workplaceContrast, weight: 1.3, requiredPlaceholders: ["quiet", "top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_any.01", category: .workplace, rule: .workplaceSoloAny, weight: 1.0, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_any.02", category: .workplace, rule: .workplaceSoloAny, weight: 1.0, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_any.03", category: .workplace, rule: .workplaceSoloAny, weight: 1.0, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_any.04", category: .workplace, rule: .workplaceSoloAny, weight: 1.0, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_any.05", category: .workplace, rule: .workplaceSoloAny, weight: 1.0, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_any.06", category: .workplace, rule: .workplaceSoloAny, weight: 1.0, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_any.07", category: .workplace, rule: .workplaceSoloAny, weight: 1.0, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_skewed.01", category: .workplace, rule: .workplaceSoloSkewed, weight: 1.2, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_skewed.02", category: .workplace, rule: .workplaceSoloSkewed, weight: 1.2, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_skewed.03", category: .workplace, rule: .workplaceSoloSkewed, weight: 1.2, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_skewed.04", category: .workplace, rule: .workplaceSoloSkewed, weight: 1.2, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.solo_skewed.05", category: .workplace, rule: .workplaceSoloSkewed, weight: 1.2, requiredPlaceholders: ["top"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.01", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.02", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.03", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.04", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.05", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.06", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.07", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.08", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.09", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.10", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.11", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.rivals.12", category: .workplace, rule: .workplaceRivals, weight: 1.3, requiredPlaceholders: ["first", "second"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_sources.01", category: .workplace, rule: .workplaceEnsembleSources, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_sources.02", category: .workplace, rule: .workplaceEnsembleSources, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_sources.03", category: .workplace, rule: .workplaceEnsembleSources, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_sources.04", category: .workplace, rule: .workplaceEnsembleSources, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_sources.05", category: .workplace, rule: .workplaceEnsembleSources, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_sources.06", category: .workplace, rule: .workplaceEnsembleSources, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_models.01", category: .workplace, rule: .workplaceEnsembleModels, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_models.02", category: .workplace, rule: .workplaceEnsembleModels, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_models.03", category: .workplace, rule: .workplaceEnsembleModels, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_models.04", category: .workplace, rule: .workplaceEnsembleModels, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_models.05", category: .workplace, rule: .workplaceEnsembleModels, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.workplace.ensemble_models.06", category: .workplace, rule: .workplaceEnsembleModels, weight: 1.1, requiredPlaceholders: ["count"]),
        ShareCopyEntry(id: "share.copy.dev.general.01", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.02", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.03", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.04", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.05", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.06", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.07", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.08", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.09", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.10", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.11", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.12", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.13", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.14", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.15", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.16", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.17", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.18", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.19", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.20", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.21", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.22", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.23", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.24", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.25", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.26", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.general.27", category: .devHumor, rule: .devGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.01", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.02", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.03", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.04", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.05", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.06", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.07", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.08", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.09", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.10", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.11", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.big_scale.12", category: .devHumor, rule: .devBigScale, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.reasoning.01", category: .devHumor, rule: .devReasoning, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.reasoning.02", category: .devHumor, rule: .devReasoning, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.reasoning.03", category: .devHumor, rule: .devReasoning, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.reasoning.04", category: .devHumor, rule: .devReasoning, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.reasoning.05", category: .devHumor, rule: .devReasoning, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.reasoning.06", category: .devHumor, rule: .devReasoning, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.reasoning.07", category: .devHumor, rule: .devReasoning, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.reasoning.08", category: .devHumor, rule: .devReasoning, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.dev.reasoning.09", category: .devHumor, rule: .devReasoning, weight: 1.4, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.01", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.02", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.03", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.04", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.05", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.06", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.07", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.08", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.09", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.10", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.11", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.12", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.13", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.14", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.15", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.16", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.17", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.18", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.19", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.general.20", category: .understated, rule: .understatedGeneral, weight: 1.0, requiredPlaceholders: []),
        ShareCopyEntry(id: "share.copy.understated.period.01", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
        ShareCopyEntry(id: "share.copy.understated.period.02", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
        ShareCopyEntry(id: "share.copy.understated.period.03", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
        ShareCopyEntry(id: "share.copy.understated.period.04", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
        ShareCopyEntry(id: "share.copy.understated.period.05", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
        ShareCopyEntry(id: "share.copy.understated.period.06", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
        ShareCopyEntry(id: "share.copy.understated.period.07", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
        ShareCopyEntry(id: "share.copy.understated.period.08", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
        ShareCopyEntry(id: "share.copy.understated.period.09", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
        ShareCopyEntry(id: "share.copy.understated.period.10", category: .understated, rule: .understatedPeriod, weight: 1.2, requiredPlaceholders: ["period"]),
    ]

    public static var allEntries: [ShareCopyEntry] {
        smartEntries + fieldPoeticEntries
    }
}

public enum ShareCopyEngine {
    /// Deterministic SplitMix64 generator seeded from a `UInt64`.
    public struct SplitMix64: RandomNumberGenerator, Sendable {
        private var state: UInt64

        public init(seed: UInt64) {
            self.state = seed
        }

        public mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }

        mutating func nextUnitDouble() -> Double {
            Double(next() >> 11) * 0x1p-53
        }
    }

    private struct EvaluatedContext {
        let context: ShareCopyContext
        let positiveItems: [ShareCopyItem]
        let rankedTotal: Int64
        let shortTop: String
        let shortQuiet: String
        let shortFirst: String
        let shortSecond: String
        let topShare: Double
        let quietShare: Double

        init(_ context: ShareCopyContext) {
            self.context = context
            let positive = context.rankedItems
                .filter { $0.tokens > 0 }
                .sorted { $0.tokens > $1.tokens }
            self.positiveItems = positive
            let sum = positive.reduce(Int64(0)) { $0 + $1.tokens }
            self.rankedTotal = sum

            if let top = positive.first {
                self.shortTop = ShareCopyEngine.shortenDisplayName(top.name.isEmpty ? top.id : top.name)
                self.topShare = sum > 0 ? Double(top.tokens) / Double(sum) : 0
            } else {
                self.shortTop = ""
                self.topShare = 0
            }

            if positive.count >= 2, let quiet = positive.last {
                self.shortQuiet = ShareCopyEngine.shortenDisplayName(quiet.name.isEmpty ? quiet.id : quiet.name)
                self.quietShare = sum > 0 ? Double(quiet.tokens) / Double(sum) : 0
                let first = positive[0]
                let second = positive[1]
                self.shortFirst = ShareCopyEngine.shortenDisplayName(first.name.isEmpty ? first.id : first.name)
                self.shortSecond = ShareCopyEngine.shortenDisplayName(second.name.isEmpty ? second.id : second.name)
            } else {
                self.shortQuiet = ""
                self.quietShare = 0
                self.shortFirst = ""
                self.shortSecond = ""
            }
        }
    }

    /// Cleans a source or model name for inline share-card copy:
    /// trims whitespace, drops provider slash prefixes (e.g. `anthropic/claude-opus-4-6`),
    /// strips trailing `YYYYMMDD` or `YYYY-MM-DD` date suffixes, and collapses extra spaces.
    public static func shortenDisplayName(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }

        if let slash = value.lastIndex(of: "/") {
            let tail = value[value.index(after: slash)...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty {
                value = tail
            }
        }

        let stripped = value.replacingOccurrences(
            of: #"[-_@\s](?:19|20)\d{2}(?:-\d{2}-\d{2}|\d{4})$"#,
            with: "",
            options: .regularExpression
        )
        if !stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            value = stripped
        }

        return value
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Category weights normalized across whichever categories have eligible candidates.
    public static func categoryWeight(for category: ShareCopyCategory) -> Double {
        switch category {
        case .workplace: 0.34
        case .physical: 0.28
        case .devHumor: 0.26
        case .understated: 0.12
        case .fieldPoetic: 0.10
        }
    }

    /// Pure eligibility predicate for each copy rule against the share-card context.
    public static func isEligible(_ rule: ShareCopyRule, for context: ShareCopyContext) -> Bool {
        isEligible(rule, evaluated: EvaluatedContext(context))
    }

    private static func isEligible(_ rule: ShareCopyRule, evaluated: EvaluatedContext) -> Bool {
        let context = evaluated.context
        let positive = evaluated.positiveItems

        switch rule {
        case .physicalGeneral:
            return context.totalTokens >= 50_000

        case .physicalHeavy:
            return context.totalTokens >= 5_000_000

        case .physicalMassive:
            return context.totalTokens >= 100_000_000

        case .physicalContextWear:
            guard context.totalTokens >= 200_000 else { return false }
            let ratio = Double(context.cacheReadTokens) / Double(max(context.totalTokens, 1))
            return ratio >= 0.90

        case .workplaceContrast:
            guard positive.count >= 2,
                  let top = positive.first,
                  let quiet = positive.last
            else { return false }
            let (scaledQuiet, overflow) = quiet.tokens.multipliedReportingOverflow(by: 15)
            guard !overflow, top.tokens >= scaledQuiet else { return false }
            return evaluated.topShare >= 0.45
                && evaluated.quietShare <= 0.08
                && !evaluated.shortTop.isEmpty
                && !evaluated.shortQuiet.isEmpty
                && evaluated.shortTop != evaluated.shortQuiet

        case .workplaceSoloAny:
            return positive.count >= 1
                && evaluated.topShare >= 0.80
                && !evaluated.shortTop.isEmpty

        case .workplaceSoloSkewed:
            return positive.count >= 2
                && evaluated.topShare >= 0.80
                && !evaluated.shortTop.isEmpty

        case .workplaceRivals:
            guard positive.count >= 2, evaluated.rankedTotal > 0 else { return false }
            let first = positive[0]
            let second = positive[1]
            let closeRatio = Double(second.tokens) / Double(first.tokens)
            let combinedShare = Double(first.tokens + second.tokens) / Double(evaluated.rankedTotal)
            return closeRatio >= 0.65
                && combinedShare >= 0.60
                && !evaluated.shortFirst.isEmpty
                && !evaluated.shortSecond.isEmpty
                && evaluated.shortFirst != evaluated.shortSecond

        case .workplaceEnsembleSources:
            return !context.isSingleItemScope && context.activeSourceCount >= 4

        case .workplaceEnsembleModels:
            return !context.isSingleItemScope && context.activeModelCount >= 5

        case .devGeneral:
            return context.totalTokens >= 50_000

        case .devBigScale:
            return context.totalTokens >= 5_000_000

        case .devReasoning:
            guard context.reasoningTokens >= 100_000 else { return false }
            let denominator = max(context.outputTokens + context.reasoningTokens, 1)
            return Double(context.reasoningTokens) / Double(denominator) >= 0.25

        case .understatedGeneral:
            return true

        case .understatedPeriod:
            return true

        case .fieldPoetic:
            return context.isFieldTheme
        }
    }

    /// Builds placeholder substitutions for a rule/entry, returning `nil` if any required placeholder cannot be populated cleanly.
    public static func substitutions(
        for entry: ShareCopyEntry,
        context: ShareCopyContext,
        periodText: String? = nil
    ) -> [String: String]? {
        substitutions(
            for: entry.rule,
            requiredPlaceholders: entry.requiredPlaceholders,
            evaluated: EvaluatedContext(context),
            periodText: periodText
        )
    }

    private static func substitutions(
        for rule: ShareCopyRule,
        requiredPlaceholders: Set<String>,
        evaluated: EvaluatedContext,
        periodText: String?
    ) -> [String: String]? {
        let context = evaluated.context
        let trimmedPeriod = periodText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var values: [String: String] = [:]

        switch rule {
        case .workplaceContrast:
            guard !evaluated.shortTop.isEmpty,
                  !evaluated.shortQuiet.isEmpty,
                  evaluated.shortTop != evaluated.shortQuiet
            else { return nil }
            values["top"] = evaluated.shortTop
            values["quiet"] = evaluated.shortQuiet

        case .workplaceSoloAny, .workplaceSoloSkewed:
            guard !evaluated.shortTop.isEmpty else { return nil }
            values["top"] = evaluated.shortTop

        case .workplaceRivals:
            guard !evaluated.shortFirst.isEmpty,
                  !evaluated.shortSecond.isEmpty,
                  evaluated.shortFirst != evaluated.shortSecond
            else { return nil }
            values["first"] = evaluated.shortFirst
            values["second"] = evaluated.shortSecond

        case .workplaceEnsembleSources:
            guard context.activeSourceCount > 0 else { return nil }
            values["count"] = String(context.activeSourceCount)

        case .workplaceEnsembleModels:
            guard context.activeModelCount > 0 else { return nil }
            values["count"] = String(context.activeModelCount)

        case .understatedPeriod:
            guard !trimmedPeriod.isEmpty else { return nil }
            values["period"] = trimmedPeriod

        case .physicalGeneral, .physicalHeavy, .physicalMassive, .physicalContextWear,
             .devGeneral, .devBigScale, .devReasoning,
             .understatedGeneral, .fieldPoetic:
            break
        }

        for placeholder in requiredPlaceholders {
            if let existing = values[placeholder], !existing.isEmpty {
                continue
            }
            switch placeholder {
            case "top":
                guard !evaluated.shortTop.isEmpty else { return nil }
                values["top"] = evaluated.shortTop
            case "quiet":
                guard !evaluated.shortQuiet.isEmpty, evaluated.shortTop != evaluated.shortQuiet else { return nil }
                values["quiet"] = evaluated.shortQuiet
            case "first":
                guard !evaluated.shortFirst.isEmpty else { return nil }
                values["first"] = evaluated.shortFirst
            case "second":
                guard !evaluated.shortSecond.isEmpty, evaluated.shortFirst != evaluated.shortSecond else { return nil }
                values["second"] = evaluated.shortSecond
            case "count":
                let countValue: Int
                switch rule {
                case .workplaceEnsembleSources: countValue = context.activeSourceCount
                case .workplaceEnsembleModels: countValue = context.activeModelCount
                default: countValue = evaluated.positiveItems.count
                }
                guard countValue > 0 else { return nil }
                values["count"] = String(countValue)
            case "period":
                guard !trimmedPeriod.isEmpty else { return nil }
                values["period"] = trimmedPeriod
            default:
                return nil
            }
        }

        return values
    }

    /// Two-stage deterministic weighted selection:
    /// 1. Filters eligible entries with valid substitutions, excluding `excludingID` (when >1 candidate exists)
    ///    and preferring entries absent from `recentIDs`.
    /// 2. Picks a `ShareCopyCategory` by normalized category weight, then picks an entry within that category by `entry.weight`.
    public static func select(
        for context: ShareCopyContext,
        seed: UInt64,
        recentIDs: [String] = [],
        excludingID: String? = nil,
        entries: [ShareCopyEntry] = ShareCopyCatalog.allEntries,
        periodText: String? = nil
    ) -> ShareCopySelection? {
        let evaluated = EvaluatedContext(context)
        var candidates: [ShareCopySelection] = []
        candidates.reserveCapacity(entries.count)

        for entry in entries {
            guard entry.weight > 0,
                  isEligible(entry.rule, evaluated: evaluated),
                  let subs = substitutions(
                      for: entry.rule,
                      requiredPlaceholders: entry.requiredPlaceholders,
                      evaluated: evaluated,
                      periodText: periodText
                  )
            else {
                continue
            }
            candidates.append(ShareCopySelection(entry: entry, substitutions: subs))
        }

        guard !candidates.isEmpty else { return nil }

        if let excludingID, candidates.count > 1 {
            let withoutExcluded = candidates.filter { $0.entry.id != excludingID }
            if !withoutExcluded.isEmpty {
                candidates = withoutExcluded
            }
        }

        if !recentIDs.isEmpty {
            let recentSet = Set(recentIDs)
            let fresh = candidates.filter { !recentSet.contains($0.entry.id) }
            if !fresh.isEmpty {
                candidates = fresh
            }
        }

        // Preserve fixed category order for deterministic selection across runs.
        var byCategory: [ShareCopyCategory: [ShareCopySelection]] = [:]
        for candidate in candidates {
            byCategory[candidate.entry.category, default: []].append(candidate)
        }

        let groups: [(category: ShareCopyCategory, weight: Double, items: [ShareCopySelection])] = ShareCopyCategory.allCases.compactMap { category in
            guard let items = byCategory[category], !items.isEmpty else { return nil }
            return (category: category, weight: categoryWeight(for: category), items: items)
        }

        var rng = SplitMix64(seed: seed)
        guard let chosenGroup = pickWeighted(from: groups, weight: \.weight, rng: &rng) else {
            return nil
        }
        return pickWeighted(from: chosenGroup.items, weight: { $0.entry.weight }, rng: &rng)
    }

    /// Replaces `{key}` tokens in `template` using a single pass over the string.
    public static func render(template: String, substitutions: [String: String]) -> String {
        guard !substitutions.isEmpty, template.contains("{") else { return template }
        var result = ""
        result.reserveCapacity(template.count)
        var index = template.startIndex
        while index < template.endIndex {
            if template[index] == "{",
               let closeIndex = template[template.index(after: index)...].firstIndex(of: "}")
            {
                let key = String(template[template.index(after: index)..<closeIndex])
                if let value = substitutions[key] {
                    result.append(value)
                    index = template.index(after: closeIndex)
                    continue
                }
            }
            result.append(template[index])
            index = template.index(after: index)
        }
        return result
    }

    private static func pickWeighted<T>(
        from items: [T],
        weight: (T) -> Double,
        rng: inout SplitMix64
    ) -> T? {
        guard !items.isEmpty else { return nil }
        if items.count == 1 { return items[0] }
        let totalWeight = items.reduce(0.0) { $0 + max(0, weight($1)) }
        guard totalWeight > 0 else {
            let index = Int(rng.next() % UInt64(items.count))
            return items[index]
        }
        var target = rng.nextUnitDouble() * totalWeight
        for item in items {
            let w = max(0, weight(item))
            if target < w {
                return item
            }
            target -= w
        }
        return items.last
    }
}

/// Thread-safe session LRU ring buffer tracking recently shown share-card copy IDs.
public final class ShareCopyRecentHistory: @unchecked Sendable {
    public static let shared = ShareCopyRecentHistory()

    public let capacity: Int

    private let lock = NSLock()
    private var order: [String] = []
    private var seedCounter: UInt64

    public init(capacity: Int = 24) {
        self.capacity = max(0, capacity)
        self.seedCounter = UInt64.random(in: .min ... .max)
    }

    public func recentIDs() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return order
    }

    public func record(_ id: String) {
        guard capacity > 0, !id.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if let existing = order.firstIndex(of: id) {
            order.remove(at: existing)
        }
        order.append(id)
        if order.count > capacity {
            order.removeFirst(order.count - capacity)
        }
    }

    public func nextSeed() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        seedCounter &+= 0x9E3779B97F4A7C15
        var z = seedCounter
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    public func reset() {
        lock.lock()
        defer { lock.unlock() }
        order.removeAll(keepingCapacity: false)
    }
}
