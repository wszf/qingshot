import AppKit
import CoreGraphics
import Foundation

struct WindowCandidate: Equatable {
    let id: CGWindowID
    let ownerPID: pid_t
    let layer: Int
    let alpha: Double
    // CG global coordinates: origin at top-left of the primary display, +Y downward.
    let bounds: CGRect
    let owner: String
    let title: String
    let isOnScreen: Bool

    init(
        id: CGWindowID,
        ownerPID: pid_t,
        layer: Int,
        alpha: Double,
        bounds: CGRect,
        owner: String = "",
        title: String = "",
        isOnScreen: Bool = true
    ) {
        self.id = id
        self.ownerPID = ownerPID
        self.layer = layer
        self.alpha = alpha
        self.bounds = bounds
        self.owner = owner
        self.title = title
        self.isOnScreen = isOnScreen
    }
}

struct WindowHitResult: Equatable {
    // Nil when the pointer is not over any valid window and falls back to the display.
    let window: WindowCandidate?
    // Flipped overlay view coordinates (origin top-left of screenFrame, +Y down), clipped to screen bounds.
    let viewRect: NSRect
    // AppKit global coordinates (origin bottom-left of main display, +Y up), clipped to screenFrame.
    let globalRect: NSRect
    // Pixel coordinates inside the display's frozen CGImage (origin top-left, +Y down).
    let pixelRect: CGRect
}

struct CaptureSelection: Equatable {
    // Selection rectangle in AppKit global coordinates (clipped to the current display).
    let rect: NSRect
    // Set only when the user clicked a detected window (nil for manual drag or display fallback).
    let windowID: CGWindowID?
    // Original unclipped window bounds in AppKit global coordinates when windowID is set.
    let unclippedWindowRect: NSRect?

    init(rect: NSRect, windowID: CGWindowID? = nil, unclippedWindowRect: NSRect? = nil) {
        self.rect = rect
        self.windowID = windowID
        self.unclippedWindowRect = unclippedWindowRect
    }
}

struct ResolvedCapture {
    let image: NSImage
    let usedIndependentWindow: Bool
}

protocol WindowImageCapturing {
    func captureWindow(id: CGWindowID) async throws -> NSImage?
}

enum CaptureImageResolver {
    static func resolve(
        selection: CaptureSelection,
        frames: [FrozenFrame],
        windowCapturer: (any WindowImageCapturing)?,
        cropFallback: ([FrozenFrame], NSRect) -> NSImage? = FrozenCapture.crop
    ) async -> ResolvedCapture? {
        if let windowID = selection.windowID, let windowCapturer {
            if let captured = try? await windowCapturer.captureWindow(id: windowID),
               captured.pixelSize.width >= 1,
               captured.pixelSize.height >= 1 {
                let finalImage = clipIndependentWindowImage(
                    captured,
                    selectionRect: selection.rect,
                    unclippedWindowRect: selection.unclippedWindowRect
                ) ?? captured
                return ResolvedCapture(image: finalImage, usedIndependentWindow: true)
            }
        }
        guard let cropped = cropFallback(frames, selection.rect) else { return nil }
        return ResolvedCapture(image: cropped, usedIndependentWindow: false)
    }

