import Foundation

public struct LensBucket: Hashable, Sendable, Identifiable {
    /// Index of the bucket within its series.
    public let id: Int
    public let start: Date
    /// Exclusive.
    public let end: Date
    public let label: String
    public let counts: TokenCounts
    public var total: Int64 { counts.total }
    public let bySource: [String: TokenCounts]
    public let byModel: [String: TokenCounts]
    public let byDevice: [String: TokenCounts]
    public let cost: CostEstimate?
    public let isFuture: Bool
    /// False when hourly coverage is missing for any contributing daily device/source.
    public let isKnown: Bool
    /// False when any contributing hourly row could not report reasoning tokens, so its reasoning count is unknown, not zero.
    public let reasoningKnown: Bool

    public init(
        id: Int,
        start: Date,
        end: Date,
        label: String,
        counts: TokenCounts,
        bySource: [String: TokenCounts],
        byModel: [String: TokenCounts],
        byDevice: [String: TokenCounts],
        cost: CostEstimate?,
        isFuture: Bool,
        isKnown: Bool = true,
        reasoningKnown: Bool = true
    ) {
        self.id = id
        self.start = start
        self.end = end
        self.label = label
        self.counts = counts
        self.bySource = bySource
        self.byModel = byModel
        self.byDevice = byDevice
        self.cost = cost
        self.isFuture = isFuture
        self.isKnown = isKnown
        self.reasoningKnown = reasoningKnown
    }
}

public struct LensSlice: Sendable {
    public let range: ClosedRange<Int>
    public let start: Date
    /// Exclusive.
    public let end: Date
    public let counts: TokenCounts
    public let bySource: [Breakdown]
    public let byModel: [Breakdown]
    public let byDevice: [Breakdown]
    public let cost: CostEstimate?
    public let hasModelDetail: Bool
    /// False when any elapsed bucket in the slice lacks full coverage; a zero total is then unknown, not measured.
    public let isKnown: Bool
    /// False when any elapsed bucket in the slice has unknown reasoning counts.
    public let reasoningKnown: Bool

    public init(
        range: ClosedRange<Int>,
        start: Date,
        end: Date,
        counts: TokenCounts,
        bySource: [Breakdown],
        byModel: [Breakdown],
        byDevice: [Breakdown],
        cost: CostEstimate?,
        hasModelDetail: Bool,
        isKnown: Bool = true,
        reasoningKnown: Bool = true
    ) {
        self.range = range
        self.start = start
        self.end = end
        self.counts = counts
        self.bySource = bySource
        self.byModel = byModel
        self.byDevice = byDevice
        self.cost = cost
        self.hasModelDetail = hasModelDetail
        self.isKnown = isKnown
        self.reasoningKnown = reasoningKnown
    }
}

public struct LensCalloutRect: Equatable, Sendable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var maxX: Double { x + max(0, width) }
    public var minY: Double { y }
    public var maxY: Double { y + max(0, height) }
    public var area: Double { max(0, width) * max(0, height) }

    public func intersectionArea(_ other: LensCalloutRect) -> Double {
        let overlapW = min(maxX, other.maxX) - max(minX, other.minX)
        guard overlapW > 0 else { return 0 }
        let overlapH = min(maxY, other.maxY) - max(minY, other.minY)
        guard overlapH > 0 else { return 0 }
        return overlapW * overlapH
    }
}

public struct LensCalloutBarObstacle: Equatable, Sendable {
    public let index: Int
    public let rect: LensCalloutRect

    public init(index: Int, rect: LensCalloutRect) {
        self.index = index
        self.rect = rect
    }
}

public struct LensCalloutPlacement: Equatable, Sendable {
    public enum Side: String, Equatable, Sendable {
        case left
        case right
    }

    public let x: Double
    public let y: Double
    public let side: Side

    public init(x: Double, y: Double, side: Side) {
        self.x = x
        self.y = y
        self.side = side
    }

