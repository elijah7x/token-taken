import AppKit
import Foundation
import SwiftUI
import TokenTakenKit

// MARK: - Left sidebar summary rail

/// Total and cost estimate for the selected period.
struct SummaryRail: View {
    let summary: UsageSummary
    var isCollecting = false

    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if isCollecting {
                Text(verbatim: "—")
                    .font(ThemeFont.role(.heroNumber))
                    .foregroundStyle(Palette.ink3)
                    .padding(.top, 4)
                    .accessibilityHidden(true)

                Text("Summarising…")
                    .font(ThemeFont.role(.caption))
                    .foregroundStyle(Palette.ink3)
                    .padding(.top, 4)
            } else {
                DataHoverPopover(width: 280) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(TokenFormat.short(summary.total.total))
                            .font(ThemeFont.role(.heroNumber))
                            .tracking(-1.0)
                            .foregroundStyle(Palette.ink1)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .contentTransition(reduceMotion ? .identity : .numericText())
                        Text("tokens")
                            .font(ThemeFont.role(.heroUnit))
                            .foregroundStyle(Palette.ink2)
                            .fixedSize()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Total"))
                    .accessibilityValue(Text("\(summary.total.total.formatted(.number.locale(locale))) tokens"))
                } content: {
                    Text("\(summary.total.total.formatted(.number.locale(locale))) tokens")
                }
                .padding(.top, 6)

                DataHoverPopover(width: 280) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Group {
                            if isFullyUnpriced {
                                Text("Unpriced")
                            } else {
                                Text("≈ \(TokenFormat.usd(summary.cost.estimatedUSD)) · estimate")
                            }
                        }
                        .font(ThemeFont.role(.secondaryNumber))
                        .foregroundStyle(Palette.ink1)
                        .contentTransition(reduceMotion ? .identity : .numericText())

