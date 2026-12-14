import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Export Settings & Preferences Store

enum ExportImageFormat: String, Codable, CaseIterable, Identifiable {
    case png
    case jpeg
    case heic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        }
    }

    var shortLabel: String { title }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        }
    }

    var utType: UTType {
        switch self {
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        }
    }

    static func from(fileExtension ext: String) -> ExportImageFormat? {
        switch ext.lowercased() {
        case "png": return .png
        case "jpg", "jpeg": return .jpeg
        case "heic", "heif": return .heic
        default: return nil
        }
    }
}

enum ExportPurpose {
    case clipboard
    case file
    case drag
    case pin
}

struct ExportSettings: Codable, Equatable {
    static let minQuality = 10
    static let maxQuality = 100
    static let defaultQuality = 90

    var compressionEnabled: Bool = true
    var format: ExportImageFormat = .jpeg
    /// Integer percentage in 10...100. 100 means lossless optimized PNG regardless of format.
    var quality: Int = ExportSettings.defaultQuality
    var downscaleTo1x: Bool = false
    var clipboardKeepsPNG: Bool = false

    static let defaultValue = ExportSettings()

    static func clampQuality(_ value: Int) -> Int {
        min(maxQuality, max(minQuality, value))
    }

    static func migrateLegacyQualityString(_ raw: String) -> Int? {
        switch raw.lowercased() {
        case "high": return 90
        case "standard": return 80
        case "small": return 70
        default: return nil
        }
    }

    var clampedQuality: Int {
        Self.clampQuality(quality)
    }

    var lossyQualityFraction: Double {
        Double(clampedQuality) / 100.0
    }

    func withQualityOverride(_ overridePercent: Int?) -> ExportSettings {
        guard let overridePercent else { return self }
        var copy = self
        copy.quality = Self.clampQuality(overridePercent)
        return copy
    }

    init(
        compressionEnabled: Bool = true,
        format: ExportImageFormat = .jpeg,
        quality: Int = ExportSettings.defaultQuality,
        downscaleTo1x: Bool = false,
        clipboardKeepsPNG: Bool = false
    ) {
        self.compressionEnabled = compressionEnabled
        self.format = format
        self.quality = Self.clampQuality(quality)
        self.downscaleTo1x = downscaleTo1x
        self.clipboardKeepsPNG = clipboardKeepsPNG
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.defaultValue
        compressionEnabled = try c.decodeIfPresent(Bool.self, forKey: .compressionEnabled) ?? d.compressionEnabled
        format = try c.decodeIfPresent(ExportImageFormat.self, forKey: .format) ?? d.format
        if let intQuality = try? c.decodeIfPresent(Int.self, forKey: .quality) {
            quality = Self.clampQuality(intQuality)
        } else if let legacyString = try? c.decodeIfPresent(String.self, forKey: .quality),
                  let mapped = Self.migrateLegacyQualityString(legacyString) {
            quality = mapped
        } else {
            quality = d.quality
        }
        downscaleTo1x = try c.decodeIfPresent(Bool.self, forKey: .downscaleTo1x) ?? d.downscaleTo1x
        clipboardKeepsPNG = try c.decodeIfPresent(Bool.self, forKey: .clipboardKeepsPNG) ?? d.clipboardKeepsPNG
    }
}

@MainActor final class ExportPreferencesStore: ObservableObject {
    static let shared = ExportPreferencesStore()
    nonisolated static let defaultsKey = "export.v1"

    private let defaults: UserDefaults
    private var suppressPersist = false

