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

/// Drives the shared shimmer phase; still under Reduce Motion.
struct SkeletonPhase<Content: View>: View {
    private let content: (Double) -> Content
    private let design = DesignAppearance()

    init(@ViewBuilder content: @escaping (Double) -> Content) {
        self.content = content
    }

    var body: some View {
        if design.effectiveReduceMotion {
            content(0)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
                content((sin(context.date.timeIntervalSinceReferenceDate * 3.2) + 1) * 0.5)
            }
        }
    }
}

/// Line-height-matched bone for a text role: same box the loaded text takes.
@MainActor
private func textBone(_ role: TextRole, width: CGFloat? = nil, phase: Double, density: DesignTokens.Density) -> some View {
    SkeletonBone(
        width: width,
        height: (role.size(in: density) * DesignTokens.lhSnug).rounded(),
        cornerRadius: DesignTokens.radiusXs,
        phase: phase
    )
}

struct SkeletonRowContent: View {
    let phase: Double
    private let design = DesignAppearance()

    var body: some View {
        let d = design.density
        HStack(spacing: d.spaceMd) {
            SkeletonBone(width: d.coverSm, height: d.coverSm, cornerRadius: DesignTokens.radiusSm, phase: phase)
            VStack(alignment: .leading, spacing: d.space2xs) {
                textBone(.body, phase: phase, density: d)
                textBone(.label, width: 120, phase: phase, density: d)
            }
            SkeletonBone(width: 36, height: d.textCaption, cornerRadius: DesignTokens.radiusXs, phase: phase)
        }
        .padding(.vertical, d.space2xs)
        .frame(minHeight: design.theme.rowHeight)
    }
}

struct SkeletonCardContent: View {
    let round: Bool
    let phase: Double
    private let design = DesignAppearance()

    var body: some View {
        let d = design.density
        let radius = round ? DesignTokens.radiusFull : DesignTokens.radiusMd
        VStack(alignment: .leading, spacing: d.spaceSm) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { SkeletonBone(cornerRadius: radius, phase: phase) }
            VStack(alignment: .leading, spacing: d.space2xs) {
                textBone(.label, phase: phase, density: d)
                textBone(.caption, width: 84, phase: phase, density: d)
            }
        }
    }
}

struct SkeletonHeroContent: View {
    let phase: Double
    @Environment(\.horizontalSizeClass) private var sizeClass
    private let design = DesignAppearance()

    var body: some View {
        let d = design.density
        let side = EntityHeroMetrics.artworkSize(isRegular: sizeClass == .regular)
        let layout = sizeClass == .regular ? AnyLayout(HStackLayout(alignment: .bottom, spacing: d.spaceLg)) : AnyLayout(VStackLayout(alignment: .leading, spacing: d.spaceMd))
        layout {
            SkeletonBone(width: side, height: side, cornerRadius: DesignTokens.radiusMd, phase: phase)
            VStack(alignment: .leading, spacing: d.spaceXs) {
                textBone(.caption, width: 72, phase: phase, density: d)
                textBone(.h1, phase: phase, density: d)
                textBone(.body, width: 160, phase: phase, density: d)
                textBone(.caption, width: 120, phase: phase, density: d)
                SkeletonBone(width: 200, height: d.controlH, cornerRadius: DesignTokens.radiusFull, phase: phase)
                    .padding(.top, d.spaceSm)
            }
        }
        .padding(.top, d.spaceSm)
        .padding(.bottom, d.spaceMd)
    }
}

/// One loading row in the loaded row's geometry (`rowH`, `coverSm`).
public struct SkeletonRow: View {
    public init() {}
    public var body: some View {
        SkeletonPhase { SkeletonRowContent(phase: $0) }
            .accessibilityHidden(true)
    }
}

/// A loading rail in the loaded rail's geometry (`browseCardMin` cards).
public struct SkeletonRail: View {
    private let count: Int
    private let round: Bool
    private let design = DesignAppearance()

    public init(count: Int = 6, round: Bool = false) {
        self.count = count
        self.round = round
    }

    public var body: some View {
        SkeletonPhase { phase in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: design.density.browseCardGap) {
                    ForEach(0..<max(0, count), id: \.self) { _ in
                        SkeletonCardContent(round: round, phase: phase)
                            .frame(width: design.density.browseCardMin)
                    }
                }
            }
            .scrollDisabled(true)
            .scrollClipDisabled()
        }
        .accessibilityHidden(true)
    }
}

/// A loading entity header in the loaded hero's geometry.
public struct SkeletonHero: View {
    public init() {}
    public var body: some View {
        SkeletonPhase { SkeletonHeroContent(phase: $0) }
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
        SkeletonPhase { sectionBody(phase: $0) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(loadingLabel)
    }

    private func sectionBody(phase: Double) -> some View {
        VStack(alignment: .leading, spacing: design.density.spaceMd) {
            if showHeader {
                textBone(.h2, width: 140, phase: phase, density: design.density)
            }

            switch layout {
            case .hero:
                SkeletonHeroContent(phase: phase)

            case let .rows(count):
                VStack(spacing: design.density.listGap) {
                    ForEach(0..<max(0, count), id: \.self) { _ in
                        SkeletonRowContent(phase: phase)
                    }
                }

            case let .rail(count, round):
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: design.density.browseCardGap) {
                        ForEach(0..<max(0, count), id: \.self) { _ in
                            SkeletonCardContent(round: round, phase: phase).frame(width: design.density.browseCardMin)
                        }
                    }
                }
                .scrollDisabled(true)
                .scrollClipDisabled()

            case let .grid(count, round):
                BrowseGrid(Array(0..<max(0, count)), id: \.self) { _ in
                    SkeletonCardContent(round: round, phase: phase)
                }
            }
        }
    }
}
#endif
