import AppKit
import CoreGraphics
import Foundation
import PDFKit
import SwiftUI

enum WatermarkMode: String, Codable, CaseIterable, Identifiable {
    case single, tiled
    var id: String { rawValue }
    var title: String {
        switch self {
        case .single: return L("单个")
        case .tiled: return L("平铺")
        }
    }
}

enum WatermarkPosition: String, Codable, CaseIterable, Identifiable {
    case topLeft, top, topRight
    case left, center, right
    case bottomLeft, bottom, bottomRight

    var id: String { rawValue }

    var gridRow: Int {
        switch self {
        case .topLeft, .top, .topRight: return 0
        case .left, .center, .right: return 1
        case .bottomLeft, .bottom, .bottomRight: return 2
        }
    }

    var gridCol: Int {
        switch self {
        case .topLeft, .left, .bottomLeft: return 0
        case .top, .center, .bottom: return 1
        case .topRight, .right, .bottomRight: return 2
        }
    }
}

enum WatermarkColorMode: String, Codable, CaseIterable, Identifiable {
    case auto, manual
    var id: String { rawValue }
}

struct WatermarkSettings: Codable, Equatable {
    var autoApply: Bool = true
    var text: String = ""
    var logoFileName: String? = nil
    var logoScale: Double = 0.14
    var mode: WatermarkMode = .single
    var position: WatermarkPosition = .bottomRight
    var margin: Double = 0.02
    var opacity: Double = 0.40
    var fontScale: Double = 0.035
    var colorMode: WatermarkColorMode = .auto
    var colorHex: UInt32 = 0xFFFFFF
    var shadow: Bool = true
    var tileAngle: Double = -30
    var tileSpacing: Double = 1.2

    static let defaultValue = WatermarkSettings()

    var hasText: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func isEffectivelyEmpty(hasAvailableLogo: Bool) -> Bool {
        !hasText && !hasAvailableLogo
    }

    init(
        autoApply: Bool = true,
        text: String = "",
        logoFileName: String? = nil,
        logoScale: Double = 0.14,
        mode: WatermarkMode = .single,
        position: WatermarkPosition = .bottomRight,
        margin: Double = 0.02,
        opacity: Double = 0.40,
        fontScale: Double = 0.035,
        colorMode: WatermarkColorMode = .auto,
        colorHex: UInt32 = 0xFFFFFF,
        shadow: Bool = true,
        tileAngle: Double = -30,
        tileSpacing: Double = 1.2
    ) {
        self.autoApply = autoApply
        self.text = text
        self.logoFileName = logoFileName
        self.logoScale = logoScale
        self.mode = mode
        self.position = position
        self.margin = margin
        self.opacity = opacity
        self.fontScale = fontScale
        self.colorMode = colorMode
        self.colorHex = colorHex
        self.shadow = shadow
        self.tileAngle = tileAngle
        self.tileSpacing = tileSpacing
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WatermarkSettings.defaultValue
        autoApply = try c.decodeIfPresent(Bool.self, forKey: .autoApply) ?? d.autoApply
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? d.text
        logoFileName = try c.decodeIfPresent(String.self, forKey: .logoFileName)
        logoScale = try c.decodeIfPresent(Double.self, forKey: .logoScale) ?? d.logoScale
        mode = try c.decodeIfPresent(WatermarkMode.self, forKey: .mode) ?? d.mode
        position = try c.decodeIfPresent(WatermarkPosition.self, forKey: .position) ?? d.position
        margin = try c.decodeIfPresent(Double.self, forKey: .margin) ?? d.margin
        opacity = try c.decodeIfPresent(Double.self, forKey: .opacity) ?? d.opacity
        fontScale = try c.decodeIfPresent(Double.self, forKey: .fontScale) ?? d.fontScale
        colorMode = try c.decodeIfPresent(WatermarkColorMode.self, forKey: .colorMode) ?? .auto
        colorHex = try c.decodeIfPresent(UInt32.self, forKey: .colorHex) ?? d.colorHex
        shadow = try c.decodeIfPresent(Bool.self, forKey: .shadow) ?? d.shadow
        tileAngle = try c.decodeIfPresent(Double.self, forKey: .tileAngle) ?? d.tileAngle
        tileSpacing = try c.decodeIfPresent(Double.self, forKey: .tileSpacing) ?? d.tileSpacing
    }
}

