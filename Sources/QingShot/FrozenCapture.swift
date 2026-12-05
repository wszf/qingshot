import AppKit
import Combine
import ScreenCaptureKit
import SwiftUI

extension NSScreen {
    var displayID: CGDirectDisplayID? { (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value }
}

extension NSImage {
    // NSImage(cgImage:size:) creates an NSCGImageSnapshotRep whose pixelsWide follows the
    // current display scale on Retina (e.g. a 1512 px image reports 3024 px). Wrap the
    // CGImage in a bitmap rep so pixelSize always describes the real pixels.
    convenience init(pixelImage cgImage: CGImage) {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = NSSize(width: cgImage.width, height: cgImage.height)
        self.init(size: rep.size)
        addRepresentation(rep)
    }
}

// A display frozen at the moment the capture was triggered. `frame` uses NSScreen's
// bottom-left global coordinate space; image pixels are top-left based.
struct FrozenFrame {
    let displayID: CGDirectDisplayID
    let frame: NSRect
    let image: NSImage
    let cgImage: CGImage
    // The CGImage is the source of truth: never derive this from NSImage.pixelSize.
    var scale: CGFloat { frame.width > 0 ? CGFloat(cgImage.width) / frame.width : 1 }
}

struct SCWindowCapturer: WindowImageCapturing {
    let scWindows: [CGWindowID: SCWindow]

    func captureWindow(id: CGWindowID) async throws -> NSImage? {
        guard let scWindow = scWindows[id] else { return nil }
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let pixelScale = max(1, CGFloat(filter.pointPixelScale))
        let baseSize = (scWindow.frame.width > 0 && scWindow.frame.height > 0)
            ? scWindow.frame.size
            : filter.contentRect.size
        guard baseSize.width >= 1, baseSize.height >= 1 else { return nil }
        let config = SCStreamConfiguration()
        config.width = max(1, Int((baseSize.width * pixelScale).rounded()))
        config.height = max(1, Int((baseSize.height * pixelScale).rounded()))
        config.captureResolution = .best
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.ignoreGlobalClipSingleWindow = true
        config.shouldBeOpaque = false
        config.backgroundColor = CGColor.clear
        config.scalesToFit = true
        let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard cgImage.width >= 1, cgImage.height >= 1 else { return nil }
        return NSImage(pixelImage: cgImage)
    }
}

enum FrozenCapture {
    struct Snapshot {
        let frames: [FrozenFrame]
        let windows: [WindowCandidate]
        let scWindows: [CGWindowID: SCWindow]
        let mainDisplayHeight: CGFloat
    }

    // Grabs every connected display at once, plus the on-screen window list, so the
    // selection UI never shows anything that happened after the trigger.
    @MainActor
    static func take() async throws -> Snapshot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownWindowIDs = Set(NSApp.windows.compactMap { CGWindowID(exactly: $0.windowNumber) })
        let excluded = content.applications.filter { $0.processID == ownPID }
        var screens: [CGDirectDisplayID: NSScreen] = [:]
        for screen in NSScreen.screens { if let id = screen.displayID { screens[id] = screen } }
        // Snapshot the window list once alongside display capture so hit testing matches the frozen frame.
        let mainHeight = CGDisplayBounds(CGMainDisplayID()).height
        let windows = onScreenWindows(excludingPID: ownPID, excludingWindowIDs: ownWindowIDs)
        var scWindows: [CGWindowID: SCWindow] = [:]
        for scWindow in content.windows where scWindow.owningApplication?.processID != ownPID && !ownWindowIDs.contains(scWindow.windowID) {
            scWindows[scWindow.windowID] = scWindow
        }
        let shots = try await withThrowingTaskGroup(of: (CGDirectDisplayID, CGImage).self) { group -> [(CGDirectDisplayID, CGImage)] in
            for display in content.displays {
                group.addTask {
                    let filter = SCContentFilter(display: display, excludingApplications: excluded, exceptingWindows: [])
                    // SCDisplay.width/height are points; SCStreamConfiguration width/height
                    // are pixels. Scale by the filter's point-to-pixel factor for native output.
                    let pixelScale = CGFloat(filter.pointPixelScale)
                    let config = SCStreamConfiguration()
                    config.width = max(1, Int((CGFloat(display.width) * pixelScale).rounded()))
                    config.height = max(1, Int((CGFloat(display.height) * pixelScale).rounded()))
                    config.captureResolution = .best
                    config.showsCursor = false
                    return (display.displayID, try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config))
                }
            }
            var result: [(CGDirectDisplayID, CGImage)] = []
            for try await shot in group { result.append(shot) }
            return result
        }
        let frames = shots.compactMap { id, cg -> FrozenFrame? in
            guard let screen = screens[id] else { return nil }
            return FrozenFrame(displayID: id, frame: screen.frame, image: NSImage(pixelImage: cg), cgImage: cg)
        }
        guard !frames.isEmpty else { throw CocoaError(.featureUnsupported) }
        return Snapshot(frames: frames, windows: windows, scWindows: scWindows, mainDisplayHeight: mainHeight)
    }

    // CGWindowListCopyWindowInfo is documented front-to-back, which gives us both the
    // hit-testing order and plain CG window bounds at the exact freeze moment.
    private static func onScreenWindows(excludingPID: pid_t, excludingWindowIDs: Set<CGWindowID>) -> [WindowCandidate] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let candidates = WindowDetection.parseWindowList(list)
        return WindowDetection.filterWindows(candidates, excludingPID: excludingPID, excludingWindowIDs: excludingWindowIDs)
    }

    // Crops a global (NSScreen space) rectangle out of the frozen frames at native pixel
    // resolution. Windows spanning displays are composited from each frozen frame.
    static func crop(_ frames: [FrozenFrame], rect: NSRect) -> NSImage? {
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let parts = frames.compactMap { source -> (FrozenFrame, CGRect, CGRect)? in
            let overlap = source.frame.intersection(rect)
            guard !overlap.isEmpty else { return nil }
            let localOverlap = NSRect(
                x: overlap.minX - source.frame.minX,
                y: source.frame.maxY - overlap.maxY,
                width: overlap.width,
                height: overlap.height
            )
            let crop = WindowDetection.overlayViewRectToImagePixels(
                localOverlap,
                scale: source.scale,
                imageSize: CGSize(width: source.cgImage.width, height: source.cgImage.height)
            )
            guard !crop.isEmpty else { return nil }
            return (source, crop, CGRect(x: overlap.minX - rect.minX, y: rect.maxY - overlap.maxY, width: overlap.width, height: overlap.height))
        }
        guard let primary = parts.max(by: { $0.2.width * $0.2.height < $1.2.width * $1.2.height }) else { return nil }
        let scale = primary.0.scale
        return Renderer.bitmap(size: CGSize(width: rect.width * scale, height: rect.height * scale)) {
            for (source, crop, dest) in parts {
                guard let piece = source.cgImage.cropping(to: crop) else { continue }
                let image = NSImage(pixelImage: piece)
                Renderer.drawImage(image, in: CGRect(x: dest.minX * scale, y: dest.minY * scale, width: dest.width * scale, height: dest.height * scale))
            }
        }
    }
}