    // When a clicked window spans outside the active display, crop the independent window
    // image to match the on-screen portion highlighted by the overlay. Returns nil if no
    // clipping is needed so the original CGImage (with native rounded-corner alpha) stays intact.
    static func clipIndependentWindowImage(
        _ image: NSImage,
        selectionRect: NSRect,
        unclippedWindowRect: NSRect?
    ) -> NSImage? {
        guard let full = unclippedWindowRect, full.width >= 1, full.height >= 1 else { return nil }
        let tolerance: CGFloat = 1
        let needsClip = abs(selectionRect.minX - full.minX) > tolerance
            || abs(selectionRect.maxX - full.maxX) > tolerance
            || abs(selectionRect.minY - full.minY) > tolerance
            || abs(selectionRect.maxY - full.maxY) > tolerance
        guard needsClip else { return nil }
        let pixelSize = image.pixelSize
        guard pixelSize.width >= 1, pixelSize.height >= 1 else { return nil }
        let x = ((selectionRect.minX - full.minX) / full.width) * pixelSize.width
        let y = ((full.maxY - selectionRect.maxY) / full.height) * pixelSize.height
        let width = (selectionRect.width / full.width) * pixelSize.width
        let height = (selectionRect.height / full.height) * pixelSize.height
        let cropRect = CGRect(x: x, y: y, width: width, height: height)
            .integral
            .intersection(CGRect(origin: .zero, size: pixelSize))
        guard cropRect.width >= 1, cropRect.height >= 1 else { return nil }
        if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
           let piece = cg.cropping(to: cropRect) {
            return NSImage(pixelImage: piece)
        }
        return Renderer.crop(image, rect: cropRect)
    }
}