// MARK: - Pure Layout, Token & Geometry Engine

struct WatermarkUnitMetrics: Equatable {
    let totalSize: CGSize
    let logoRect: CGRect?
    let textRect: CGRect?
    let fontSize: CGFloat
}

enum WatermarkLayout {
    static let minFontPixels: CGFloat = 12
    static let maxFontPixels: CGFloat = 400
    static let minMarginPixels: CGFloat = 12
    static let minLogoPixels: CGFloat = 16
    static let defaultMaxTileCount = 2000

    static func resolveTokens(
        in text: String,
        now: Date = Date(),
        timeZone: TimeZone = .current
    ) -> String {
        guard text.contains("{") else { return text }
        let dfDate = DateFormatter()
        dfDate.locale = Locale(identifier: "en_US_POSIX")
        dfDate.timeZone = timeZone
        dfDate.dateFormat = "yyyy-MM-dd"

        let dfTime = DateFormatter()
        dfTime.locale = Locale(identifier: "en_US_POSIX")
        dfTime.timeZone = timeZone
        dfTime.dateFormat = "HH:mm"

        let dateStr = dfDate.string(from: now)
        let timeStr = dfTime.string(from: now)
        let dateTimeStr = "\(dateStr) \(timeStr)"

        return text
            .replacingOccurrences(of: "{datetime}", with: dateTimeStr)
            .replacingOccurrences(of: "{date}", with: dateStr)
            .replacingOccurrences(of: "{time}", with: timeStr)
    }

    static func shortestSide(of canvasSize: CGSize) -> CGFloat {
        max(1, min(canvasSize.width, canvasSize.height))
    }

    static func resolvedFontSize(canvasSize: CGSize, fontScale: Double) -> CGFloat {
        let clampedScale = min(0.12, max(0.015, fontScale))
        let raw = shortestSide(of: canvasSize) * CGFloat(clampedScale)
        return min(maxFontPixels, max(minFontPixels, raw))
    }

    static func resolvedMargin(canvasSize: CGSize, marginRatio: Double) -> CGFloat {
        let clampedRatio = min(0.20, max(0.0, marginRatio))
        return max(minMarginPixels, shortestSide(of: canvasSize) * CGFloat(clampedRatio))
    }

    static func resolvedLogoSize(
        canvasSize: CGSize,
        logoPixelSize: CGSize,
        logoScale: Double,
        coordinatingWithTextSize textSize: CGSize?,
        fontSize: CGFloat
    ) -> CGSize {
        guard logoPixelSize.width > 0, logoPixelSize.height > 0 else { return .zero }
        let aspect = logoPixelSize.width / logoPixelSize.height
        let short = shortestSide(of: canvasSize)
        let clampedScale = min(0.50, max(0.04, logoScale))

        if let textSize, textSize.height > 0 {
            // Side-by-side with text: harmonize logo height with text block height
            let targetH = max(
                minLogoPixels,
                min(max(fontSize * 1.35, textSize.height * 1.05), short * CGFloat(clampedScale))
            )
            let maxW = min(canvasSize.width * 0.45, targetH * 3.5)
            var w = targetH * aspect
            var h = targetH
            if w > maxW {
                w = maxW
                h = max(minLogoPixels, w / max(0.05, aspect))
            }
            return CGSize(width: w.rounded(), height: h.rounded())
        } else {
            // Standalone logo: width proportional to canvas shortest side
            var w = min(canvasSize.width * 0.85, max(minLogoPixels, short * CGFloat(clampedScale)))
            var h = w / max(0.05, aspect)
            let maxH = canvasSize.height * 0.85
            if h > maxH {
                h = maxH
                w = max(minLogoPixels, h * aspect)
            }
            return CGSize(width: w.rounded(), height: h.rounded())
        }
    }