// Optional diagnostics: `defaults write local.qingshot.capture debugCapture -bool true`
// writes frozen displays, frames/scales, the selection and the crop to ~/Library/Caches/QingShot/debug.
@MainActor enum CaptureDebug {
    static var enabled: Bool { UserDefaults.standard.bool(forKey:"debugCapture") }
    private static var folder: URL?

    private static var baseURL: URL {
        FileManager.default.urls(for:.cachesDirectory,in:.userDomainMask)[0].appendingPathComponent("QingShot/debug",isDirectory:true)
    }

    static func begin(_ snapshot:FrozenCapture.Snapshot, mode:String) {
        guard enabled else { return }
        let stamp = ISO8601DateFormatter().string(from:Date()).replacingOccurrences(of:":",with:"-")
        let dir = baseURL.appendingPathComponent("\(stamp)-\(mode)",isDirectory:true)
        guard (try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)) != nil else { return }
        folder = dir
        var lines = ["QingShot capture debug","date: \(Date())","mode: \(mode)","","screens:"]
        for screen in NSScreen.screens {
            lines.append("  id=\(screen.displayID ?? 0) frame=\(screen.frame) visible=\(screen.visibleFrame) scale=\(screen.backingScaleFactor)")
        }
        lines += ["","frozen frames:"]
        for frame in snapshot.frames {
            lines.append("  id=\(frame.displayID) frame=\(frame.frame) cg=\(frame.cgImage.width)x\(frame.cgImage.height) image=\(frame.image.pixelSize) scale=\(frame.scale)")
            if let data = frame.image.png { try? data.write(to:dir.appendingPathComponent("display-\(frame.displayID).png")) }
        }
        lines += ["","windows:"]
        for window in snapshot.windows {
            let appKitFrame = WindowDetection.cgRectToAppKitGlobal(window.bounds, mainDisplayHeight: snapshot.mainDisplayHeight)
            lines.append("  id=\(window.id) cgBounds=\(window.bounds) frame=\(appKitFrame) owner=\(window.owner) title=\(window.title)")
        }
        try? lines.joined(separator:"\n").write(to:dir.appendingPathComponent("snapshot.txt"),atomically:true,encoding:.utf8)
    }

    static func finish(selection:NSRect?, output:NSImage?) {
        guard let dir = folder else { return }
        folder = nil
        var lines = ["selection: \(selection.map { "\($0)" } ?? "none")"]
        if let selection {
            for screen in NSScreen.screens {
                let overlap = selection.intersection(screen.frame)
                let local = NSRect(x:selection.minX-screen.frame.minX,y:screen.frame.maxY-selection.maxY,width:selection.width,height:selection.height)
                lines.append("  screen id=\(screen.displayID ?? 0) frame=\(screen.frame) scale=\(screen.backingScaleFactor) overlap=\(overlap) local=\(local)")
            }
        }
        lines.append("output: \(output.map { "\($0.pixelSize)" } ?? "none")")
        try? lines.joined(separator:"\n").write(to:dir.appendingPathComponent("selection.txt"),atomically:true,encoding:.utf8)
        if let output,let data = output.png { try? data.write(to:dir.appendingPathComponent("output.png")) }
    }

    static func fail(_ error:Error) {
        guard enabled else { return }
        try? FileManager.default.createDirectory(at:baseURL,withIntermediateDirectories:true)
        try? "error: \(error)".write(to:baseURL.appendingPathComponent("last-error.txt"),atomically:true,encoding:.utf8)
    }
}

