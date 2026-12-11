import AppKit
import SwiftUI

// MARK: - Live Recording Exterior Border (Non-Intrusive, Outside Capture Rect)

@MainActor final class RecordingBorderWindow {
    private var window: NSWindow?
    private let borderWidth: CGFloat = 2
    private let gap: CGFloat = 1

    func show(around captureRect: NSRect) {
        let outerFrame = RecordingGeometry.exteriorBorderFrame(for: captureRect, borderWidth: borderWidth, gap: gap)
        if let window {
            window.setFrame(outerFrame, display: true)
            window.orderFrontRegardless()
            return
        }
        let w = NSWindow(
            contentRect: outerFrame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.sharingType = .none
        w.isReleasedWhenClosed = false
        w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.contentView = RecordingBorderView(frame: NSRect(origin: .zero, size: outerFrame.size), borderWidth: borderWidth)
        w.orderFrontRegardless()
        self.window = w
    }

    func update(around captureRect: NSRect) {
        guard let window else { return }
        let outerFrame = RecordingGeometry.exteriorBorderFrame(for: captureRect, borderWidth: borderWidth, gap: gap)
        if window.frame != outerFrame {
            window.setFrame(outerFrame, display: true)
        }
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }
}

private final class RecordingBorderView: NSView {
    private let borderWidth: CGFloat

    init(frame: NSRect, borderWidth: CGFloat) {
        self.borderWidth = borderWidth
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let inset = borderWidth / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        guard rect.width > 0, rect.height > 0 else { return }
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        path.lineWidth = borderWidth
        NSColor(hex: 0xE5484D).setStroke()
        path.stroke()
    }
}

// MARK: - Countdown Overlay Window

@MainActor final class RecordingCountdownOverlay {
    private var window: NSPanel?

    func show(number: Int, centeredIn targetRect: NSRect) {
        let size = CGSize(width: 124, height: 124)
        let origin = NSPoint(
            x: (targetRect.midX - size.width / 2).rounded(),
            y: (targetRect.midY - size.height / 2).rounded()
        )
        let frame = NSRect(origin: origin, size: size)
        let view = RecordingCountdownView(number: number)
        if let window {
            window.contentView = NSHostingView(rootView: view)
            window.setFrame(frame, display: true)
            window.orderFrontRegardless()
            return
        }
        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.sharingType = .none
        panel.isReleasedWhenClosed = false
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: view)
        panel.orderFrontRegardless()
        self.window = panel
    }

    func close() {
        window?.orderOut(nil)
        window = nil
    }
}

struct RecordingCountdownView: View {
    let number: Int