    @Published var settings: ExportSettings {
        didSet {
            let clamped = ExportSettings.clampQuality(settings.quality)
            if settings.quality != clamped {
                settings.quality = clamped
                return
            }
            guard !suppressPersist else { return }
            persist()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.suppressPersist = true
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(ExportSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = .defaultValue
        }
        self.suppressPersist = false
    }

    func resetToDefaults() {
        suppressPersist = true
        settings = .defaultValue
        defaults.removeObject(forKey: Self.defaultsKey)
        suppressPersist = false
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

// MARK: - Capsule State Presentation & Debounced Version Gate (Pure, Unit-Testable)

enum ExportCapsuleDisplayMode: Equatable {
    case losslessPNG
    case transparentPNG
    case lossy(format: ExportImageFormat, quality: Int)
}

struct ExportCapsulePresentation: Equatable {
    let mode: ExportCapsuleDisplayMode
    let badgeText: String
    let isSliderDisabled: Bool
}

enum ExportCapsulePresenter {
    static func evaluate(settings: ExportSettings, isOpaque: Bool) -> ExportCapsulePresentation {
        let q = settings.clampedQuality
        if !settings.compressionEnabled {
            return ExportCapsulePresentation(
                mode: .losslessPNG,
                badgeText: L("PNG（无损）"),
                isSliderDisabled: true
            )
        }
        if settings.format == .png {
            return ExportCapsulePresentation(
                mode: .losslessPNG,
                badgeText: L("PNG（无损）"),
                isSliderDisabled: true
            )
        }
        if !isOpaque {
            return ExportCapsulePresentation(
                mode: .transparentPNG,
                badgeText: L("PNG（透明）"),
                isSliderDisabled: true
            )
        }
        if q >= ExportSettings.maxQuality {
            return ExportCapsulePresentation(
                mode: .losslessPNG,
                badgeText: L("PNG（无损）"),
                isSliderDisabled: false
            )
        }
        let displayFormat: ExportImageFormat = (settings.format == .heic && !ImageExporter.isHEICEncodingSupported)
            ? .jpeg
            : settings.format
        return ExportCapsulePresentation(
            mode: .lossy(format: displayFormat, quality: q),
            badgeText: "\(displayFormat.shortLabel) \(q)%",
            isSliderDisabled: false
        )
    }

    static func formatEstimatedBytes(_ bytes: Int?) -> String {
        guard let bytes, bytes > 0 else { return "…" }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return "≈ \(formatted)"
    }
}

struct EstimationVersionGate: Equatable {
    private(set) var latestVersion: UInt64 = 0

    mutating func nextVersion() -> UInt64 {
        latestVersion &+= 1
        return latestVersion
    }

    func shouldAccept(_ version: UInt64) -> Bool {
        version == latestVersion
    }
}

@MainActor final class ExportSizeEstimator: ObservableObject {
    @Published private(set) var estimatedBytes: Int? = nil
    @Published private(set) var isOpaque: Bool = true
    @Published private(set) var isEstimating: Bool = false

    private var gate = EstimationVersionGate()
    private var pendingTask: Task<Void, Never>?

    func schedule(
        image: NSImage?,
        settings: ExportSettings,
        debounceNanoseconds: UInt64 = 180_000_000
    ) {
        pendingTask?.cancel()
        let version = gate.nextVersion()

        guard let image,
              let cgImage = ImageExporter.extractCGImage(from: image) else {
            estimatedBytes = nil
            isOpaque = true
            isEstimating = false
            return
        }

        let pointSize = image.size
        isEstimating = true

        pendingTask = Task { @MainActor [weak self] in
            if debounceNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: debounceNanoseconds)
            }
            guard !Task.isCancelled else { return }

            let result: (bytes: Int, isOpaque: Bool)? = await Task.detached(priority: .userInitiated) {
                ImageExporter.estimateEncodedMetrics(
                    cgImage: cgImage,
                    pointSize: pointSize,
                    settings: settings,
                    purpose: .file
                )
            }.value

            guard let self, !Task.isCancelled, self.gate.shouldAccept(version) else { return }
            self.isEstimating = false
            if let result {
                self.estimatedBytes = result.bytes
                self.isOpaque = result.isOpaque
            }
        }
    }

    func cancel() {
        pendingTask?.cancel()
        pendingTask = nil
        isEstimating = false
    }
}

// MARK: - Encoded Result & ImageIO Exporter

struct EncodedImage {
    let data: Data
    let format: ExportImageFormat
    let utType: UTType
    let fileExtension: String
    let isOpaque: Bool
    let pixelSize: CGSize
    let pngFallback: Data?

    var formattedByteSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }

    var summaryLabel: String {
        "\(format.shortLabel) \(formattedByteSize)"
    }
}

struct SavePanelFormatSpec: Equatable {
    let primaryFormat: ExportImageFormat
    let fileExtension: String
    let allowedContentTypes: [UTType]
}

enum ImageExporter {
    static var isHEICEncodingSupported: Bool {
        guard let supported = CGImageDestinationCopyTypeIdentifiers() as? [String] else { return false }
        return supported.contains(UTType.heic.identifier)
    }