// Keeps the frozen frames on screen while the user picks a region or window.
@MainActor final class FrozenCaptureSession {
    private let snapshot: FrozenCapture.Snapshot
    private let mode: String
    private let autoDetectWindows: Bool
    private let windowCapturer: (any WindowImageCapturing)?
    private let completion: ((NSImage?) -> Void)?
    private let onInlineEnd: ((Bool) -> Void)?
    private let model: ShotModel?
    private var windows: [FrozenOverlayWindow] = []
    private var overlayViews: [FrozenOverlayView] = []
    private var toolbar: NSPanel?
    private var monitor: Any?
    private var activeView: FrozenOverlayView?
    private var inlineSelection: NSRect?
    private var inlineStarted = false
    private var resolvingSelection = false
    private var finished = false
    private static let overlayLevel = NSWindow.Level.screenSaver
    private var isInline: Bool {model != nil && onInlineEnd != nil}

    init(snapshot: FrozenCapture.Snapshot, mode: String, autoDetectWindows: Bool = WindowDetection.isEnabled(), windowCapturer: (any WindowImageCapturing)? = nil, completion: @escaping (NSImage?) -> Void) {
        self.snapshot = snapshot
        self.mode = mode
        self.autoDetectWindows = autoDetectWindows
        self.windowCapturer = windowCapturer ?? SCWindowCapturer(scWindows: snapshot.scWindows)
        self.completion = completion
        self.onInlineEnd = nil
        self.model = nil
    }

    init(snapshot: FrozenCapture.Snapshot, mode: String, model: ShotModel, autoDetectWindows: Bool = WindowDetection.isEnabled(), windowCapturer: (any WindowImageCapturing)? = nil, onInlineEnd: @escaping (Bool) -> Void) {
        self.snapshot = snapshot
        self.mode = mode
        self.autoDetectWindows = autoDetectWindows
        self.windowCapturer = windowCapturer ?? SCWindowCapturer(scWindows: snapshot.scWindows)
        self.completion = nil
        self.onInlineEnd = onInlineEnd
        self.model = model
    }

