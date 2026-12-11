import AppKit
import SwiftUI

final class MenuBarPopoverPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor final class MenuBarPopoverController: NSObject {
    private var panel: MenuBarPopoverPanel?
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var windowKeyObserver: NSObjectProtocol?
    private weak var anchorButton: NSStatusBarButton?

    var isShown: Bool { panel?.isVisible == true }

    func toggle(
        relativeTo button: NSStatusBarButton,
        model: ShotModel,
        shortcuts: ShortcutStore,
        onCapture: @escaping (String) -> Void,
        onScrollStitch: @escaping () -> Void,
        onStartRecord: @escaping () -> Void,
        onOpenMain: @escaping () -> Void,
        onOpenRecent: @escaping (RecentItem) -> Void,
        onCopyRecent: @escaping (RecentItem) -> Bool,
        onClearRecent: @escaping () -> Void,
        onTogglePauseRecord: @escaping () -> Void = {},
        onStopRecord: @escaping () -> Void,
        onCheckUpdates: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        if isShown {
            close()
            return
        }
        show(
            relativeTo: button,
            model: model,
            shortcuts: shortcuts,
            onCapture: onCapture,
            onScrollStitch: onScrollStitch,
            onStartRecord: onStartRecord,
            onOpenMain: onOpenMain,
            onOpenRecent: onOpenRecent,
            onCopyRecent: onCopyRecent,
            onClearRecent: onClearRecent,
            onTogglePauseRecord: onTogglePauseRecord,
            onStopRecord: onStopRecord,
            onCheckUpdates: onCheckUpdates,
            onOpenSettings: onOpenSettings,
            onQuit: onQuit
        )
    }

    func show(
        relativeTo button: NSStatusBarButton,
        model: ShotModel,
        shortcuts: ShortcutStore,
        onCapture: @escaping (String) -> Void,
        onScrollStitch: @escaping () -> Void,
        onStartRecord: @escaping () -> Void,
        onOpenMain: @escaping () -> Void,
        onOpenRecent: @escaping (RecentItem) -> Void,
        onCopyRecent: @escaping (RecentItem) -> Bool,
        onClearRecent: @escaping () -> Void,
        onTogglePauseRecord: @escaping () -> Void = {},
        onStopRecord: @escaping () -> Void,
        onCheckUpdates: @escaping () -> Void,
        onOpenSettings: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        close()
        anchorButton = button

        let rootView = MenuBarPopoverView(
            model: model,
            shortcuts: shortcuts,
            onCapture: { [weak self] mode in
                self?.close()
                onCapture(mode)
            },
            onScrollStitch: { [weak self] in
                self?.close()
                onScrollStitch()
            },
            onStartRecord: { [weak self] in
                self?.close()
                onStartRecord()
            },
            onOpenMain: { [weak self] in
                self?.close()
                onOpenMain()
            },
            onOpenRecent: { [weak self] item in
                self?.close()
                onOpenRecent(item)
            },
            onCopyRecent: onCopyRecent,
            onClearRecent: { [weak self] in
                self?.close()
                onClearRecent()
            },
            onTogglePauseRecord: { [weak self] in
                self?.close()
                onTogglePauseRecord()
            },
            onStopRecord: { [weak self] in
                self?.close()
                onStopRecord()
            },
            onCheckUpdates: { [weak self] in
                self?.close()
                onCheckUpdates()
            },
            onOpenSettings: { [weak self] in
                self?.close()
                onOpenSettings()
            },
            onQuit: { [weak self] in
                self?.close()
                onQuit()
            }
        )

        let host = NSHostingView(rootView: rootView)
        let fitting = host.fittingSize
        let size = NSSize(width: 282, height: max(260, fitting.height))
        host.frame = NSRect(origin: .zero, size: size)

        let panel = MenuBarPopoverPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.contentView = host
        panel.onCancel = { [weak self] in self?.close() }

        let buttonRect = button.window?.convertToScreen(button.convert(button.bounds, to: nil)) ?? .zero
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: buttonRect.midX, y: buttonRect.midY)) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = buttonRect.midX - size.width / 2
        x = min(max(visible.minX + 8, x), visible.maxX - size.width - 8)
        let y = buttonRect.minY - size.height - 6
        panel.setFrame(NSRect(x: x, y: max(visible.minY + 8, y), width: size.width, height: size.height), display: true)

        self.panel = panel
        button.highlight(true)
        panel.orderFrontRegardless()
        installMonitors()
    }

    func close() {
        removeMonitors()
        anchorButton?.highlight(false)
        panel?.orderOut(nil)
        panel = nil
    }

    private func installMonitors() {
        removeMonitors()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.close()
                    return nil
                }
                return event
            }
            if event.window === panel { return event }
            if let buttonWindow = self.anchorButton?.window, event.window === buttonWindow {
                return event
            }
            self.close()
            return event
        }
        windowKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let becomingKey = notification.object as? NSWindow
            Task { @MainActor in
                guard let self, let panel = self.panel, panel.isVisible else { return }
                if becomingKey !== panel {
                    self.close()
                }
            }
        }
    }

    private func removeMonitors() {
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let windowKeyObserver { NotificationCenter.default.removeObserver(windowKeyObserver); self.windowKeyObserver = nil }
    }
}