    static func unitMetrics(
        canvasSize: CGSize,
        textSize: CGSize?,
        logoPixelSize: CGSize?,
        fontScale: Double,
        logoScale: Double
    ) -> WatermarkUnitMetrics {
        let fontSize = resolvedFontSize(canvasSize: canvasSize, fontScale: fontScale)
        let validText = (textSize != nil && textSize!.width > 0 && textSize!.height > 0) ? textSize : nil
        let validLogoSize: CGSize? = logoPixelSize.flatMap { size in
            let s = resolvedLogoSize(
                canvasSize: canvasSize,
                logoPixelSize: size,
                logoScale: logoScale,
                coordinatingWithTextSize: validText,
                fontSize: fontSize
            )
            return (s.width > 0 && s.height > 0) ? s : nil
        }

        switch (validLogoSize, validText) {
        case (let logo?, let text?):
            let gap = max(6, (fontSize * 0.36).rounded())
            let totalW = logo.width + gap + text.width
            let totalH = max(logo.height, text.height)
            let logoRect = CGRect(x: 0, y: (totalH - logo.height) / 2, width: logo.width, height: logo.height)
            let textRect = CGRect(x: logo.width + gap, y: (totalH - text.height) / 2, width: text.width, height: text.height)
            return WatermarkUnitMetrics(totalSize: CGSize(width: totalW, height: totalH), logoRect: logoRect, textRect: textRect, fontSize: fontSize)

        case (let logo?, nil):
            let logoRect = CGRect(origin: .zero, size: logo)
            return WatermarkUnitMetrics(totalSize: logo, logoRect: logoRect, textRect: nil, fontSize: fontSize)

        case (nil, let text?):
            let textRect = CGRect(origin: .zero, size: text)
            return WatermarkUnitMetrics(totalSize: text, logoRect: nil, textRect: textRect, fontSize: fontSize)

        case (nil, nil):
            return WatermarkUnitMetrics(totalSize: .zero, logoRect: nil, textRect: nil, fontSize: fontSize)
        }
    }

