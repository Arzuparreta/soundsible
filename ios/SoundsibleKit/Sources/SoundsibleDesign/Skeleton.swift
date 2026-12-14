#if canImport(SwiftUI)
import SwiftUI

public enum SkeletonLayout: Equatable, Sendable {
    case hero
    case rows(count: Int)
    case rail(count: Int, round: Bool = false)
    case grid(count: Int, round: Bool = false)
}

public struct SkeletonBone: View {
    private let width: CGFloat?
    private let height: CGFloat?
    private let cornerRadius: CGFloat
    private let phase: Double?
    private let design = DesignAppearance()

    public init(width: CGFloat? = nil, height: CGFloat? = nil, cornerRadius: CGFloat = DesignTokens.radiusSm, phase: Double? = nil) {
        self.width = width
        self.height = height
        self.cornerRadius = cornerRadius
        self.phase = phase
    }

    public var body: some View {
        Group {
            if design.effectiveReduceMotion {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .fill(design.palette.skeletonBase.swiftUIColor)
            } else if let phase {
                boneShape(phase: phase)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let resolved = (sin(context.date.timeIntervalSinceReferenceDate * 3.2) + 1) * 0.5
                    boneShape(phase: resolved)
                }
            }
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
        .accessibilityHidden(true)
    }

    private func boneShape(phase: Double) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius)
            .fill(
                design.palette.skeletonBase
                    .blend(toward: design.palette.skeletonHighlight, by: phase * 0.65)
                    .swiftUIColor
            )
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
        Group {
            if design.effectiveReduceMotion {
                sectionBody(phase: 0)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                    let phase = (sin(context.date.timeIntervalSinceReferenceDate * 3.2) + 1) * 0.5
                    sectionBody(phase: phase)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(loadingLabel)
    }

    private func sectionBody(phase: Double) -> some View {
        VStack(alignment: .leading, spacing: design.density.spaceSm) {
            if showHeader {
                SkeletonBone(width: 140, height: 18, cornerRadius: DesignTokens.radiusXs, phase: phase)
            }

            switch layout {
            case .hero:
                HStack(spacing: design.density.spaceMd) {
                    SkeletonBone(width: 148, height: 148, cornerRadius: DesignTokens.radiusMd, phase: phase)
                    VStack(alignment: .leading, spacing: design.density.spaceSm) {
                        SkeletonBone(width: 96, height: 12, cornerRadius: DesignTokens.radiusXs, phase: phase)
                        SkeletonBone(height: 22, cornerRadius: DesignTokens.radiusXs, phase: phase)
                        SkeletonBone(width: 150, height: 14, cornerRadius: DesignTokens.radiusXs, phase: phase)
                    }
                }

            case let .rows(count):
                VStack(spacing: design.density.spaceSm) {
                    ForEach(0..<max(0, count), id: \.self) { _ in
                        HStack(spacing: design.density.spaceMd) {
                            SkeletonBone(
                                width: design.density.coverSm,
                                height: design.density.coverSm,
                                cornerRadius: DesignTokens.radiusSm,
                                phase: phase
                            )
                            VStack(alignment: .leading, spacing: design.density.spaceXs) {
                                SkeletonBone(height: 15, cornerRadius: DesignTokens.radiusXs, phase: phase)
                                SkeletonBone(width: 120, height: 12, cornerRadius: DesignTokens.radiusXs, phase: phase)
                            }
                            SkeletonBone(width: 36, height: 12, cornerRadius: DesignTokens.radiusXs, phase: phase)
                        }
                    }
                }

            case let .rail(count, round):
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: design.density.browseCardGap) {
                        ForEach(0..<max(0, count), id: \.self) { _ in
                            cardSkeleton(round: round, phase: phase).frame(width: design.density.browseCardMin)
                        }
                    }
                }
                .scrollDisabled(true)
                .scrollClipDisabled()

            case let .grid(count, round):
                BrowseGrid(Array(0..<max(0, count)), id: \.self) { _ in
                    cardSkeleton(round: round, phase: phase)
                }
            }
        }
    }

    private func cardSkeleton(round: Bool, phase: Double) -> some View {
        let radius = round ? DesignTokens.radiusFull : DesignTokens.radiusMd
        return VStack(alignment: .leading, spacing: design.density.spaceXs) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    SkeletonBone(cornerRadius: radius, phase: phase)
                }
            SkeletonBone(height: 14, cornerRadius: DesignTokens.radiusXs, phase: phase)
            SkeletonBone(width: 84, height: 12, cornerRadius: DesignTokens.radiusXs, phase: phase)
        }
    }
}
#endif
