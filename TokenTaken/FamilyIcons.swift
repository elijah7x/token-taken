import SwiftUI

struct SourceIcon: View {
    let sourceID: String
    let name: String
    var size: CGFloat = 18

    private var assetName: String? {
        switch sourceID.lowercased() {
        case "claude": "provider-claude"
        case "codex": "provider-codex"
        case "zcode": "provider-zcode"
        case "pi": "provider-pi"
        case "kimi": "provider-kimi"
        case "devin": "provider-devin"
        case "antigravity": "provider-antigravity"
        case "cursor": "provider-cursor"
        case "mcode": "provider-minimaxCode"
        case "omp": "provider-omp"
        case "grok": "provider-grok"
        case "opencode": "provider-opencode"
        case "dsh", "deepseek-cli": "provider-deepseek"
        case "gemini", "gemini-cli": "provider-gemini"
        case "factory", "droid": "provider-factory"
        case "fx": "provider-fx"
        case "commandcode": "provider-commandcode"
        case "copilot": "provider-copilot"
        case "tivano-code": "provider-tivanoCode"
        default: nil
        }
    }

    private var usesAdaptiveTemplate: Bool {
        guard let assetName else { return false }
        return [
            "provider-codex",
            "provider-zcode",
            "provider-devin",
            "provider-cursor",
            "provider-grok",
            "provider-opencode",
            "provider-factory",
            "provider-fx",
            "provider-commandcode",
            "provider-copilot",
            "provider-tivanoCode",
        ].contains(assetName)
    }

    var body: some View {
        if let assetName {
            Image(assetName)
                .renderingMode(usesAdaptiveTemplate ? .template : .original)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .foregroundStyle(usesAdaptiveTemplate ? Palette.ink2 : Color.primary)
                .accessibilityHidden(true)
        } else {
            SourceMonogramBadge(sourceID: sourceID, name: name, size: size)
        }
    }
}