                        if summary.cost.unpricedTokens > 0 {
                            Image(systemName: "info.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.ink3)
                                .accessibilityLabel(Text("Unpriced tokens"))
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .accessibilityElement(children: .combine)
                } content: {
                    costHelp
                }
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var isFullyUnpriced: Bool {
        summary.cost.unpricedTokens > 0 && summary.cost.unpricedTokens >= summary.total.total
    }

    private var costHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            if summary.cost.unpricedTokens > 0 {
                Text("\(TokenFormat.short(summary.cost.unpricedTokens)) tokens unpriced, not included in the estimate")
            }
            Text("estimate, not a bill")
            Text("Price table \(summary.cost.priceTableVersion)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Palette.ink3)
        }
        .font(ThemeFont.role(.caption))
        .foregroundStyle(Palette.ink2)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Divider-free device breakdown and sync status card inside the bottom-left utility dock popover.
struct TrayDevicesPopoverContent: View {
    let summary: UsageSummary
    let now: Date
    var isCollecting = false
    let syncMode: SyncMode
    let syncModeLabel: LocalizedStringKey
    let hasSevereSyncIssue: Bool
    var syncErrorMessage: String? = nil
    var onOpenSyncSettings: (() -> Void)? = nil

    @Environment(AppModel.self) private var model
    @Environment(RefreshCoordinator.self) private var refreshCoordinator: RefreshCoordinator?
    @Environment(\.locale) private var locale

    var body: some View {
        let readableMacs = model.readableMacs(in: summary, now: now)
        let missingMacs = model.missingRemoteDevices(in: summary, now: now)
        let totalMacCount = max(1, readableMacs.count + missingMacs.count)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(totalMacCount > 1 ? "Devices" : "This Mac")
                    .font(ThemeFont.role(.sectionHeader))
                    .foregroundStyle(Palette.ink3)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 8)

                Text(syncModeLabel)
                    .font(ThemeFont.role(.caption))
                    .foregroundStyle(hasSevereSyncIssue ? Palette.healthWarn : Palette.ink3)
                    .lineLimit(1)
            }

            if let syncErrorMessage, !syncErrorMessage.isEmpty {
                Text(verbatim: syncErrorMessage)
                    .font(ThemeFont.role(.caption))
                    .foregroundStyle(Palette.healthWarn)
                    .fixedSize(horizontal: false, vertical: true)
            }

            deviceList(
                readableMacs: readableMacs,
                missingMacs: missingMacs,
                totalMacCount: totalMacCount
            )

            if let onOpenSyncSettings {
                Button("Sync settings…", action: onOpenSyncSettings)
                    .buttonStyle(.plain)
                    .font(ThemeFont.role(.control))
                    .foregroundStyle(Palette.roleAccent)
                    .contentShape(Rectangle())
                    .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func deviceList(
        readableMacs: [Breakdown],
        missingMacs: [RemoteDeviceStatus],
        totalMacCount: Int
    ) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            if isCollecting {
                let macName = Host.current().localizedName ?? "Mac"
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: macName)
                            .font(ThemeFont.role(.bodyStrong))
                            .foregroundStyle(Palette.ink1)
                            .lineLimit(1)
                        if totalMacCount > 1 {
                            ThisMacBadge()
                        }
                    }
                    Text("Summarising…")
                        .font(ThemeFont.role(.caption))
                        .foregroundStyle(Palette.ink3)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(macName), \(String(localized: "This Mac", locale: locale))"))
                .accessibilityValue(Text("Summarising…"))
            } else if readableMacs.isEmpty && missingMacs.isEmpty {
                let localDevice = summary.devices.first { $0.kind != .account }
                let fallback = Breakdown(
                    id: LocalDevice.storedID() ?? localDevice?.id ?? "local",
                    name: localDevice?.name ?? Host.current().localizedName ?? "Mac",
                    counts: .zero
                )
                readableDeviceRow(fallback, totalMacCount: totalMacCount, forceLocal: true)
            } else {
                ForEach(readableMacs) { device in
                    readableDeviceRow(device, totalMacCount: totalMacCount)
                }

                // A remote Mac whose snapshot could not be read adds no rows; keep it visible, not silently absent.
                ForEach(missingMacs, id: \.deviceID) { remote in
                    missingRemoteDeviceRow(remote)
                }
            }
        }
    }

    private func readableDeviceRow(
        _ device: Breakdown,
        totalMacCount: Int,
        forceLocal: Bool = false
    ) -> some View {
        let isLocal = forceLocal || model.isLocalDevice(device, in: summary)
        let remote = isLocal ? nil : model.remoteMacStatus(for: device, in: summary)
        let isRemotePartial = remote?.presentationState(now: now) == .partial
        let hidesShare = hidesDeviceShare(now: now)

        let rowContent = VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                (device.name == device.id ? Text("Unknown Mac") : Text(verbatim: device.name))
                    .font(ThemeFont.role(.bodyStrong))
                    .foregroundStyle(Palette.ink1)
                    .lineLimit(1)
                if isLocal && totalMacCount > 1 {
                    ThisMacBadge()
                }

                Spacer(minLength: 8)

                Text(verbatim: TokenFormat.short(device.counts.total))
                    .font(ThemeFont.make(12.5, weight: .semibold, numeric: true))
                    .foregroundStyle(Palette.ink1)
                    .fixedSize()

                Group {
                    if hidesShare {
                        Text("Included")
                    } else {
                        Text(verbatim: Share.percent(device.counts.total, of: summary.total.total, locale: locale))
                    }
                }
                .font(ThemeFont.role(.numericCaption))
                .foregroundStyle(Palette.ink3)
                .fixedSize()
                .frame(minWidth: 42, alignment: .trailing)
            }

            if totalMacCount > 1 && !hidesShare {
                FullWidthProportionBar(
                    ratio: Share.ratio(device.counts.total, of: summary.total.total),
                    color: isLocal ? Palette.ink2.opacity(0.55) : Palette.ink3.opacity(0.32),
                    height: 2.5
                )
            }

            if isRemotePartial, let remote {
                VStack(alignment: .leading, spacing: 3) {
                    (remote.lastWrite.map { model.relativeDeviceUpdateText(for: $0, now: now, locale: locale) }
                        ?? Text(remote.hasOnlyMinorPartialGaps ? "Synced" : "Partially synced"))
                        .font(ThemeFont.make(11, weight: .regular))
                        .foregroundStyle(Palette.ink3)
                        .monospacedDigit()
                        .lineLimit(1)

                    PartialDataHelp(reasons: remote.partialReasons)
                }
            } else if let update = updateStatus(for: device, isLocal: isLocal, now: now) {
                update.text
                    .font(ThemeFont.make(11, weight: update.isWarning ? .medium : .regular))
                    .foregroundStyle(update.isWarning ? Palette.healthWarn : Palette.ink3)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        return Group {
            if isRemotePartial {
                rowContent
                    .accessibilityElement(children: .combine)
            } else {
                rowContent
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(deviceAccessibilityLabel(device, isLocal: isLocal))
                    .accessibilityValue(
                        deviceAccessibilityValue(
                            device,
                            isLocal: isLocal,
                            hidesShare: hidesShare,
                            now: now
                        )
                    )
            }
        }
    }

    private func missingRemoteDeviceRow(_ remote: RemoteDeviceStatus) -> some View {
        let state = remote.presentationState(now: now)
        let isUnavailable = state == .unavailable
        let isPartial = state == .partial
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if isUnavailable {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.healthWarn)
                        .accessibilityHidden(true)
                } else if isPartial {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.ink3)
                        .accessibilityHidden(true)
                }
                // An unreadable identity leaves only the device ID, which the CLI also names "Unknown Mac".
                (remote.displayName == remote.deviceID ? Text("Unknown Mac") : Text(verbatim: remote.displayName))
                    .font(ThemeFont.role(.bodyStrong))
                    .foregroundStyle(isUnavailable ? Palette.healthWarn : Palette.ink2)
                    .lineLimit(1)
            }

            if isUnavailable {
                Text("Unavailable")
                    .font(ThemeFont.make(11, weight: .medium))
                    .foregroundStyle(Palette.healthWarn)
                    .lineLimit(1)
            } else if isPartial {
                (remote.lastWrite.map { model.relativeDeviceUpdateText(for: $0, now: now, locale: locale) }
                    ?? Text(remote.hasOnlyMinorPartialGaps ? "Synced" : "Partially synced"))
                    .font(ThemeFont.make(11, weight: .regular))
                    .foregroundStyle(Palette.ink3)
                    .monospacedDigit()
                    .lineLimit(1)

                PartialDataHelp(reasons: remote.partialReasons)
            } else {
                (remote.lastWrite.map { model.relativeDeviceUpdateText(for: $0, now: now, locale: locale) }
                    ?? Text("Synced earlier"))
                    .font(ThemeFont.make(11, weight: .regular))
                    .foregroundStyle(Palette.ink3)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func deviceAccessibilityLabel(_ device: Breakdown, isLocal: Bool) -> Text {
        let name = device.name == device.id
            ? String(localized: "Unknown Mac", locale: locale)
            : device.name
        if isLocal {
            return Text(verbatim: "\(name), \(String(localized: "This Mac", locale: locale))")
        }
        return Text(verbatim: name)
    }

    private func deviceAccessibilityValue(
        _ device: Breakdown,
        isLocal: Bool,
        hidesShare: Bool,
        now: Date
    ) -> Text {
        var parts = [
            String(localized: "\(TokenFormat.spoken(device.counts.total)) tokens", locale: locale),
            hidesShare
                ? String(localized: "Included", locale: locale)
                : Share.percent(device.counts.total, of: summary.total.total, locale: locale)
        ]
        if let update = updateStatusText(for: device, isLocal: isLocal, now: now) {
            parts.append(update.text)
        }
        return Text(verbatim: parts.joined(separator: ", "))
    }

    private func updateStatus(
        for device: Breakdown,
        isLocal: Bool,
        now: Date
    ) -> (text: Text, isWarning: Bool)? {
        guard let status = updateStatusText(for: device, isLocal: isLocal, now: now) else {
            return nil
        }
        return (Text(verbatim: status.text), status.isWarning)
    }

    private func updateStatusText(
        for device: Breakdown,
        isLocal: Bool,
        now: Date
    ) -> (text: String, isWarning: Bool)? {
        if isLocal {
            if model.storageError != nil || model.readError != nil {
                return (String(localized: "Storage unavailable", locale: locale), true)
            }
            guard let refreshCoordinator else {
                return (String(localized: "Not updated yet", locale: locale), false)
            }
            if refreshCoordinator.isRefreshing {
                return (String(localized: "Updating…", locale: locale), false)
            }
            switch refreshCoordinator.engineStatus {
            case .found:
                break
            case .missing:
                return (String(localized: "Collection engine not found", locale: locale), true)
            case .invalidOverride:
                return (String(localized: "Invalid engine override", locale: locale), true)
            }
            if let lastScan = model.lastUpdated {
                return (model.relativeDeviceUpdateString(for: lastScan, now: now, locale: locale), false)
            }
            return (String(localized: "Not updated yet", locale: locale), false)
        }

        guard let remote = model.remoteMacStatus(for: device, in: summary) else {
            return nil
        }

        let effectiveState = remote.presentationState(now: now)

        switch effectiveState {
        case .ok, .stale:
            if let lastWrite = remote.lastWrite {
                return (model.relativeDeviceUpdateString(for: lastWrite, now: now, locale: locale), false)
            }
            if effectiveState == .stale {
                return (String(localized: "Synced earlier", locale: locale), false)
            }
            return nil
        case .partial:
            if let lastWrite = remote.lastWrite {
                return (model.relativeDeviceUpdateString(for: lastWrite, now: now, locale: locale), false)
            }
            return (
                remote.hasOnlyMinorPartialGaps
                    ? String(localized: "Synced", locale: locale)
                    : String(localized: "Partially synced", locale: locale),
                false
            )
        case .unavailable:
            return (String(localized: "Unavailable", locale: locale), true)
        }
    }

    /// Avoids showing misleading device shares when another Mac is unavailable or missing daily totals.
    private func hidesDeviceShare(now: Date) -> Bool {
        model.remoteMacs.contains { remote in
            let state = remote.presentationState(now: now)
            if state == .unavailable { return true }
            if state == .partial {
                return !remote.hasOnlyMinorPartialGaps
            }
            return false
        }
    }
}

