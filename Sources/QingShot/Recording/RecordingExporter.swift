import AppKit
import AVFoundation
import Foundation

struct RecordingArtifact: Equatable {
    let url: URL
    let duration: TimeInterval
    let pixelWidth: Int
    let pixelHeight: Int
    let fileSizeBytes: Int64
    let thumbnail: NSImage?

    var resolutionText: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "—" }
        return "\(pixelWidth) × \(pixelHeight) px"
    }

    var fileSizeText: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var durationText: String {
        RecordingStopwatch.format(duration)
    }
}

enum RecordingExportError: LocalizedError {
    case noSegments
    case saveDirectoryUnavailable(String)
    case insufficientDiskSpace(availableMB: Int)
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noSegments:
            return L("未生成有效的录制片段。")
        case .saveDirectoryUnavailable(let path):
            return L("录屏保存目录不可写：{0}", path)
        case .insufficientDiskSpace(let mb):
            return L("磁盘可用空间不足（剩余约 {0} MB），至少需要 1 GB 才能开始录制。", "\(mb)")
        case .exportFailed(let detail):
            return L("合并或保存录屏文件失败：{0}", detail)
        }
    }
}

enum RecordingExporter {
    static let minimumStartDiskBytes: Int64 = 1_000_000_000 // ~1 GB
    static let minimumActiveDiskBytes: Int64 = 500_000_000 // ~500 MB

    static func makeTemporarySessionDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QingShot-Recording-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func cleanupDirectory(_ dir: URL?) {
        guard let dir else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    static func availableDiskBytes(at directory: URL) -> Int64? {
        let target = FileManager.default.fileExists(atPath: directory.path)
            ? directory
            : directory.deletingLastPathComponent()
        let values = try? target.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let standard = values?.volumeAvailableCapacity {
            return Int64(standard)
        }
        return nil
    }

    /// Ensures the destination directory exists and is writable. Throws a clear error if not.
    static func validateSaveDirectory(_ directory: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: directory.path, isDirectory: &isDir) {
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw RecordingExportError.saveDirectoryUnavailable(directory.path)
            }
        } else if !isDir.boolValue {
            throw RecordingExportError.saveDirectoryUnavailable(directory.path)
        }
        guard fm.isWritableFile(atPath: directory.path) else {
            throw RecordingExportError.saveDirectoryUnavailable(directory.path)
        }
        if let avail = availableDiskBytes(at: directory), avail < minimumStartDiskBytes {
            throw RecordingExportError.insufficientDiskSpace(availableMB: Int(avail / 1_000_000))
        }
    }

    /// Moves a single segment or concatenates multiple segments into `destinationURL`.
    static func finalizeSegments(
        _ segmentURLs: [URL],
        to destinationURL: URL,
        fileType: AVFileType
    ) async throws -> URL {
        let validSegments = segmentURLs.filter { url in
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            return size > 0
        }
        guard !validSegments.isEmpty else {
            throw RecordingExportError.noSegments
        }

        if validSegments.count == 1 {
            let src = validSegments[0]
            try moveOrCopyFile(from: src, to: destinationURL)
            return destinationURL
        }

        try await mergeSegments(validSegments, to: destinationURL, fileType: fileType)
        return destinationURL
    }

    private static func moveOrCopyFile(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) {
            try fm.removeItem(at: dst)
        }
        do {
            try fm.moveItem(at: src, to: dst)
        } catch {
            try fm.copyItem(at: src, to: dst)
            try? fm.removeItem(at: src)
        }
    }

    /// Concatenates multiple recorded segments in order using `AVMutableComposition` and `AVAssetExportSession`.
    /// Prefers `AVAssetExportPresetPassthrough` for speed and zero quality loss, falling back to
    /// `AVAssetExportPresetHighestQuality` if passthrough is incompatible or fails.
    static func mergeSegments(
        _ segmentURLs: [URL],
        to destinationURL: URL,
        fileType: AVFileType
    ) async throws {
        guard !segmentURLs.isEmpty else { throw RecordingExportError.noSegments }
        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw RecordingExportError.exportFailed("Failed to create composition video track")
        }

        var compAudioTracks: [AVMutableCompositionTrack] = []
        var cursor = CMTime.zero
        var appliedTransform = false

        for url in segmentURLs {
            let asset = AVURLAsset(url: url)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard let srcVideo = videoTracks.first else { continue }
            let duration = try await asset.load(.duration)
            guard duration.isValid, duration.seconds > 0 else { continue }
            let timeRange = CMTimeRange(start: .zero, duration: duration)

            try compVideo.insertTimeRange(timeRange, of: srcVideo, at: cursor)
            if !appliedTransform {
                if let transform = try? await srcVideo.load(.preferredTransform) {
                    compVideo.preferredTransform = transform
                }
                appliedTransform = true
            }

            let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            for (idx, srcAudio) in audioTracks.enumerated() {
                while compAudioTracks.count <= idx {
                    if let newAudio = composition.addMutableTrack(
                        withMediaType: .audio,
                        preferredTrackID: kCMPersistentTrackID_Invalid
                    ) {
                        compAudioTracks.append(newAudio)
                    } else {
                        break
                    }
                }
                if idx < compAudioTracks.count {
                    try? compAudioTracks[idx].insertTimeRange(timeRange, of: srcAudio, at: cursor)
                }
            }

            cursor = CMTimeAdd(cursor, duration)
        }

        guard cursor.seconds > 0 else {
            throw RecordingExportError.noSegments
        }

        let presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        var lastError: Error?

        for preset in presets {
            try? FileManager.default.removeItem(at: destinationURL)
            guard let exporter = AVAssetExportSession(asset: composition, presetName: preset) else {
                continue
            }
            guard exporter.supportedFileTypes.contains(fileType) else {
                continue
            }
            exporter.outputURL = destinationURL
            exporter.outputFileType = fileType
            exporter.shouldOptimizeForNetworkUse = true
            do {
                try await exporter.export(to: destinationURL, as: fileType)
                return
            } catch {
                lastError = error
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        throw RecordingExportError.exportFailed(lastError?.localizedDescription ?? "AVAssetExportSession failed")
    }

    /// Loads video duration, pixel dimensions, file size, and a preview thumbnail for `RecordingResultPanel`.
    static func inspectArtifact(at url: URL) async -> RecordingArtifact {
        let asset = AVURLAsset(url: url)
        let durationSeconds: TimeInterval = (try? await asset.load(.duration).seconds)
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
        var pixelWidth = 0
        var pixelHeight = 0
        if let track = (try? await asset.loadTracks(withMediaType: .video))?.first,
           let naturalSize = try? await track.load(.naturalSize) {
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let transformed = naturalSize.applying(transform)
            pixelWidth = Int(abs(transformed.width).rounded())
            pixelHeight = Int(abs(transformed.height).rounded())
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let fileSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 400)
        let sampleTime = CMTime(seconds: min(0.5, durationSeconds * 0.25), preferredTimescale: 600)
        var thumbnail: NSImage?
        if let cg = try? await generator.image(at: sampleTime).image {
            thumbnail = NSImage(pixelImage: cg)
        } else if let cg = try? await generator.image(at: .zero).image {
            thumbnail = NSImage(pixelImage: cg)
        }

        return RecordingArtifact(
            url: url,
            duration: durationSeconds,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            fileSizeBytes: fileSize,
            thumbnail: thumbnail
        )
    }
}