    public static func resolve(
        chartWidth: Double,
        chartHeight: Double,
        plotRect: LensCalloutRect,
        lensRect: LensCalloutRect,
        activeRange: ClosedRange<Int>,
        cardWidth: Double,
        cardHeight: Double,
        bars: [LensCalloutBarObstacle],
        topInset: Double = 4,
        inset: Double = 4,
        lensGap: Double = 10,
        preferredSide: Side? = nil,
        hysteresisMargin: Double = 0.10
    ) -> LensCalloutPlacement {
        let boundsMinX = inset
        let boundsMaxX = max(inset, chartWidth - inset)
        let boundsMinY = max(inset, topInset)
        let boundsMaxY = max(boundsMinY, chartHeight - inset)

        let fittedW = min(max(0, cardWidth), max(0, boundsMaxX - boundsMinX))
        let fittedH = min(max(0, cardHeight), max(0, boundsMaxY - boundsMinY))

        let maxX = max(boundsMinX, boundsMaxX - fittedW)
        let maxY = max(boundsMinY, boundsMaxY - fittedH)

        let y = min(max(min(lensRect.minY, plotRect.minY), boundsMinY), maxY)
        let cardArea = max(1.0, fittedW * fittedH)

        func score(for candidateX: Double, includeLensPenalty: Bool) -> Double {
            let cardRect = LensCalloutRect(x: candidateX, y: y, width: fittedW, height: fittedH)
            var barScore = 0.0
            for bar in bars {
                let overlap = cardRect.intersectionArea(bar.rect)
                guard overlap > 0 else { continue }
                let slotDist: Int
                if bar.index < activeRange.lowerBound {
                    slotDist = activeRange.lowerBound - bar.index
                } else if bar.index > activeRange.upperBound {
                    slotDist = bar.index - activeRange.upperBound
                } else {
                    slotDist = 0
                }
                let weight = slotDist <= 2 ? 1.5 : 1.0
                barScore += (overlap * weight) / cardArea
            }
            let axisOverlapWidth = max(0, min(cardRect.maxX, plotRect.minX) - cardRect.minX)
            let axisPenalty = (axisOverlapWidth / max(1.0, fittedW)) * 0.008
            let lensPenalty = includeLensPenalty
                ? (cardRect.intersectionArea(lensRect) / cardArea) * 4.0
                : 0.0
            return barScore + axisPenalty + lensPenalty
        }

        func chooseSide(leftScore: Double, rightScore: Double) -> Side {
            switch preferredSide {
            case .right:
                return leftScore + hysteresisMargin < rightScore ? .left : .right
            case .left:
                return rightScore + hysteresisMargin < leftScore ? .right : .left
            case .none:
                return leftScore + 1e-6 < rightScore ? .left : .right
            }
        }

        let rightX = lensRect.maxX + lensGap
        let rightFeasible = (rightX + fittedW <= boundsMaxX + 0.001) && (rightX >= boundsMinX - 0.001)
        let leftX = lensRect.minX - lensGap - fittedW
        let leftFeasible = (leftX >= boundsMinX - 0.001) && (leftX + fittedW <= boundsMaxX + 0.001)

        if rightFeasible && !leftFeasible {
            return LensCalloutPlacement(x: min(max(rightX, boundsMinX), maxX), y: y, side: .right)
        }
        if leftFeasible && !rightFeasible {
            return LensCalloutPlacement(x: min(max(leftX, boundsMinX), maxX), y: y, side: .left)
        }
        if rightFeasible && leftFeasible {
            let rightScore = score(for: rightX, includeLensPenalty: false)
            let leftScore = score(for: leftX, includeLensPenalty: false)
            let side = chooseSide(leftScore: leftScore, rightScore: rightScore)
            let rawX = side == .left ? leftX : rightX
            return LensCalloutPlacement(x: min(max(rawX, boundsMinX), maxX), y: y, side: side)
        }

        let candidateLeftX = boundsMinX
        let candidateRightX = maxX
        let leftScore = score(for: candidateLeftX, includeLensPenalty: true)
        let rightScore = score(for: candidateRightX, includeLensPenalty: true)
        let side = chooseSide(leftScore: leftScore, rightScore: rightScore)
        let fallbackX = side == .left ? candidateLeftX : candidateRightX
        return LensCalloutPlacement(x: fallbackX, y: y, side: side)
    }
}