struct MenuBarPopoverView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var model: ShotModel
    @ObservedObject var shortcuts: ShortcutStore
    @ObservedObject var prefs = PreferencesStore.shared

    let onCapture: (String) -> Void
    let onScrollStitch: () -> Void
    let onStartRecord: () -> Void
    let onOpenMain: () -> Void
    let onOpenRecent: (RecentItem) -> Void
    let onCopyRecent: (RecentItem) -> Bool
    let onClearRecent: () -> Void
    var onTogglePauseRecord: () -> Void = {}
    let onStopRecord: () -> Void
    let onCheckUpdates: () -> Void
    let onOpenSettings: () -> Void
    let onQuit: () -> Void

    @State private var copiedItemID: String?

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 9) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Theme.accent)
                        .frame(width: 24, height: 24)
                    Image(systemName: "viewfinder")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textOnAccent)
                }
                Text(L("轻截图"))
                    .font(Theme.Typography.panelHeading)
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                Text(Theme.appVersionString)
                    .font(Theme.Typography.mono(10.5, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Theme.control)
                    .clipShape(Capsule())
            }
            .padding(.horizontal, 14)
            .padding(.top, 13)
            .padding(.bottom, 11)

            // 3 Capture Cards
            HStack(spacing: 8) {
                CaptureTileButton(
                    icon: "viewfinder",
                    title: L("区域截图"),
                    shortcut: shortcuts.display(.area),
                    isPrimary: true,
                    isDisabled: model.busy || model.recording || model.recordStarting
                ) {
                    onCapture("area")
                }
                CaptureTileButton(
                    icon: "macwindow",
                    title: L("窗口截图"),
                    shortcut: shortcuts.display(.window),
                    isPrimary: false,
                    isDisabled: model.busy || model.recording || model.recordStarting
                ) {
                    onCapture("window")
                }
                CaptureTileButton(
                    icon: "display",
                    title: L("全屏截图"),
                    shortcut: shortcuts.display(.full),
                    isPrimary: false,
                    isDisabled: model.busy || model.recording || model.recordStarting
                ) {
                    onCapture("full")
                }
            }
            .padding(.horizontal, 12)

            // Post-capture mode quick switcher (A / B)
            HStack(spacing: 8) {
                Text(L("截后模式"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    modeSegment(title: L("居中编辑"), mode: .editor)
                    modeSegment(title: L("就地标注"), mode: .inline)
                }
                .padding(2)
                .background(Theme.control)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            .padding(.horizontal, 14)
            .padding(.top, 11)
            .padding(.bottom, 10)

            dividerLine

            // Action Rows (All Stage 1–4 features)
            VStack(spacing: 2) {
                if model.recording {
                    HStack(spacing: 6) {
                        if model.recordingPaused {
                            Image(systemName: "pause.circle.fill")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(Theme.warning)
                        } else {
                            Circle()
                                .fill(Theme.danger)
                                .frame(width: 8, height: 8)
                        }
                        Text(model.recordingPaused ? L("已暂停") : L("正在录屏"))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(model.recordingPaused ? Theme.warning : Theme.danger)
                        Text(model.recordingDurationText)
                            .font(Theme.Typography.mono(11.5, weight: .semibold))
                            .foregroundStyle(model.recordingPaused ? Theme.warning : Theme.danger)
                        Spacer()
                        Button(action: onTogglePauseRecord) {
                            Image(systemName: model.recordingPaused ? "play.fill" : "pause.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .frame(width: 24, height: 22)
                                .background(Theme.control)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help(model.recordingPaused ? L("继续录制") : L("暂停录制"))
                        Button(action: onStopRecord) {
                            HStack(spacing: 4) {
                                Image(systemName: "stop.fill").font(.system(size: 9))
                                Text(L("停止"))
                                    .font(.system(size: 11.5, weight: .semibold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Theme.danger)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(model.recordingPaused ? Theme.control : Theme.dangerTint)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                            .strokeBorder((model.recordingPaused ? Theme.warning : Theme.danger).opacity(0.35), lineWidth: 0.5)
                    )
                    .padding(.horizontal, 2)
                    .padding(.bottom, 2)
                }
                PopoverActionRow(
                    icon: "text.viewfinder",
                    title: L("截图并提取文字 (OCR)"),
                    trailing: nil,
                    isDisabled: model.busy || model.recording || model.recordStarting
                ) {
                    onCapture("ocr")
                }
                if !model.recording {
                    PopoverActionRow(
                        icon: "record.circle",
                        title: L("屏幕录制"),
                        trailing: shortcuts.display(.record),
                        isDisabled: model.busy || model.recordStarting
                    ) {
                        onStartRecord()
                    }
                }
                PopoverActionRow(
                    icon: "rectangle.split.1x2",
                    title: L("拼接长图…"),
                    trailing: nil,
                    isDisabled: model.busy || model.recording || model.recordStarting
                ) {
                    onScrollStitch()
                }
                PopoverActionRow(
                    icon: "macwindow",
                    title: L("打开主编辑器"),
                    trailing: nil
                ) {
                    onOpenMain()
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)

            dividerLine

            // Recent Captures Section (Stage 2)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(L("最近截图"))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    if !model.history.isEmpty {
                        Button(action: onClearRecent) {
                            Text(L("清空"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .buttonStyle(.plain)
                        .help(L("清空最近截图"))
                    }
                    Text("\(model.history.count) / \(model.recentStore.maxCount)")
                        .font(Theme.Typography.mono(10.5, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 6)

                if model.history.isEmpty {
                    Text(L("暂无最近截图"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 5) {
                        ForEach(Array(model.history.prefix(3))) { item in
                            PopoverRecentRow(
                                item: item,
                                thumbnail: model.recentStore.thumbnail(for: item),
                                isCopied: copiedItemID == item.id,
                                onOpen: { onOpenRecent(item) },
                                onCopy: {
                                    if onCopyRecent(item) {
                                        copiedItemID = item.id
                                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                                            if copiedItemID == item.id { copiedItemID = nil }
                                        }
                                    }
                                }
                            )
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)

            dividerLine

            // System Rows
            VStack(spacing: 2) {
                PopoverActionRow(
                    icon: "arrow.clockwise",
                    title: L("检查更新…"),
                    trailing: nil
                ) {
                    onCheckUpdates()
                }
                PopoverActionRow(
                    icon: "gearshape",
                    title: L("设置…"),
                    trailing: "⌘,"
                ) {
                    onOpenSettings()
                }
                PopoverActionRow(
                    icon: "power",
                    title: L("退出轻截图"),
                    trailing: "⌘Q"
                ) {
                    onQuit()
                }
            }
            .padding(.horizontal, 6)
            .padding(.top, 6)
            .padding(.bottom, 8)
        }
        .frame(width: 282)
        .floatingGlassChrome(cornerRadius: Theme.Radius.popover, material: .popover, fallback: Theme.panel)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }

    private var dividerLine: some View {
        Rectangle()
            .fill(Theme.borderHairline)
            .frame(height: 0.5)
            .padding(.horizontal, 12)
    }

    private func modeSegment(title: String, mode: PostCaptureMode) -> some View {
        let selected = prefs.postCaptureMode == mode
        return Button {
            withAnimation(.easeOut(duration: 0.14)) {
                prefs.postCaptureMode = mode
            }
        } label: {
            Text(title)
                .font(.system(size: 11, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(selected ? Theme.card : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                .shadow(color: selected ? Color.black.opacity(0.08) : .clear, radius: 1.5, y: 0.5)
        }
        .buttonStyle(.plain)
    }
}

private struct PopoverRecentRow: View {
    let item: RecentItem
    let thumbnail: NSImage?
    let isCopied: Bool
    let onOpen: () -> Void
    let onCopy: () -> Void
    @State private var hovering = false
    @State private var hoveringCopy = false

    var body: some View {
        HStack(spacing: 9) {
            Button(action: onOpen) {
                HStack(spacing: 9) {
                    Group {
                        if let thumbnail {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                        } else {
                            Color.gray.opacity(0.15)
                        }
                    }
                    .frame(width: 42, height: 29)
                    .background(Theme.thumb)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
                    )

                    VStack(alignment: .leading, spacing: 2.5) {
                        Text(item.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(spacing: 4) {
                            Text(item.date, format: .dateTime.hour().minute())
                            Text("·")
                            Text(verbatim: "\(item.pixelWidth) × \(item.pixelHeight)")
                        }
                        .font(Theme.Typography.mono(9.5, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(action: onCopy) {
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 11.5, weight: isCopied ? .bold : .medium))
                    .foregroundStyle(isCopied ? Theme.accent : (hoveringCopy ? Theme.textPrimary : Theme.textSecondary))
                    .frame(width: 26, height: 26)
                    .background(isCopied ? Theme.accentTint : (hoveringCopy ? Theme.controlHover : Theme.control))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L("复制图片"))
            .onHover { hoveringCopy = $0 }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 6)
        .background(hovering ? Theme.controlHover : Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: 8.5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
        )
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
    }
}

private struct CaptureTileButton: View {
    let icon: String
    let title: String
    let shortcut: String
    let isPrimary: Bool
    let isDisabled: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(isPrimary ? Theme.textOnAccent : Theme.accent)
                    .frame(height: 20)
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isPrimary ? Theme.textOnAccent : Theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(shortcut)
                    .font(Theme.Typography.mono(10.5, weight: .medium))
                    .foregroundStyle(isPrimary ? Theme.textOnAccent.opacity(0.76) : Theme.textTertiary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 11)
            .padding(.horizontal, 4)
            .background(
                isPrimary
                    ? (hovering ? Theme.accentHover : Theme.accent)
                    : (hovering ? Theme.controlHover : Theme.card)
            )
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .strokeBorder(
                        isPrimary ? Color.white.opacity(0.18) : Theme.borderHairline,
                        lineWidth: 0.5
                    )
            )
            .shadow(color: Color.black.opacity(isPrimary ? 0.14 : 0.05), radius: 2, y: 1)
            .opacity(isDisabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct PopoverActionRow: View {
    let icon: String
    let title: String
    let trailing: String?
    var iconColor: Color = Theme.textSecondary
    var trailingColor: Color = Theme.textTertiary
    var isDisabled: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hovering && !isDisabled ? Theme.accent : iconColor)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12.5, weight: .regular))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(Theme.Typography.mono(11, weight: .medium))
                        .foregroundStyle(trailingColor)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6.5)
            .background(hovering && !isDisabled ? Theme.control : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
            .opacity(isDisabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
    }
}
