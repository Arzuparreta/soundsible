import Foundation

/// The last answer the engine gave for each browse node, kept on disk.
///
/// Downloads are only reachable through the browse tree, and the tree came
/// only from the engine: with no signal the app opened on "Could not reach your
/// Soundsible" and the music on the phone had no way in. Each node the app has
/// opened is kept here, and shown when the engine cannot be reached.
public struct BrowseCache: Sendable {
    private let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// `nil` is the root, `/api/car/home`.
    public func save(_ response: PlayableItemsResponse, for itemID: String?) {
        guard let data = try? JSONEncoder().encode(response) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url(for: itemID), options: .atomic)
    }

    public func load(_ itemID: String?) -> PlayableItemsResponse? {
        guard let data = try? Data(contentsOf: url(for: itemID)) else { return nil }
        return try? JSONDecoder().decode(PlayableItemsResponse.self, from: data)
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Node ids carry `:`, `%` and anything a playlist name holds, and a long
    /// name would pass the file-name limit, so the file is named after a
    /// 64-bit FNV-1a hash of the id instead.
    func url(for itemID: String?) -> URL {
        let key = itemID.map { "node-" + String(Self.fnv1a($0), radix: 16) } ?? "home"
        return directory.appendingPathComponent(key + ".json")
    }

    static func fnv1a(_ text: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash
    }
}
