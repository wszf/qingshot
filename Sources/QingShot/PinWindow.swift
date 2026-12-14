import AppKit
import SwiftUI
import UniformTypeIdentifiers

final class BorderlessPinPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class PinWindowState: ObservableObject {
    @Published var isHovered = false
    @Published var opacityLevel: CGFloat = 1.0
    @Published var scale: CGFloat = 1.0
    @Published var copiedToast = false
}

@MainActor final class PinWindowController: NSObject {
    let image: NSImage
    let panel: BorderlessPinPanel
    let state = PinWindowState()
    private let basePointSize: CGSize
    private var trackingView: PinHostContainerView!
    private var scrollMonitor: Any?
    private let onOCR: (NSImage) -> Void
    private let onClosed: (PinWindowController) -> Void
    private var isClosed = false

    init(
        image: NSImage,
        onOCR: @escaping (NSImage) -> Void,
        onClosed: @escaping (PinWindowController) -> Void
    ) {
        self.image = image
        self.onOCR = onOCR
        self.onClosed = onClosed

        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let backingScale = max(1, screen?.backingScaleFactor ?? 2)
        let nativePoints = CGSize(
            width: max(48, image.pixelSize.width / backingScale),
            height: max(48, image.pixelSize.height / backingScale)
        )
        self.basePointSize = nativePoints

        let initialScale = min(1.0, 520 / nativePoints.width, 620 / nativePoints.height)
        self.state.scale = initialScale
        let initialSize = CGSize(
            width: max(140, (nativePoints.width * initialScale).rounded()),
            height: max(96, (nativePoints.height * initialScale).rounded())
        )

        let panel = BorderlessPinPanel(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.acceptsMouseMovedEvents = true
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel

        super.init()

        let swiftUIView = PinCardView(
            image: image,
            state: state,
            onOpacityChange: { [weak self] val in self?.applyOpacity(val) },
            onResetZoom: { [weak self] in self?.resetZoom() },
            onOCR: { [weak self] in
                guard let self else { return }
                self.onOCR(self.image)
            },
            onCopy: { [weak self] in self?.copyImage() },
            onSave: { [weak self] in self?.saveImage() },
            onClose: { [weak self] in self?.close() }
        )

        let container = PinHostContainerView(frame: NSRect(origin: .zero, size: initialSize))
        container.onHoverChanged = { [weak self] hovered in
            guard let self else { return }
            withAnimation(.easeOut(duration: hovered ? 0.14 : 0.18)) {
                self.state.isHovered = hovered
            }
        }
        container.onDoubleClick = { [weak self] in self?.close() }
        container.onScrollWheel = { [weak self] event in self?.handleScroll(event) }

        let host = NSHostingView(rootView: swiftUIView)
        host.autoresizingMask = [.width, .height]
        host.frame = container.bounds
        container.addSubview(host)
        self.trackingView = container
        panel.contentView = container
        panel.center()
        panel.orderFrontRegardless()

        // Local scroll monitor catches wheel events even when hovered without focus
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            let mouse = NSEvent.mouseLocation
            if self.panel.frame.contains(mouse) {
                self.handleScroll(event)
                return nil
            }
            return event
        }
    }

    func applyOpacity(_ value: CGFloat) {
        let clamped = min(1.0, max(0.20, value))
        state.opacityLevel = clamped
        panel.alphaValue = clamped
    }

    func resetZoom() {
        applyScale(1.0)
    }

    private func applyScale(_ newScale: CGFloat) {
        let clamped = min(4.0, max(0.25, newScale))
        guard abs(clamped - state.scale) > 0.001 else { return }
        let oldFrame = panel.frame
        let newW = max(120, (basePointSize.width * clamped).rounded())
        let newH = max(84, (basePointSize.height * clamped).rounded())
        let newOrigin = NSPoint(
            x: (oldFrame.midX - newW / 2).rounded(),
            y: (oldFrame.midY - newH / 2).rounded()
        )
        state.scale = clamped
        panel.setFrame(NSRect(origin: newOrigin, size: CGSize(width: newW, height: newH)), display: true)
    }

    private func handleScroll(_ event: NSEvent) {
        let delta = event.scrollingDeltaY
        guard abs(delta) > 0.01 else { return }
        let stepScale: CGFloat = event.hasPreciseScrollingDeltas ? 0.004 : 0.04
        if event.modifierFlags.contains(.option) {
            applyOpacity(state.opacityLevel + delta * stepScale)
        } else {
            let factor = 1 + delta * stepScale
            applyScale(state.scale * factor)
        }
    }

