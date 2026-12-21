import Foundation
import SoundsibleContract

/// Pure multi-select state over a song list, keyed by stable item identity
/// so selections survive sorting and filtering.
public struct TrackSelection: Equatable, Sendable {
    public private(set) var isActive = false
    public private(set) var selectedKeys: Set<String> = []

    public init() {}

    public static func key(for item: PlayableItem) -> String {
        item.itemID ?? item.id
    }

    public var count: Int { selectedKeys.count }
    public var isEmpty: Bool { selectedKeys.isEmpty }

    public mutating func enter(selecting item: PlayableItem? = nil) {
        isActive = true
        if let item {
            selectedKeys.insert(Self.key(for: item))
        }
    }

    public mutating func exit() {
        isActive = false
        selectedKeys.removeAll()
    }

    public func isSelected(_ item: PlayableItem) -> Bool {
        selectedKeys.contains(Self.key(for: item))
    }

    public mutating func toggle(_ item: PlayableItem) {
        let key = Self.key(for: item)
        if !selectedKeys.remove(key).isNil { return }
        selectedKeys.insert(key)
    }

    public mutating func selectAll(_ items: [PlayableItem]) {
        isActive = true
        for item in items where item.isPlayable {
            selectedKeys.insert(Self.key(for: item))
        }
    }

    public mutating func clear() {
        selectedKeys.removeAll()
    }

    /// Returns selected items in `items` order, deduplicated by selection key.
    public func selectedItems(from items: [PlayableItem]) -> [PlayableItem] {
        guard !selectedKeys.isEmpty else { return [] }
        var seen: Set<String> = []
        var result: [PlayableItem] = []
        for item in items {
            let key = Self.key(for: item)
            guard selectedKeys.contains(key), seen.insert(key).inserted else { continue }
            result.append(item)
        }
        return result
    }

    /// Resolves unique station Refs for the selected items in `items` order.
    public func selectedRefs(from items: [PlayableItem], resolve: (PlayableItem) -> Ref?) -> [Ref] {
        var seen: Set<Ref> = []
        var refs: [Ref] = []
        for item in selectedItems(from: items) {
            guard let ref = resolve(item), seen.insert(ref).inserted else { continue }
            refs.append(ref)
        }
        return refs
    }
}

private extension Optional {
    var isNil: Bool { self == nil }
}
