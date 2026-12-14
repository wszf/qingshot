import AppKit
import Foundation

struct RecentRecord: Codable, Equatable {
    let id: String
    let name: String
    let date: Date
    let pixelWidth: Int
    let pixelHeight: Int
    let byteSize: Int
}

struct RecentItem: Identifiable, Equatable {
    let id: String
    let imageURL: URL
    let thumbURL: URL
    let name: String
    let date: Date
    let pixelWidth: Int
    let pixelHeight: Int
    let byteSize: Int

    var pixelSize: CGSize { CGSize(width: pixelWidth, height: pixelHeight) }

    func loadThumbnail() -> NSImage? {
        if let thumb = NSImage(contentsOf: thumbURL) { return thumb }
        return NSImage(contentsOf: imageURL)
    }

    func loadFullImage() -> NSImage? {
        NSImage(contentsOf: imageURL)
    }
}

@MainActor final class RecentCaptureStore: ObservableObject {
    nonisolated static let defaultMaxCount = 30
    nonisolated static let defaultMaxTotalBytes = 120 * 1024 * 1024 // 120 MB

    let baseURL: URL
    let thumbsURL: URL
    let indexURL: URL
    let maxCount: Int
    let maxTotalBytes: Int

    @Published private(set) var items: [RecentItem] = []
    private var thumbCache: [String: NSImage] = [:]

    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QingShot/Recent", isDirectory: true)
    }

    nonisolated static var legacyHistoryDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QingShot/History", isDirectory: true)
    }

    nonisolated static let legacyMigrationKey = "recentMigratedFromHistory.v1"

    init(
        baseURL: URL = RecentCaptureStore.defaultDirectory,
        maxCount: Int = RecentCaptureStore.defaultMaxCount,
        maxTotalBytes: Int = RecentCaptureStore.defaultMaxTotalBytes,
        legacyHistoryURL: URL? = nil,
        migrationDefaults: UserDefaults? = nil
    ) {
        self.baseURL = baseURL
        self.thumbsURL = baseURL.appendingPathComponent("thumbs", isDirectory: true)
        self.indexURL = baseURL.appendingPathComponent("index.json")
        self.maxCount = max(1, maxCount)
        self.maxTotalBytes = max(1024, maxTotalBytes)
        load()
        if let legacyHistoryURL {
            migrateLegacyHistoryIfNeeded(from: legacyHistoryURL, defaults: migrationDefaults)
        } else if baseURL == Self.defaultDirectory {
            migrateLegacyHistoryIfNeeded(from: Self.legacyHistoryDirectory, defaults: migrationDefaults ?? .standard)
        }
    }

    // Non-destructively copies existing PNGs from legacy History/ into Recent/ on first launch.
    // Never deletes or modifies files in legacyURL; if any copy fails, leaves migration unmarked.
    @discardableResult
    func migrateLegacyHistoryIfNeeded(from legacyURL: URL, defaults: UserDefaults? = .standard) -> Bool {
        if let defaults, defaults.bool(forKey: Self.legacyMigrationKey) {
            return true
        }
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: legacyURL.path, isDirectory: &isDir), isDir.boolValue else {
            defaults?.set(true, forKey: Self.legacyMigrationKey)
            return true
        }
        guard let entries = try? fm.contentsOfDirectory(
            at: legacyURL,
            includingPropertiesForKeys: [.creationDateKey, .fileSizeKey]
        ) else {
            // Leave unmarked and keep legacy directory intact on read error.
            return false
        }
        let pngURLs = entries
            .filter { $0.pathExtension.lowercased() == "png" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        guard !pngURLs.isEmpty else {
            defaults?.set(true, forKey: Self.legacyMigrationKey)
            return true
        }

        do {
            try fm.createDirectory(at: baseURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: thumbsURL, withIntermediateDirectories: true)
        } catch {
            return false
        }

        var existingRecords = currentRecords()
        var existingIDs = Set(existingRecords.map(\.id))
        var allSucceeded = true
        var addedAny = false

        for srcURL in pngURLs.prefix(maxCount) {
            let legacyID = "legacy-" + srcURL.deletingPathExtension().lastPathComponent
            if existingIDs.contains(legacyID) { continue }
            let dstURL = imageURL(for: legacyID)
            do {
                if !fm.fileExists(atPath: dstURL.path) {
                    try fm.copyItem(at: srcURL, to: dstURL)
                }
                guard let img = NSImage(contentsOf: dstURL) else {
                    try? fm.removeItem(at: dstURL)
                    allSucceeded = false
                    continue
                }
                writeThumbnail(for: img, id: legacyID)
                let vals = try? srcURL.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
                let size = img.pixelSize
                existingRecords.append(RecentRecord(
                    id: legacyID,
                    name: L("历史截图"),
                    date: vals?.creationDate ?? Date(),
                    pixelWidth: Int(size.width.rounded()),
                    pixelHeight: Int(size.height.rounded()),
                    byteSize: vals?.fileSize ?? 0
                ))
                existingIDs.insert(legacyID)
                addedAny = true
            } catch {
                allSucceeded = false
            }
        }

        if addedAny {
            existingRecords.sort { $0.date > $1.date }
            let trimmed = enforceLimits(existingRecords)
            saveIndex(trimmed)
            publish(trimmed)
        }

        if allSucceeded {
            defaults?.set(true, forKey: Self.legacyMigrationKey)
        }
        return allSucceeded
    }

    func thumbnail(for item: RecentItem) -> NSImage? {
        if let cached = thumbCache[item.id] { return cached }
        if let loaded = item.loadThumbnail() {
            thumbCache[item.id] = loaded
            return loaded
        }
        return nil
    }

    func load() {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: baseURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: thumbsURL, withIntermediateDirectories: true)
        } catch {
            items = []
            return
        }

        var records: [RecentRecord] = []
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([RecentRecord].self, from: data) {
            records = decoded.filter { fm.fileExists(atPath: imageURL(for: $0.id).path) }
        } else {
            // Reconstruct from existing PNGs in baseURL if index.json doesn't exist yet
            let urls = (try? fm.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: [.creationDateKey, .fileSizeKey]))?
                .filter { $0.pathExtension.lowercased() == "png" }
                .sorted { $0.lastPathComponent > $1.lastPathComponent } ?? []
            for url in urls.prefix(maxCount) {
                let id = url.deletingPathExtension().lastPathComponent
                let vals = try? url.resourceValues(forKeys: [.creationDateKey, .fileSizeKey])
                let img = NSImage(contentsOf: url)
                let size = img?.pixelSize ?? .zero
                if let img, !fm.fileExists(atPath: thumbURL(for: id).path) {
                    writeThumbnail(for: img, id: id)
                }
                records.append(RecentRecord(
                    id: id,
                    name: L("历史截图"),
                    date: vals?.creationDate ?? Date(),
                    pixelWidth: Int(size.width.rounded()),
                    pixelHeight: Int(size.height.rounded()),
                    byteSize: vals?.fileSize ?? 0
                ))
            }
            if !records.isEmpty { saveIndex(records) }
        }

        records.sort { $0.date > $1.date }
        let trimmed = enforceLimits(records)
        if trimmed != records { saveIndex(trimmed) }
        publish(trimmed)
    }

    @discardableResult
    func add(image: NSImage, name: String) -> RecentItem? {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: baseURL, withIntermediateDirectories: true)
            try fm.createDirectory(at: thumbsURL, withIntermediateDirectories: true)
            guard let data = image.png else { return nil }

            let now = Date()
            let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
            let id = "\(stamp)-\(UUID().uuidString.prefix(6))"
            let fileURL = imageURL(for: id)
            try data.write(to: fileURL, options: .atomic)

            let thumbImage = makeThumbnail(from: image)
            if let thumbData = thumbPNG(from: thumbImage) {
                try? thumbData.write(to: thumbURL(for: id), options: .atomic)
                thumbCache[id] = thumbImage
            }

            let size = image.pixelSize
            let record = RecentRecord(
                id: id,
                name: name.isEmpty ? L("未命名截图") : name,
                date: now,
                pixelWidth: Int(size.width.rounded()),
                pixelHeight: Int(size.height.rounded()),
                byteSize: data.count
            )

            var current = currentRecords()
            current.insert(record, at: 0)
            let trimmed = enforceLimits(current)
            saveIndex(trimmed)
            publish(trimmed)
            return items.first { $0.id == id }
        } catch {
            return nil
        }
    }

    func delete(_ item: RecentItem) {
        removeFiles(for: item.id)
        let remaining = currentRecords().filter { $0.id != item.id }
        saveIndex(remaining)
        publish(remaining)
    }

    func clearAll() {
        for item in items {
            removeFiles(for: item.id)
        }
        // Also remove any leftover files inside baseURL & thumbsURL
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: baseURL, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension.lowercased() == "png" {
            try? fm.removeItem(at: url)
        }
        for url in (try? fm.contentsOfDirectory(at: thumbsURL, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.removeItem(at: url)
        }
        thumbCache.removeAll()
        saveIndex([])
        items = []
    }

    func copyToPasteboard(_ item: RecentItem) -> Bool {
        copyToPasteboardEncoded(item) != nil
    }

    @discardableResult
    func copyToPasteboardEncoded(
        _ item: RecentItem,
        settings: ExportSettings? = nil,
        pasteboard: NSPasteboard = .general
    ) -> EncodedImage? {
        guard let fullImage = item.loadFullImage() else { return nil }
        let effective = settings ?? ExportPreferencesStore.shared.settings
        return ImageExporter.writeToPasteboard(
            image: fullImage,
            settings: effective,
            purpose: .clipboard,
            pasteboard: pasteboard
        )
    }

    var totalBytes: Int {
        items.reduce(0) { $0 + $1.byteSize }
    }

    // MARK: - Private

    private func imageURL(for id: String) -> URL {
        baseURL.appendingPathComponent("\(id).png")
    }

    private func thumbURL(for id: String) -> URL {
        thumbsURL.appendingPathComponent("\(id).png")
    }

    private func currentRecords() -> [RecentRecord] {
        items.map {
            RecentRecord(
                id: $0.id,
                name: $0.name,
                date: $0.date,
                pixelWidth: $0.pixelWidth,
                pixelHeight: $0.pixelHeight,
                byteSize: $0.byteSize
            )
        }
    }

    private func enforceLimits(_ records: [RecentRecord]) -> [RecentRecord] {
        var kept: [RecentRecord] = []
        var bytesUsed = 0
        for (idx, rec) in records.enumerated() {
            let overCount = idx >= maxCount
            let overSize = !kept.isEmpty && (bytesUsed + rec.byteSize > maxTotalBytes)
            if overCount || overSize {
                removeFiles(for: rec.id)
            } else {
                kept.append(rec)
                bytesUsed += rec.byteSize
            }
        }
        return kept
    }

    private func removeFiles(for id: String) {
        let fm = FileManager.default
        try? fm.removeItem(at: imageURL(for: id))
        try? fm.removeItem(at: thumbURL(for: id))
        thumbCache.removeValue(forKey: id)
    }

    private func saveIndex(_ records: [RecentRecord]) {
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func publish(_ records: [RecentRecord]) {
        items = records.map {
            RecentItem(
                id: $0.id,
                imageURL: imageURL(for: $0.id),
                thumbURL: thumbURL(for: $0.id),
                name: $0.name,
                date: $0.date,
                pixelWidth: $0.pixelWidth,
                pixelHeight: $0.pixelHeight,
                byteSize: $0.byteSize
            )
        }
    }

    private func makeThumbnail(from image: NSImage, maxDimension: CGFloat = 240) -> NSImage {
        let size = image.pixelSize
        guard size.width > 0, size.height > 0 else { return image }
        let ratio = min(1, maxDimension / max(size.width, size.height))
        let target = CGSize(width: max(1, (size.width * ratio).rounded()), height: max(1, (size.height * ratio).rounded()))
        return Renderer.bitmap(size: target) {
            Renderer.drawImage(image, in: CGRect(origin: .zero, size: target))
        }
    }

    private func writeThumbnail(for image: NSImage, id: String) {
        let thumb = makeThumbnail(from: image)
        if let data = thumbPNG(from: thumb) {
            try? data.write(to: thumbURL(for: id), options: .atomic)
        }
    }

    private func thumbPNG(from image: NSImage) -> Data? {
        image.png
    }
}