extension AppModel {
    func deviceKind(of device: Breakdown, in summary: UsageSummary) -> DeviceKind {
        summary.devices.first { $0.id == device.id }?.kind ?? .mac
    }

    func isLocalDevice(_ device: Breakdown, in summary: UsageSummary) -> Bool {
        if deviceKind(of: device, in: summary) == .account { return false }
        if let storedID = LocalDevice.storedID(), summary.devices.contains(where: { $0.id == storedID }) {
            return device.id == storedID
        }
        if !remoteDevices.isEmpty {
            return !remoteDevices.contains { $0.deviceID == device.id }
        }
        return summary.devices.first?.id == device.id
    }

    func remoteMacStatus(for device: Breakdown, in summary: UsageSummary) -> RemoteDeviceStatus? {
        if let exact = remoteMacs.first(where: { $0.deviceID == device.id }) {
            return exact
        }
        return remoteMacs.first { remote in
            remote.displayName == device.name && !summary.byDevice.contains(where: { $0.id == remote.deviceID })
        }
    }

    func readableMacs(in summary: UsageSummary, now: Date) -> [Breakdown] {
        var list = summary.byDevice.filter { deviceKind(of: $0, in: summary) != .account }
        var seenIDs = Set(list.map(\.id))

        let localID = LocalDevice.storedID()
            ?? summary.devices.first(where: { device in
                device.kind != .account && !remoteMacs.contains(where: { $0.deviceID == device.id })
            })?.id
        if let localID, !seenIDs.contains(localID), !remoteMacs.isEmpty {
            let localName = summary.devices.first(where: { $0.id == localID })?.name
                ?? Host.current().localizedName
                ?? "Mac"
            list.append(Breakdown(id: localID, name: localName, counts: .zero))
            seenIDs.insert(localID)
        }

        for remote in remoteMacs where !seenIDs.contains(remote.deviceID) {
            let state = remote.presentationState(now: now)
            if state == .ok || state == .stale {
                list.append(Breakdown(id: remote.deviceID, name: remote.displayName, counts: .zero))
                seenIDs.insert(remote.deviceID)
            }
        }
        return list
    }

