import Foundation
import ImageIO
import SoundsibleContract
import SoundsibleCore
import SoundsibleDesign
import UIKit

enum ArtworkTier: Int, Sendable {
    case thumbnail = 160
    case card = 320
    case hero = 640
    case full = 0

    var pixelSize: Int? {
        self == .full ? nil : rawValue
    }

    var maxDecodePixels: Int {
        self == .full ? 1024 : rawValue
    }
}

@MainActor
final class ArtworkService {
    private let connection: ServerConnection
    private let session: URLSession
    private let memoryCache = NSCache<NSString, UIImage>()
    private let seedCache = NSCache<NSString, SRGBBox>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let diskStore: DiskArtworkCache
    private var invalidationEpoch = 0

    init(
        connection: ServerConnection,
        session: URLSession = .shared,
        cacheDirectory: URL? = nil,
        maxDiskBytes: Int64 = 64 * 1024 * 1024
    ) {
        self.connection = connection
        self.session = session
        let root = cacheDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Artwork", isDirectory: true)
        self.diskStore = DiskArtworkCache(directory: root, maxBytes: maxDiskBytes)
        memoryCache.countLimit = 180
        memoryCache.totalCostLimit = 48 * 1024 * 1024
    }

    func url(for path: MediaPath, tier: ArtworkTier = .card) -> URL? {
        if let sized = MediaAccess.stationArtworkURL(for: path, size: tier.pixelSize, baseURL: connection.baseURL) {
            return sized
        }
        return connection.resolve(path)
    }

    func cachedImage(for path: MediaPath, tier: ArtworkTier = .card) -> UIImage? {
        guard let url = url(for: path, tier: tier) else { return nil }
        return memoryCache.object(forKey: cacheKey(for: url, tier: tier))
    }

    func image(for path: MediaPath, tier: ArtworkTier = .card) async -> UIImage? {
        guard let url = url(for: path, tier: tier) else { return nil }
        return await image(at: url, maxPixels: tier.maxDecodePixels)
    }

    func image(at url: URL, maxPixels: Int = 640) async -> UIImage? {
        let keyString = "\(maxPixels):\(url.absoluteString)"
        let key = keyString as NSString
        if let cached = memoryCache.object(forKey: key) {
            return cached
        }
        if let existing = inFlight[keyString] {
            return await existing.value
        }

        let epoch = invalidationEpoch
        let baseURL = connection.baseURL
        let token = connection.token
        let session = self.session
        let diskStore = self.diskStore

        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            if let diskData = await diskStore.read(key: keyString),
               let decoded = Self.decodeImage(diskData, maxPixels: maxPixels) {
                return decoded
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            if MediaAccess.isSameOrigin(url, as: baseURL) {
                request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200..<300).contains(http.statusCode),
                      let decoded = Self.decodeImage(data, maxPixels: maxPixels) else {
                    return nil
                }
                await diskStore.write(key: keyString, data: data)
                return decoded
            } catch {
                Log.artwork.debug("Artwork fetch failed for \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }

        inFlight[keyString] = task
        let image = await task.value
        inFlight.removeValue(forKey: keyString)

        if let image, invalidationEpoch == epoch {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height }
                ?? Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            memoryCache.setObject(image, forKey: key, cost: max(1, cost))
        }
        return image
    }

    func seed(for path: MediaPath, tier: ArtworkTier = .thumbnail) async -> SRGBColor? {
        guard let url = url(for: path, tier: tier) else { return nil }
        return await seed(at: url)
    }

    func seed(at url: URL) async -> SRGBColor? {
        let key = url.absoluteString as NSString
        if let cached = seedCache.object(forKey: key) {
            return cached.color
        }
        guard let artwork = await image(at: url, maxPixels: 160)?.cgImage,
              let extracted = Self.extractAverageColor(artwork) else {
            return nil
        }
        seedCache.setObject(SRGBBox(extracted), forKey: key)
        return extracted
    }

    func invalidateAll() {
        invalidationEpoch += 1
        for (_, task) in inFlight {
            task.cancel()
        }
        inFlight.removeAll()
        memoryCache.removeAllObjects()
        seedCache.removeAllObjects()
        let diskStore = self.diskStore
        Task {
            await diskStore.clear()
        }
    }

    // MARK: - Helpers

    private func cacheKey(for url: URL, tier: ArtworkTier) -> NSString {
        "\(tier.maxDecodePixels):\(url.absoluteString)" as NSString
    }

    nonisolated private static func decodeImage(_ data: Data, maxPixels: Int) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    nonisolated private static func extractAverageColor(_ artwork: CGImage) -> SRGBColor? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        return pixel.withUnsafeMutableBytes { memory in
            guard let context = CGContext(
                data: memory.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else {
                return nil
            }
            context.interpolationQuality = .high
            context.draw(artwork, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let alpha = Int(memory[3])
            guard alpha > 0 else { return nil }
            return SRGBColor(
                min(255, Int(memory[0]) * 255 / alpha),
                min(255, Int(memory[1]) * 255 / alpha),
                min(255, Int(memory[2]) * 255 / alpha)
            )
        }
    }
}

private final class SRGBBox {
    let color: SRGBColor
    init(_ color: SRGBColor) { self.color = color }
}

private actor DiskArtworkCache {
    private let directory: URL
    private let maxBytes: Int64
    private var prepared = false

    init(directory: URL, maxBytes: Int64) {
        self.directory = directory
        self.maxBytes = maxBytes
    }

    func read(key: String) -> Data? {
        let file = fileURL(for: key)
        guard FileManager.default.fileExists(atPath: file.path),
              let data = try? Data(contentsOf: file) else {
            return nil
        }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
        return data
    }

    func write(key: String, data: Data) {
        guard !data.isEmpty else { return }
        ensureDirectory()
        let file = fileURL(for: key)
        try? data.write(to: file, options: .atomic)
        pruneIfNeeded()
    }

    func clear() {
        prepared = false
        try? FileManager.default.removeItem(at: directory)
    }

    private func fileURL(for key: String) -> URL {
        directory.appendingPathComponent(CredentialHash.sha256Hex(key) + ".bin")
    }

    private func ensureDirectory() {
        guard !prepared else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = directory
        try? url.setResourceValues(values)
        prepared = true
    }

    private func pruneIfNeeded() {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else {
            return
        }
        var total: Int64 = 0
        var entries: [(url: URL, date: Date, size: Int64)] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  let size = values.fileSize else { continue }
            let intSize = Int64(size)
            total += intSize
            entries.append((url, values.contentModificationDate ?? .distantPast, intSize))
        }
        guard total > maxBytes else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries {
            guard total > maxBytes else { break }
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}
