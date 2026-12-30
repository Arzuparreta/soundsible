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
    private struct InFlightEntry {
        let token = UUID()
        let task: Task<UIImage?, Never>
        var waiters: Set<UUID>
    }

    private let connection: ServerConnection
    private let session: URLSession
    private let memoryCache = NSCache<NSString, UIImage>()
    private let seedCache = NSCache<NSString, SRGBBox>()
    private var inFlight: [String: InFlightEntry] = [:]
    private let diskStore: DiskArtworkCache
    private var invalidationEpoch = 0

    init(
        connection: ServerConnection,
        session: URLSession? = nil,
        cacheDirectory: URL? = nil,
        maxDiskBytes: Int64 = 64 * 1024 * 1024
    ) {
        self.connection = connection
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.httpMaximumConnectionsPerHost = 12
            config.urlCache = nil
            config.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: config)
        }
        let root = cacheDirectory
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Artwork", isDirectory: true)
        self.diskStore = DiskArtworkCache(directory: root, maxBytes: maxDiskBytes)
        memoryCache.countLimit = 300
        memoryCache.totalCostLimit = 64 * 1024 * 1024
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

    func image(
        for path: MediaPath,
        tier: ArtworkTier = .card,
        budget: ArtworkDecodeBudget = .shared
    ) async -> UIImage? {
        guard let url = url(for: path, tier: tier) else { return nil }
        return await image(at: url, maxPixels: tier.maxDecodePixels, budget: budget)
    }

    func image(
        at url: URL,
        maxPixels: Int = 640,
        budget: ArtworkDecodeBudget = .shared
    ) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let keyString = "\(maxPixels):\(url.absoluteString)"
        let key = keyString as NSString
        if let cached = memoryCache.object(forKey: key) {
            return cached
        }

        let epoch = invalidationEpoch
        let waiterID = UUID()
        let token: UUID
        let task: Task<UIImage?, Never>
        if var existing = inFlight[keyString] {
            existing.waiters.insert(waiterID)
            inFlight[keyString] = existing
            token = existing.token
            task = existing.task
        } else {
            let baseURL = connection.baseURL
            let authToken = connection.token
            let session = self.session
            let diskStore = self.diskStore

            let created = Task<UIImage?, Never> {
                let data: Data
                if let diskData = await diskStore.read(key: keyString) {
                    data = diskData
                } else {
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 15
                    if MediaAccess.isSameOrigin(url, as: baseURL) {
                        request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
                    }
                    do {
                        let (fetched, response) = try await session.data(for: request)
                        guard let http = response as? HTTPURLResponse,
                              (200..<300).contains(http.statusCode),
                              !fetched.isEmpty else {
                            return nil
                        }
                        data = fetched
                        Task.detached(priority: .utility) {
                            await diskStore.write(key: keyString, data: fetched)
                        }
                    } catch {
                        Log.artwork.debug("Artwork fetch failed for \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                        return nil
                    }
                }

                guard await budget.acquire() else { return nil }
                defer { budget.release() }
                guard !Task.isCancelled else { return nil }
                return await Task.detached(priority: .userInitiated) {
                    Self.decodeImage(data, maxPixels: maxPixels)
                }.value
            }

            let entry = InFlightEntry(task: created, waiters: [waiterID])
            inFlight[keyString] = entry
            token = entry.token
            task = created
        }

        let image = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.releaseInFlightWaiter(waiterID, forKey: keyString, token: token)
            }
        }
        if Task.isCancelled {
            releaseInFlightWaiter(waiterID, forKey: keyString, token: token)
            return nil
        }
        completeInFlight(forKey: keyString, token: token)

        if let image, invalidationEpoch == epoch {
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height }
                ?? Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            memoryCache.setObject(image, forKey: key, cost: max(1, cost))
        }
        return image
    }

    private func releaseInFlightWaiter(_ waiterID: UUID, forKey key: String, token: UUID) {
        guard var entry = inFlight[key], entry.token == token else { return }
        entry.waiters.remove(waiterID)
        if entry.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
    }

    private func completeInFlight(forKey key: String, token: UUID) {
        guard let entry = inFlight[key], entry.token == token else { return }
        inFlight.removeValue(forKey: key)
    }

    /// Warms uncached visible/upcoming artwork for a newly loaded page without
    /// blocking UI tasks.
    func prefetch(page: Page, maxItems: Int = 14) {
        var targets: [(MediaPath, ArtworkTier)] = []
        targets.reserveCapacity(maxItems)
        for section in page.sections {
            let tier: ArtworkTier = switch section.layout {
            case .rail, .grid, .gridRound: .card
            case .hero, .rows, .unknown: .thumbnail
            }
            for card in section.cards.prefix(6) {
                guard let path = card.artwork, cachedImage(for: path, tier: tier) == nil else { continue }
                targets.append((path, tier))
                if targets.count >= maxItems { break }
            }
            if targets.count >= maxItems { break }
        }
        guard !targets.isEmpty else { return }
        for (path, tier) in targets {
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                _ = await self.image(for: path, tier: tier)
            }
        }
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
        for (_, entry) in inFlight {
            entry.task.cancel()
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
    private static let mtimeRefreshInterval: TimeInterval = 24 * 60 * 60
    private let directory: URL
    private let maxBytes: Int64
    private var prepared = false
    private var writesSincePrune = 0
    private var bytesSincePrune: Int64 = 0
    private var lastTouched: [String: Date] = [:]

    init(directory: URL, maxBytes: Int64) {
        self.directory = directory
        self.maxBytes = maxBytes
    }

    func read(key: String) -> Data? {
        let file = fileURL(for: key)
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe), !data.isEmpty else {
            return nil
        }
        touchIfStale(file: file, key: key)
        return data
    }

    func write(key: String, data: Data) {
        guard !data.isEmpty else { return }
        ensureDirectory()
        let file = fileURL(for: key)
        try? data.write(to: file, options: .atomic)
        lastTouched[key] = Date()
        writesSincePrune += 1
        bytesSincePrune += Int64(data.count)
        if writesSincePrune >= 32 || bytesSincePrune >= 4 * 1024 * 1024 {
            writesSincePrune = 0
            bytesSincePrune = 0
            pruneIfNeeded()
        }
    }

    func clear() {
        prepared = false
        writesSincePrune = 0
        bytesSincePrune = 0
        lastTouched.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    private func touchIfStale(file: URL, key: String) {
        let now = Date()
        if let touched = lastTouched[key], now.timeIntervalSince(touched) < Self.mtimeRefreshInterval {
            return
        }
        let currentMtime = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        if let currentMtime, now.timeIntervalSince(currentMtime) < Self.mtimeRefreshInterval {
            lastTouched[key] = currentMtime
            return
        }
        var values = URLResourceValues()
        values.contentModificationDate = now
        var mutableFile = file
        try? mutableFile.setResourceValues(values)
        lastTouched[key] = now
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