    func missingRemoteDevices(in summary: UsageSummary, now: Date) -> [RemoteDeviceStatus] {
        remoteMacs.filter { remote in
            let state = remote.presentationState(now: now)
            return (state == .unavailable || state == .partial)
                && !summary.byDevice.contains { $0.id == remote.deviceID }
        }
    }

    func relativeDeviceUpdateString(for date: Date, now: Date, locale: Locale) -> String {
        if now.timeIntervalSince(date) < 60 {
            return String(localized: "Updated just now", locale: locale)
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.locale = locale
        let relative = formatter.localizedString(for: min(date, now), relativeTo: now)
        return String(localized: "Updated \(relative)", locale: locale)
    }

    func relativeDeviceUpdateText(for date: Date, now: Date, locale: Locale) -> Text {
        Text(verbatim: relativeDeviceUpdateString(for: date, now: now, locale: locale))
    }
}

private struct ThisMacBadge: View {
    var body: some View {
        Text("This Mac")
            .font(ThemeFont.role(.caption))
            .foregroundStyle(Palette.ink3)
            .fixedSize()
    }
}

private struct CategoryRow: View {
    let category: TokenCategory
    let value: Int64
    let total: Int64
    let isCollecting: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(Palette.color(for: category).opacity(isCollecting ? 0.45 : 1))
                .frame(width: 8, height: 8)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(category.title)
                        .font(ThemeFont.role(.bodyStrong))
                        .foregroundStyle(Palette.ink1)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if isCollecting {
                        Text(verbatim: "—")
                            .font(ThemeFont.role(.body))
                            .foregroundStyle(Palette.ink3)
                    } else {
                        Text(Share.percent(value, of: total))
                            .font(ThemeFont.make(13, weight: .semibold, numeric: true))
                            .foregroundStyle(Palette.ink1)
                    }
                }

