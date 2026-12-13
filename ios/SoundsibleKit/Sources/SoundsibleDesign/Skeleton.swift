#if canImport(SwiftUI)
import SwiftUI

public enum SkeletonLayout: Equatable, Sendable {
    case hero
    case rows(count: Int)
    case rail(count: Int)
    case grid(count: Int)
}

public struct SkeletonBone: View {
    private let width: CGFloat?
    private let height: CGFloat
    private let cornerRadius: CGFloat
    private let design = DesignAppearance()

    public init(width: CGFloat? = nil, height: CGFloat, cornerRadius: CGFloat = DesignTokens.radiusSm) {
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        Group {
            if design.effectiveReduceMotion {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(design.palette.skeletonBase.swiftUIColor)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let phase = (sin(context.date.timeIntervalSinceReferenceDate * 3.2) + 1) * 0.5
                    RoundedRectangle(cornerRadius: cornerRadius)
                        .fill(
                            design.palette.skeletonBase
                                .blend(toward: design.palette.skeletonHighlight, by: phase * 0.65)
                                .swiftUIColor
                        )
                }
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .accessibilityHidden(true)
    }
}

public struct SkeletonSection: View {
    private let layout: SkeletonLayout
    private let showHeader: Bool
    private let loadingLabel: String
    private let design = DesignAppearance()

    public init(layout: SkeletonLayout, showHeader: Bool = true, loadingLabel: String) {
        self.layout = layout
        self.showHeader = showHeader
        self.loadingLabel = loadingLabel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: design.density.spaceSm) {
            if showHeader {
                SkeletonBone(width: 140, height: 18, cornerRadius: DesignTokens.radiusXs)
            }

            switch layout {
            case .hero:
                HStack(spacing: design.density.spaceMd) {
                    SkeletonBone(width: 112, height: 112, cornerRadius: DesignTokens.radiusMd)
                    VStack(alignment: .leading, spacing: design.density.spaceSm) {
                        SkeletonBone(width: 96, height: 12, cornerRadius: DesignTokens.radiusXs)
                        SkeletonBone(height: 22, cornerRadius: DesignTokens.radiusXs)
                        SkeletonBone(width: 150, height: 14, cornerRadius: DesignTokens.radiusXs)
                    }
                }

            case let .rows(count):
                VStack(spacing: design.density.spaceSm) {
                    ForEach(0..<max(0, count), id: \.self) { _ in
                        HStack(spacing: design.density.spaceMd) {
                            SkeletonBone(
                                width: design.density.coverSm,
                                height: design.density.coverSm,
                                cornerRadius: DesignTokens.radiusSm
                            )
                            VStack(alignment: .leading, spacing: design.density.spaceXs) {
                                SkeletonBone(height: 15, cornerRadius: DesignTokens.radiusXs)
                                SkeletonBone(width: 120, height: 12, cornerRadius: DesignTokens.radiusXs)
                            }
                            SkeletonBone(width: 36, height: 12, cornerRadius: DesignTokens.radiusXs)
                        }
                    }
                }

            case let .rail(count):
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: design.density.browseCardGap) {
                        ForEach(0..<max(0, count), id: \.self) { _ in
                            cardSkeleton.frame(width: design.density.browseCardMin)
                        }
                    }
                }
                .scrollDisabled(true)

            case let .grid(count):
                LazyVGrid(
                    columns: [
                        GridItem(
                            .adaptive(minimum: max(120, design.density.browseCardMin * 0.85)),
                            spacing: design.density.browseCardGap,
                            alignment: .topLeading
                        ),
                    ],
                    spacing: design.density.browseCardGap
                ) {
                    ForEach(0..<max(0, count), id: \.self) { _ in
                        cardSkeleton
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loadingLabel)
    }

    private var cardSkeleton: some View {
        VStack(alignment: .leading, spacing: design.density.spaceXs) {
            SkeletonBone(height: design.density.browseCardMin, cornerRadius: DesignTokens.radiusSm)
            SkeletonBone(height: 14, cornerRadius: DesignTokens.radiusXs)
            SkeletonBone(width: 84, height: 12, cornerRadius: DesignTokens.radiusXs)
        }
    }
}
#endif