    /// Computes the top-left origin frame of a single watermark unit inside `canvasSize`,
    /// obeying 9-grid position + margin and clamped so it never leaves the canvas.
    static func singleUnitFrame(
        canvasSize: CGSize,
        unitSize: CGSize,
        position: WatermarkPosition,
        margin: CGFloat
    ) -> CGRect {
        let w = min(unitSize.width, canvasSize.width)
        let h = min(unitSize.height, canvasSize.height)
        let rawX: CGFloat
        switch position.gridCol {
        case 0: rawX = margin
        case 1: rawX = (canvasSize.width - w) / 2
        default: rawX = canvasSize.width - margin - w
        }
        let rawY: CGFloat
        switch position.gridRow {
        case 0: rawY = margin
        case 1: rawY = (canvasSize.height - h) / 2
        default: rawY = canvasSize.height - margin - h
        }
        let x = min(max(0, rawX), max(0, canvasSize.width - w))
        let y = min(max(0, rawY), max(0, canvasSize.height - h))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Computes tile center points in canvas coordinates (top-left origin) for diagonal/orthogonal tiling
    /// with half-step row staggering, full-canvas + corner margin coverage, and a hard count cap.
    static func tileCenters(
        canvasSize: CGSize,
        unitSize: CGSize,
        angleDegrees: Double,
        spacingRatio: Double,
        maxCount: Int = defaultMaxTileCount
    ) -> [CGPoint] {
        guard canvasSize.width > 0, canvasSize.height > 0,
              unitSize.width > 0, unitSize.height > 0,
              maxCount > 0 else { return [] }

        let clampedAngle = min(80, max(-80, angleDegrees))
        let theta = CGFloat(clampedAngle) * .pi / 180
        let cosT = cos(theta)
        let sinT = sin(theta)

        let cx = canvasSize.width / 2
        let cy = canvasSize.height / 2
        let spacing = CGFloat(min(4.0, max(0.3, spacingRatio)))
        var stepX = max(16, unitSize.width * (1 + spacing))
        var stepY = max(16, unitSize.height * (1 + spacing))

        // Half-extents of the canvas projected onto the rotated axes
        let halfRotW = abs(cx * cosT) + abs(cy * sinT) + unitSize.width
        let halfRotH = abs(cx * sinT) + abs(cy * cosT) + unitSize.height

        // Scale step up slightly if candidate grid would exceed maxCount so coverage stays uniform
        let estCols = Int(ceil(halfRotW / stepX)) * 2 + 1
        let estRows = Int(ceil(halfRotH / stepY)) * 2 + 1
        let estimatedTotal = estCols * estRows
        if estimatedTotal > maxCount {
            let factor = sqrt(Double(estimatedTotal) / Double(maxCount)) * 1.08
            stepX *= CGFloat(factor)
            stepY *= CGFloat(factor)
        }

        let colRange = Int(ceil(halfRotW / stepX))
        let rowRange = Int(ceil(halfRotH / stepY))
        let hitPad = hypot(unitSize.width, unitSize.height) * 0.5 + 4

        var centers: [CGPoint] = []
        centers.reserveCapacity(min(maxCount, (colRange * 2 + 1) * (rowRange * 2 + 1)))

        for row in -rowRange...rowRange {
            let staggerX: CGFloat = (row & 1) != 0 ? (stepX * 0.5) : 0
            let ry = CGFloat(row) * stepY
            for col in -colRange...colRange {
                let rx = CGFloat(col) * stepX + staggerX
                let x = cx + rx * cosT - ry * sinT
                let y = cy + rx * sinT + ry * cosT
                if x >= -hitPad && x <= canvasSize.width + hitPad &&
                    y >= -hitPad && y <= canvasSize.height + hitPad {
                    centers.append(CGPoint(x: x, y: y))
                    if centers.count >= maxCount {
                        return centers
                    }
                }
            }
        }
        return centers
    }
}

// MARK: - Auto Color-by-Luminance Sampling (Pure & Unit-Testable)

enum WatermarkAutoColor {
    struct ResolvedStyle: Equatable {
        let textHex: UInt32
        let shadowHex: UInt32
        let shadowAlpha: CGFloat

        var textColor: NSColor { NSColor(hex: textHex) }
        var shadowColor: CGColor { NSColor(hex: shadowHex).withAlphaComponent(shadowAlpha).cgColor }
    }

    static let luminanceThreshold: Double = 0.55
    static let lightTextStyle = ResolvedStyle(textHex: 0xFFFFFF, shadowHex: 0x000000, shadowAlpha: 0.30)
    static let darkTextStyle = ResolvedStyle(textHex: 0x1A1A1A, shadowHex: 0xFFFFFF, shadowAlpha: 0.45)

    static func linearize(_ channel: Double) -> Double {
        let c = min(1.0, max(0.0, channel))
        return c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
    }

    static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    static func style(forLuminance y: Double) -> ResolvedStyle {
        y >= luminanceThreshold ? darkTextStyle : lightTextStyle
    }

    /// Grid-samples relative luminance inside `rect` (top-left pixel coordinates) on an `NSBitmapImageRep`.
    static func averageLuminance(
        in bitmap: NSBitmapImageRep,
        rect: CGRect,
        gridSteps: Int = 24
    ) -> Double? {
        let w = bitmap.pixelsWide
        let h = bitmap.pixelsHigh
        guard w > 0, h > 0, gridSteps > 0 else { return nil }
        let minX = max(0, Int(floor(rect.minX)))
        let maxX = min(w, Int(ceil(rect.maxX)))
        let minY = max(0, Int(floor(rect.minY)))
        let maxY = min(h, Int(ceil(rect.maxY)))
        let spanX = maxX - minX
        let spanY = maxY - minY
        guard spanX > 0, spanY > 0 else { return nil }

        let cols = min(spanX, gridSteps)
        let rows = min(spanY, gridSteps)
        var weightedY = 0.0
        var totalWeight = 0.0

        for r in 0..<rows {
            let py = min(maxY - 1, minY + Int((Double(r) + 0.5) * Double(spanY) / Double(rows)))
            for c in 0..<cols {
                let px = min(maxX - 1, minX + Int((Double(c) + 0.5) * Double(spanX) / Double(cols)))
                guard let color = bitmap.colorAt(x: px, y: py)?.usingColorSpace(.sRGB) else { continue }
                let a = Double(color.alphaComponent)
                guard a >= 0.05 else { continue }
                let y = relativeLuminance(
                    r: Double(color.redComponent),
                    g: Double(color.greenComponent),
                    b: Double(color.blueComponent)
                )
                weightedY += y * a
                totalWeight += a
            }
        }
        guard totalWeight > 0 else { return nil }
        return weightedY / totalWeight
    }