                FullWidthProportionBar(
                    ratio: isCollecting ? 0 : Share.ratio(value, of: total),
                    color: Palette.color(for: category),
                    height: 3
                )

                if !isCollecting {
                    Text("\(TokenFormat.short(value)) tokens")
                        .font(ThemeFont.role(.numericCaption))
                        .foregroundStyle(Palette.ink3)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(category.title))
        .accessibilityValue(
            isCollecting
                ? Text("Summarising…")
                : Text("\(TokenFormat.spoken(value)) tokens, \(Share.percent(value, of: total)) of total")
        )
    }
}

struct FullWidthProportionBar: View {
    let ratio: Double
    let color: Color
    let height: CGFloat

    var body: some View {
        let clamped = min(max(ratio, 0), 1)
        let barShape = RoundedRectangle(cornerRadius: min(height / 2, RadiusRole.badge.value), style: .continuous)
        GeometryReader { proxy in
            let width = proxy.size.width
            let fillWidth = clamped > 0 ? min(width, max(height, width * CGFloat(clamped))) : 0
            ZStack(alignment: .leading) {
                barShape
                    .fill(Palette.barTrack)
                    .frame(width: width, height: height)
                if fillWidth > 0 {
                    barShape
                        .fill(color)
                        .frame(width: fillWidth, height: height)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

private struct ProportionBar: View {
    let ratio: Double
    let color: Color
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        let clamped = min(max(ratio, 0), 1)
        let fillWidth = clamped > 0 ? max(height, width * CGFloat(clamped)) : 0
        let barShape = RoundedRectangle(cornerRadius: min(height / 2, RadiusRole.badge.value), style: .continuous)
        ZStack(alignment: .leading) {
            barShape
                .fill(Palette.barTrack)
                .frame(width: width, height: height)
            if fillWidth > 0 {
                barShape
                    .fill(color)
                    .frame(width: fillWidth, height: height)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct RailSection<Content: View>: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHead(title: title, note: note)
            content
        }
        .padding(.top, 16)
        .overlay(alignment: .top) { Rectangle().fill(Palette.hairline).frame(height: 1) }
        .padding(.top, 16)
    }
}

struct SectionHead: View {
    let title: LocalizedStringKey
    let note: LocalizedStringKey?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(ThemeFont.role(.title))
                .foregroundStyle(Palette.ink1)
            Spacer(minLength: 8)
            if let note {
                Text(note)
                    .font(ThemeFont.role(.caption))
                    .foregroundStyle(Palette.ink3)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Bottom breakdown card

/// Single-column breakdown list matching the active `BreakdownDimension`.
struct BreakdownCard: View {
    let summary: UsageSummary
    let dimension: BreakdownDimension
    @Binding var isExpanded: Bool
    @Binding var highlight: String?
    let itemSubtitles: [String: String]
    let itemColors: [String: Color]

    init(
        summary: UsageSummary,
        dimension: BreakdownDimension,
        isExpanded: Binding<Bool>,
        highlight: Binding<String?> = .constant(nil),
        itemSubtitles: [String: String] = [:],
        itemColors: [String: Color] = [:]
    ) {
        self.summary = summary
        self.dimension = dimension
        self._isExpanded = isExpanded
        self._highlight = highlight
        self.itemSubtitles = itemSubtitles
        self.itemColors = itemColors
    }

    // A footer that folds a single row saves nothing; show it instead.
    static func foldLimit(forCount count: Int) -> Int {
        count == 5 ? 5 : 4
    }

    private var limit: Int { Self.foldLimit(forCount: items.count) }

    @State private var cacheDetailItemID: String?
    @FocusState private var focusedItemID: String?
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var items: [Breakdown] {
        switch dimension {
        case .models: summary.byModel
        case .sources: summary.bySource
        }
    }

    private var soleActiveSourceName: String? {
        let active = summary.bySource.filter { $0.counts.total > 0 }
        return active.count == 1 ? active[0].name : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if items.isEmpty {
                Text("No usage in this period")
                    .font(ThemeFont.role(.body))
                    .foregroundStyle(Palette.ink3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
            } else {
                let visible = isExpanded ? items : Array(items.prefix(limit))
                let modelColors = dimension == .models ? Palette.modelColors(for: visible.map(\.id)) : [:]
                // Row-independent, so resolved once for the whole list instead of per row.
                let soleSource = soleActiveSourceName
                rowList(visible, modelColors: modelColors, soleSource: soleSource)

                if items.count > limit {
                    footer
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: dimension) {
            cacheDetailItemID = nil
            focusedItemID = nil
        }
        .onChange(of: focusedItemID) { oldID, newID in
            if let newID {
                highlight = newID
            } else if let oldID, highlight == oldID {
                highlight = nil
            }
        }
    }

    private func rowList(
        _ visible: [Breakdown],
        modelColors: [String: Color],
        soleSource: String?
    ) -> some View {
        VStack(spacing: 0) {
            ForEach(visible) { item in
                row(item, modelColors: modelColors, soleSource: soleSource)
            }
        }
    }

    @ViewBuilder
    private func row(_ item: Breakdown, modelColors: [String: Color], soleSource: String?) -> some View {
        let isModel = dimension == .models
        let isHighlighted = highlight == item.id
        let isFocused = focusedItemID == item.id
        let color = itemColors[item.id] ?? (
            isModel
                ? (modelColors[item.id] ?? Palette.color(for: .output))
                : Palette.color(forSource: item.id)
        )
        let subtitle = itemSubtitles[item.id].flatMap { $0.isEmpty ? nil : $0 }
        let secondary = isModel ? soleSource : nil
        let detailText = rowDetailText(subtitle: subtitle, secondary: secondary)
        let nameColor: Color = isHighlighted ? Palette.roleAccent : Palette.ink1

        let content = Group {
            if let detailText {
                VStack(spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if isModel || ThemeKind.current == .field {
                            Circle()
                                .fill(color)
                                .frame(width: 8, height: 8)
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                                .accessibilityHidden(true)
                        } else {
                            SourceIcon(sourceID: item.id, name: item.name, size: 16)
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                                .accessibilityHidden(true)
                        }

                        Text(verbatim: item.name)
                            .font(isModel && ThemeKind.current != .field
                                ? .system(size: 13, weight: .semibold, design: .monospaced)
                                : ThemeFont.role(.bodyStrong))
                            .foregroundStyle(nameColor)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 12)

                        Text(TokenFormat.short(item.counts.total))
                            .font(ThemeFont.make(13, weight: .semibold, numeric: true))
                            .foregroundStyle(Palette.ink1)
                            .fixedSize()
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        detailText
                            .font(ThemeFont.role(.caption))
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 8)

                        Text(Share.percent(item.counts.total, of: summary.total.total))
                            .font(ThemeFont.role(.numericCaption))
                            .foregroundStyle(Palette.ink2)
                            .fixedSize()
                            .frame(minWidth: 46, alignment: .trailing)
                    }
                    .padding(.leading, isModel || ThemeKind.current == .field ? 16 : 24)
                }
                .padding(.vertical, 6)
                .frame(minHeight: 44)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if isModel || ThemeKind.current == .field {
                            Circle()
                                .fill(color)
                                .frame(width: 8, height: 8)
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                                .accessibilityHidden(true)
                        } else {
                            SourceIcon(sourceID: item.id, name: item.name, size: 16)
                                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                                .accessibilityHidden(true)
                        }

                        Text(verbatim: item.name)
                            .font(isModel && ThemeKind.current != .field
                                ? .system(size: 13, weight: .semibold, design: .monospaced)
                                : ThemeFont.role(.bodyStrong))
                            .foregroundStyle(nameColor)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 0)

                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(TokenFormat.short(item.counts.total))
                            .font(ThemeFont.make(13, weight: .semibold, numeric: true))
                            .foregroundStyle(Palette.ink1)
                            .fixedSize()

                        Text(Share.percent(item.counts.total, of: summary.total.total))
                            .font(ThemeFont.role(.numericCaption))
                            .foregroundStyle(Palette.ink2)
                            .fixedSize()
                            .frame(minWidth: 46, alignment: .trailing)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 44)
            }
        }
        .background {
            RadiusRole.badge.shape
                .fill(isHighlighted ? Palette.barTrack : .clear)
        }
        .overlay {
            RadiusRole.badge.shape
                .strokeBorder(isFocused ? Palette.roleAccent : .clear, lineWidth: 1)
        }
        .contentShape(Rectangle())

        Button {
            cacheDetailItemID = item.id
        } label: {
            content
        }
        .buttonStyle(.plain)
        .focused($focusedItemID, equals: item.id)
        .onHover { inside in
            if inside {
                highlight = item.id
            } else if highlight == item.id {
                highlight = focusedItemID
            }
        }
        .help(item.name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowAccessibilityLabel(item, subtitle: subtitle))
        .accessibilityValue(rowAccessibilityValue(item, secondary: secondary))
        .accessibilityHint(Text("Shows cache details"))
        .accessibilityAddTraits(.isButton)
        .anchoredPopover(isPresented: cacheDetailPresented(for: item.id), arrowEdge: .trailing) {
            ModelCacheDetail(item: item, color: color, dimension: dimension)
        }
    }

    private func rowDetailText(subtitle: String?, secondary: String?) -> Text? {
        switch (subtitle, secondary) {
        case let (subtitle?, secondary?):
            return Text(verbatim: "\(subtitle) · ") + Text("Mainly from \(secondary)")
        case let (subtitle?, nil):
            return Text(verbatim: subtitle)
        case let (nil, secondary?):
            return Text("Mainly from \(secondary)")
        case (nil, nil):
            return nil
        }
    }

    private func rowAccessibilityLabel(_ item: Breakdown, subtitle: String?) -> Text {
        if let subtitle {
            return Text(verbatim: "\(item.name), \(subtitle)")
        }
        return Text(verbatim: item.name)
    }

    private func cacheDetailPresented(for itemID: String) -> Binding<Bool> {
        Binding(
            get: { cacheDetailItemID == itemID },
            set: { isPresented in
                if isPresented {
                    cacheDetailItemID = itemID
                } else if cacheDetailItemID == itemID {
                    cacheDetailItemID = nil
                }
            }
        )
    }

    private func rowAccessibilityValue(_ item: Breakdown, secondary: String?) -> Text {
        let base = Text("\(item.counts.total.formatted(.number.locale(locale))) tokens, \(Share.percent(item.counts.total, of: summary.total.total)) of total")
        if let secondary {
            return base + Text(verbatim: ", ") + Text("Mainly from \(secondary)")
        }
        return base
    }

    private var footer: some View {
        let remaining = Array(items.dropFirst(limit))
        return VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                if isExpanded {
                    Text("Showing all \(items.count)")
                        .font(ThemeFont.role(.caption))
                        .foregroundStyle(Palette.ink3)
                        .monospacedDigit()
                } else {
                    Text(otherSummaryText(for: remaining))
                        .font(ThemeFont.role(.caption))
                        .foregroundStyle(Palette.ink3)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                Button {
                    toggleExpanded()
                } label: {
                    Group {
                        if isExpanded {
                            Text("Show less")
                        } else {
                            Text("Show all")
                        }
                    }
                    .font(ThemeFont.role(.control))
                    .foregroundStyle(Palette.roleAccent)
                    .monospacedDigit()
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
            .padding(.top, 4)
        }
    }

    private func toggleExpanded() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            isExpanded.toggle()
        }
    }

    private func otherSummaryText(for remaining: [Breakdown]) -> LocalizedStringKey {
        let isChinese = locale.language.languageCode == .chinese
        let separator = isChinese ? "、" : ", "
        let preview: String = switch remaining.count {
        case 0:
            ""
        case 1:
            remaining[0].name
        case 2:
            remaining.map(\.name).joined(separator: separator)
        default:
            remaining.prefix(2).map(\.name).joined(separator: separator) + (isChinese ? " 等" : ", …")
        }
        let remainingTokens = remaining.reduce(Int64(0)) { $0 + $1.counts.total }
        let totalShort = TokenFormat.short(remainingTokens)
        let shareText = Share.percent(remainingTokens, of: summary.total.total)
        return switch dimension {
        case .models:
            "Other \(remaining.count) models (\(preview)) total \(totalShort) (\(shareText))"
        case .sources:
            "Other \(remaining.count) harnesses (\(preview)) total \(totalShort) (\(shareText))"
        }
    }
}

struct ModelCacheDetail: View {
    let item: Breakdown
    let color: Color
    var dimension: BreakdownDimension = .models

    @Environment(\.locale) private var locale

    private static let popoverWidth: CGFloat = 260
    private static let popoverPadding: CGFloat = 14
    private static let barWidth: CGFloat = popoverWidth - popoverPadding * 2

    private var promptTokens: Int64 {
        item.counts.input + item.counts.cacheRead + item.counts.cacheWrite
    }

    private var missingRateReason: LocalizedStringKey {
        if promptTokens == 0 && item.counts.uncategorized == 0 {
            return "No input tokens in this period."
        }
        switch dimension {
        case .models:
            return "Most usage for this model has no category split."
        case .sources:
            return "Most usage for this harness has no category split."
        }
    }

    private var footnoteText: LocalizedStringKey {
        switch dimension {
        case .models:
            return "Rate = cache read ÷ all input tokens. Providers report cache writes differently, so compare models from the same provider."
        case .sources:
            return "Rate = cache read ÷ all input tokens. Providers report cache writes differently, so tools using different providers are not directly comparable."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: item.name)
                .font(dimension == .models
                    ? .system(size: 13, weight: .semibold, design: .monospaced)
                    : ThemeFont.role(.bodyStrong))
                .foregroundStyle(Palette.ink1)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Cache hit rate")
                    .font(ThemeFont.role(.caption))
                    .foregroundStyle(Palette.ink2)

                if let rate = item.counts.cacheHitRate {
                    Text(rate, format: .percent.precision(.fractionLength(0)))
                        .font(ThemeFont.role(.secondaryNumber, size: 22))
                        .foregroundStyle(Palette.ink1)
                } else {
                    Text(verbatim: "-")
                        .font(ThemeFont.role(.secondaryNumber, size: 22))
                        .foregroundStyle(Palette.ink3)

                    Text(missingRateReason)
                        .font(ThemeFont.role(.caption))
                        .foregroundStyle(Palette.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
            }

            Rectangle()
                .fill(Palette.hairline)
                .frame(height: ThemeChrome.ruleWidth)

            VStack(alignment: .leading, spacing: 8) {
                splitRow(title: "Uncached input", value: item.counts.input, barColor: color.opacity(0.45))
                splitRow(title: "Cache read", value: item.counts.cacheRead, barColor: color)
                splitRow(title: "Cache write", value: item.counts.cacheWrite, barColor: color.opacity(0.45))
            }

            if dimension == .models {
                Rectangle()
                    .fill(Palette.hairline)
                    .frame(height: ThemeChrome.ruleWidth)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Estimated savings")
                        .font(ThemeFont.role(.control))
                        .foregroundStyle(Palette.ink2)
                    Spacer(minLength: 8)
                    if let savings = item.cacheSavingsUSD {
                        Text(verbatim: TokenFormat.usd(savings))
                            .font(ThemeFont.make(12, weight: .semibold, numeric: true))
                            .foregroundStyle(Palette.ink1)
                    } else {
                        Text("Unpriced")
                            .font(ThemeFont.role(.caption))
                            .foregroundStyle(Palette.ink3)
                    }
                }
                .accessibilityElement(children: .combine)
            }

            Text(footnoteText)
                .font(ThemeFont.role(.caption))
                .foregroundStyle(Palette.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Self.popoverPadding)
        .frame(width: Self.popoverWidth, alignment: .leading)
        .fixedSize(horizontal: true, vertical: true)
        .modifier(ThemedPopoverBackground())
    }

    private func splitRow(title: LocalizedStringKey, value: Int64, barColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(ThemeFont.role(.control))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(verbatim: TokenFormat.short(value))
                    .font(ThemeFont.make(12, weight: .semibold, numeric: true))
                    .foregroundStyle(Palette.ink1)
                    .fixedSize()
                Text(verbatim: Share.percent(value, of: promptTokens, locale: locale))
                    .font(ThemeFont.role(.numericCaption))
                    .foregroundStyle(Palette.ink2)
                    .fixedSize()
                    .frame(minWidth: 44, alignment: .trailing)
            }

            ProportionBar(
                ratio: Share.ratio(value, of: promptTokens),
                color: barColor,
                width: Self.barWidth,
                height: 4
            )
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ThemedPopoverBackground: ViewModifier {
    func body(content: Content) -> some View {
        switch ThemeKind.current {
        case .field:
            content.background(Palette.cardSurface)
        case .liquidGlass:
            content
        }
    }
}