    /// Computes output pixel dimensions, handling `downscaleTo1x` cleanly for both:
    /// - Retina NSImages whose `size` is in points and `pixelSize` is 2x/3x pixels
    /// - Pixel-sized NSImages (e.g. `Renderer.render` / `FrozenCapture.crop` where `size == pixelSize`),
    ///   assuming 2x and halving width/height (rounded to even, min 1).
    static func targetPixelSize(
        pixelSize: CGSize,
        pointSize: CGSize,
        downscaleTo1x: Bool
    ) -> (width: Int, height: Int) {
        let baseW = max(1, Int(pixelSize.width.rounded()))
        let baseH = max(1, Int(pixelSize.height.rounded()))
        guard downscaleTo1x else { return (baseW, baseH) }

        let scale: CGFloat
        if pointSize.width > 0, pointSize.height > 0 {
            let rx = CGFloat(baseW) / pointSize.width
            let ry = CGFloat(baseH) / pointSize.height
            if rx > 1.05 || ry > 1.05 {
                scale = max(rx, ry)
            } else {
                // `Renderer.render` and `FrozenCapture` store physical pixels with size == pixelSize.
                // Assume 2x Retina source and halve dimensions.
                scale = 2.0
            }
        } else {
            scale = 2.0
        }

        guard scale > 1.01 else { return (baseW, baseH) }
        let rawW = CGFloat(baseW) / scale
        let rawH = CGFloat(baseH) / scale
        let outW = rawW >= 2 ? max(2, (Int(rawW.rounded()) / 2) * 2) : max(1, Int(rawW.rounded()))
        let outH = rawH >= 2 ? max(2, (Int(rawH.rounded()) / 2) * 2) : max(1, Int(rawH.rounded()))
        return (outW, outH)
    }

    /// Resolves effective format given user settings, opacity, purpose, and optional explicit format override.
    /// `compressionEnabled == false` OR `quality >= 100` always outputs lossless optimized PNG.
    static func resolveFormat(
        settings: ExportSettings,
        isOpaque: Bool,
        purpose: ExportPurpose,
        overrideFormat: ExportImageFormat? = nil
    ) -> ExportImageFormat {
        if let overrideFormat {
            if overrideFormat == .heic && !isHEICEncodingSupported {
                return isOpaque ? .jpeg : .png
            }
            return overrideFormat
        }
        guard settings.compressionEnabled, settings.clampedQuality < ExportSettings.maxQuality else {
            return .png
        }
        if purpose == .clipboard {
            if settings.clipboardKeepsPNG || !isOpaque {
                return .png
            }
            // Clipboard uses JPEG (with PNG fallback) for both JPEG and HEIC settings for compatibility.
            return settings.format == .png ? .png : .jpeg
        }
        // File / Drag / Pin: transparent images automatically fall back to PNG to preserve rounded alpha.
        if !isOpaque {
            return .png
        }
        switch settings.format {
        case .png:
            return .png
        case .jpeg:
            return .jpeg
        case .heic:
            return isHEICEncodingSupported ? .heic : .jpeg
        }
    }

    /// Computes NSSavePanel extension & allowed content types for a given image and settings.
    static func savePanelSpec(for image: NSImage, settings: ExportSettings) -> SavePanelFormatSpec {
        let opaque = isImageOpaque(image)
        let primary = resolveFormat(settings: settings, isOpaque: opaque, purpose: .file)
        var types: [UTType] = [primary.utType]
        for candidate in [ExportImageFormat.jpeg, .png, .heic] {
            if candidate == .heic && !isHEICEncodingSupported { continue }
            if !types.contains(candidate.utType) {
                types.append(candidate.utType)
            }
        }
        return SavePanelFormatSpec(
            primaryFormat: primary,
            fileExtension: primary.fileExtension,
            allowedContentTypes: types
        )
    }

    /// Encodes `image` using ImageIO `CGImageDestination` with sRGB 8-bit normalization,
    /// metadata stripping, alpha optimization, optional 1x downscaling, and transparent PNG fallback.
    static func encode(
        _ image: NSImage,
        settings: ExportSettings,
        purpose: ExportPurpose,
        qualityOverride: Int? = nil,
        overrideFormat: ExportImageFormat? = nil
    ) -> EncodedImage? {
        guard let sourceCG = extractCGImage(from: image) else { return nil }
        let effectiveSettings = settings.withQualityOverride(qualityOverride)
        return encodeCG(
            sourceCG,
            pointSize: image.size,
            settings: effectiveSettings,
            purpose: purpose,
            overrideFormat: overrideFormat
        )
    }