    /// Grid-samples relative luminance inside `rect` (top-left pixel coordinates) on a `CGImage`.
    static func averageLuminance(
        in cgImage: CGImage,
        rect: CGRect,
        gridSteps: Int = 24
    ) -> Double? {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 0, h > 0, gridSteps > 0 else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        let clipped = rect.integral.intersection(bounds)
        guard clipped.width >= 1, clipped.height >= 1,
              let cropped = cgImage.cropping(to: clipped) else { return nil }

        let sampleW = min(Int(clipped.width), gridSteps)
        let sampleH = min(Int(clipped.height), gridSteps)
        guard sampleW > 0, sampleH > 0,
              let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }

        var bytes = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        guard let ctx = CGContext(
            data: &bytes,
            width: sampleW,
            height: sampleH,
            bitsPerComponent: 8,
            bytesPerRow: sampleW * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: sampleW, height: sampleH))

        var weightedY = 0.0
        var totalWeight = 0.0
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let a = Double(bytes[i + 3]) / 255.0
            guard a >= 0.05 else { continue }
            let r = min(1.0, (Double(bytes[i]) / 255.0) / a)
            let g = min(1.0, (Double(bytes[i + 1]) / 255.0) / a)
            let b = min(1.0, (Double(bytes[i + 2]) / 255.0) / a)
            weightedY += relativeLuminance(r: r, g: g, b: b) * a
            totalWeight += a
        }
        guard totalWeight > 0 else { return nil }
        return weightedY / totalWeight
    }

    static func resolveStyle(
        settings: WatermarkSettings,
        sampleRect: CGRect,
        samplingBitmap: NSBitmapImageRep?,
        samplingImage: NSImage?,
        canvasSize: CGSize
    ) -> ResolvedStyle {
        guard settings.colorMode == .auto else {
            return ResolvedStyle(textHex: settings.colorHex, shadowHex: 0x000000, shadowAlpha: 0.30)
        }
        if let bitmap = samplingBitmap,
           let y = averageLuminance(in: bitmap, rect: sampleRect) {
            return style(forLuminance: y)
        }
        if let img = samplingImage {
            let imgSize = img.pixelSize
            if imgSize.width > 0, imgSize.height > 0, canvasSize.width > 0, canvasSize.height > 0 {
                let sx = imgSize.width / canvasSize.width
                let sy = imgSize.height / canvasSize.height
                let mapped = CGRect(
                    x: sampleRect.minX * sx,
                    y: sampleRect.minY * sy,
                    width: sampleRect.width * sx,
                    height: sampleRect.height * sy
                )
                if let rep = img.representations.compactMap({ $0 as? NSBitmapImageRep }).max(by: { $0.pixelsWide < $1.pixelsWide }),
                   let y = averageLuminance(in: rep, rect: mapped) {
                    return style(forLuminance: y)
                }
                if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil),
                   let y = averageLuminance(in: cg, rect: mapped) {
                    return style(forLuminance: y)
                }
            }
        }
        return lightTextStyle
    }
}

// MARK: - CoreGraphics / AppKit Watermark Renderer (Top-Left Flipped Coordinates)