enum WindowDetection {
    static let defaultsKey = "autoDetectWindows.v1"
    static let minWindowSize: CGFloat = 20

    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: defaultsKey) != nil else { return true }
        return defaults.bool(forKey: defaultsKey)
    }

    static func setEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: defaultsKey)
    }

    static func parseWindowList(_ list: [[String: Any]]) -> [WindowCandidate] {
        list.compactMap { info in
            guard let number = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let rawBounds = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: rawBounds as CFDictionary) else {
                return nil
            }
            let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1
            let owner = info[kCGWindowOwnerName as String] as? String ?? ""
            let title = info[kCGWindowName as String] as? String ?? ""
            let isOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true
            return WindowCandidate(
                id: number,
                ownerPID: ownerPID,
                layer: layer,
                alpha: alpha,
                bounds: bounds,
                owner: owner,
                title: title,
                isOnScreen: isOnScreen
            )
        }
    }

    // Preserves front-to-back order from CGWindowListCopyWindowInfo while skipping
    // non-normal layers, QingShot's own windows, invisible windows and tiny helper windows.
    static func filterWindows(
        _ candidates: [WindowCandidate],
        excludingPID: pid_t,
        excludingWindowIDs: Set<CGWindowID> = [],
        minSize: CGFloat = minWindowSize
    ) -> [WindowCandidate] {
        candidates.filter { candidate in
            candidate.isOnScreen
                && candidate.layer == 0
                && candidate.ownerPID != excludingPID
                && !excludingWindowIDs.contains(candidate.id)
                && candidate.alpha > 0.01
                && candidate.bounds.width >= minSize
                && candidate.bounds.height >= minSize
        }
    }

    // CG global (top-left of main display, +Y down) -> AppKit global (bottom-left of main display, +Y up).
    static func cgRectToAppKitGlobal(_ cgRect: CGRect, mainDisplayHeight: CGFloat) -> NSRect {
        NSRect(
            x: cgRect.minX,
            y: mainDisplayHeight - cgRect.maxY,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    // AppKit global point -> CG global point.
    static func appKitGlobalPointToCG(_ point: NSPoint, mainDisplayHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: mainDisplayHeight - point.y)
    }

    // Flipped overlay view point (top-left of screenFrame, +Y down) -> CG global point.
    static func overlayViewPointToCG(_ viewPoint: NSPoint, screenFrame: NSRect, mainDisplayHeight: CGFloat) -> CGPoint {
        let screenCGTop = mainDisplayHeight - screenFrame.maxY
        return CGPoint(
            x: screenFrame.minX + viewPoint.x,
            y: screenCGTop + viewPoint.y
        )
    }

    // CG global rect -> flipped overlay view rect (points) for a display, clipped to display bounds by default.
    static func cgRectToOverlayView(
        _ cgRect: CGRect,
        screenFrame: NSRect,
        mainDisplayHeight: CGFloat,
        clipToScreen: Bool = true
    ) -> NSRect {
        let appKitRect = cgRectToAppKitGlobal(cgRect, mainDisplayHeight: mainDisplayHeight)
        let local = NSRect(
            x: appKitRect.minX - screenFrame.minX,
            y: screenFrame.maxY - appKitRect.maxY,
            width: appKitRect.width,
            height: appKitRect.height
        )
        guard clipToScreen else { return local }
        let screenBounds = NSRect(origin: .zero, size: screenFrame.size)
        let clipped = local.intersection(screenBounds)
        return clipped.isNull ? .zero : clipped
    }

    // Flipped overlay view rect (points) -> AppKit global rect (points), clipped to screenFrame.
    static func overlayViewRectToAppKitGlobal(_ viewRect: NSRect, screenFrame: NSRect) -> NSRect {
        let screenBounds = NSRect(origin: .zero, size: screenFrame.size)
        let clipped = viewRect.intersection(screenBounds)
        guard !clipped.isNull, !clipped.isEmpty else { return .zero }
        return NSRect(
            x: screenFrame.minX + clipped.minX,
            y: screenFrame.maxY - clipped.maxY,
            width: clipped.width,
            height: clipped.height
        )
    }

    // Flipped overlay view rect (points) -> frozen CGImage pixel rect (top-left origin, pixels).
    static func overlayViewRectToImagePixels(
        _ viewRect: NSRect,
        scale: CGFloat,
        imageSize: CGSize
    ) -> CGRect {
        guard scale > 0, viewRect.width > 0, viewRect.height > 0, imageSize.width > 0, imageSize.height > 0 else {
            return .zero
        }
        let scaled = CGRect(
            x: viewRect.minX * scale,
            y: viewRect.minY * scale,
            width: viewRect.width * scale,
            height: viewRect.height * scale
        ).integral
        let imageBounds = CGRect(origin: .zero, size: imageSize)
        let clipped = scaled.intersection(imageBounds)
        return clipped.isNull ? .zero : clipped
    }

    // Filters raw candidates and hit-tests front-to-back at a CG global point.
    // Falls back to the full display when no valid window contains the point.
    static func hitTest(
        cgPoint: CGPoint,
        candidates: [WindowCandidate],
        excludingPID: pid_t,
        excludingWindowIDs: Set<CGWindowID> = [],
        screenFrame: NSRect,
        mainDisplayHeight: CGFloat,
        scale: CGFloat,
        imageSize: CGSize
    ) -> WindowHitResult {
        let valid = filterWindows(candidates, excludingPID: excludingPID, excludingWindowIDs: excludingWindowIDs)
        return hitTestFiltered(
            cgPoint: cgPoint,
            windows: valid,
            screenFrame: screenFrame,
            mainDisplayHeight: mainDisplayHeight,
            scale: scale,
            imageSize: imageSize
        )
    }

    static func hitTestFiltered(
        cgPoint: CGPoint,
        windows: [WindowCandidate],
        screenFrame: NSRect,
        mainDisplayHeight: CGFloat,
        scale: CGFloat,
        imageSize: CGSize
    ) -> WindowHitResult {
        for window in windows {
            guard window.bounds.contains(cgPoint) else { continue }
            let viewRect = cgRectToOverlayView(
                window.bounds,
                screenFrame: screenFrame,
                mainDisplayHeight: mainDisplayHeight,
                clipToScreen: true
            )
            guard viewRect.width >= 1, viewRect.height >= 1 else { continue }
            let globalRect = overlayViewRectToAppKitGlobal(viewRect, screenFrame: screenFrame)
            let pixelRect = overlayViewRectToImagePixels(viewRect, scale: scale, imageSize: imageSize)
            return WindowHitResult(window: window, viewRect: viewRect, globalRect: globalRect, pixelRect: pixelRect)
        }
        let fullView = NSRect(origin: .zero, size: screenFrame.size)
        let pixelRect = overlayViewRectToImagePixels(fullView, scale: scale, imageSize: imageSize)
        return WindowHitResult(window: nil, viewRect: fullView, globalRect: screenFrame, pixelRect: pixelRect)
    }
}
