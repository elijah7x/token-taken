import AppKit
import SwiftUI
import TokenTakenKit

struct DataHoverCard<Content: View>: View {
    private let width: CGFloat
    private let showsSurface: Bool
    private let content: Content

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    init(width: CGFloat = 280, showsSurface: Bool = true, @ViewBuilder content: () -> Content) {
        self.width = width
        self.showsSurface = showsSurface
        self.content = content()
    }

    @ViewBuilder
    var body: some View {
        let card = content
            .padding(12)
            .frame(width: width, alignment: .leading)

        if showsSurface {
            card.tooltipSurface(reduceTransparency: reduceTransparency)
        } else {
            card
        }
    }
}

struct DataHoverPopover<Label: View, Content: View>: View {
    private let width: CGFloat
    private let arrowEdge: Edge
    private let label: Label
    private let content: Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPresented = false
    @State private var isPinned = false
    @State private var labelHovered = false
    @State private var popoverHovered = false
    @State private var hoverTask: Task<Void, Never>?

    init(
        width: CGFloat = 280,
        arrowEdge: Edge = .bottom,
        @ViewBuilder label: () -> Label,
        @ViewBuilder content: () -> Content
    ) {
        self.width = width
        self.arrowEdge = arrowEdge
        self.label = label()
        self.content = content()
    }

    var body: some View {
        Button(action: togglePinned) {
            label
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            labelHovered = hovering
            updateHover()
        }
        .onExitCommand(perform: dismiss)
        .popover(isPresented: presentation, arrowEdge: arrowEdge) {
            DataHoverCard(width: width, showsSurface: false) {
                content
            }
            .modifier(DataHoverPopoverSurface())
            .contentShape(Rectangle())
            .onHover { hovering in
                popoverHovered = hovering
                updateHover()
            }
            .onExitCommand(perform: dismiss)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            dismiss()
        }
        .onDisappear(perform: dismiss)
        .transaction { transaction in
            transaction.disablesAnimations = reduceMotion
        }
    }

    private var presentation: Binding<Bool> {
        Binding {
            isPresented
        } set: { presented in
            if presented {
                isPresented = true
            } else {
                dismiss()
            }
        }
    }

    private func updateHover() {
        cancelHoverTask()

        let shouldPresent = labelHovered || popoverHovered
        if shouldPresent {
            isPresented = true
            return
        }
        guard isPresented, !isPinned else { return }

        hoverTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            hoverTask = nil
            guard !labelHovered, !popoverHovered, !isPinned else { return }
            isPresented = false
        }
    }

    private func togglePinned() {
        if isPresented, isPinned {
            dismiss()
        } else {
            cancelHoverTask()
            isPinned = true
            isPresented = true
        }
    }

    private func dismiss() {
        cancelHoverTask()
        labelHovered = false
        popoverHovered = false
        isPinned = false
        isPresented = false
    }

    private func cancelHoverTask() {
        hoverTask?.cancel()
        hoverTask = nil
    }
}

private struct DataHoverPopoverSurface: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        switch ThemeKind.current {
        case .field, .cosmos:
            content.presentationBackground(Palette.cardSurface)
        case .liquidGlass:
            content
        }
    }
}

struct PartialDataHelp: View {
    let reasons: Set<RemoteDeviceStatus.PartialReason>
    var actionTitle: LocalizedStringKey? = nil
    var action: (() -> Void)? = nil

    init(
        reasons: Set<RemoteDeviceStatus.PartialReason> = [],
        actionTitle: LocalizedStringKey? = nil,
        action: (() -> Void)? = nil
    ) {
        self.reasons = reasons
        self.actionTitle = actionTitle
        self.action = action
    }

    private var hasOnlyMinorGaps: Bool {
        !reasons.isEmpty && reasons.subtracting([.hourlyUnavailable, .sourceSkipped]).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if reasons.isEmpty {
                Text("One or more harnesses on that Mac haven't refreshed recently.")
            } else {
                if reasons.contains(.dailyUnavailable) {
                    Text("Daily history files for this Mac are not yet downloaded or could not be read in iCloud; only recent hourly data is shown.")
                } else if reasons.contains(.hourlyUnavailable) {
                    Text("Only the recent hourly breakdown is missing; daily totals are fully synced.")
                }
                if reasons.contains(.accountPending) {
                    Text("Account usage files in iCloud are not yet downloaded or could not be read, so that account's history is omitted.")
                }
                if reasons.contains(.deviceStale) {
                    Text("One or more other Macs haven't synced to iCloud in over 24 hours.")
                }
                if reasons.contains(.sourceSkipped) {
                    Text("Some harnesses skipped a few unreadable log lines; valid sessions are counted.")
                }
                if reasons.contains(.sourceStaleOrUnavailable) {
                    Text("One or more harnesses on that Mac haven't refreshed recently.")
                }
            }

            Text(
                hasOnlyMinorGaps
                    ? "Core token usage is counted; impact on totals is typically minimal."
                    : "Totals reflect currently readable data and update when sync or harness collection completes."
            )
            .foregroundStyle(Palette.ink3)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.roleAccent)
                    .contentShape(Rectangle())
            }
        }
        .font(ThemeFont.role(.caption))
        .foregroundStyle(Palette.ink2)
        .fixedSize(horizontal: false, vertical: true)
    }
}
