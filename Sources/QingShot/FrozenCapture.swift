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

enum CapturePurpose {
    case screenshot
    case recording
}

// Keeps the frozen frames on screen while the user picks a region or window.
@MainActor final class FrozenCaptureSession {
    private let snapshot: FrozenCapture.Snapshot
    private let mode: String
    private let purpose: CapturePurpose
    private let autoDetectWindows: Bool
    private let windowCapturer: (any WindowImageCapturing)?
    private let completion: ((NSImage?) -> Void)?
    private let regionCompletion: ((NSRect, NSImage?) -> Void)?
    private let recordingSelectionCompletion: ((CaptureSelection?, FrozenFrame?) -> Void)?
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
        self.purpose = .screenshot
        self.autoDetectWindows = autoDetectWindows
        self.windowCapturer = windowCapturer ?? SCWindowCapturer(scWindows: snapshot.scWindows)
        self.completion = completion
        self.regionCompletion = nil
        self.recordingSelectionCompletion = nil
        self.onInlineEnd = nil
        self.model = nil
    }

    init(snapshot: FrozenCapture.Snapshot, autoDetectWindows: Bool = WindowDetection.isEnabled(), onRegionSelected: @escaping (NSRect, NSImage?) -> Void) {
        self.snapshot = snapshot
        self.mode = "area"
        self.purpose = .screenshot
        self.autoDetectWindows = autoDetectWindows
        self.windowCapturer = nil
        self.completion = nil
        self.regionCompletion = onRegionSelected
        self.recordingSelectionCompletion = nil
        self.onInlineEnd = nil
        self.model = nil
    }

    init(
        snapshot: FrozenCapture.Snapshot,
        purpose: CapturePurpose,
        mode: String = "area",
        autoDetectWindows: Bool = WindowDetection.isEnabled(),
        onRecordingSelection: @escaping (CaptureSelection?, FrozenFrame?) -> Void
    ) {
        self.snapshot = snapshot
        self.mode = mode
        self.purpose = purpose
        self.autoDetectWindows = autoDetectWindows
        self.windowCapturer = nil
        self.completion = nil
        self.regionCompletion = nil
        self.recordingSelectionCompletion = onRecordingSelection
        self.onInlineEnd = nil
        self.model = nil
    }

    init(snapshot: FrozenCapture.Snapshot, mode: String, model: ShotModel, autoDetectWindows: Bool = WindowDetection.isEnabled(), windowCapturer: (any WindowImageCapturing)? = nil, onInlineEnd: @escaping (Bool) -> Void) {
        self.snapshot = snapshot
        self.mode = mode
        self.purpose = .screenshot
        self.autoDetectWindows = autoDetectWindows
        self.windowCapturer = windowCapturer ?? SCWindowCapturer(scWindows: snapshot.scWindows)
        self.completion = nil
        self.regionCompletion = nil
        self.recordingSelectionCompletion = nil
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
                purpose: purpose,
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
                view.onCapture = { [weak self] selection in self?.finishSelection(selection, frame: frame) }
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

    private func toolbarSize(for selection: NSRect, screen: NSScreen?) -> CGSize {
        let maxW = max(320, (screen?.frame.width ?? 930) - 16)
        let singleRow = selection.width >= 820 && maxW >= 916
        if singleRow {
            return CGSize(width: min(916, maxW), height: 42)
        }
        return CGSize(width: min(528, maxW), height: 78)
    }

    private func showToolbar(selection: NSRect) {
        guard let model else { return }
        let center = NSPoint(x: selection.midX, y: selection.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(center) } ?? NSScreen.main
        let size = toolbarSize(for: selection, screen: screen)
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
        let size = toolbarSize(for: selection, screen: screen)
        let frame = InlineToolbarLayout.frame(selection: selection, size: size, screen: screen.frame, gap: 12)
        toolbar.setFrame(frame, display: true)
    }

    private func installMonitor() {
        removeMonitor()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = event.window,
                  self.windows.contains(where: { $0 === window }) || window === self.toolbar,
                  CaptureKeyRouter.isTextInput(window) == false else { return event }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            // Unmodified 'C' copies the hovered pixel hex color before inline editing starts.
            if !self.inlineStarted, flags.isEmpty, event.keyCode == 8 {
                if let view = self.overlayViews.first(where: { $0.hasCursor }) ?? self.overlayViews.first,
                   view.copyCurrentPixelHex() != nil {
                    return nil
                }
            }
            guard let action = CaptureKeyRouter.action(event) else { return event }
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

    private func finishSelection(_ selection: CaptureSelection, frame: FrozenFrame? = nil) {
        guard !finished, !resolvingSelection else { return }
        if let recordingSelectionCompletion {
            finished = true
            resolvingSelection = false
            removeMonitor()
            windows.forEach { $0.orderOut(nil) }
            windows.removeAll()
            overlayViews.removeAll()
            recordingSelectionCompletion(selection, frame)
            return
        }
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
        if let recordingSelectionCompletion {
            recordingSelectionCompletion(nil, nil)
        } else if let regionCompletion {
            if let rect { regionCompletion(rect, result) }
            else { regionCompletion(.zero, nil) }
        } else {
            completion?(result)
        }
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

private enum SelectionChromeStyle {
    static let accent = NSColor(hex: 0x34D1B2)
    static let outerHalo = NSColor.black.withAlphaComponent(0.45)
    static let dimIdle = NSColor(hex: 0x05080C, alpha: 0.46)
    static let dimWindow = NSColor(hex: 0x05080C, alpha: 0.54)
    static let dimDrag = NSColor(hex: 0x05080C, alpha: 0.54)
    static let dimInline = NSColor(hex: 0x05080C, alpha: 0.60)
    static let windowTint = NSColor(hex: 0x34D1B2, alpha: 0.06)
    static let crosshair = NSColor(hex: 0x34D1B2, alpha: 0.28)
    static let hudFill = NSColor(hex: 0x16181D, alpha: 0.88)
    static let hudBorder = NSColor.white.withAlphaComponent(0.14)
    static let hudSeparator = NSColor.white.withAlphaComponent(0.18)
    static let hudPrimary = NSColor(hex: 0xF2F4F8)
    static let hudSecondary = NSColor(hex: 0x9CA3AF)
    static let keycapFill = NSColor.white.withAlphaComponent(0.11)
    static let keycapBorder = NSColor.white.withAlphaComponent(0.16)
    static let handleDiameter: CGFloat = 9
    static let loupeSize = CGSize(width: 136, height: 126)
    static let loupePreviewHeight: CGFloat = 86
}

private enum InlineHandle: CaseIterable {case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left}

final class FrozenOverlayView: NSView {
    private static let dragThreshold: CGFloat = 3
    private let frozen: FrozenFrame
    private let windows: [WindowCandidate]
    private let mainDisplayHeight: CGFloat
    private let mode: String
    private let purpose: CapturePurpose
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
    private var cursorPoint: NSPoint?
    private var lastLoupeFrame: NSRect = .null
    private var copiedHexNotice: String?
    private var copiedHexClearWork: DispatchWorkItem?
    private var isDraggingArea = false
    private var lockSquare = false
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

    var hasCursor: Bool { cursorPoint != nil }

    init(
        frame: FrozenFrame,
        windows: [WindowCandidate],
        mainDisplayHeight: CGFloat,
        mode: String,
        purpose: CapturePurpose = .screenshot,
        inlineMode: Bool = false,
        autoDetectWindows: Bool = true
    ) {
        self.frozen = frame
        self.windows = windows
        self.mainDisplayHeight = mainDisplayHeight
        self.mode = mode
        self.purpose = purpose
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
        let hadState = detectedHit != nil || hoveredWindow != nil || cursorPoint != nil
        guard hadState else { return }
        detectedHit = nil
        hoveredWindow = nil
        cursorPoint = nil
        lastLoupeFrame = .null
        needsDisplay = true
    }

    func lockSelection() {
        isSelectionLocked = true
        start = nil
        current = nil
        cursorPoint = nil
        lastLoupeFrame = .null
        isDraggingArea = false
        clearHover()
    }

    func beginInlineAnnotation(model: ShotModel, selection: NSRect, usesIndependentImage: Bool) {
        inlineSelection = selection
        inlineModel = model
        self.usesIndependentImage = usesIndependentImage
        start = nil; current = nil; cursorPoint = nil; lastLoupeFrame = .null
        isDraggingArea = false; detectedHit = nil; hoveredWindow = nil
        revisionSink = model.$revision.sink { [weak self] _ in self?.needsDisplay = true }
        needsDisplay = true
    }

    func setUsesIndependentImage(_ flag: Bool) {
        usesIndependentImage = flag
        needsDisplay = true
    }

    @discardableResult
    func copyCurrentPixelHex() -> String? {
        guard inlineSelection == nil, let pt = cursorPoint else { return nil }
        guard let sample = samplePixel(at: pt) else { return nil }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sample.hex, forType: .string)
        copiedHexNotice = sample.hex
        copiedHexClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.copiedHexNotice = nil
            if !self.lastLoupeFrame.isNull {
                self.setNeedsDisplay(self.lastLoupeFrame.insetBy(dx: -10, dy: -10))
            } else {
                self.needsDisplay = true
            }
        }
        copiedHexClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: work)
        if !lastLoupeFrame.isNull {
            setNeedsDisplay(lastLoupeFrame.insetBy(dx: -10, dy: -10))
        } else {
            needsDisplay = true
        }
        return sample.hex
    }

    private var dragRect: NSRect? {
        guard mode == "area", let start, let current else { return nil }
        if lockSquare {
            let dx = current.x - start.x
            let dy = current.y - start.y
            let side = max(abs(dx), abs(dy))
            let endX = start.x + (dx >= 0 ? side : -side)
            let endY = start.y + (dy >= 0 ? side : -side)
            return NSRect(x: min(start.x, endX), y: min(start.y, endY), width: abs(endX - start.x), height: abs(endY - start.y)).intersection(bounds)
        }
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
        let clamped = clampedLocalPoint(localPoint)
        let hadCursor = cursorPoint != nil
        cursorPoint = clamped
        onHoverActivated?()

        if mode == "window" {
            let hit = hitTest(at: clamped)
            let next = hit.window != nil ? hit : nil
            if next != hoveredWindow || !hadCursor {
                hoveredWindow = next
                needsDisplay = true
            }
            return
        }
        guard mode == "area", start == nil else { return }
        let newLoupe = loupeRect(for: clamped)
        if autoDetectWindows {
            let hit = hitTest(at: clamped)
            if hit != detectedHit || !hadCursor {
                detectedHit = hit
                lastLoupeFrame = newLoupe
                needsDisplay = true
                return
            }
        } else if !hadCursor {
            lastLoupeFrame = newLoupe
            needsDisplay = true
            return
        }
        // Only the loupe moved: redraw only the union of old & new loupe bounds for 120Hz smoothness.
        let dirty = lastLoupeFrame.isNull ? newLoupe : lastLoupeFrame.union(newLoupe)
        lastLoupeFrame = newLoupe
        setNeedsDisplay(dirty.insetBy(dx: -10, dy: -10))
    }

    override func draw(_ dirtyRect: NSRect) {
        Renderer.drawImage(frozen.image, in: bounds)
        if inlineMode {
            if inlineSelection != nil { drawInline() } else if mode == "window" { drawWindows() } else { drawArea() }
            return
        }
        if mode == "area" { drawArea() } else { drawWindows() }
        if RecordingOverlayBannerStyle.shouldDrawRecordingBorder(purpose: purpose) {
            Self.drawRecordingScreenBorder(in: bounds)
        }
        if RecordingOverlayBannerStyle.shouldShowTopBanner(purpose: purpose) {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            Self.drawRecordingTopBanner(in: bounds, mode: mode, isDark: isDark)
        }
    }

    static func drawRecordingScreenBorder(in bounds: NSRect) {
        let insetRect = bounds.insetBy(dx: 1, dy: 1)
        guard insetRect.width > 2, insetRect.height > 2 else { return }
        NSGraphicsContext.saveGraphicsState()
        NSColor(hex: 0xE5484D, alpha: 0.72).setStroke()
        let border = NSBezierPath(rect: insetRect)
        border.lineWidth = 2.0
        border.stroke()
        NSGraphicsContext.restoreGraphicsState()
    }

    static func drawRecordingTopBanner(in bounds: NSRect, mode: String, isDark: Bool) {
        let text = RecordingOverlayBannerStyle.topBannerText(mode: mode)
        let textColor = isDark ? NSColor(hex: 0xF2F4F8) : NSColor(hex: 0x14161A)
        let fillColor = isDark
            ? NSColor(hex: 0x222429, alpha: 0.88)
            : NSColor(hex: 0xFCFCFD, alpha: 0.90)
        let strokeColor = isDark
            ? NSColor(hex: 0xE5484D, alpha: 0.55)
            : NSColor(hex: 0xE5484D, alpha: 0.45)

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: textColor
        ]
        let textSize = (text as NSString).size(withAttributes: attrs)
        let dotDiameter: CGFloat = 10
        let haloDiameter: CGFloat = 18
        let padLeft: CGFloat = 14
        let padRight: CGFloat = 18
        let gap: CGFloat = 9
        let pillH: CGFloat = 42
        let pillW = min(bounds.width - 32, padLeft + haloDiameter + gap + textSize.width + padRight)
        let pillRect = NSRect(
            x: ((bounds.width - pillW) / 2).rounded(),
            y: min(44, max(20, bounds.height * 0.045)),
            width: pillW,
            height: pillH
        )

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(isDark ? 0.45 : 0.22)
        shadow.shadowBlurRadius = 16
        shadow.shadowOffset = NSSize(width: 0, height: -5)
        shadow.set()

        let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2, yRadius: pillH / 2)
        fillColor.setFill()
        pillPath.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        strokeColor.setStroke()
        pillPath.lineWidth = 1.0
        pillPath.stroke()

        // Prominent recording red dot + soft outer halo
        let dotCenterX = pillRect.minX + padLeft + haloDiameter / 2
        let dotCenterY = pillRect.midY
        NSColor(hex: 0xE5484D, alpha: 0.24).setFill()
        NSBezierPath(ovalIn: NSRect(
            x: dotCenterX - haloDiameter / 2,
            y: dotCenterY - haloDiameter / 2,
            width: haloDiameter,
            height: haloDiameter
        )).fill()
        NSColor(hex: 0xE5484D).setFill()
        NSBezierPath(ovalIn: NSRect(
            x: dotCenterX - dotDiameter / 2,
            y: dotCenterY - dotDiameter / 2,
            width: dotDiameter,
            height: dotDiameter
        )).fill()

        let textX = pillRect.minX + padLeft + haloDiameter + gap
        let textY = pillRect.midY - textSize.height / 2
        let maxTextW = max(20, pillRect.maxX - textX - padRight + 4)
        (text as NSString).draw(
            in: NSRect(x: textX, y: textY, width: maxTextW, height: textSize.height + 2),
            withAttributes: attrs
        )
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawArea() {
        if isDraggingArea, let rect = dragRect, rect.width >= 1, rect.height >= 1 {
            let r = rect.integral.intersection(bounds)
            let pixels = WindowDetection.overlayViewRectToImagePixels(
                r,
                scale: frozen.scale,
                imageSize: CGSize(width: frozen.cgImage.width, height: frozen.cgImage.height)
            )
            drawDragChrome(for: r, pixelSize: pixels.size)
            if let cursor = cursorPoint {
                drawLoupe(at: cursor)
            }
            if purpose == .recording {
                drawBottomHint(items: [
                    (L("松开"), L("确认录制区域")),
                    ("⇧", L("锁定正方形")),
                    ("Esc", L("取消"))
                ])
            } else {
                drawBottomHint(items: [
                    (L("松开"), L("进入编辑")),
                    ("⇧", L("锁定正方形")),
                    ("C", L("复制色值")),
                    ("Esc", L("取消"))
                ])
            }
            return
        }
        if autoDetectWindows, let hit = detectedHit, hit.viewRect.width >= 1, hit.viewRect.height >= 1 {
            drawWindowDetectChrome(for: hit)
            if let cursor = cursorPoint {
                drawLoupe(at: cursor)
            }
            if purpose == .recording {
                drawBottomHint(items: [
                    (L("拖动"), L("选择录制区域")),
                    (L("单击"), L("窗口")),
                    (L("双击"), L("录制整屏")),
                    ("Esc", L("取消"))
                ])
            } else {
                drawBottomHint(items: [
                    (L("单击"), L("截取当前窗口")),
                    (L("拖动"), L("自由框选")),
                    ("C", L("复制色值")),
                    ("Esc", L("取消"))
                ])
            }
            return
        }
        SelectionChromeStyle.dimIdle.setFill()
        NSBezierPath(rect: bounds).fill()
        if let cursor = cursorPoint {
            drawCrosshairs(at: cursor)
            drawLoupe(at: cursor)
        }
        if RecordingOverlayBannerStyle.shouldAlwaysShowBottomHint(purpose: purpose) {
            drawBottomHint(items: [
                (L("拖动"), L("选择录制区域")),
                (L("单击"), L("窗口")),
                (L("双击"), L("录制整屏")),
                ("Esc", L("取消"))
            ])
        } else if cursorPoint != nil {
            drawBottomHint(items: [
                (L("拖动"), L("自由框选")),
                ("C", L("复制色值")),
                ("Esc", L("取消"))
            ])
        }
    }

    private func drawWindowDetectChrome(for hit: WindowHitResult) {
        let r = hit.viewRect.intersection(bounds)
        guard !r.isEmpty else { return }
        SelectionChromeStyle.dimWindow.setFill()
        dim(around: r)
        SelectionChromeStyle.windowTint.setFill()
        NSBezierPath(rect: r).fill()
        drawCeladonBorder(around: r, lineWidth: 1.75)

        let dimText = "\(Int(hit.pixelRect.width.rounded())) × \(Int(hit.pixelRect.height.rounded())) px"
        if let window = hit.window {
            let rawTitle = window.title.isEmpty ? window.owner : "\(window.owner) — \(window.title)"
            let title = rawTitle.count > 36 ? String(rawTitle.prefix(35)) + "…" : rawTitle
            drawBadge(leading: title, trailing: dimText, near: r, above: true, showWindowIcon: true)
        } else {
            drawBadge(leading: dimText, trailing: purpose == .recording ? L("双击录制整屏") : L("全屏"), near: r, above: true, accentLeading: true)
        }
    }

    private func drawDragChrome(for rect: NSRect, pixelSize: CGSize) {
        let r = rect.intersection(bounds)
        guard !r.isEmpty else { return }
        SelectionChromeStyle.dimDrag.setFill()
        dim(around: r)
        if let cursor = cursorPoint {
            drawCrosshairs(at: cursor)
        }
        drawCeladonBorder(around: r, lineWidth: 1.5)
        drawHandles(r)
        let dimText = "\(Int(pixelSize.width.rounded())) × \(Int(pixelSize.height.rounded())) px"
        let scaleText = frozen.scale >= 1.5 ? "\(Int(frozen.scale.rounded()))× Retina" : "1×"
        drawBadge(leading: dimText, trailing: scaleText, near: r, above: true, accentLeading: true)
    }

    private func drawCeladonBorder(around rect: NSRect, lineWidth: CGFloat) {
        let outer = strokeBounds(for: rect)
        SelectionChromeStyle.outerHalo.setStroke()
        let halo = NSBezierPath(rect: outer.insetBy(dx: -0.75, dy: -0.75))
        halo.lineWidth = lineWidth + 1.5
        halo.stroke()

        SelectionChromeStyle.accent.setStroke()
        let border = NSBezierPath(rect: outer)
        border.lineWidth = lineWidth
        border.stroke()
    }

    private func drawCrosshairs(at point: NSPoint) {
        SelectionChromeStyle.crosshair.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 0.75
        path.move(to: NSPoint(x: 0, y: point.y + 0.5))
        path.line(to: NSPoint(x: bounds.width, y: point.y + 0.5))
        path.move(to: NSPoint(x: point.x + 0.5, y: 0))
        path.line(to: NSPoint(x: point.x + 0.5, y: bounds.height))
        path.stroke()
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
        SelectionChromeStyle.dimInline.setFill()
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
            for mark in model.marks { Renderer.drawMark(mark) }
            if let draft { Renderer.drawMark(draft) }
            if let wm = model.activeWatermarkSettings, imgSize.width > 0, imgSize.height > 0 {
                WatermarkRenderer.draw(
                    in: CGRect(origin: .zero, size: imgSize),
                    settings: wm,
                    logo: model.watermarkStore.cachedLogo,
                    samplingImage: model.image
                )
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        drawCeladonBorder(around: local, lineWidth: 1.5)
        if (inlineModel?.marks.isEmpty ?? true), mode == "area" { drawHandles(local) }
        let displayPixels = (usesIndependentImage ? inlineModel?.image?.pixelSize : nil)
            ?? CGSize(width: selection.width * frozen.scale, height: selection.height * frozen.scale)
        let dimText = "\(Int(displayPixels.width.rounded())) × \(Int(displayPixels.height.rounded())) px"
        drawBadge(leading: dimText, trailing: L("就地标注 B 模式"), near: local, above: true, accentLeading: true)
        drawBottomHint(items: [
            ("1–9", L("切换工具")),
            ("⌘Z", L("撤销")),
            (L("双击选区 / ⏎"), L("复制并结束")),
            ("Esc", L("取消"))
        ])
    }

    private func dim(around rect: NSRect) {
        for region in [NSRect(x: 0, y: 0, width: bounds.width, height: rect.minY),
                       NSRect(x: 0, y: rect.maxY, width: bounds.width, height: bounds.height - rect.maxY),
                       NSRect(x: 0, y: rect.minY, width: rect.minX, height: rect.height),
                       NSRect(x: rect.maxX, y: rect.minY, width: bounds.width - rect.maxX, height: rect.height)] {
            if !region.isEmpty { NSBezierPath(rect: region).fill() }
        }
    }

    private func drawHandles(_ rect: NSRect) {
        let d = SelectionChromeStyle.handleDiameter
        let r = d / 2
        let points = [
            NSPoint(x: rect.minX, y: rect.minY), NSPoint(x: rect.midX, y: rect.minY), NSPoint(x: rect.maxX, y: rect.minY),
            NSPoint(x: rect.maxX, y: rect.midY), NSPoint(x: rect.maxX, y: rect.maxY), NSPoint(x: rect.midX, y: rect.maxY),
            NSPoint(x: rect.minX, y: rect.maxY), NSPoint(x: rect.minX, y: rect.midY)
        ]
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.set()
        for point in points {
            let circleRect = NSRect(x: point.x - r, y: point.y - r, width: d, height: d)
            let oval = NSBezierPath(ovalIn: circleRect)
            NSColor.white.setFill()
            oval.fill()
            SelectionChromeStyle.accent.setStroke()
            oval.lineWidth = 1.8
            oval.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawWindows() {
        SelectionChromeStyle.dimWindow.setFill()
        NSBezierPath(rect: bounds).fill()
        if let hit = hoveredWindow, let window = hit.window {
            let rect = hit.viewRect.intersection(bounds)
            if !rect.isEmpty {
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: rect).addClip()
                Renderer.drawImage(frozen.image, in: bounds)
                NSGraphicsContext.restoreGraphicsState()
                SelectionChromeStyle.windowTint.setFill()
                NSBezierPath(rect: rect).fill()
                drawCeladonBorder(around: rect, lineWidth: 1.75)
                let rawTitle = window.title.isEmpty ? window.owner : "\(window.owner) — \(window.title)"
                let title = rawTitle.count > 36 ? String(rawTitle.prefix(35)) + "…" : rawTitle
                let dimText = "\(Int(hit.pixelRect.width.rounded())) × \(Int(hit.pixelRect.height.rounded())) px"
                drawBadge(leading: title, trailing: dimText, near: rect, above: true, showWindowIcon: true)
            }
        }
        if RecordingOverlayBannerStyle.shouldAlwaysShowBottomHint(purpose: purpose) {
            drawBottomHint(items: [
                (L("单击"), L("选择录制窗口")),
                ("Esc", L("取消"))
            ])
        } else if cursorPoint != nil {
            drawBottomHint(items: [
                (L("单击"), L("截取当前窗口")),
                ("Esc", L("取消"))
            ])
        }
    }

    // MARK: - Frosted HUD Badges, Loupe & Hint Pill

    private func drawBadge(
        leading: String,
        trailing: String? = nil,
        near rect: NSRect,
        above: Bool = true,
        accentLeading: Bool = false,
        showWindowIcon: Bool = false
    ) {
        guard !leading.isEmpty else { return }
        let leadingFont = accentLeading
            ? NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
            : NSFont.systemFont(ofSize: 11.5, weight: .medium)
        let trailingFont = accentLeading
            ? NSFont.systemFont(ofSize: 11, weight: .regular)
            : NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold)
        let leadingAttrs: [NSAttributedString.Key: Any] = [
            .font: leadingFont,
            .foregroundColor: accentLeading ? SelectionChromeStyle.accent : SelectionChromeStyle.hudPrimary
        ]
        let trailingAttrs: [NSAttributedString.Key: Any] = [
            .font: trailingFont,
            .foregroundColor: accentLeading ? SelectionChromeStyle.hudSecondary : SelectionChromeStyle.accent
        ]

        let iconW: CGFloat = showWindowIcon ? 18 : 0
        let lSize = (leading as NSString).size(withAttributes: leadingAttrs)
        let tSize = trailing.map { ($0 as NSString).size(withAttributes: trailingAttrs) } ?? .zero
        let divW: CGFloat = trailing != nil ? 13 : 0
        let padX: CGFloat = 10
        let padY: CGFloat = 5
        let pillW = min(bounds.width - 16, padX * 2 + iconW + lSize.width + divW + tSize.width)
        let pillH = max(lSize.height, tSize.height) + padY * 2

        var x = rect.minX
        var y = above ? (rect.minY - pillH - 8) : (rect.maxY + 8)
        if above && y < 8 { y = rect.minY + 10; x = rect.minX + 10 }
        if !above && y + pillH > bounds.height - 8 { y = rect.maxY - pillH - 10 }
        x = min(max(8, x), max(8, bounds.width - pillW - 8))
        y = max(8, y)

        let pillRect = NSRect(x: x, y: y, width: pillW, height: pillH)
        drawFrostedPill(in: pillRect, cornerRadius: 7)

        var cursorX = pillRect.minX + padX
        if showWindowIcon {
            let iconRect = NSRect(x: cursorX, y: pillRect.midY - 5, width: 12, height: 10)
            let winPath = NSBezierPath(roundedRect: iconRect, xRadius: 2, yRadius: 2)
            SelectionChromeStyle.hudPrimary.withAlphaComponent(0.85).setStroke()
            winPath.lineWidth = 1.1
            winPath.stroke()
            let bar = NSBezierPath()
            bar.move(to: NSPoint(x: iconRect.minX + 0.5, y: iconRect.minY + 3))
            bar.line(to: NSPoint(x: iconRect.maxX - 0.5, y: iconRect.minY + 3))
            bar.lineWidth = 1
            bar.stroke()
            cursorX += iconW
        }

        (leading as NSString).draw(at: NSPoint(x: cursorX, y: pillRect.midY - lSize.height / 2), withAttributes: leadingAttrs)
        cursorX += lSize.width

        if let trailing {
            let sepX = cursorX + 6
            SelectionChromeStyle.hudSeparator.setFill()
            NSBezierPath(rect: NSRect(x: sepX, y: pillRect.midY - 5.5, width: 1, height: 11)).fill()
            cursorX += divW
            (trailing as NSString).draw(at: NSPoint(x: cursorX, y: pillRect.midY - tSize.height / 2), withAttributes: trailingAttrs)
        }
    }

    private func drawFrostedPill(in rect: NSRect, cornerRadius: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 10
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.set()
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)
        SelectionChromeStyle.hudFill.setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        SelectionChromeStyle.hudBorder.setStroke()
        let border = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: cornerRadius, yRadius: cornerRadius)
        border.lineWidth = 0.75
        border.stroke()
    }

    private func loupeRect(for cursor: NSPoint) -> NSRect {
        let size = SelectionChromeStyle.loupeSize
        var x = cursor.x + 20
        var y = cursor.y + 20
        if x + size.width > bounds.width - 12 { x = cursor.x - size.width - 20 }
        if y + size.height > bounds.height - 68 { y = cursor.y - size.height - 20 }
        x = min(max(12, x), max(12, bounds.width - size.width - 12))
        y = min(max(12, y), max(12, bounds.height - size.height - 12))
        return NSRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height)
    }

    private func samplePixel(at localPoint: NSPoint) -> (px: Int, py: Int, color: NSColor, hex: String)? {
        let maxX = max(0, frozen.cgImage.width - 1)
        let maxY = max(0, frozen.cgImage.height - 1)
        let px = min(max(0, Int((localPoint.x * frozen.scale).rounded(.down))), maxX)
        let py = min(max(0, Int((localPoint.y * frozen.scale).rounded(.down))), maxY)
        guard let crop = frozen.cgImage.cropping(to: CGRect(x: px, y: py, width: 1, height: 1)) else { return nil }
        var rgba: [UInt8] = [0, 0, 0, 255]
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &rgba,
            width: 1,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(crop, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let r = Int(rgba[0]), g = Int(rgba[1]), b = Int(rgba[2])
        let color = NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
        let hex = String(format: "#%02X%02X%02X", r, g, b)
        return (px, py, color, hex)
    }

    private func drawLoupe(at cursor: NSPoint) {
        guard let sample = samplePixel(at: cursor) else { return }
        let frame = loupeRect(for: cursor)
        lastLoupeFrame = frame

        drawFrostedPill(in: frame, cornerRadius: 10)

        let previewRect = NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: SelectionChromeStyle.loupePreviewHeight)
        let cols = 15
        let rows = 9
        let halfC = cols / 2
        let halfR = rows / 2

        NSGraphicsContext.saveGraphicsState()
        let clipPath = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: 9.5, yRadius: 9.5)
        clipPath.addClip()

        // Pixel-sharp zoomed crop from frozen CGImage
        let cellW = previewRect.width / CGFloat(cols)
        let cellH = previewRect.height / CGFloat(rows)
        let srcX = sample.px - halfC
        let srcY = sample.py - halfR
        let imgBounds = CGRect(x: 0, y: 0, width: frozen.cgImage.width, height: frozen.cgImage.height)
        let reqRect = CGRect(x: srcX, y: srcY, width: cols, height: rows)
        let validRect = reqRect.intersection(imgBounds)

        NSColor(hex: 0x0D0F13).setFill()
        NSBezierPath(rect: previewRect).fill()

        if !validRect.isEmpty, let cropped = frozen.cgImage.cropping(to: validRect) {
            let ctx = NSGraphicsContext.current!.cgContext
            ctx.saveGState()
            ctx.interpolationQuality = .none
            let dx = (validRect.minX - CGFloat(srcX)) * cellW
            let dy = (validRect.minY - CGFloat(srcY)) * cellH
            let dw = validRect.width * cellW
            let dh = validRect.height * cellH
            // Flip locally for CGContext.draw since view is flipped
            let dest = CGRect(x: previewRect.minX + dx, y: previewRect.minY + dy, width: dw, height: dh)
            ctx.translateBy(x: dest.minX, y: dest.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(cropped, in: CGRect(origin: .zero, size: dest.size))
            ctx.restoreGState()
        }

        // Subtle pixel grid
        NSColor.white.withAlphaComponent(0.08).setStroke()
        let grid = NSBezierPath()
        grid.lineWidth = 0.5
        for c in 1..<cols {
            let x = previewRect.minX + CGFloat(c) * cellW
            grid.move(to: NSPoint(x: x, y: previewRect.minY))
            grid.line(to: NSPoint(x: x, y: previewRect.maxY))
        }
        for r in 1..<rows {
            let y = previewRect.minY + CGFloat(r) * cellH
            grid.move(to: NSPoint(x: previewRect.minX, y: y))
            grid.line(to: NSPoint(x: previewRect.maxX, y: y))
        }
        grid.stroke()

        // Center target pixel highlight
        let centerRect = NSRect(
            x: previewRect.minX + CGFloat(halfC) * cellW,
            y: previewRect.minY + CGFloat(halfR) * cellH,
            width: cellW,
            height: cellH
        )
        SelectionChromeStyle.accent.setStroke()
        let targetBox = NSBezierPath(rect: centerRect.insetBy(dx: 0.5, dy: 0.5))
        targetBox.lineWidth = 1.5
        targetBox.stroke()

        // Footer divider
        SelectionChromeStyle.hudBorder.setFill()
        NSBezierPath(rect: NSRect(x: frame.minX, y: previewRect.maxY, width: frame.width, height: 0.5)).fill()

        // Footer coordinates & hex
        let coordAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: SelectionChromeStyle.hudPrimary
        ]
        let coordText = "X:\(sample.px) Y:\(sample.py)"
        (coordText as NSString).draw(at: NSPoint(x: frame.minX + 10, y: previewRect.maxY + 6), withAttributes: coordAttrs)

        let swatchRect = NSRect(x: frame.minX + 10, y: previewRect.maxY + 23, width: 9, height: 9)
        sample.color.setFill()
        NSBezierPath(roundedRect: swatchRect, xRadius: 2, yRadius: 2).fill()
        NSColor.white.withAlphaComponent(0.35).setStroke()
        let swBorder = NSBezierPath(roundedRect: swatchRect, xRadius: 2, yRadius: 2)
        swBorder.lineWidth = 0.5
        swBorder.stroke()

        let hexText = copiedHexNotice != nil ? L("已复制") + " \(sample.hex)" : sample.hex
        let hexAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: SelectionChromeStyle.accent
        ]
        (hexText as NSString).draw(at: NSPoint(x: frame.minX + 24, y: previewRect.maxY + 20.5), withAttributes: hexAttrs)

        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawBottomHint(items: [(key: String, label: String)]) {
        let keyAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: SelectionChromeStyle.hudPrimary
        ]
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: SelectionChromeStyle.hudSecondary
        ]

        var itemWidths: [(keyW: CGFloat, labelW: CGFloat, keyH: CGFloat, labelH: CGFloat)] = []
        var totalContentW: CGFloat = 0
        let keyPadX: CGFloat = 6
        let keyGap: CGFloat = 6
        let itemGap: CGFloat = 14

        for (idx, item) in items.enumerated() {
            let ks = (item.key as NSString).size(withAttributes: keyAttrs)
            let ls = (item.label as NSString).size(withAttributes: labelAttrs)
            itemWidths.append((ks.width, ls.width, ks.height, ls.height))
            totalContentW += (ks.width + keyPadX * 2) + keyGap + ls.width
            if idx < items.count - 1 { totalContentW += itemGap }
        }

        let pillPadX: CGFloat = 14
        let pillH: CGFloat = 32
        let pillW = min(bounds.width - 24, totalContentW + pillPadX * 2)
        let pillRect = NSRect(
            x: (bounds.width - pillW) / 2,
            y: bounds.height - pillH - 22,
            width: pillW,
            height: pillH
        )
        drawFrostedPill(in: pillRect, cornerRadius: pillH / 2)

        var x = pillRect.minX + pillPadX
        for (idx, item) in items.enumerated() {
            let m = itemWidths[idx]
            let chipW = m.keyW + keyPadX * 2
            let chipH: CGFloat = 20
            let chipRect = NSRect(x: x, y: pillRect.midY - chipH / 2, width: chipW, height: chipH)
            SelectionChromeStyle.keycapFill.setFill()
            let chipPath = NSBezierPath(roundedRect: chipRect, xRadius: 5, yRadius: 5)
            chipPath.fill()
            SelectionChromeStyle.keycapBorder.setStroke()
            chipPath.lineWidth = 0.5
            chipPath.stroke()

            (item.key as NSString).draw(at: NSPoint(x: chipRect.minX + keyPadX, y: chipRect.midY - m.keyH / 2), withAttributes: keyAttrs)
            x += chipW + keyGap
            (item.label as NSString).draw(at: NSPoint(x: x, y: pillRect.midY - m.labelH / 2), withAttributes: labelAttrs)
            x += m.labelW + itemGap
        }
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
        cursorPoint = point
        lockSquare = event.modifierFlags.contains(.shift)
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
        cursorPoint = point
        lockSquare = event.modifierFlags.contains(.shift)
        if !isDraggingArea, hypot(point.x - start.x, point.y - start.y) >= Self.dragThreshold {
            isDraggingArea = true
            detectedHit = nil
        }
        needsDisplay = true
    }

    override func flagsChanged(with event: NSEvent) {
        if isDraggingArea {
            let next = event.modifierFlags.contains(.shift)
            if next != lockSquare {
                lockSquare = next
                needsDisplay = true
            }
        }
        super.flagsChanged(with: event)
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
        cursorPoint = point
        lockSquare = event.modifierFlags.contains(.shift)
        let wasClick = !isDraggingArea && hypot(point.x - start.x, point.y - start.y) < Self.dragThreshold
        if wasClick {
            let hit = autoDetectWindows ? (detectedHit ?? hitTest(at: point)) : nil
            self.start = nil; self.current = nil; self.isDraggingArea = false; self.lockSquare = false
            if purpose == .recording {
                if let hit, hit.window != nil, hit.globalRect.width >= 1, hit.globalRect.height >= 1 {
                    onCapture?(captureSelection(for: hit))
                } else if event.clickCount >= 2 {
                    onCapture?(CaptureSelection(rect: frozen.frame))
                } else {
                    needsDisplay = true
                }
                return
            }
            if let hit, hit.globalRect.width >= 1, hit.globalRect.height >= 1 {
                let selection = captureSelection(for: hit)
                if inlineMode {submitInline(selection)} else {onCapture?(selection)}
            } else {
                needsDisplay = true
            }
            return
        }
        let rect = dragGlobalRect
        self.start = nil; self.current = nil; self.isDraggingArea = false; self.lockSquare = false
        let minDrag = purpose == .recording ? max(12, Self.dragThreshold) : Self.dragThreshold
        if let rect, rect.width >= minDrag, rect.height >= minDrag {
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