    private func copyImage() {
        let settings = ExportPreferencesStore.shared.settings
        guard ImageExporter.writeToPasteboard(image: image, settings: settings, purpose: .pin) != nil else { return }
        state.copiedToast = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
            self?.state.copiedToast = false
        }
    }

    private func saveImage() {
        let settings = ExportPreferencesStore.shared.settings
        let spec = ImageExporter.savePanelSpec(for: image, settings: settings)
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = spec.allowedContentTypes
        savePanel.nameFieldStringValue = "QingShot-Pin-\(Int(Date().timeIntervalSince1970)).\(spec.fileExtension)"
        savePanel.level = .floating
        guard savePanel.runModal() == .OK, let url = savePanel.url else { return }
        let requested = ExportImageFormat.from(fileExtension: url.pathExtension)
        let overrideFmt: ExportImageFormat? = (requested != nil && requested != spec.primaryFormat) ? requested : nil
        guard let encoded = ImageExporter.encode(image, settings: settings, purpose: .pin, overrideFormat: overrideFmt) else { return }
        try? encoded.data.write(to: url, options: .atomic)
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor); self.scrollMonitor = nil }
        panel.orderOut(nil)
        onClosed(self)
    }
}

private final class PinHostContainerView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    var onDoubleClick: (() -> Void)?
    var onScrollWheel: ((NSEvent) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach { removeTrackingArea($0) }
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            // Only close on double-click outside the bottom HUD zone
            let pt = convert(event.locationInWindow, from: nil)
            if pt.y > 52 {
                onDoubleClick?()
                return
            }
        }
        super.mouseDown(with: event)
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollWheel?(event)
    }
}

struct PinCardView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    let image: NSImage
    @ObservedObject var state: PinWindowState
    let onOpacityChange: (CGFloat) -> Void
    let onResetZoom: () -> Void
    let onOCR: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()

            if state.isHovered {
                // Top bar overlays: zoom badge (left) + close button (right)
                VStack {
                    HStack {
                        HStack(spacing: 4) {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("\(Int((state.scale * 100).rounded()))%")
                                .font(Theme.Typography.mono(10.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(nsColor: NSColor(hex: 0x16181D, alpha: 0.82)))
                        .clipShape(Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))

                        Spacer()

                        Button(action: onClose) {
                            Image(systemName: "xmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color.white)
                                .frame(width: 24, height: 24)
                                .background(Color(nsColor: NSColor(hex: 0x16181D, alpha: 0.82)))
                                .clipShape(Circle())
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .help(L("关闭"))
                    }
                    .padding(10)

                    Spacer()

                    // Bottom Mini HUD Capsule
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "eye")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color.white.opacity(0.75))
                            Slider(
                                value: Binding(
                                    get: { Double(state.opacityLevel) },
                                    set: { onOpacityChange(CGFloat($0)) }
                                ),
                                in: 0.2...1.0
                            )
                            .controlSize(.mini)
                            .tint(Color(nsColor: NSColor(hex: 0x34D1B2)))
                            .frame(width: 68)
                            Text("\(Int((state.opacityLevel * 100).rounded()))%")
                                .font(Theme.Typography.mono(10.5, weight: .semibold))
                                .foregroundStyle(Color(nsColor: NSColor(hex: 0x34D1B2)))
                                .frame(width: 32, alignment: .trailing)
                        }

                        Rectangle()
                            .fill(Color.white.opacity(0.16))
                            .frame(width: 1, height: 14)

                        PinHUDIconButton(icon: "1.magnifyingglass", tooltip: L("重置缩放 (100%)"), action: onResetZoom)
                        PinHUDIconButton(icon: "text.viewfinder", tooltip: L("提取文字"), action: onOCR)
                        PinHUDIconButton(
                            icon: state.copiedToast ? "checkmark" : "doc.on.doc",
                            tooltip: L("复制"),
                            accentHighlight: state.copiedToast,
                            action: onCopy
                        )
                        PinHUDIconButton(icon: "arrow.down.to.line", tooltip: L("保存"), action: onSave)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: NSColor(hex: 0x16181D, alpha: 0.86)))
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 0.5))
                    .shadow(color: Color.black.opacity(0.35), radius: 10, y: 4)
                    .padding(.bottom, 10)
                }
                .transition(.opacity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous)
                .strokeBorder(Theme.specularRing, lineWidth: 0.5)
        )
    }
}

private struct PinHUDIconButton: View {
    let icon: String
    let tooltip: String
    var accentHighlight: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(
                    accentHighlight
                        ? Color(nsColor: NSColor(hex: 0x34D1B2))
                        : (hovering ? Color.white : Color.white.opacity(0.82))
                )
                .frame(width: 24, height: 24)
                .background(hovering ? Color.white.opacity(0.14) : Color.clear)
                .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
    }
}