    /// Thread-safe background entry point used by `ExportSizeEstimator` (shares the exact encoding pipeline).
    static func estimateEncodedMetrics(
        cgImage: CGImage,
        pointSize: CGSize,
        settings: ExportSettings,
        purpose: ExportPurpose = .file
    ) -> (bytes: Int, isOpaque: Bool)? {
        guard let encoded = encodeCG(
            cgImage,
            pointSize: pointSize,
            settings: settings,
            purpose: purpose
        ) else { return nil }
        return (encoded.data.count, encoded.isOpaque)
    }

    private static func encodeCG(
        _ sourceCG: CGImage,
        pointSize: CGSize,
        settings: ExportSettings,
        purpose: ExportPurpose,
        overrideFormat: ExportImageFormat? = nil
    ) -> EncodedImage? {
        let srcPixelSize = CGSize(width: sourceCG.width, height: sourceCG.height)
        let targetDims = targetPixelSize(
            pixelSize: srcPixelSize,
            pointSize: pointSize,
            downscaleTo1x: settings.downscaleTo1x
        )

        guard let normalized = normalizeToSRGB(
            sourceCG,
            targetWidth: targetDims.width,
            targetHeight: targetDims.height
        ) else {
            return nil
        }

        let effectiveFormat = resolveFormat(
            settings: settings,
            isOpaque: normalized.isOpaque,
            purpose: purpose,
            overrideFormat: overrideFormat
        )

        let qualityFraction = settings.lossyQualityFraction
        guard let primaryData = encodeCGImage(
            normalized.cgImage,
            format: effectiveFormat,
            quality: qualityFraction
        ) else {
            return nil
        }

        // Clipboard dual-write: when primary is JPEG (opaque & !clipboardKeepsPNG), also attach lossless PNG fallback.
        var pngFallback: Data? = nil
        if purpose == .clipboard, effectiveFormat != .png {
            pngFallback = encodeCGImage(normalized.cgImage, format: .png, quality: 1.0)
        }

        return EncodedImage(
            data: primaryData,
            format: effectiveFormat,
            utType: effectiveFormat.utType,
            fileExtension: effectiveFormat.fileExtension,
            isOpaque: normalized.isOpaque,
            pixelSize: CGSize(width: targetDims.width, height: targetDims.height),
            pngFallback: pngFallback
        )
    }

    /// Writes `image` to `pasteboard` (defaults to `.general`) using a single `NSPasteboardItem`.
    /// When compressed (<100%) & opaque & `!clipboardKeepsPNG`, writes BOTH `public.jpeg` and lossless `public.png`
    /// onto the same item so apps pick whichever they prefer.
    @discardableResult
    static func writeToPasteboard(
        image: NSImage,
        settings: ExportSettings,
        purpose: ExportPurpose = .clipboard,
        pasteboard: NSPasteboard = .general
    ) -> EncodedImage? {
        guard let encoded = encode(image, settings: settings, purpose: .clipboard) else { return nil }
        let item = NSPasteboardItem()
        if encoded.format == .png {
            item.setData(encoded.data, forType: .png)
        } else {
            item.setData(encoded.data, forType: NSPasteboard.PasteboardType(encoded.utType.identifier))
            if let pngFallback = encoded.pngFallback {
                item.setData(pngFallback, forType: .png)
            }
        }
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
        return encoded
    }