enum WatermarkRenderer {
    static func draw(
        in canvasRect: CGRect,
        settings: WatermarkSettings,
        logo: NSImage?,
        now: Date = Date(),
        timeZone: TimeZone = .current,
        samplingBitmap: NSBitmapImageRep? = nil,
        samplingImage: NSImage? = nil
    ) {
        let resolvedText = WatermarkLayout.resolveTokens(in: settings.text, now: now, timeZone: timeZone)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let hasText = !resolvedText.isEmpty
        let effectiveLogo: NSImage? = (logo != nil && logo!.pixelSize.width > 0 && logo!.pixelSize.height > 0) ? logo : nil
        guard hasText || effectiveLogo != nil else { return }
        guard canvasRect.width >= 1, canvasRect.height >= 1, let nsCtx = NSGraphicsContext.current else { return }

        let fontSize = WatermarkLayout.resolvedFontSize(canvasSize: canvasRect.size, fontScale: settings.fontScale)
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = max(2, fontSize * 0.16)
        paragraph.alignment = .left

        let measureAttrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph
        ]
        let measuredTextSize: CGSize? = hasText ? {
            let maxW = max(fontSize * 4, canvasRect.width * 0.85)
            let bounds = NSAttributedString(string: resolvedText, attributes: measureAttrs).boundingRect(
                with: NSSize(width: maxW, height: canvasRect.height * 0.85),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            return CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
        }() : nil

        let metrics = WatermarkLayout.unitMetrics(
            canvasSize: canvasRect.size,
            textSize: measuredTextSize,
            logoPixelSize: effectiveLogo?.pixelSize,
            fontScale: settings.fontScale,
            logoScale: settings.logoScale
        )
        guard metrics.totalSize.width > 0, metrics.totalSize.height > 0 else { return }

        let singleFrame: CGRect? = settings.mode == .single ? {
            let margin = WatermarkLayout.resolvedMargin(canvasSize: canvasRect.size, marginRatio: settings.margin)
            return WatermarkLayout.singleUnitFrame(
                canvasSize: canvasRect.size,
                unitSize: metrics.totalSize,
                position: settings.position,
                margin: margin
            )
        }() : nil

        let sampleRect: CGRect = {
            if let frame = singleFrame {
                let shifted = frame.offsetBy(dx: canvasRect.minX, dy: canvasRect.minY)
                let clipped = shifted.intersection(canvasRect)
                return clipped.isEmpty ? canvasRect : clipped
            }
            return canvasRect
        }()

        let resolvedStyle: WatermarkAutoColor.ResolvedStyle = hasText
            ? WatermarkAutoColor.resolveStyle(
                settings: settings,
                sampleRect: sampleRect,
                samplingBitmap: samplingBitmap,
                samplingImage: samplingImage,
                canvasSize: canvasRect.size
            )
            : WatermarkAutoColor.lightTextStyle

        let attrString: NSAttributedString? = hasText ? NSAttributedString(
            string: resolvedText,
            attributes: [
                .font: font,
                .foregroundColor: resolvedStyle.textColor,
                .paragraphStyle: paragraph
            ]
        ) : nil

        let cgCtx = nsCtx.cgContext
        let opacity = CGFloat(min(1.0, max(0.05, settings.opacity)))

        let shadowBlur = max(1.5, fontSize * 0.15)
        let shadowOffset = CGSize(width: 0, height: -max(1, fontSize * 0.05))
        let logoShadowColor = NSColor.black.withAlphaComponent(0.30).cgColor
        let textShadowColor = resolvedStyle.shadowColor

        func drawUnit() {
            if let logoRect = metrics.logoRect, let logoImg = effectiveLogo {
                cgCtx.saveGState()
                if settings.shadow {
                    cgCtx.setShadow(offset: shadowOffset, blur: shadowBlur, color: logoShadowColor)
                }
                logoImg.draw(
                    in: logoRect,
                    from: .zero,
                    operation: .sourceOver,
                    fraction: 1.0,
                    respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high]
                )
                cgCtx.restoreGState()
            }
            if let textRect = metrics.textRect, let str = attrString {
                cgCtx.saveGState()
                if settings.shadow {
                    cgCtx.setShadow(offset: shadowOffset, blur: shadowBlur, color: textShadowColor)
                }
                str.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
                cgCtx.restoreGState()
            }
        }

