import AppKit
import SwiftUI

enum RecordingSetupBarLayout {
    static func frame(
        for targetRect: NSRect,
        isFullDisplay: Bool,
        barSize: CGSize,
        screenFrame: NSRect,
        gap: CGFloat = 14
    ) -> NSRect {
        let pad: CGFloat = 12
        let clampedX = min(
            max(screenFrame.minX + pad, targetRect.midX - barSize.width / 2),
            max(screenFrame.minX + pad, screenFrame.maxX - barSize.width - pad)
        )
        if isFullDisplay {
            let y = screenFrame.minY + 48
            return NSRect(x: clampedX, y: y, width: barSize.width, height: barSize.height)
        }
        // Prefer below selection outside
        let belowY = targetRect.minY - gap - barSize.height
        if belowY >= screenFrame.minY + pad {
            return NSRect(x: clampedX, y: belowY, width: barSize.width, height: barSize.height)
        }
        // Fallback: above selection outside
        let aboveY = targetRect.maxY + gap
        if aboveY + barSize.height <= screenFrame.maxY - pad {
            return NSRect(x: clampedX, y: aboveY, width: barSize.width, height: barSize.height)
        }
        // Fallback: inside bottom edge of selection
        let insideY = min(
            max(screenFrame.minY + pad, targetRect.minY + 18),
            screenFrame.maxY - barSize.height - pad
        )
        return NSRect(x: clampedX, y: insideY, width: barSize.width, height: barSize.height)
    }
}

@MainActor final class RecordingSetupBarPanel {
    private var panel: SetupBarNSPanel?
    private var hosting: NSHostingView<RecordingSetupBarView>?

    func show(
        target: RecordingTarget,
        prefs: RecordingPreferencesStore,
        onSelectScope: @escaping (RecordingScopeMode) -> Void,
        onToggleMicrophone: @escaping (Bool) -> Void,
        onStart: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        let view = RecordingSetupBarView(
            scope: target.scopeMode,
            pixelSizeText: pixelSizeText(for: target, resolution: prefs.settings.resolution),
            prefs: prefs,
            onSelectScope: onSelectScope,
            onToggleMicrophone: onToggleMicrophone,
            onStart: onStart,
            onCancel: onCancel
        )
        let host = NSHostingView(rootView: view)
        let fitted = host.fittingSize
        let size = CGSize(width: max(560, fitted.width), height: max(46, fitted.height))

        let screen = NSScreen.screens.first(where: { $0.frame.intersects(target.globalRect) }) ?? NSScreen.main ?? NSScreen.screens.first
        let screenFrame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = RecordingSetupBarLayout.frame(
            for: target.globalRect,
            isFullDisplay: target.scopeMode == .display,
            barSize: size,
            screenFrame: screenFrame
        )

        if let panel, let existingHost = hosting {
            existingHost.rootView = view
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
            return
        }

        let p = SetupBarNSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.sharingType = .none
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 2)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.onCancel = onCancel
        p.onStart = onStart
        host.frame = NSRect(origin: .zero, size: frame.size)
        p.contentView = host
        p.orderFrontRegardless()
        self.panel = p
        self.hosting = host
    }

    func update(
        target: RecordingTarget,
        prefs: RecordingPreferencesStore,
        onSelectScope: @escaping (RecordingScopeMode) -> Void,
        onToggleMicrophone: @escaping (Bool) -> Void,
        onStart: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        show(
            target: target,
            prefs: prefs,
            onSelectScope: onSelectScope,
            onToggleMicrophone: onToggleMicrophone,
            onStart: onStart,
            onCancel: onCancel
        )
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
        hosting = nil
    }

    private func pixelSizeText(for target: RecordingTarget, resolution: RecordingResolution) -> String {
        let dims = target.estimatedPixelSize(resolution: resolution)
        return "\(dims.width) × \(dims.height)"
    }
}

