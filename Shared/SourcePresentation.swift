import Foundation

/// Presentation-layer source grouping shared by TokenTakenKit and TokenTakenMobile.
/// Raw storage, sync payloads, and CLI output keep individual source identifiers untouched;
/// UI surfaces fold aliased sources under their canonical presentation group.
public enum SourcePresentation {
    public static let groupAliases: [String: String] = ["cursor": "grok"]
    public static let displayNameOverrides: [String: String] = ["grok": "Grok Build"]

    public static func canonicalID(for rawSourceID: String) -> String {
        groupAliases[rawSourceID] ?? rawSourceID
    }

    public static func isAliased(_ rawSourceID: String) -> Bool {
        groupAliases[rawSourceID] != nil
    }

    public static func orderedMemberIDs(for presentationID: String) -> [String] {
        let canonical = canonicalID(for: presentationID)
        let aliases = groupAliases.compactMap { $0.value == canonical ? $0.key : nil }.sorted()
        return [canonical] + aliases
    }

    public static func memberIDs(for presentationID: String) -> Set<String> {
        let canonical = canonicalID(for: presentationID)
        var members: Set<String> = [canonical]
        for (raw, target) in groupAliases where target == canonical {
            members.insert(raw)
        }
        return members
    }

    public static func displayName(for presentationID: String, fallback: String) -> String {
        displayNameOverrides[canonicalID(for: presentationID)] ?? fallback
    }

    public static func accountDeviceDisplayName(deviceID: String, fallback: String) -> String {
        for (raw, canonical) in groupAliases where deviceID.hasPrefix("account-\(raw)-") {
            return displayNameOverrides[canonical] ?? fallback
        }
        return fallback
    }
}