        cgCtx.saveGState()
        cgCtx.clip(to: canvasRect)
        cgCtx.setAlpha(opacity)
        cgCtx.beginTransparencyLayer(auxiliaryInfo: nil)

        switch settings.mode {
        case .single:
            if let frame = singleFrame {
                cgCtx.saveGState()
                cgCtx.translateBy(x: canvasRect.minX + frame.minX, y: canvasRect.minY + frame.minY)
                drawUnit()
                cgCtx.restoreGState()
            }

        case .tiled:
            let theta = CGFloat(min(80, max(-80, settings.tileAngle))) * .pi / 180
            let centers = WatermarkLayout.tileCenters(
                canvasSize: canvasRect.size,
                unitSize: metrics.totalSize,
                angleDegrees: settings.tileAngle,
                spacingRatio: settings.tileSpacing
            )
            for center in centers {
                cgCtx.saveGState()
                cgCtx.translateBy(x: canvasRect.minX + center.x, y: canvasRect.minY + center.y)
                cgCtx.rotate(by: theta)
                cgCtx.translateBy(x: -metrics.totalSize.width / 2, y: -metrics.totalSize.height / 2)
                drawUnit()
                cgCtx.restoreGState()
            }
        }

        cgCtx.endTransparencyLayer()
        cgCtx.restoreGState()
    }
}

// MARK: - Persistence & Logo File Management

enum WatermarkLogoError: LocalizedError {
    case fileTooLarge
    case unreadableImage
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .fileTooLarge:
            return L("Logo 图片体积超过 20 MB，请选择更小的图片。")
        case .unreadableImage:
            return L("无法读取该图片或 PDF 文件，请选择有效的 PNG、JPG 或 PDF。")
        case .copyFailed(let msg):
            return L("导入 Logo 失败：{0}", msg)
        }
    }
}