    func start() {
        let mouse = NSEvent.mouseLocation
        for frame in snapshot.frames {
            let window = FrozenOverlayWindow(contentRect: frame.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.level = Self.overlayLevel
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.acceptsMouseMovedEvents = true
            let view = FrozenOverlayView(
                frame: frame,
                windows: snapshot.windows,
                mainDisplayHeight: snapshot.mainDisplayHeight,
                mode: mode,
                inlineMode: isInline,
                autoDetectWindows: autoDetectWindows
            )
            view.onCancel = { [weak self] in self?.cancel() }
            view.onHoverActivated = { [weak self, weak view] in
                guard let self, let view else { return }
                for other in self.overlayViews where other !== view {
                    other.clearHover()
                }
            }
            if isInline {
                view.onInlineSelection = { [weak self, weak view] selection in
                    guard let self, let view else { return }
                    self.beginInline(selection, view: view)
                }
                view.onInlineSelectionChanged = { [weak self] rect in self?.updateInline(rect) }
                view.onInlineIndependentCrop = { [weak self] rect, pixelRect in self?.cropInlineIndependent(rect, pixelRect: pixelRect) }
                view.onInlineFinish = { [weak self] in self?.copyAndFinish() }
                view.onInlineCancel = { [weak self] in self?.finishInline(kept: false) }
            } else {
                view.onCapture = { [weak self] selection in self?.finishSelection(selection) }
            }
            window.onCancel = { [weak self] in self?.cancel() }
            window.contentView = view
            window.makeFirstResponder(view)
            window.orderFrontRegardless()
            windows.append(window)
            overlayViews.append(view)
        }
        NSApp.activate(ignoringOtherApps: true)
        if let key = windows.first(where: { $0.frame.contains(mouse) }) ?? windows.first {
            key.makeKeyAndOrderFront(nil)
            key.makeFirstResponder(key.contentView)
        }
        if let initialView = overlayViews.first(where: { $0.containsGlobalPoint(mouse) }) {
            initialView.updateHover(globalAppKitPoint: mouse)
        }
        installMonitor()
    }

    func cancel() {
        if isInline {finishInline(kept: false)} else {finish(selection: nil, image: nil)}
    }

    private func beginInline(_ selection: CaptureSelection, view: FrozenOverlayView) {
        guard !inlineStarted, !resolvingSelection, !finished, let model else { return }
        if selection.windowID == nil {
            guard let crop = FrozenCapture.crop(snapshot.frames, rect: selection.rect) else {
                finishInline(kept: false); return
            }
            activateInline(rect: selection.rect, image: crop, usesIndependentImage: false, view: view, model: model)
            return
        }
        resolvingSelection = true
        let frames = snapshot.frames
        let capturer = windowCapturer
        Task { @MainActor [weak self, weak view] in
            let resolved = await CaptureImageResolver.resolve(selection: selection, frames: frames, windowCapturer: capturer)
            guard let self, let view, !self.finished else { return }
            self.resolvingSelection = false
            guard let resolved else { self.finishInline(kept: false); return }
            self.activateInline(rect: selection.rect, image: resolved.image, usesIndependentImage: resolved.usedIndependentWindow, view: view, model: model)
        }
    }

    private func activateInline(rect: NSRect, image: NSImage, usesIndependentImage: Bool, view: FrozenOverlayView, model: ShotModel) {
        guard !inlineStarted, !finished else { return }
        inlineStarted = true
        activeView = view
        inlineSelection = rect
        for other in overlayViews where other !== view {
            other.lockSelection()
        }
        model.beginInlineCapture(image, name: (mode == "window" || usesIndependentImage) ? L("窗口截图") : L("区域截图"))
        model.status = L("在选区上直接标注 · 回车复制 · Esc 取消")
        view.beginInlineAnnotation(model: model, selection: rect, usesIndependentImage: usesIndependentImage)
        showToolbar(selection: rect)
    }

    private func updateInline(_ rect: NSRect) {
        guard inlineStarted, let model, model.marks.isEmpty, let crop = FrozenCapture.crop(snapshot.frames, rect: rect) else { return }
        inlineSelection = rect
        activeView?.setUsesIndependentImage(false)
        model.updateInlineImage(crop)
        positionToolbar(selection: rect)
    }

    private func cropInlineIndependent(_ rect: NSRect, pixelRect: CGRect) {
        guard inlineStarted, let model, model.marks.isEmpty, let currentImage = model.image else { return }
        let cropped = Renderer.crop(currentImage, rect: pixelRect)
        guard cropped.pixelSize.width >= 1, cropped.pixelSize.height >= 1 else { return }
        inlineSelection = rect
        model.updateInlineImage(cropped)
        positionToolbar(selection: rect)
    }

    private func copyAndFinish() {
        guard inlineStarted, let model else { return }
        model.copy()
        finishInline(kept: true)
        model.status = L("已复制图片，可粘贴到其他应用")
    }

    private func finishInline(kept: Bool) {
        guard !finished else { return }
        finished = true
        NSColorPanel.shared.level = .floating
        removeMonitor()
        toolbar?.orderOut(nil); toolbar = nil
        CaptureDebug.finish(selection: inlineSelection, output: kept ? model?.output() : nil)
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        overlayViews.removeAll()
        onInlineEnd?(kept)
    }

    private func showToolbar(selection: NSRect) {
        guard let model else { return }
        let center = NSPoint(x: selection.midX, y: selection.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
        let width = min(820, max(320, (screen?.frame.width ?? 820) - 16))
        let size = CGSize(width: width, height: width >= 800 ? 46 : 72)
        let content = InlineToolbarView(
            model: model,
            onCancel: { [weak self] in self?.finishInline(kept: false) },
            onCopy: { [weak self] in self?.copyAndFinish() },
            onSave: { model.save(elevated: true) },
            onPin: { [weak self] in model.pin(); self?.finishInline(kept: true) },
            onOCR: { [weak self] in self?.finishInline(kept: true); model.showWindow(); model.recognize() },
            onMain: { [weak self] in self?.finishInline(kept: true); model.showWindow() }
        )
        let host = NSHostingView(rootView: content)
        host.frame = NSRect(origin: .zero, size: size)
        let panel = InlineToolbarPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = NSWindow.Level(rawValue: Self.overlayLevel.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = host
        toolbar = panel
        NSColorPanel.shared.level = NSWindow.Level(rawValue: Self.overlayLevel.rawValue + 3)
        NSColorPanel.shared.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        positionToolbar(selection: selection)
        panel.orderFrontRegardless()
    }

    private func positionToolbar(selection: NSRect) {
        guard let toolbar else { return }
        let center = NSPoint(x: selection.midX, y: selection.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main ?? windows.first?.screen
        guard let screen else { return }
        toolbar.setFrame(InlineToolbarLayout.frame(selection: selection, size: toolbar.frame.size, screen: screen.frame), display: true)
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = event.window,
                  self.windows.contains(where: { $0 === window }) || window === self.toolbar,
                  CaptureKeyRouter.isTextInput(window) == false,
                  let action = CaptureKeyRouter.action(event) else { return event }
            if !self.isInline {
                if case .cancel = action { self.cancel(); return nil }
                return event
            }
            switch action {
            case .cancel:
                self.finishInline(kept: false)
            case .copy:
                if self.inlineStarted {self.copyAndFinish()}
            case .save:
                if self.inlineStarted {self.model?.save(elevated: true)}
            case .undo:
                if self.inlineStarted {self.model?.undo()}
            case .redo:
                if self.inlineStarted {self.model?.redo()}
            case .tool(let index):
                if MarkTool.allCases.indices.contains(index - 1) {self.model?.tool = MarkTool.allCases[index - 1]}
            }
            return nil
        }
    }

    private func removeMonitor() {
        if let monitor {NSEvent.removeMonitor(monitor);self.monitor = nil}
    }

    private func finishSelection(_ selection: CaptureSelection) {
        guard !finished, !resolvingSelection else { return }
        resolvingSelection = true
        removeMonitor()
        // Hide overlays before taking an independent window capture so they can never enter the frame.
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        overlayViews.removeAll()
        if selection.windowID == nil {
            let result = FrozenCapture.crop(snapshot.frames, rect: selection.rect)
            finish(selection: selection.rect, image: result)
            return
        }
        let frames = snapshot.frames
        let capturer = windowCapturer
        Task { @MainActor [weak self] in
            let resolved = await CaptureImageResolver.resolve(selection: selection, frames: frames, windowCapturer: capturer)
            guard let self, !self.finished else { return }
            self.finish(selection: selection.rect, image: resolved?.image)
        }
    }

    private func finish(selection rect: NSRect?, image result: NSImage?) {
        guard !finished else { return }
        finished = true
        resolvingSelection = false
        removeMonitor()
        CaptureDebug.finish(selection: rect, output: result)
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        overlayViews.removeAll()
        completion?(result)
    }
}

final class FrozenOverlayWindow: NSWindow {
    var onCancel:(()->Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func keyDown(with event:NSEvent) {
        if event.keyCode == 53 {onCancel?()} else {super.keyDown(with:event)}
    }
    override func cancelOperation(_ sender:Any?) {onCancel?()}
}

private enum InlineHandle: CaseIterable {case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left}

final class FrozenOverlayView: NSView {
    private static let dragThreshold: CGFloat = 3
    private let frozen: FrozenFrame
    private let windows: [WindowCandidate]
    private let mainDisplayHeight: CGFloat
    private let mode: String
    private let inlineMode: Bool
    private let autoDetectWindows: Bool
    var onCapture: ((CaptureSelection) -> Void)?
    var onCancel: (() -> Void)?
    var onHoverActivated: (() -> Void)?
    var onInlineSelection: ((CaptureSelection) -> Void)?
    var onInlineSelectionChanged: ((NSRect) -> Void)?
    var onInlineIndependentCrop: ((NSRect, CGRect) -> Void)?
    var onInlineFinish: (() -> Void)?
    var onInlineCancel: (() -> Void)?
    private var start: NSPoint?
    private var current: NSPoint?
    private var isDraggingArea = false
    private var isSelectionLocked = false
    private var detectedHit: WindowHitResult?
    private var hoveredWindow: WindowHitResult?
    private var inlineSelection: NSRect?
    private var inlineModel: ShotModel?
    private var usesIndependentImage = false
    private var revisionSink: AnyCancellable?
    private var draft: Mark?
    private var resizeHandle: InlineHandle?
    private var dragStart: NSPoint?
    private var dragOriginal: NSRect?

    init(
        frame: FrozenFrame,
        windows: [WindowCandidate],
        mainDisplayHeight: CGFloat,
        mode: String,
        inlineMode: Bool = false,
        autoDetectWindows: Bool = true
    ) {
        self.frozen = frame
        self.windows = windows
        self.mainDisplayHeight = mainDisplayHeight
        self.mode = mode
        self.inlineMode = inlineMode
        self.autoDetectWindows = autoDetectWindows
        super.init(frame: NSRect(origin: .zero, size: frame.frame.size))
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func containsGlobalPoint(_ point: NSPoint) -> Bool {
        frozen.frame.contains(point)
    }

    func updateHover(globalAppKitPoint point: NSPoint) {
        guard !isSelectionLocked else { return }
        let local = NSPoint(x: point.x - frozen.frame.minX, y: frozen.frame.maxY - point.y)
        updateHover(localPoint: local)
    }

    func clearHover() {
        guard detectedHit != nil || hoveredWindow != nil else { return }
        detectedHit = nil
        hoveredWindow = nil
        needsDisplay = true
    }

    func lockSelection() {
        isSelectionLocked = true
        start = nil
        current = nil
        isDraggingArea = false
        clearHover()
    }

    func beginInlineAnnotation(model: ShotModel, selection: NSRect, usesIndependentImage: Bool) {
        inlineSelection = selection
        inlineModel = model
        self.usesIndependentImage = usesIndependentImage
        start = nil; current = nil; isDraggingArea = false; detectedHit = nil; hoveredWindow = nil
        revisionSink = model.$revision.sink { [weak self] _ in self?.needsDisplay = true }
        needsDisplay = true
    }

    func setUsesIndependentImage(_ flag: Bool) {
        usesIndependentImage = flag
        needsDisplay = true
    }

    private var dragRect: NSRect? {
        guard mode == "area", let start, let current else { return nil }
        return NSRect(x: min(start.x, current.x), y: min(start.y, current.y), width: abs(current.x - start.x), height: abs(current.y - start.y))
    }

    // Selected region in NSScreen global coordinates.
    private var dragGlobalRect: NSRect? {
        guard let rect = dragRect else { return nil }
        return WindowDetection.overlayViewRectToAppKitGlobal(rect, screenFrame: frozen.frame)
    }

    private func localRect(_ global: NSRect) -> NSRect {
        NSRect(x: global.minX - frozen.frame.minX, y: frozen.frame.maxY - global.maxY, width: global.width, height: global.height)
    }

    private func globalRect(_ local: NSRect) -> NSRect {
        NSRect(x: frozen.frame.minX + local.minX, y: frozen.frame.maxY - local.maxY, width: local.width, height: local.height)
    }

    private func clampedLocalPoint(_ point: NSPoint) -> NSPoint {
        NSPoint(x: min(max(point.x, 0), bounds.width), y: min(max(point.y, 0), bounds.height))
    }

    private func hitTest(at localPoint: NSPoint) -> WindowHitResult {
        let clamped = clampedLocalPoint(localPoint)
        let cgPoint = WindowDetection.overlayViewPointToCG(clamped, screenFrame: frozen.frame, mainDisplayHeight: mainDisplayHeight)
        return WindowDetection.hitTestFiltered(
            cgPoint: cgPoint,
            windows: windows,
            screenFrame: frozen.frame,
            mainDisplayHeight: mainDisplayHeight,
            scale: frozen.scale,
            imageSize: CGSize(width: frozen.cgImage.width, height: frozen.cgImage.height)
        )
    }

    private func updateHover(localPoint: NSPoint) {
        guard !isSelectionLocked else { return }
        if inlineMode, inlineSelection != nil { return }
        if mode == "window" {
            let hit = hitTest(at: localPoint)
            let next = hit.window != nil ? hit : nil
            onHoverActivated?()
            if next != hoveredWindow {
                hoveredWindow = next
                needsDisplay = true
            }
            return
        }
        guard mode == "area", autoDetectWindows, start == nil else { return }
        let hit = hitTest(at: localPoint)
        onHoverActivated?()
        if hit != detectedHit {
            detectedHit = hit
            needsDisplay = true
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Renderer.drawImage(frozen.image, in: bounds)
        if inlineMode {
            if inlineSelection != nil {drawInline()} else if mode == "window" {drawWindows()} else {drawArea()}
            return
        }
        if mode == "area" {drawArea()} else {drawWindows()}
    }

    private func drawArea() {
        if isDraggingArea, let rect = dragRect, rect.width >= 1, rect.height >= 1 {
            let r = rect.integral.intersection(bounds)
            let pixels = WindowDetection.overlayViewRectToImagePixels(
                r,
                scale: frozen.scale,
                imageSize: CGSize(width: frozen.cgImage.width, height: frozen.cgImage.height)
            )
            drawSelectionChrome(for: r, pixelSize: pixels.size)
            return
        }
        if autoDetectWindows, let hit = detectedHit, hit.viewRect.width >= 1, hit.viewRect.height >= 1 {
            drawSelectionChrome(for: hit.viewRect, pixelSize: hit.pixelRect.size)
            return
        }
        NSColor.black.withAlphaComponent(0.35).setFill()
        NSBezierPath(rect: bounds).fill()
    }

    private func drawSelectionChrome(for rect: NSRect, pixelSize: CGSize) {
        let r = rect.intersection(bounds)
        guard !r.isEmpty else { return }
        NSColor.black.withAlphaComponent(0.45).setFill()
        dim(around: r)
        let outerRect = strokeBounds(for: r)
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: outerRect); border.lineWidth = 2; border.stroke()
        let innerRect = outerRect.insetBy(dx: 1, dy: 1)
        if innerRect.width > 0, innerRect.height > 0 {
            NSColor.black.withAlphaComponent(0.6).setStroke()
            let inner = NSBezierPath(rect: innerRect); inner.lineWidth = 1; inner.stroke()
        }
        drawLabel("\(Int(pixelSize.width.rounded())) × \(Int(pixelSize.height.rounded()))", near: r)
    }

    private func strokeBounds(for rect: NSRect) -> NSRect {
        guard rect.width >= 4, rect.height >= 4 else { return rect }
        let minX = max(1, rect.minX)
        let minY = max(1, rect.minY)
        let maxX = min(bounds.width - 1, rect.maxX)
        let maxY = min(bounds.height - 1, rect.maxY)
        guard maxX > minX, maxY > minY else { return rect }
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func captureSelection(for hit: WindowHitResult) -> CaptureSelection {
        guard let window = hit.window else {
            return CaptureSelection(rect: hit.globalRect)
        }
        let unclipped = WindowDetection.cgRectToAppKitGlobal(window.bounds, mainDisplayHeight: mainDisplayHeight)
        return CaptureSelection(rect: hit.globalRect, windowID: window.id, unclippedWindowRect: unclipped)
    }

    private func drawInline() {
        guard let selection = inlineSelection else { return }
        let local = localRect(selection).intersection(bounds)
        guard !local.isEmpty else { return }
        NSColor.black.withAlphaComponent(0.5).setFill()
        dim(around: local)
        if let model = inlineModel {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: local).addClip()
            if usesIndependentImage, let image = model.image {
                Renderer.drawImage(image, in: local)
            }
            let context = NSGraphicsContext.current!.cgContext
            context.translateBy(x: local.minX, y: local.minY)
            let imgSize = model.image?.pixelSize ?? .zero
            let scaleX = imgSize.width > 0 ? local.width / imgSize.width : (1 / frozen.scale)
            let scaleY = imgSize.height > 0 ? local.height / imgSize.height : (1 / frozen.scale)
            context.scaleBy(x: scaleX, y: scaleY)
            for mark in model.marks {Renderer.drawMark(mark)}
            if let draft {Renderer.drawMark(draft)}
            NSGraphicsContext.restoreGraphicsState()
        }
        NSColor.systemBlue.setStroke()
        let border = NSBezierPath(rect: local); border.lineWidth = 2; border.stroke()
        if (inlineModel?.marks.isEmpty ?? true), mode == "area" {drawHandles(local)}
        let displayPixels = (usesIndependentImage ? inlineModel?.image?.pixelSize : nil)
            ?? CGSize(width: selection.width * frozen.scale, height: selection.height * frozen.scale)
        drawLabel("\(Int(displayPixels.width.rounded())) × \(Int(displayPixels.height.rounded()))", near: local, above: true)
    }

    private func dim(around rect: NSRect) {
        for region in [NSRect(x: 0, y: 0, width: bounds.width, height: rect.minY),
                       NSRect(x: 0, y: rect.maxY, width: bounds.width, height: bounds.height - rect.maxY),
                       NSRect(x: 0, y: rect.minY, width: rect.minX, height: rect.height),
                       NSRect(x: rect.maxX, y: rect.minY, width: bounds.width - rect.maxX, height: rect.height)] {
            if !region.isEmpty {NSBezierPath(rect: region).fill()}
        }
    }

    private func drawHandles(_ rect: NSRect) {
        let points = [NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.midX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY),
                      NSPoint(x: rect.maxX, y: rect.midY), NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: rect.midX, y: rect.maxY),
                      NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.midY)]
        NSColor.white.setFill(); NSColor.systemBlue.setStroke()
        for point in points {
            let handle = NSRect(x: point.x - 3.5, y: point.y - 3.5, width: 7, height: 7)
            NSBezierPath(rect: handle).fill()
            let border = NSBezierPath(rect: handle); border.lineWidth = 1; border.stroke()
        }
    }

    private func drawWindows() {
        NSColor.black.withAlphaComponent(0.32).setFill()
        NSBezierPath(rect: bounds).fill()
        guard let hit = hoveredWindow, let window = hit.window else { return }
        let rect = hit.viewRect.intersection(bounds)
        guard !rect.isEmpty else { return }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: rect).addClip()
        Renderer.drawImage(frozen.image, in: bounds)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.systemBlue.withAlphaComponent(0.16).setFill()
        NSBezierPath(rect: rect).fill()
        NSColor.systemBlue.setStroke()
        let border = NSBezierPath(rect: rect); border.lineWidth = 2.5; border.stroke()
        let title = window.title.isEmpty ? window.owner : "\(window.owner) — \(window.title)"
        drawLabel(title, near: rect)
    }

    private func drawLabel(_ text: String, near rect: NSRect, above: Bool = false) {
        guard !text.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white]
        let size = (text as NSString).size(withAttributes: attrs)
        var origin = above ? NSPoint(x: rect.minX + 8, y: rect.minY - size.height - 12) : NSPoint(x: rect.minX + 8, y: rect.maxY + 8)
        if above && origin.y < 4 {origin.y = rect.minY + 8}
        if !above && origin.y + size.height > bounds.height { origin.y = rect.maxY - size.height - 8 }
        if origin.y < 4 { origin.y = 4 }
        origin.x = min(max(4, origin.x), max(4, bounds.width - size.width - 12))
        let background = NSRect(x: origin.x - 6, y: origin.y - 4, width: min(size.width + 12, bounds.width - 8), height: size.height + 8)
        NSColor.black.withAlphaComponent(0.68).setFill()
        NSBezierPath(roundedRect: background, xRadius: 5, yRadius: 5).fill()
        (text as NSString).draw(at: origin, withAttributes: attrs)
    }

