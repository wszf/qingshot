import AppKit
import SwiftUI

// MARK: - Pure Start-Flow Policy & Overlay Banner Logic (Unit-Testable)

enum RecordingStartAction: Equatable {
    case proceed
    case recoverFromFailed
    case stopActiveRecording
    case cancelPreparing
    case blockedSaving
    case blockedModelBusy
    case blockedNoPermission
}

enum RecordingStartPolicy {
    static func evaluate(
        state: RecordingState,
        modelBusy: Bool,
        hasScreenPermission: Bool
    ) -> RecordingStartAction {
        if state.isRecordingOrPaused {
            return .stopActiveRecording
        }
        if state.isPreparingOverlay {
            return .cancelPreparing
        }
        if state == .finishing {
            return .blockedSaving
        }
        if modelBusy {
            return .blockedModelBusy
        }
        if !hasScreenPermission {
            return .blockedNoPermission
        }
        if case .failed = state {
            return .recoverFromFailed
        }
        return .proceed
    }
}

enum RecordingOverlayBannerStyle {
    static func shouldShowTopBanner(purpose: CapturePurpose) -> Bool {
        purpose == .recording
    }

    static func shouldAlwaysShowBottomHint(purpose: CapturePurpose) -> Bool {
        purpose == .recording
    }

    static func shouldDrawRecordingBorder(purpose: CapturePurpose) -> Bool {
        purpose == .recording
    }

    static func topBannerText(mode: String) -> String {
        if mode == "window" {
            return L("屏幕录制 · 单击选择要录制的窗口 · Esc 取消")
        }
        return L("屏幕录制 · 拖拽框选区域 · 单击窗口 · 双击整屏 · Esc 取消")
    }
}

// MARK: - Unified Floating Recording Toast (Top-Center, Non-Intrusive, Never Captured)

enum RecordingToastKind: Equatable {
    case preparing
    case recordingStarted
    case paused
    case resumed
    case saving
    case saved
    case cancelled
    case warning
}

@MainActor final class RecordingToastPanel {
    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?

    func show(
        kind: RecordingToastKind,
        text: String,
        on screen: NSScreen? = nil,
        autoDismissAfter duration: TimeInterval? = 2.2
    ) {
        dismissWork?.cancel()
        dismissWork = nil

        let view = RecordingToastView(kind: kind, text: text)
        let host = NSHostingView(rootView: view)
        let fitted = host.fittingSize
        let size = CGSize(width: max(140, ceil(fitted.width)), height: max(38, ceil(fitted.height)))

        let targetScreen = screen
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = NSPoint(
            x: (visible.midX - size.width / 2).rounded(),
            y: (visible.maxY - size.height - 18).rounded()
        )
        let frame = NSRect(origin: origin, size: size)

        if let panel {
            host.frame = NSRect(origin: .zero, size: size)
            panel.contentView = host
            panel.setFrame(frame, display: true)
            panel.orderFrontRegardless()
        } else {
            let p = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.ignoresMouseEvents = true
            p.sharingType = .none
            p.isReleasedWhenClosed = false
            p.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            host.frame = NSRect(origin: .zero, size: size)
            p.contentView = host
            p.orderFrontRegardless()
            self.panel = p
        }

        if let duration, duration > 0 {
            let work = DispatchWorkItem { [weak self] in
                self?.dismiss()
            }
            dismissWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
        }
    }

    func dismiss() {
        dismissWork?.cancel()
        dismissWork = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

struct RecordingToastView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    let kind: RecordingToastKind
    let text: String
    @Environment(\.colorScheme) private var colorScheme

    private var surfaceTint: Color {
        colorScheme == .dark
            ? Color(nsColor: NSColor(hex: 0x222429, alpha: 0.84))
            : Color(nsColor: NSColor(hex: 0xFCFCFD, alpha: 0.88))
    }

    var body: some View {
        HStack(spacing: 8) {
            leadingBadge
            Text(text)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            ZStack {
                VisualEffectView(material: .hudWindow, blendingMode: .behindWindow)
                surfaceTint
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 19, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 19, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 0.85)
        )
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }

    private var borderColor: Color {
        switch kind {
        case .preparing, .recordingStarted:
            return Theme.danger.opacity(0.42)
        case .paused, .warning:
            return Theme.warning.opacity(0.45)
        case .resumed, .saved:
            return Theme.accentRing
        case .saving, .cancelled:
            return Theme.specularRing
        }
    }

    @ViewBuilder
    private var leadingBadge: some View {
        switch kind {
        case .preparing, .recordingStarted:
            ZStack {
                Circle()
                    .fill(Theme.danger.opacity(0.24))
                    .frame(width: 15, height: 15)
                Circle()
                    .fill(Theme.danger)
                    .frame(width: 8.5, height: 8.5)
            }
        case .paused:
            Image(systemName: "pause.circle.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.warning)
        case .resumed:
            Image(systemName: "play.circle.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.accent)
        case .saving:
            ProgressView()
                .controlSize(.small)
                .frame(width: 13, height: 13)
        case .saved:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.accent)
        case .cancelled:
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
        case .warning:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.warning)
        }
    }
}