    /// Builds an `NSItemProvider` for drag-and-drop with the compressed representation (and PNG fallback when applicable).
    static func makeDragItemProvider(
        for image: NSImage,
        settings: ExportSettings,
        suggestedBaseName: String = "QingShot"
    ) -> NSItemProvider {
        guard let encoded = encode(image, settings: settings, purpose: .drag) else {
            return NSItemProvider()
        }
        let provider = NSItemProvider()
        let cleanBase = suggestedBaseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleanBase.isEmpty ? "QingShot" : cleanBase
        provider.suggestedName = "\(base).\(encoded.fileExtension)"

        let primaryData = encoded.data
        provider.registerDataRepresentation(forTypeIdentifier: encoded.utType.identifier, visibility: .all) { completion in
            completion(primaryData, nil)
            return nil
        }

        if encoded.format != .png,
           let pngEncoded = encode(image, settings: settings, purpose: .drag, overrideFormat: .png) {
            let pngData = pngEncoded.data
            provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
                completion(pngData, nil)
                return nil
            }
        }
        return provider
    }

    /// Quickly determines whether `image` is fully opaque (no pixel with alpha < 255).
    static func isImageOpaque(_ image: NSImage) -> Bool {
        guard let cg = extractCGImage(from: image) else { return true }
        return isCGImageOpaque(cg)
    }

    static func extractCGImage(from image: NSImage) -> CGImage? {
        if let rep = image.representations
            .compactMap({ $0 as? NSBitmapImageRep })
            .max(by: { $0.pixelsWide < $1.pixelsWide }),
           let cg = rep.cgImage {
            return cg
        }
        var proposed = CGRect(origin: .zero, size: image.pixelSize)
        return image.cgImage(forProposedRect: &proposed, context: nil, hints: nil)
            ?? image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    // MARK: - Internal CGImage / ImageIO Pipeline

    private struct NormalizedImage {
        let cgImage: CGImage
        let isOpaque: Bool
    }

    private static func alphaInfoIndicatesOpaque(_ info: CGImageAlphaInfo) -> Bool {
        switch info {
        case .none, .noneSkipFirst, .noneSkipLast:
            return true
        default:
            return false
        }
    }

    private static func isCGImageOpaque(_ cgImage: CGImage) -> Bool {
        if alphaInfoIndicatesOpaque(cgImage.alphaInfo) {
            return true
        }
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0, let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return true }
        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: h * bytesPerRow)
        guard let ctx = CGContext(
            data: &buffer,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return true }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return bufferHasAllOpaqueAlpha(buffer)
    }

    private static func bufferHasAllOpaqueAlpha(_ rgba: [UInt8]) -> Bool {
        rgba.withUnsafeBufferPointer { ptr in
            guard let base = ptr.baseAddress else { return true }
            let count = ptr.count
            var i = 3
            while i < count {
                if base[i] < 255 {
                    return false
                }
                i += 4
            }
            return true
        }
    }

    private static func normalizeToSRGB(
        _ sourceCG: CGImage,
        targetWidth: Int,
        targetHeight: Int
    ) -> NormalizedImage? {
        guard targetWidth >= 1, targetHeight >= 1,
              let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        let drawRect = CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight)

        // Fast path: source alphaInfo guarantees opacity — draw directly into RGBx (noneSkipLast) sRGB buffer.
        if alphaInfoIndicatesOpaque(sourceCG.alphaInfo) {
            guard let ctx = CGContext(
                data: nil,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: targetWidth * 4,
                space: srgb,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(sourceCG, in: drawRect)
            guard let outCG = ctx.makeImage() else { return nil }
            return NormalizedImage(cgImage: outCG, isOpaque: true)
        }

        // Source may contain transparency: draw into RGBA sRGB buffer, scan alpha bytes,
        // and strip alpha channel if all pixels are opaque (255).
        let bytesPerRow = targetWidth * 4
        var buffer = [UInt8](repeating: 0, count: targetHeight * bytesPerRow)
        let opaque: Bool
        let rgbaImage: CGImage
        do {
            guard let ctx = CGContext(
                data: &buffer,
                width: targetWidth,
                height: targetHeight,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: srgb,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .high
            ctx.clear(drawRect)
            ctx.draw(sourceCG, in: drawRect)
            opaque = bufferHasAllOpaqueAlpha(buffer)
            if !opaque {
                guard let img = ctx.makeImage() else { return nil }
                rgbaImage = img
                return NormalizedImage(cgImage: rgbaImage, isOpaque: false)
            }
            guard let img = ctx.makeImage() else { return nil }
            rgbaImage = img
        }

        // All pixels are opaque (alpha == 255): render into noneSkipLast so PNG drops the alpha channel.
        guard let opaqueCtx = CGContext(
            data: nil,
            width: targetWidth,
            height: targetHeight,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else {
            return NormalizedImage(cgImage: rgbaImage, isOpaque: true)
        }
        opaqueCtx.draw(rgbaImage, in: drawRect)
        guard let strippedCG = opaqueCtx.makeImage() else {
            return NormalizedImage(cgImage: rgbaImage, isOpaque: true)
        }
        return NormalizedImage(cgImage: strippedCG, isOpaque: true)
    }

    private static func encodeCGImage(
        _ cgImage: CGImage,
        format: ExportImageFormat,
        quality: Double
    ) -> Data? {
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            format.utType.identifier as CFString,
            1,
            nil
        ) else { return nil }

        // Explicitly omit EXIF / TIFF / metadata dictionaries for minimal size.
        var properties: [CFString: Any] = [:]
        if format == .jpeg || format == .heic {
            properties[kCGImageDestinationLossyCompressionQuality] = min(1.0, max(0.1, quality))
        }
        CGImageDestinationAddImage(dest, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }
}