    private func submitInline(_ selection: CaptureSelection) {
        start = nil;current = nil;isDraggingArea = false
        onInlineSelection?(selection)
    }

    private func imagePoint(_ point: NSPoint) -> CGPoint {
        guard let selection = inlineSelection, let model = inlineModel else { return .zero }
        let local = localRect(selection).intersection(bounds)
        let size = model.image?.pixelSize ?? .zero
        guard local.width > 0, local.height > 0, size.width > 0, size.height > 0 else { return .zero }
        let x = ((point.x - local.minX) / local.width) * size.width
        let y = ((point.y - local.minY) / local.height) * size.height
        return CGPoint(x: min(size.width, max(0, x)), y: min(size.height, max(0, y)))
    }

    private func beginDraft(at point: NSPoint) {
        guard let model = inlineModel else { return }
        var mark = Mark(tool: model.tool, points: [imagePoint(point)], color: NSColor(model.color), width: model.lineWidth)
        if model.tool == .text {
            let alert = NSAlert(); alert.messageText = L("添加文字"); let field = NSTextField(string: ""); field.frame = NSRect(x: 0, y: 0, width: 300, height: 28); alert.accessoryView = field
            alert.addButton(withTitle: L("添加")); alert.addButton(withTitle: L("取消")); alert.window.initialFirstResponder = field
            alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2)
            if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty {mark.text = field.stringValue;model.add(mark)}
        } else if model.tool == .number {
            mark.text = "\(model.marks.filter {$0.tool == .number}.count + 1)";model.add(mark)
        } else {
            draft = mark;needsDisplay = true
        }
    }

    private func handle(at point: NSPoint, in rect: NSRect) -> InlineHandle? {
        guard rect.width >= 12, rect.height >= 12 else { return nil }
        let candidates: [(InlineHandle, NSPoint)] = [(.topLeft, NSPoint(x: rect.minX, y: rect.minY)), (.top, NSPoint(x: rect.midX, y: rect.minY)), (.topRight, NSPoint(x: rect.maxX, y: rect.minY)),
            (.right, NSPoint(x: rect.maxX, y: rect.midY)), (.bottomRight, NSPoint(x: rect.maxX, y: rect.maxY)), (.bottom, NSPoint(x: rect.midX, y: rect.maxY)),
            (.bottomLeft, NSPoint(x: rect.minX, y: rect.maxY)), (.left, NSPoint(x: rect.minX, y: rect.midY))]
        return candidates.first {abs(point.x - $0.1.x) <= 8 && abs(point.y - $0.1.y) <= 8}?.0
    }

    private func nearBorder(_ point: NSPoint, in rect: NSRect) -> Bool {
        let outer = rect.insetBy(dx: -8, dy: -8), inner = rect.insetBy(dx: 8, dy: 8)
        return outer.contains(point) && !inner.contains(point)
    }

    private func clampSelection(_ rect: NSRect) -> NSRect {
        let minSize: CGFloat = 3
        let minX = min(max(0, rect.minX), bounds.width - minSize)
        let maxX = max(minX + minSize, min(bounds.width, rect.maxX))
        let minY = min(max(0, rect.minY), bounds.height - minSize)
        let maxY = max(minY + minSize, min(bounds.height, rect.maxY))
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func inlineMouseDown(_ point: NSPoint, _ event: NSEvent) {
        guard let selection = inlineSelection else { return }
        let local = localRect(selection).intersection(bounds)
        if (inlineModel?.marks.isEmpty ?? false), mode == "area" {
            if let handle = handle(at: point, in: local) {
                resizeHandle = handle;dragStart = point;dragOriginal = selection;return
            }
            if nearBorder(point, in: local) {
                resizeHandle = nil;dragStart = point;dragOriginal = selection;return
            }
        }
        guard local.contains(point) else { return }
        if event.clickCount == 2 {onInlineFinish?();return}
        beginDraft(at: point)
    }

    private func inlineMouseDragged(_ point: NSPoint) {
        if let dragStart, let original = dragOriginal {
            let delta = CGSize(width: point.x - dragStart.x, height: point.y - dragStart.y)
            let local = localRect(original)
            var minX = local.minX, maxX = local.maxX, minY = local.minY, maxY = local.maxY
            if let resizeHandle {
                switch resizeHandle {
                case .topLeft: minX += delta.width; minY += delta.height
                case .top: minY += delta.height
                case .topRight: maxX += delta.width; minY += delta.height
                case .right: maxX += delta.width
                case .bottomRight: maxX += delta.width; maxY += delta.height
                case .bottom: maxY += delta.height
                case .bottomLeft: minX += delta.width; maxY += delta.height
                case .left: minX += delta.width
                }
            } else {
                minX += delta.width; maxX += delta.width; minY += delta.height; maxY += delta.height
            }
            usesIndependentImage = false
            inlineSelection = globalRect(clampSelection(NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)))
            needsDisplay = true
            return
        }
        guard var mark = draft else { return }
        let point = imagePoint(point)
        if mark.tool == .pen || mark.points.count == 1 {mark.points.append(point)} else {mark.points[mark.points.count - 1] = point}
        draft = mark;needsDisplay = true
    }

    private func inlineMouseUp() {
        if dragOriginal != nil {
            dragStart = nil;dragOriginal = nil;resizeHandle = nil
            if let selection = inlineSelection {onInlineSelectionChanged?(selection)}
            needsDisplay = true
            return
        }
        guard let mark = draft else { return }
        draft = nil
        if mark.tool == .crop {
            if let model = inlineModel, model.marks.isEmpty, let selection = inlineSelection {
                let imgSize = model.image?.pixelSize ?? .zero
                let scaleX = imgSize.width > 0 && selection.width > 0 ? imgSize.width / selection.width : frozen.scale
                let scaleY = imgSize.height > 0 && selection.height > 0 ? imgSize.height / selection.height : frozen.scale
                let rect = NSRect(x: selection.minX + mark.rect.minX / scaleX, y: selection.maxY - mark.rect.maxY / scaleY, width: mark.rect.width / scaleX, height: mark.rect.height / scaleY)
                if rect.width >= 3, rect.height >= 3 {
                    inlineSelection = rect
                    if usesIndependentImage {
                        onInlineIndependentCrop?(rect, mark.rect)
                    } else {
                        onInlineSelectionChanged?(rect)
                    }
                }
            }
        } else if mark.tool == .pen || mark.rect.width + mark.rect.height > 3 {
            inlineModel?.add(mark)
        }
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard !isSelectionLocked else { return }
        let point = clampedLocalPoint(convert(event.locationInWindow, from: nil))
        if inlineMode, inlineSelection != nil {
            inlineMouseDown(point, event)
            return
        }
        if mode == "window" {
            let hit = hitTest(at: point)
            guard hit.window != nil, hit.globalRect.width >= 1, hit.globalRect.height >= 1 else { return }
            let selection = captureSelection(for: hit)
            if inlineMode {submitInline(selection)} else {onCapture?(selection)}
            return
        }
        start = point
        current = point
        isDraggingArea = false
        if autoDetectWindows {
            detectedHit = hitTest(at: point)
            onHoverActivated?()
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard !isSelectionLocked else { return }
        let point = clampedLocalPoint(convert(event.locationInWindow, from: nil))
        if inlineMode, inlineSelection != nil {
            inlineMouseDragged(point)
            return
        }
        guard mode == "area", let start else { return }
        current = point
        if !isDraggingArea, hypot(point.x - start.x, point.y - start.y) >= Self.dragThreshold {
            isDraggingArea = true
            detectedHit = nil
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard !isSelectionLocked else { return }
        if inlineMode, inlineSelection != nil {
            inlineMouseUp()
            return
        }
        guard mode == "area", let start else { return }
        let point = clampedLocalPoint(convert(event.locationInWindow, from: nil))
        current = point
        let wasClick = !isDraggingArea && hypot(point.x - start.x, point.y - start.y) < Self.dragThreshold
        if wasClick {
            let hit = autoDetectWindows ? (detectedHit ?? hitTest(at: point)) : nil
            self.start = nil; self.current = nil; self.isDraggingArea = false
            if let hit, hit.globalRect.width >= 1, hit.globalRect.height >= 1 {
                let selection = captureSelection(for: hit)
                if inlineMode {submitInline(selection)} else {onCapture?(selection)}
            } else {
                needsDisplay = true
            }
            return
        }
        let rect = dragGlobalRect
        self.start = nil; self.current = nil; self.isDraggingArea = false
        if let rect, rect.width >= Self.dragThreshold, rect.height >= Self.dragThreshold {
            let selection = CaptureSelection(rect: rect)
            if inlineMode {submitInline(selection)} else {onCapture?(selection)}
            return
        }
        if autoDetectWindows {
            detectedHit = hitTest(at: point)
            onHoverActivated?()
        }
        needsDisplay = true
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(localPoint: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(localPoint: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        guard !isSelectionLocked else { return }
        if inlineMode, inlineSelection != nil { return }
        guard start == nil else { return }
        clearHover()
    }

    override func rightMouseDown(with event: NSEvent) {
        if inlineMode {onInlineCancel?()} else {onCancel?()}
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            if inlineMode {onInlineCancel?()} else {onCancel?()}
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender:Any?) {
        if inlineMode {onInlineCancel?()} else {onCancel?()}
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: mode == "window" && !inlineMode ? .pointingHand : .crosshair)
    }
}