@MainActor final class WatermarkStore: ObservableObject {
    static let shared = WatermarkStore()
    nonisolated static let defaultsKey = "watermark.v1"
    nonisolated static let hintSeenKey = "watermark.hintSeen.v1"
    nonisolated static let maxLogoBytes: Int64 = 20 * 1024 * 1024

    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("QingShot/Watermark", isDirectory: true)
    }

    private let defaults: UserDefaults
    let baseDirectory: URL
    private var suppressPersist = false

    @Published var settings: WatermarkSettings {
        didSet {
            guard !suppressPersist else { return }
            persist()
            if settings.hasText || cachedLogo != nil {
                markHintSeen()
            }
        }
    }
    @Published private(set) var cachedLogo: NSImage?
    @Published private(set) var logoMissing: Bool = false
    @Published var hintSeen: Bool {
        didSet {
            guard !suppressPersist else { return }
            defaults.set(hintSeen, forKey: Self.hintSeenKey)
        }
    }

    var isEffectivelyEmpty: Bool {
        settings.isEffectivelyEmpty(hasAvailableLogo: cachedLogo != nil)
    }

    init(
        defaults: UserDefaults = .standard,
        baseDirectory: URL = WatermarkStore.defaultDirectory
    ) {
        self.defaults = defaults
        self.baseDirectory = baseDirectory
        self.suppressPersist = true
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(WatermarkSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = .defaultValue
        }
        self.hintSeen = defaults.bool(forKey: Self.hintSeenKey)
        self.suppressPersist = false
        reloadLogo()
    }

    func markHintSeen() {
        if !hintSeen {
            hintSeen = true
        }
    }

    func reloadLogo() {
        guard let fileName = settings.logoFileName, !fileName.isEmpty else {
            cachedLogo = nil
            logoMissing = false
            return
        }
        let url = baseDirectory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path),
              let img = NSImage(contentsOf: url),
              img.pixelSize.width >= 1,
              img.pixelSize.height >= 1 else {
            cachedLogo = nil
            logoMissing = true
            return
        }
        cachedLogo = img
        logoMissing = false
    }

    func importLogo(from sourceURL: URL) throws {
        let fm = FileManager.default
        let vals = try? sourceURL.resourceValues(forKeys: [.fileSizeKey])
        if let fileSize = vals?.fileSize, Int64(fileSize) > Self.maxLogoBytes {
            throw WatermarkLogoError.fileTooLarge
        }

        do {
            try fm.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        } catch {
            throw WatermarkLogoError.copyFailed(error.localizedDescription)
        }

        let ext = sourceURL.pathExtension.lowercased()
        let targetFileName: String
        let finalImage: NSImage

        if ext == "pdf" {
            guard let rasterized = rasterizePDF(at: sourceURL, maxEdge: 1536),
                  let pngData = rasterized.png else {
                throw WatermarkLogoError.unreadableImage
            }
            targetFileName = "logo.png"
            let dst = baseDirectory.appendingPathComponent(targetFileName)
            removeStoredLogoFiles()
            do {
                try pngData.write(to: dst, options: .atomic)
            } catch {
                throw WatermarkLogoError.copyFailed(error.localizedDescription)
            }
            finalImage = rasterized
        } else {
            guard let loaded = NSImage(contentsOf: sourceURL),
                  loaded.pixelSize.width >= 1,
                  loaded.pixelSize.height >= 1 else {
                throw WatermarkLogoError.unreadableImage
            }
            let safeExt = ["png", "jpg", "jpeg", "tiff", "heic"].contains(ext) ? ext : "png"
            targetFileName = "logo.\(safeExt)"
            let dst = baseDirectory.appendingPathComponent(targetFileName)
            removeStoredLogoFiles()
            do {
                try fm.copyItem(at: sourceURL, to: dst)
            } catch {
                throw WatermarkLogoError.copyFailed(error.localizedDescription)
            }
            finalImage = NSImage(contentsOf: dst) ?? loaded
        }

        cachedLogo = finalImage
        logoMissing = false
        settings.logoFileName = targetFileName
        markHintSeen()
    }

    func removeLogo() {
        removeStoredLogoFiles()
        cachedLogo = nil
        logoMissing = false
        settings.logoFileName = nil
    }

    func resetToDefaults() {
        removeStoredLogoFiles()
        cachedLogo = nil
        logoMissing = false
        suppressPersist = true
        settings = .defaultValue
        hintSeen = false
        suppressPersist = false
        defaults.removeObject(forKey: Self.defaultsKey)
        defaults.removeObject(forKey: Self.hintSeenKey)
    }

    func applyUnifiedSize(_ newFontScale: Double) {
        let clampedFont = min(0.12, max(0.015, newFontScale))
        var next = settings
        next.fontScale = clampedFont
        next.logoScale = min(0.50, max(0.04, clampedFont * 4.0))
        settings = next
    }

    func insertToken(_ token: String) {
        if settings.text.isEmpty || settings.text.hasSuffix(" ") || settings.text.hasSuffix("\n") {
            settings.text += token
        } else {
            settings.text += " \(token)"
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }

    private func removeStoredLogoFiles() {
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: baseDirectory, includingPropertiesForKeys: nil) {
            for file in files where file.lastPathComponent.hasPrefix("logo.") {
                try? fm.removeItem(at: file)
            }
        }
    }

    private func rasterizePDF(at url: URL, maxEdge: CGFloat) -> NSImage? {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return nil }
        let scale = maxEdge / max(bounds.width, bounds.height)
        let targetW = max(1, Int((bounds.width * scale).rounded()))
        let targetH = max(1, Int((bounds.height * scale).rounded()))
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return nil }
        rep.size = CGSize(width: targetW, height: targetH)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        if let ctx = NSGraphicsContext.current?.cgContext {
            ctx.clear(CGRect(x: 0, y: 0, width: targetW, height: targetH))
            ctx.scaleBy(x: CGFloat(targetW) / bounds.width, y: CGFloat(targetH) / bounds.height)
            ctx.translateBy(x: -bounds.minX, y: -bounds.minY)
            page.draw(with: .mediaBox, to: ctx)
        }
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}

