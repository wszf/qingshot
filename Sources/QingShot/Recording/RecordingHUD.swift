import AppKit
import SwiftUI

enum RecordingHUDLayout {
    static func frame(
        for targetRect: NSRect,
        isFullDisplay: Bool,
        hudSize: CGSize,
        screenFrame: NSRect,
        gap: CGFloat = 14
    ) -> NSRect {
        let pad: CGFloat = 14
        if isFullDisplay {
            let x = (screenFrame.midX - hudSize.width / 2).rounded()
            let y = screenFrame.maxY - hudSize.height - 44
            return NSRect(x: x, y: y, width: hudSize.width, height: hudSize.height)
        }
        let clampedX = min(
            max(screenFrame.minX + pad, targetRect.midX - hudSize.width / 2),
            max(screenFrame.minX + pad, screenFrame.maxX - hudSize.width - pad)
        )
        let belowY = targetRect.minY - gap - hudSize.height
        if belowY >= screenFrame.minY + pad {
            return NSRect(x: clampedX, y: belowY, width: hudSize.width, height: hudSize.height)
        }
        let aboveY = targetRect.maxY + gap
        if aboveY + hudSize.height <= screenFrame.maxY - pad {
            return NSRect(x: clampedX, y: aboveY, width: hudSize.width, height: hudSize.height)
        }
        let topCenterY = screenFrame.maxY - hudSize.height - 44
        return NSRect(x: clampedX, y: topCenterY, width: hudSize.width, height: hudSize.height)
    }
}

@MainActor final class RecordingHUDPanel {
    private var panel: NSPanel?
    private var hosting: NSHostingView<RecordingHUDView>?

    func show(
        target: RecordingTarget,
        state: RecordingHUDModel,
        onTogglePause: @escaping () -> Void,
        onToggleMicMute: @escaping () -> Void,
        onStop: @escaping () -> Void
    ) {
        let view = RecordingHUDView(
            hudModel: state,
            onTogglePause: onTogglePause,
            onToggleMicMute: onToggleMicMute,
            onStop: onStop
        )
        let host = NSHostingView(rootView: view)
        let fitted = host.fittingSize
        let size = CGSize(width: max(224, fitted.width), height: max(44, fitted.height))

        let screen = NSScreen.screens.first(where: { $0.frame.intersects(target.globalRect) }) ?? NSScreen.main ?? NSScreen.screens.first
        let screenFrame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = RecordingHUDLayout.frame(
            for: target.globalRect,
            isFullDisplay: target.scopeMode == .display,
            hudSize: size,
            screenFrame: screenFrame
        )

        if let panel, let existingHost = hosting {
            existingHost.rootView = view
            panel.orderFrontRegardless()
            return
        }

        let p = NSPanel(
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
        p.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        host.frame = NSRect(origin: .zero, size: frame.size)
        p.contentView = host
        p.orderFrontRegardless()
        self.panel = p
        self.hosting = host
    }

    func resizeToFitIfNeeded() {
        guard let panel, let hosting else { return }
        let fitted = hosting.fittingSize
        let nextSize = CGSize(width: max(224, fitted.width), height: max(44, fitted.height))
        if abs(panel.frame.width - nextSize.width) > 2 || abs(panel.frame.height - nextSize.height) > 2 {
            let newOrigin = NSPoint(
                x: panel.frame.midX - nextSize.width / 2,
                y: panel.frame.maxY - nextSize.height
            )
            panel.setFrame(NSRect(origin: newOrigin, size: nextSize), display: true)
        }
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
        hosting = nil
    }
}

@MainActor final class RecordingHUDModel: ObservableObject {
    @Published var state: RecordingState = .recording
    @Published var elapsedText: String = "00:00"
    @Published var micEnabled: Bool = false
    @Published var micMuted: Bool = false
    @Published var notice: String? = nil
}

struct RecordingHUDView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var hudModel: RecordingHUDModel
    let onTogglePause: () -> Void
    let onToggleMicMute: () -> Void
    let onStop: () -> Void

    @State private var pulse = false
    @Environment(\.colorScheme) private var colorScheme

    private var capsuleTint: Color {
        colorScheme == .dark
            ? Color(nsColor: NSColor(hex: 0x222429, alpha: 0.78))
            : Color(nsColor: NSColor(hex: 0xFCFCFD, alpha: 0.82))
    }

    private var isPaused: Bool { hudModel.state == .paused }
    private var isFinishing: Bool { hudModel.state == .finishing }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                // Status dot / spinner
                if isFinishing {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 12, height: 12)
                } else if isPaused {
                    Image(systemName: "pause.circle.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.warning)
                } else {
                    Circle()
                        .fill(Theme.danger)
                        .frame(width: 9, height: 9)
                        .opacity(pulse ? 0.35 : 1.0)
                        .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: pulse)
                        .onAppear { pulse = true }
                }

                // Elapsed time or saving text
                Text(isFinishing ? L("正在保存…") : hudModel.elapsedText)
                    .font(Theme.Typography.mono(13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .fixedSize()

                Rectangle()
                    .fill(Theme.borderHairline)
                    .frame(width: 0.75, height: 16)

                // Pause / Resume button
                Button(action: onTogglePause) {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isPaused ? Theme.accent : Theme.textPrimary)
                        .frame(width: 28, height: 28)
                        .background(isPaused ? Theme.accentTint : Theme.control)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(isFinishing)
                .help(isPaused ? L("继续录制") : L("暂停录制"))

                // Mic mute toggle (only when mic is enabled)
                if hudModel.micEnabled {
                    Button(action: onToggleMicMute) {
                        Image(systemName: hudModel.micMuted ? "mic.slash.fill" : "mic.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(hudModel.micMuted ? Theme.danger : Theme.accent)
                            .frame(width: 28, height: 28)
                            .background(hudModel.micMuted ? Theme.dangerTint : Theme.accentTint)
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isFinishing)
                    .help(hudModel.micMuted ? L("取消静音") : L("麦克风静音"))
                }

                // Stop button
                Button(action: onStop) {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9.5, weight: .bold))
                        Text(L("停止"))
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(Theme.danger)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isFinishing)
                .help(L("停止录制"))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                ZStack {
                    VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                    capsuleTint
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .strokeBorder(Theme.specularRing, lineWidth: 0.75)
            )

            if let notice = hudModel.notice, !notice.isEmpty {
                Text(notice)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.hudSolid.opacity(0.92))
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Theme.borderHairline, lineWidth: 0.5))
                    .fixedSize()
            }
        }
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }
}