    var body: some View {
        ZStack {
            VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                .clipShape(Circle())
            Circle()
                .fill(Theme.panel.opacity(0.45))
            Circle()
                .strokeBorder(Theme.accent, lineWidth: 3)
            VStack(spacing: 2) {
                Text("\(number)")
                    .font(.system(size: 56, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                Text(L("Esc 取消"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .frame(width: 124, height: 124)
    }
}

// MARK: - Live Transparent Setup Dimming & Resize Overlay

@MainActor final class RecordingSetupOverlayController {
    private var windows: [RecordingSetupOverlayWindow] = []
    private var views: [RecordingSetupOverlayView] = []
    private var currentTarget: RecordingTarget?

    var onSelectionChanged: ((RecordingTarget) -> Void)?
    var onStartRequested: (() -> Void)?
    var onCancelRequested: (() -> Void)?

    func show(target: RecordingTarget, resolution: RecordingResolution) {
        currentTarget = target
        if windows.isEmpty {
            for screen in NSScreen.screens {
                guard let displayID = screen.displayID else { continue }
                let w = RecordingSetupOverlayWindow(
                    contentRect: screen.frame,
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                w.isOpaque = false
                w.backgroundColor = .clear
                w.hasShadow = false
                w.sharingType = .none
                w.isReleasedWhenClosed = false
                w.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue)
                w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
                w.acceptsMouseMovedEvents = true
                w.onCancel = { [weak self] in self?.onCancelRequested?() }
                w.onStart = { [weak self] in self?.onStartRequested?() }

                let v = RecordingSetupOverlayView(
                    displayID: displayID,
                    screenFrame: screen.frame,
                    scale: screen.backingScaleFactor
                )
                v.onTargetEdited = { [weak self] newTarget in
                    self?.currentTarget = newTarget
                    self?.syncTargetToAllViews(newTarget, resolution: resolution)
                    self?.onSelectionChanged?(newTarget)
                }
                v.onCancel = { [weak self] in self?.onCancelRequested?() }
                v.onStart = { [weak self] in self?.onStartRequested?() }

                w.contentView = v
                w.orderFrontRegardless()
                windows.append(w)
                views.append(v)
            }
        }
        syncTargetToAllViews(target, resolution: resolution)
        if let activeWindow = windows.first(where: { $0.frame.intersects(target.globalRect) }) ?? windows.first {
            activeWindow.makeKeyAndOrderFront(nil)
            activeWindow.makeFirstResponder(activeWindow.contentView)
        }
    }

    func update(target: RecordingTarget, resolution: RecordingResolution) {
        currentTarget = target
        syncTargetToAllViews(target, resolution: resolution)
    }

    private func syncTargetToAllViews(_ target: RecordingTarget, resolution: RecordingResolution) {
        for v in views {
            v.update(target: target, resolution: resolution)
        }
    }

    func close() {
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        views.removeAll()
        currentTarget = nil
    }
}

private final class RecordingSetupOverlayWindow: NSWindow {
    var onCancel: (() -> Void)?
    var onStart: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?(); return }
        if event.keyCode == 36 || event.keyCode == 76 { onStart?(); return }
        super.keyDown(with: event)
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

private enum SetupResizeHandle: CaseIterable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
}

private final class RecordingSetupOverlayView: NSView {
    private let displayID: CGDirectDisplayID
    private let screenFrame: NSRect
    private let scale: CGFloat
    private var target: RecordingTarget?
    private var resolution: RecordingResolution = .native

    private var activeHandle: SetupResizeHandle?
    private var dragMode: DragMode?
    private var dragStart: NSPoint = .zero
    private var dragOriginalLocal: NSRect = .zero
    private var redrawRect: NSRect?
    private var lockSquare = false

    private enum DragMode {
        case move
        case resize(SetupResizeHandle)
        case redraw
    }

    var onTargetEdited: ((RecordingTarget) -> Void)?
    var onStart: (() -> Void)?
    var onCancel: (() -> Void)?

    init(displayID: CGDirectDisplayID, screenFrame: NSRect, scale: CGFloat) {
        self.displayID = displayID
        self.screenFrame = screenFrame
        self.scale = max(1, scale)
        super.init(frame: NSRect(origin: .zero, size: screenFrame.size))
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(target: RecordingTarget, resolution: RecordingResolution) {
        self.target = target
        self.resolution = resolution
        self.redrawRect = nil
        needsDisplay = true
    }

    private func localRect(from global: NSRect) -> NSRect {
        NSRect(
            x: global.minX - screenFrame.minX,
            y: screenFrame.maxY - global.maxY,
            width: global.width,
            height: global.height
        )
    }

    private func globalRect(from local: NSRect) -> NSRect {
        NSRect(
            x: screenFrame.minX + local.minX,
            y: screenFrame.maxY - local.maxY,
            width: local.width,
            height: local.height
        )
    }

    private var activeLocalSelection: NSRect? {
        if let redrawRect, redrawRect.width >= 2, redrawRect.height >= 2 {
            return redrawRect.intersection(bounds)
        }
        guard let target else { return nil }
        let overlap = target.globalRect.intersection(screenFrame)
        guard !overlap.isNull, overlap.width >= 1, overlap.height >= 1 else { return nil }
        return localRect(from: overlap).intersection(bounds)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        NSBezierPath(rect: bounds).fill()

        guard let local = activeLocalSelection else {
            NSColor(hex: 0x05080C, alpha: 0.42).setFill()
            NSBezierPath(rect: bounds).fill()
            return
        }

        // Dim outside selection; keep inside completely transparent for live preview
        NSColor(hex: 0x05080C, alpha: 0.44).setFill()
        for region in [
            NSRect(x: 0, y: 0, width: bounds.width, height: local.minY),
            NSRect(x: 0, y: local.maxY, width: bounds.width, height: bounds.height - local.maxY),
            NSRect(x: 0, y: local.minY, width: local.minX, height: local.height),
            NSRect(x: local.maxX, y: local.minY, width: bounds.width - local.maxX, height: local.height)
        ] where !region.isEmpty {
            NSBezierPath(rect: region).fill()
        }

        // Celadon selection border
        let outerHalo = NSBezierPath(rect: local.insetBy(dx: -1.5, dy: -1.5))
        NSColor.black.withAlphaComponent(0.45).setStroke()
        outerHalo.lineWidth = 2.0
        outerHalo.stroke()

        let border = NSBezierPath(rect: local.insetBy(dx: -0.75, dy: -0.75))
        NSColor(hex: 0x34D1B2).setStroke()
        border.lineWidth = 1.75
        border.stroke()

        // 8 resize handles for area (and full display if user wants to narrow it)
        if target?.scopeMode != .window || redrawRect != nil {
            drawHandles(local)
        }

        // Pixel dimension badge above top-left of selection
        let dims = RecordingGeometry.pixelDimensions(pointSize: local.size, scale: scale, resolution: resolution)
        let label = "\(dims.width) × \(dims.height) px"
        let scopeTag: String = {
            if redrawRect != nil { return L("区域") }
            switch target {
            case .window(_, let title, let owner, _, _):
                let name = title.isEmpty ? owner : "\(owner) — \(title)"
                return name.count > 28 ? String(name.prefix(27)) + "…" : name
            case .display: return L("全屏")
            case .area, nil: return L("区域")
            }
        }()
        drawDimensionBadge(text: "\(scopeTag)  ·  \(label)", near: local)
    }

    private func drawHandles(_ rect: NSRect) {
        let d: CGFloat = 9
        let r = d / 2
        let pts = [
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
        for pt in pts {
            let oval = NSBezierPath(ovalIn: NSRect(x: pt.x - r, y: pt.y - r, width: d, height: d))
            NSColor.white.setFill()
            oval.fill()
            NSColor(hex: 0x34D1B2).setStroke()
            oval.lineWidth = 1.8
            oval.stroke()
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawDimensionBadge(text: String, near rect: NSRect) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor(hex: 0xF2F4F8)
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        let pillW = size.width + 18
        let pillH = size.height + 10
        var x = rect.minX
        var y = rect.minY - pillH - 8
        if y < 8 { y = rect.minY + 10; x = rect.minX + 10 }
        x = min(max(8, x), max(8, bounds.width - pillW - 8))
        let pill = NSRect(x: x, y: y, width: pillW, height: pillH)
        let path = NSBezierPath(roundedRect: pill, xRadius: 7, yRadius: 7)
        NSColor(hex: 0x16181D, alpha: 0.88).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.14).setStroke()
        path.lineWidth = 0.75
        path.stroke()
        (text as NSString).draw(at: NSPoint(x: pill.minX + 9, y: pill.minY + 5), withAttributes: attrs)
    }

    private func handle(at point: NSPoint, in rect: NSRect) -> SetupResizeHandle? {
        guard rect.width >= 16, rect.height >= 16 else { return nil }
        let candidates: [(SetupResizeHandle, NSPoint)] = [
            (.topLeft, NSPoint(x: rect.minX, y: rect.minY)),
            (.top, NSPoint(x: rect.midX, y: rect.minY)),
            (.topRight, NSPoint(x: rect.maxX, y: rect.minY)),
            (.right, NSPoint(x: rect.maxX, y: rect.midY)),
            (.bottomRight, NSPoint(x: rect.maxX, y: rect.maxY)),
            (.bottom, NSPoint(x: rect.midX, y: rect.maxY)),
            (.bottomLeft, NSPoint(x: rect.minX, y: rect.maxY)),
            (.left, NSPoint(x: rect.minX, y: rect.midY))
        ]
        return candidates.first { abs(point.x - $0.1.x) <= 9 && abs(point.y - $0.1.y) <= 9 }?.0
    }

    private func clamped(_ pt: NSPoint) -> NSPoint {
        NSPoint(x: min(max(0, pt.x), bounds.width), y: min(max(0, pt.y), bounds.height))
    }

    private func clampRect(_ r: NSRect) -> NSRect {
        let minSide: CGFloat = 24
        let minX = min(max(0, r.minX), max(0, bounds.width - minSide))
        let maxX = max(minX + minSide, min(bounds.width, r.maxX))
        let minY = min(max(0, r.minY), max(0, bounds.height - minSide))
        let maxY = max(minY + minSide, min(bounds.height, r.maxY))
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = clamped(convert(event.locationInWindow, from: nil))
        dragStart = pt
        lockSquare = event.modifierFlags.contains(.shift)

        if let local = activeLocalSelection {
            if let h = handle(at: pt, in: local) {
                dragMode = .resize(h)
                dragOriginalLocal = local
                return
            }
            if local.contains(pt), target?.scopeMode == .area {
                dragMode = .move
                dragOriginalLocal = local
                return
            }
        }
        // Dragging outside (or on another display) redraws a new recording area
        dragMode = .redraw
        redrawRect = NSRect(origin: pt, size: .zero)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragMode else { return }
        let pt = clamped(convert(event.locationInWindow, from: nil))
        lockSquare = event.modifierFlags.contains(.shift)

        switch dragMode {
        case .move:
            let dx = pt.x - dragStart.x
            let dy = pt.y - dragStart.y
            var next = dragOriginalLocal.offsetBy(dx: dx, dy: dy)
            next.origin.x = min(max(0, next.origin.x), max(0, bounds.width - next.width))
            next.origin.y = min(max(0, next.origin.y), max(0, bounds.height - next.height))
            emitAreaTarget(local: next)

        case .resize(let h):
            let dx = pt.x - dragStart.x
            let dy = pt.y - dragStart.y
            var minX = dragOriginalLocal.minX
            var maxX = dragOriginalLocal.maxX
            var minY = dragOriginalLocal.minY
            var maxY = dragOriginalLocal.maxY
            switch h {
            case .topLeft: minX += dx; minY += dy
            case .top: minY += dy
            case .topRight: maxX += dx; minY += dy
            case .right: maxX += dx
            case .bottomRight: maxX += dx; maxY += dy
            case .bottom: maxY += dy
            case .bottomLeft: minX += dx; maxY += dy
            case .left: minX += dx
            }
            let normalized = NSRect(
                x: min(minX, maxX),
                y: min(minY, maxY),
                width: abs(maxX - minX),
                height: abs(maxY - minY)
            )
            emitAreaTarget(local: clampRect(normalized))

        case .redraw:
            let dx = pt.x - dragStart.x
            let dy = pt.y - dragStart.y
            let rect: NSRect
            if lockSquare {
                let side = max(abs(dx), abs(dy))
                let endX = dragStart.x + (dx >= 0 ? side : -side)
                let endY = dragStart.y + (dy >= 0 ? side : -side)
                rect = NSRect(
                    x: min(dragStart.x, endX),
                    y: min(dragStart.y, endY),
                    width: abs(endX - dragStart.x),
                    height: abs(endY - dragStart.y)
                ).intersection(bounds)
            } else {
                rect = NSRect(
                    x: min(dragStart.x, pt.x),
                    y: min(dragStart.y, pt.y),
                    width: abs(dx),
                    height: abs(dy)
                )
            }
            redrawRect = rect
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if case .redraw = dragMode, let r = redrawRect, r.width >= 20, r.height >= 20 {
            redrawRect = nil
            emitAreaTarget(local: clampRect(r))
        } else {
            redrawRect = nil
            needsDisplay = true
        }
        dragMode = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?(); return }
        if event.keyCode == 36 || event.keyCode == 76 { onStart?(); return }
        super.keyDown(with: event)
    }

    private func emitAreaTarget(local: NSRect) {
        let global = globalRect(from: local)
        let newTarget = RecordingTarget.area(
            displayID: displayID,
            globalRect: global,
            displayFrame: screenFrame,
            scale: scale
        )
        target = newTarget
        needsDisplay = true
        onTargetEdited?(newTarget)
    }
}
