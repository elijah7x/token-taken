import SwiftUI

enum SettingsVisualTileMetrics {
    static let width: CGFloat = 76
    static let height: CGFloat = 48
    static let cornerRadius: CGFloat = 6
    static let ringInset: CGFloat = 3
    static let ringWidth: CGFloat = 2
    static let spacing: CGFloat = 12
    static let captionSpacing: CGFloat = 6
}

/// Reusable flat visual picker tile used for Settings choices (View thumbnails, App icon, etc.).
struct SettingsVisualTile<Content: View>: View {
    let title: LocalizedStringKey
    let isSelected: Bool
    let isHovered: Bool
    let action: () -> Void
    let content: Content

    @Environment(\.colorSchemeContrast) private var contrast

    init(
        title: LocalizedStringKey,
        isSelected: Bool,
        isHovered: Bool,
        action: @escaping () -> Void,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.isSelected = isSelected
        self.isHovered = isHovered
        self.action = action
        self.content = content()
    }

    var body: some View {
        let stageShape = RoundedRectangle(
            cornerRadius: SettingsVisualTileMetrics.cornerRadius,
            style: .continuous
        )
        let ringShape = RoundedRectangle(
            cornerRadius: SettingsVisualTileMetrics.cornerRadius + SettingsVisualTileMetrics.ringInset,
            style: .continuous
        )

        Button(action: action) {
            VStack(spacing: SettingsVisualTileMetrics.captionSpacing) {
                ZStack {
                    content
                }
                .foregroundStyle(isSelected ? Palette.roleAccent : Palette.ink2)
                .frame(
                    width: SettingsVisualTileMetrics.width,
                    height: SettingsVisualTileMetrics.height
                )
                .background {
                    stageShape.fill(Palette.settingsTileFill(highlighted: isHovered || isSelected))
                }
                .overlay {
                    if contrast == .increased && !isSelected {
                        stageShape.strokeBorder(Palette.hairline, lineWidth: 0.5)
                    }
                }
                .clipShape(stageShape)
                .padding(SettingsVisualTileMetrics.ringInset)
                .overlay {
                    ringShape.strokeBorder(
                        isSelected ? Palette.roleAccent : .clear,
                        lineWidth: SettingsVisualTileMetrics.ringWidth
                    )
                }

                Text(title)
                    .font(ThemeFont.make(12, weight: .regular))
                    .foregroundStyle(isSelected ? Palette.ink1 : Palette.ink2)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
                    .frame(width: SettingsVisualTileMetrics.width)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Two selectable monochrome schematic thumbnail tiles for Liquid Glass's View setting (`Confluence` vs `Lens`).
struct LiquidViewPicker: View {
    @Binding var selection: LiquidView

    @FocusState private var focusedOption: LiquidView?
    @State private var hoveredOption: LiquidView?

    var body: some View {
        HStack(alignment: .top, spacing: SettingsVisualTileMetrics.spacing) {
            ForEach(LiquidView.allCases) { option in
                optionTile(option)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("View"))
    }

    private func optionTile(_ option: LiquidView) -> some View {
        let isSelected = selection == option
        let isHovered = hoveredOption == option

        return SettingsVisualTile(
            title: option.title,
            isSelected: isSelected,
            isHovered: isHovered,
            action: { selection = option }
        ) {
            switch option {
            case .confluence:
                ConfluenceThumbnailCanvas()
            case .lens:
                LensThumbnailCanvas()
            }
        }
        .onHover { hovering in
            if hovering {
                hoveredOption = option
            } else if hoveredOption == option {
                hoveredOption = nil
            }
        }
        .focused($focusedOption, equals: option)
        .onKeyPress(.leftArrow) {
            selection = .confluence
            focusedOption = .confluence
            return .handled
        }
        .onKeyPress(.rightArrow) {
            selection = .lens
            focusedOption = .lens
            return .handled
        }
    }
}

/// Flat monochrome Confluence schematic: three converging Bezier ribbons flowing into a stratified vessel.
private struct ConfluenceThumbnailCanvas: View {
    var body: some View {
        Canvas { context, size in
            let vesselRect = CGRect(
                x: size.width - 26,
                y: 2.5,
                width: 24,
                height: size.height - 5
            )
            let targetX = vesselRect.minX + 0.5

            // Three smooth cubic-Bezier ribbons entering from the left into the vessel wall.
            let ribbons: [(y0: CGFloat, h0: CGFloat, y1: CGFloat, h1: CGFloat, opacity: Double)] = [
                (5.5, 5.5, 11.6, 4.2, 0.88),
                (14.5, 4.8, 16.8, 3.8, 0.60),
                (22.8, 4.2, 21.6, 3.6, 0.36),
            ]

            for ribbon in ribbons {
                let path = ribbonPath(
                    x0: 2,
                    top0: ribbon.y0,
                    bottom0: ribbon.y0 + ribbon.h0,
                    x1: targetX,
                    top1: ribbon.y1,
                    bottom1: ribbon.y1 + ribbon.h1
                )
                context.opacity = ribbon.opacity
                context.fill(path, with: .foreground)
            }

            // Rounded rectangular vessel with stratified horizontal bands and a subtle meniscus.
            let vesselShape = Path(roundedRect: vesselRect, cornerRadius: 5.5, style: .continuous)
            let innerRect = vesselRect.insetBy(dx: 1.5, dy: 1.5)
            let innerClip = Path(roundedRect: innerRect, cornerRadius: 4.0, style: .continuous)

            context.opacity = 1
            context.drawLayer { layer in
                layer.clip(to: innerClip)

                let waterTop = innerRect.minY + innerRect.height * 0.27
                let waterH = innerRect.maxY - waterTop
                let band1 = CGRect(x: innerRect.minX, y: waterTop, width: innerRect.width, height: waterH * 0.33)
                let band2 = CGRect(x: innerRect.minX, y: band1.maxY, width: innerRect.width, height: waterH * 0.33)
                let band3 = CGRect(
                    x: innerRect.minX,
                    y: band2.maxY,
                    width: innerRect.width,
                    height: innerRect.maxY - band2.maxY
                )

                layer.opacity = 0.24
                layer.fill(Path(band1), with: .foreground)
                layer.opacity = 0.44
                layer.fill(Path(band2), with: .foreground)
                layer.opacity = 0.68
                layer.fill(Path(band3), with: .foreground)

                var meniscus = Path()
                meniscus.move(to: CGPoint(x: innerRect.minX, y: waterTop))
                meniscus.addQuadCurve(
                    to: CGPoint(x: innerRect.maxX, y: waterTop),
                    control: CGPoint(x: innerRect.midX, y: waterTop + 1.8)
                )
                layer.opacity = 0.90
                layer.stroke(
                    meniscus,
                    with: .foreground,
                    style: StrokeStyle(lineWidth: 1.0, lineCap: .round)
                )
            }

            context.opacity = 0.85
            context.stroke(vesselShape, with: .foreground, lineWidth: 1.2)
        }
        .frame(width: 60, height: 34)
        .accessibilityHidden(true)
    }

    private func ribbonPath(
        x0: CGFloat,
        top0: CGFloat,
        bottom0: CGFloat,
        x1: CGFloat,
        top1: CGFloat,
        bottom1: CGFloat
    ) -> Path {
        let midX = x0 + (x1 - x0) * 0.52
        var path = Path()
        path.move(to: CGPoint(x: x0, y: top0))
        path.addCurve(
            to: CGPoint(x: x1, y: top1),
            control1: CGPoint(x: midX, y: top0),
            control2: CGPoint(x: midX, y: top1)
        )
        path.addLine(to: CGPoint(x: x1, y: bottom1))
        path.addCurve(
            to: CGPoint(x: x0, y: bottom0),
            control1: CGPoint(x: midX, y: bottom1),
            control2: CGPoint(x: midX, y: bottom0)
        )
        path.closeSubpath()
        return path
    }
}

/// Flat monochrome Lens schematic: 7 vertical bars with a central capsule magnifying the center bar.
private struct LensThumbnailCanvas: View {
    private static let barHeights: [CGFloat] = [9, 14, 11, 18, 15, 10, 12]

    var body: some View {
        Canvas { context, size in
            let leftPad: CGFloat = 4
            let rightPad: CGFloat = 4
            let baselineY = size.height - 4
            let plotW = size.width - leftPad - rightPad
            let count = Self.barHeights.count
            let slotW = plotW / CGFloat(count)
            let barW: CGFloat = 4

            // 0.75pt horizontal baseline.
            var baseline = Path()
            baseline.move(to: CGPoint(x: leftPad, y: baselineY))
            baseline.addLine(to: CGPoint(x: size.width - rightPad, y: baselineY))
            context.opacity = 0.35
            context.stroke(baseline, with: .foreground, lineWidth: 0.75)

            let centerIndex = 3
            let lensCx = leftPad + (CGFloat(centerIndex) + 0.5) * slotW
            let lensRect = CGRect(
                x: lensCx - 9,
                y: (size.height - 30) * 0.5,
                width: 18,
                height: 30
            )
            let lensShape = Path(roundedRect: lensRect, cornerRadius: 9, style: .continuous)

            // Outer bars clipped outside the central lens capsule.
            context.opacity = 1
            context.drawLayer { outerLayer in
                var inverseClip = Path(CGRect(origin: .zero, size: size))
                inverseClip.addPath(lensShape)
                outerLayer.clip(to: inverseClip, style: FillStyle(eoFill: true))
                outerLayer.opacity = 0.32

                for (index, height) in Self.barHeights.enumerated() {
                    let cx = leftPad + (CGFloat(index) + 0.5) * slotW
                    let barPath = roundedTopBarPath(
                        centerX: cx,
                        bottomY: baselineY,
                        width: barW,
                        height: height,
                        topRadius: 1.6
                    )
                    outerLayer.fill(barPath, with: .foreground)
                }
            }

            // Flat monochrome central lens capsule fill.
            context.opacity = 0.08
            context.fill(lensShape, with: .foreground)

            // Magnified center bar (two stacked segments with 1pt gap) and partial neighbors inside the lens.
            context.opacity = 1
            context.drawLayer { magLayer in
                magLayer.clip(to: lensShape)

                magLayer.opacity = 0.48
                for neighborIndex in [centerIndex - 1, centerIndex + 1] {
                    let slotCx = leftPad + (CGFloat(neighborIndex) + 0.5) * slotW
                    let cx = lensCx + (slotCx - lensCx) * 1.14
                    let neighborPath = roundedTopBarPath(
                        centerX: cx,
                        bottomY: baselineY,
                        width: 4.4,
                        height: Self.barHeights[neighborIndex] * 1.15,
                        topRadius: 1.8
                    )
                    magLayer.fill(neighborPath, with: .foreground)
                }

                magLayer.opacity = 0.95
                let magBarW: CGFloat = 5.2
                let bottomSegH: CGFloat = 13
                let gap: CGFloat = 1
                let topSegH: CGFloat = 8
                let x = lensCx - magBarW * 0.5

                let bottomRect = CGRect(
                    x: x,
                    y: baselineY - bottomSegH,
                    width: magBarW,
                    height: bottomSegH
                )
                magLayer.fill(Path(bottomRect), with: .foreground)

                let topPath = roundedTopBarPath(
                    centerX: lensCx,
                    bottomY: baselineY - bottomSegH - gap,
                    width: magBarW,
                    height: topSegH,
                    topRadius: 2.0
                )
                magLayer.fill(topPath, with: .foreground)
            }

            // Central lens capsule outline.
            context.opacity = 0.95
            context.stroke(lensShape, with: .foreground, lineWidth: 1.25)
        }
        .frame(width: 60, height: 34)
        .accessibilityHidden(true)
    }

    private func roundedTopBarPath(
        centerX: CGFloat,
        bottomY: CGFloat,
        width: CGFloat,
        height: CGFloat,
        topRadius: CGFloat
    ) -> Path {
        let rect = CGRect(
            x: centerX - width * 0.5,
            y: bottomY - height,
            width: width,
            height: height
        )
        let r = min(topRadius, width * 0.5, height)
        return Path(
            roundedRect: rect,
            cornerRadii: RectangleCornerRadii(
                topLeading: r,
                bottomLeading: 0,
                bottomTrailing: 0,
                topTrailing: r
            ),
            style: .continuous
        )
    }
}