private final class SetupBarNSPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onStart: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?(); return }
        if event.keyCode == 36 || event.keyCode == 76 { onStart?(); return }
        super.keyDown(with: event)
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

struct RecordingSetupBarView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    let scope: RecordingScopeMode
    let pixelSizeText: String
    @ObservedObject var prefs: RecordingPreferencesStore
    let onSelectScope: (RecordingScopeMode) -> Void
    let onToggleMicrophone: (Bool) -> Void
    let onStart: () -> Void
    let onCancel: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var capsuleOverlayTint: Color {
        colorScheme == .dark
            ? Color(nsColor: NSColor(hex: 0x222429, alpha: 0.72))
            : Color(nsColor: NSColor(hex: 0xFCFCFD, alpha: 0.76))
    }

    var body: some View {
        HStack(spacing: 8) {
            // Scope Switcher (Area / Window / Full Screen)
            HStack(spacing: 2) {
                ForEach(RecordingScopeMode.allCases) { mode in
                    let selected = (mode == scope)
                    Button {
                        onSelectScope(mode)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            Text(mode.title)
                                .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                        }
                        .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                        .padding(.horizontal, 8)
                        .frame(height: 28)
                        .background(selected ? Theme.accentTintStrong : Color.clear)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
            }
            .padding(2)
            .background(Theme.control)
            .clipShape(Capsule())

            // Pixel dimension readout
            Text(verbatim: "\(pixelSizeText) px")
                .font(Theme.Typography.mono(10.5, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize()

            barDivider

            // Feature toggles: System Audio, Microphone, Cursor, Click Highlight
            HStack(spacing: 4) {
                SetupToggleIconButton(
                    icon: prefs.settings.capturesSystemAudio ? "speaker.wave.2.fill" : "speaker.slash",
                    active: prefs.settings.capturesSystemAudio,
                    tooltip: L("系统声音")
                ) {
                    prefs.settings.capturesSystemAudio.toggle()
                }

                SetupToggleIconButton(
                    icon: prefs.settings.capturesMicrophone ? "mic.fill" : "mic.slash",
                    active: prefs.settings.capturesMicrophone,
                    tooltip: L("麦克风")
                ) {
                    onToggleMicrophone(!prefs.settings.capturesMicrophone)
                }

                SetupToggleIconButton(
                    icon: "cursorarrow",
                    active: prefs.settings.showsCursor,
                    tooltip: L("显示光标")
                ) {
                    prefs.settings.showsCursor.toggle()
                }

                SetupToggleIconButton(
                    icon: "cursorarrow.click.2",
                    active: prefs.settings.showMouseClicks,
                    tooltip: L("点击高亮")
                ) {
                    prefs.settings.showMouseClicks.toggle()
                }
            }

            barDivider

            // Start Recording primary pill button
            Button(action: onStart) {
                HStack(spacing: 5) {
                    Image(systemName: "record.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                    Text(L("开始录制"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(Theme.textOnAccent)
                .padding(.horizontal, 13)
                .frame(height: 30)
                .background(Theme.accent)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(L("开始录制 (⏎)"))

            // Cancel icon button
            Button(action: onCancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 26, height: 26)
                    .background(Theme.control)
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("取消 (Esc)"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                capsuleOverlayTint
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Theme.specularRing, lineWidth: 0.75)
        )
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }

    private var barDivider: some View {
        Rectangle()
            .fill(Theme.borderHairline)
            .frame(width: 0.75, height: 18)
    }
}

private struct SetupToggleIconButton: View {
    let icon: String
    let active: Bool
    let tooltip: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Theme.accent : Theme.textSecondary)
                .frame(width: 28, height: 28)
                .background(active ? Theme.accentTintStrong : (hovering ? Theme.controlHover : Color.clear))
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .strokeBorder(active ? Theme.accentRing : Color.clear, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .help(tooltip)
        .onHover { hovering = $0 }
    }
}
