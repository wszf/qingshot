import AppKit
import AVFoundation
import Combine
import Foundation
import ScreenCaptureKit

@MainActor enum MicrophonePermission {
    static func requestIfNeeded() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            if !granted {
                showDeniedAlert()
            }
            return granted
        case .denied, .restricted:
            showDeniedAlert()
            return false
        @unknown default:
            return false
        }
    }

    static func showDeniedAlert() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("需要麦克风权限")
        alert.informativeText = L("已在系统设置中拒绝麦克风访问，已自动关闭麦克风录制。你可以在「系统设置 → 隐私与安全性 → 麦克风」中允许 QingShot。")
        alert.addButton(withTitle: L("打开系统设置"))
        alert.addButton(withTitle: L("继续无麦克风录制"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

@MainActor final class RecordingSessionController: ObservableObject {
    @Published private(set) var state: RecordingState = .idle
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var elapsedText: String = "00:00"
    @Published private(set) var micMuted: Bool = false
    @Published private(set) var activeTarget: RecordingTarget?

    let prefsStore: RecordingPreferencesStore
    weak var shotModel: ShotModel?

    private var frozenSelectionSession: FrozenCaptureSession?
    private var lastSnapshot: FrozenCapture.Snapshot?
    private let setupOverlay = RecordingSetupOverlayController()
    private let setupBar = RecordingSetupBarPanel()
    private let countdownOverlay = RecordingCountdownOverlay()
    private let borderWindow = RecordingBorderWindow()
    private let hudPanel = RecordingHUDPanel()
    private let hudModel = RecordingHUDModel()
    private let resultPanel = RecordingResultPanelController()
    private let toastPanel = RecordingToastPanel()

    private var recorder: ScreenRecorder?
    private var tempSessionDir: URL?
    private var stopwatch = RecordingStopwatch()
    private var uiTimer: Timer?
    private var diskTimer: Timer?
    private var windowTrackTimer: Timer?
    private var countdownTask: Task<Void, Never>?
    private var countdownKeyMonitor: Any?
    private var sleepObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var prefsSink: AnyCancellable?
    private var noticeClearWork: DispatchWorkItem?

    private var wasMainWindowVisibleBeforeRecording = false
    private var pendingTerminationReply = false
    private var mainDisplayHeight: CGFloat = 0

    var isRecordingOrPaused: Bool { state.isRecordingOrPaused }
    var isPaused: Bool { state == .paused }
    var isBusy: Bool { state.isBusy }

    init(prefsStore: RecordingPreferencesStore? = nil) {
        let store = prefsStore ?? .shared
        self.prefsStore = store
        prefsSink = store.$settings.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, self.state == .setup, let target = self.activeTarget else { return }
            self.setupOverlay.update(target: target, resolution: self.prefsStore.settings.resolution)
            self.refreshSetupBar(target: target)
        }
    }

    // MARK: - Entry & Selection

    func startFlow(initialMode: String = "area") {
        let mouseScreen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let action = RecordingStartPolicy.evaluate(
            state: state,
            modelBusy: shotModel?.busy ?? false,
            hasScreenPermission: true
        )
        switch action {
        case .stopActiveRecording:
            toastPanel.show(kind: .saving, text: L("正在停止录屏…"), on: mouseScreen, autoDismissAfter: 2.0)
            stop()
            return
        case .cancelPreparing:
            cancelPreparing(showToast: true)
            return
        case .blockedSaving:
            toastPanel.show(kind: .warning, text: L("上一次录屏仍在保存，请稍候"), on: mouseScreen, autoDismissAfter: 2.5)
            shotModel?.status = L("上一次录屏仍在保存，请稍候")
            return
        case .blockedModelBusy:
            toastPanel.show(kind: .warning, text: L("正在进行截图或识别，请稍后再试"), on: mouseScreen, autoDismissAfter: 2.5)
            shotModel?.status = L("正在进行截图或识别，请稍后再试")
            return
        case .recoverFromFailed:
            finishCleanup()
        case .blockedNoPermission, .proceed:
            break
        }

        guard let model = shotModel else {
            toastPanel.show(kind: .warning, text: L("录屏模块尚未就绪，请稍后再试"), on: mouseScreen, autoDismissAfter: 2.5)
            return
        }
        guard model.ensureScreenCaptureAccess() else { return }

        // Show immediate visible feedback BEFORE hiding windows or freezing screens.
        // Do NOT call NSApp.hide(nil) so the preparing toast stays visible; FrozenCapture excludes ownPID.
        toastPanel.show(kind: .preparing, text: L("正在准备录屏…"), on: mouseScreen, autoDismissAfter: nil)
        transition(to: .selecting)
        wasMainWindowVisibleBeforeRecording = model.window?.isVisible ?? false
        model.postCapture.close()
        resultPanel.close()
        model.window?.orderOut(nil)
        model.pins.forEach { $0.orderOut(nil) }
        model.status = L("正在准备录屏…")

        Task { @MainActor [weak self] in
            // Short yield so the ordered-out main window leaves the compositor before freezing.
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard let self, self.state == .selecting else { return }
            do {
                let snapshot = try await FrozenCapture.take()
                guard self.state == .selecting else { return }
                self.lastSnapshot = snapshot
                self.mainDisplayHeight = snapshot.mainDisplayHeight
                self.toastPanel.dismiss()
                NSApp.activate(ignoringOtherApps: true)
                self.shotModel?.status = L("拖动选择录制区域 · 单击窗口 · 双击录制整屏 · Esc 取消")
                self.launchFrozenSelector(snapshot: snapshot, mode: initialMode)
            } catch {
                self.toastPanel.dismiss()
                self.restoreWindowAndPins()
                self.transition(to: .idle)
                self.shotModel?.status = L("无法启动录制选区，请检查屏幕录制权限")
                self.showFreezeFailureAlert(error: error)
            }
        }
    }

    private func showFreezeFailureAlert(error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("无法启动屏幕录制")
        alert.informativeText = L("获取屏幕画面失败，请确认已在「系统设置 → 隐私与安全性 → 录屏与系统录音」中允许 QingShot（授权后需重启应用）。\n\n详细信息：{0}", error.localizedDescription)
        alert.addButton(withTitle: L("打开系统设置"))
        alert.addButton(withTitle: L("好"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func launchFrozenSelector(snapshot: FrozenCapture.Snapshot, mode: String) {
        let session = FrozenCaptureSession(
            snapshot: snapshot,
            purpose: .recording,
            mode: mode,
            autoDetectWindows: PreferencesStore.shared.autoDetectWindows
        ) { [weak self] selection, frame in
            guard let self else { return }
            self.frozenSelectionSession = nil
            guard let selection else {
                self.restoreWindowAndPins()
                self.lastSnapshot = nil
                self.transition(to: .idle)
                self.shotModel?.status = L("已取消录屏")
                self.toastPanel.show(kind: .cancelled, text: L("已取消录屏选区"), autoDismissAfter: 1.6)
                return
            }
            let target = self.makeTarget(from: selection, frame: frame, snapshot: snapshot)
            self.enterSetup(target: target)
        }
        self.frozenSelectionSession = session
        session.start()
    }

    private func makeTarget(
        from selection: CaptureSelection,
        frame: FrozenFrame?,
        snapshot: FrozenCapture.Snapshot
    ) -> RecordingTarget {
        let matchedFrame = frame
            ?? snapshot.frames.first(where: { $0.frame.intersects(selection.rect) })
            ?? snapshot.frames.first
        let scale = matchedFrame?.scale ?? NSScreen.main?.backingScaleFactor ?? 2
        let displayID = matchedFrame?.displayID ?? CGMainDisplayID()
        let displayFrame = matchedFrame?.frame ?? NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        if let windowID = selection.windowID {
            let win = snapshot.windows.first(where: { $0.id == windowID })
            return .window(
                windowID: windowID,
                title: win?.title ?? "",
                owner: win?.owner ?? L("窗口"),
                initialRect: selection.unclippedWindowRect ?? selection.rect,
                scale: scale
            )
        }
        let isFullDisplay = abs(selection.rect.width - displayFrame.width) < 2
            && abs(selection.rect.height - displayFrame.height) < 2
        if isFullDisplay {
            return .display(displayID: displayID, displayFrame: displayFrame, scale: scale)
        }
        return .area(
            displayID: displayID,
            globalRect: selection.rect,
            displayFrame: displayFrame,
            scale: scale
        )
    }

    // MARK: - Setup State

    private func enterSetup(target: RecordingTarget) {
        activeTarget = target
        transition(to: .setup)
        shotModel?.status = L("调整录制范围或音频选项 · 回车开始录制 · Esc 取消")

        setupOverlay.onSelectionChanged = { [weak self] updated in
            guard let self else { return }
            self.activeTarget = updated
            self.refreshSetupBar(target: updated)
        }
        setupOverlay.onStartRequested = { [weak self] in self?.beginCountdownOrRecord() }
        setupOverlay.onCancelRequested = { [weak self] in self?.cancelPreparing(showToast: true) }

        NSApp.activate(ignoringOtherApps: true)
        setupOverlay.show(target: target, resolution: prefsStore.settings.resolution)
        refreshSetupBar(target: target)
    }

    private func refreshSetupBar(target: RecordingTarget) {
        setupBar.show(
            target: target,
            prefs: prefsStore,
            onSelectScope: { [weak self] scope in self?.switchScope(to: scope) },
            onToggleMicrophone: { [weak self] wantOn in self?.toggleSetupMicrophone(wantOn) },
            onStart: { [weak self] in self?.beginCountdownOrRecord() },
            onCancel: { [weak self] in self?.cancelPreparing(showToast: true) }
        )
    }

    private func switchScope(to scope: RecordingScopeMode) {
        guard state == .setup else { return }
        switch scope {
        case .window:
            setupOverlay.close()
            setupBar.close()
            transition(to: .selecting)
            if let snapshot = lastSnapshot {
                launchFrozenSelector(snapshot: snapshot, mode: "window")
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if let snapshot = try? await FrozenCapture.take() {
                        self.lastSnapshot = snapshot
                        self.mainDisplayHeight = snapshot.mainDisplayHeight
                        self.launchFrozenSelector(snapshot: snapshot, mode: "window")
                    } else {
                        self.cancelPreparing()
                    }
                }
            }

        case .display:
            let mouse = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
                ?? (activeTarget.flatMap { t in NSScreen.screens.first(where: { $0.frame.intersects(t.globalRect) }) })
                ?? NSScreen.main
                ?? NSScreen.screens.first
            guard let screen, let displayID = screen.displayID else { return }
            let next = RecordingTarget.display(
                displayID: displayID,
                displayFrame: screen.frame,
                scale: screen.backingScaleFactor
            )
            activeTarget = next
            setupOverlay.update(target: next, resolution: prefsStore.settings.resolution)
            refreshSetupBar(target: next)

        case .area:
            let current = activeTarget
            let screen = current.flatMap { t in NSScreen.screens.first(where: { $0.frame.intersects(t.globalRect) }) }
                ?? NSScreen.main
                ?? NSScreen.screens.first
            guard let screen, let displayID = screen.displayID else { return }
            let areaRect: NSRect
            if case .area(_, let existing, _, _) = current {
                areaRect = existing
            } else {
                let w = min(960, screen.frame.width * 0.6)
                let h = min(600, screen.frame.height * 0.6)
                areaRect = NSRect(
                    x: (screen.frame.midX - w / 2).rounded(),
                    y: (screen.frame.midY - h / 2).rounded(),
                    width: w.rounded(),
                    height: h.rounded()
                )
            }
            let next = RecordingTarget.area(
                displayID: displayID,
                globalRect: areaRect,
                displayFrame: screen.frame,
                scale: screen.backingScaleFactor
            )
            activeTarget = next
            setupOverlay.update(target: next, resolution: prefsStore.settings.resolution)
            refreshSetupBar(target: next)
        }
    }

    private func toggleSetupMicrophone(_ enable: Bool) {
        if !enable {
            prefsStore.settings.capturesMicrophone = false
            return
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let granted = await MicrophonePermission.requestIfNeeded()
            self.prefsStore.settings.capturesMicrophone = granted
        }
    }

    func cancelPreparing(showToast: Bool = false) {
        let screen = activeTarget.flatMap { t in NSScreen.screens.first(where: { $0.frame.intersects(t.globalRect) }) }
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
        countdownTask?.cancel()
        countdownTask = nil
        removeCountdownMonitor()
        countdownOverlay.close()
        frozenSelectionSession?.cancel()
        frozenSelectionSession = nil
        setupOverlay.close()
        setupBar.close()
        toastPanel.dismiss()
        lastSnapshot = nil
        activeTarget = nil
        restoreWindowAndPins()
        transition(to: .idle)
        shotModel?.status = L("已取消录屏")
        if showToast {
            toastPanel.show(kind: .cancelled, text: L("已取消录屏选区"), on: screen, autoDismissAfter: 1.8)
        }
    }

    // MARK: - Countdown & Start Capture

    private func beginCountdownOrRecord() {
        guard state == .setup, let target = activeTarget else { return }
        let saveDir = PreferencesStore.shared.recordingDirectoryURL
        do {
            try RecordingExporter.validateSaveDirectory(saveDir)
        } catch {
            setupOverlay.close()
            setupBar.close()
            restoreWindowAndPins()
            transition(to: .idle)
            shotModel?.alert(L("无法开始录屏"), error.localizedDescription)
            return
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            var settings = self.prefsStore.settings
            if settings.capturesMicrophone {
                let granted = await MicrophonePermission.requestIfNeeded()
                if !granted {
                    self.prefsStore.settings.capturesMicrophone = false
                    settings.capturesMicrophone = false
                }
            }
            self.setupOverlay.close()
            self.setupBar.close()
            self.lastSnapshot = nil

            let seconds = settings.countdown.rawValue
            if seconds > 0 {
                self.runCountdown(seconds: seconds, target: target, settings: settings)
            } else {
                // Brief pause so setup overlay windows fully clear the compositor before capture begins
                try? await Task.sleep(nanoseconds: 120_000_000)
                await self.startActualRecording(target: target, settings: settings)
            }
        }
    }

    private func runCountdown(seconds: Int, target: RecordingTarget, settings: RecordingSettings) {
        installCountdownMonitor()
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for remaining in stride(from: seconds, through: 1, by: -1) {
                if Task.isCancelled { return }
                self.transition(to: .countdown(remaining))
                self.countdownOverlay.show(number: remaining, centeredIn: target.globalRect)
                self.shotModel?.status = L("即将在 {0} 秒后开始录制… (Esc 取消)", "\(remaining)")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            self.removeCountdownMonitor()
            self.countdownOverlay.close()
            // Ensure countdown window is completely gone before SCStream starts
            try? await Task.sleep(nanoseconds: 120_000_000)
            if Task.isCancelled { return }
            await self.startActualRecording(target: target, settings: settings)
        }
    }

    private func installCountdownMonitor() {
        removeCountdownMonitor()
        countdownKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 {
                self?.cancelPreparing(showToast: true)
                return nil
            }
            return event
        }
    }

    private func removeCountdownMonitor() {
        if let m = countdownKeyMonitor {
            NSEvent.removeMonitor(m)
            countdownKeyMonitor = nil
        }
    }

    private func startActualRecording(target: RecordingTarget, settings: RecordingSettings) async {
        let tempDir: URL
        do {
            tempDir = try RecordingExporter.makeTemporarySessionDirectory()
        } catch {
            restoreWindowAndPins()
            transition(to: .idle)
            shotModel?.alert(L("无法开始录屏"), error.localizedDescription)
            return
        }

        let rec = ScreenRecorder()
        self.recorder = rec
        self.tempSessionDir = tempDir
        self.micMuted = false
        rec.onUnexpectedStop = { [weak self] error in
            guard let self else { return }
            self.handleUnexpectedStop(error: error)
        }

        do {
            try await rec.start(target: target, settings: settings, tempDirectory: tempDir)
            stopwatch.start()
            elapsedSeconds = 0
            elapsedText = "00:00"
            transition(to: .recording)

            hudModel.state = .recording
            hudModel.elapsedText = "00:00"
            hudModel.micEnabled = settings.capturesMicrophone
            hudModel.micMuted = false
            hudModel.notice = nil

            if target.scopeMode != .display {
                borderWindow.show(around: target.globalRect)
            }
            hudPanel.show(
                target: target,
                state: hudModel,
                onTogglePause: { [weak self] in self?.togglePause() },
                onToggleMicMute: { [weak self] in self?.toggleMicMute() },
                onStop: { [weak self] in self?.stop() }
            )

            startRuntimeMonitors(for: target)
            shotModel?.status = L("正在录制屏幕 · 点击浮条或菜单栏可暂停/停止")
            let targetScreen = NSScreen.screens.first(where: { $0.frame.intersects(target.globalRect) }) ?? NSScreen.main
            let stopKey = ShortcutStore.shared.display(.record)
            toastPanel.show(
                kind: .recordingStarted,
                text: L("开始录制 · {0} 停止", stopKey),
                on: targetScreen,
                autoDismissAfter: 1.8
            )
        } catch {
            rec.forceTeardown()
            RecordingExporter.cleanupDirectory(tempDir)
            self.recorder = nil
            self.tempSessionDir = nil
            self.activeTarget = nil
            restoreWindowAndPins()
            transition(to: .idle)
            shotModel?.alert(L("无法开始录屏"), error.localizedDescription)
        }
    }

    // MARK: - Pause / Resume / Mute / Stop

    func togglePause() {
        guard let rec = recorder else { return }
        let targetScreen = activeTarget.flatMap { t in NSScreen.screens.first(where: { $0.frame.intersects(t.globalRect) }) } ?? NSScreen.main
        if state == .recording {
            stopwatch.pause()
            refreshElapsed()
            transition(to: .paused)
            hudModel.state = .paused
            shotModel?.status = L("录屏已暂停 · 点击继续或停止保存")
            toastPanel.show(kind: .paused, text: L("已暂停"), on: targetScreen, autoDismissAfter: 1.6)
            Task { @MainActor [weak self] in
                do {
                    try await rec.pause()
                } catch {
                    self?.stop(reason: L("暂停录屏失败，已尝试保存已录内容：{0}", error.localizedDescription))
                }
            }
        } else if state == .paused {
            Task { @MainActor [weak self] in
                guard let self else { return }
                do {
                    try await rec.resume()
                    self.stopwatch.resume()
                    self.transition(to: .recording)
                    self.hudModel.state = .recording
                    self.shotModel?.status = L("正在录制屏幕 · 点击浮条或菜单栏可暂停/停止")
                    self.toastPanel.show(kind: .resumed, text: L("继续录制"), on: targetScreen, autoDismissAfter: 1.6)
                } catch {
                    self.stop(reason: L("继续录屏失败，已尝试保存已录内容：{0}", error.localizedDescription))
                }
            }
        }
    }

    func toggleMicMute() {
        guard state.isRecordingOrPaused, let rec = recorder, hudModel.micEnabled else { return }
        let nextMuted = !micMuted
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await rec.setMicrophoneMuted(nextMuted)
                self.micMuted = nextMuted
                self.hudModel.micMuted = nextMuted
            } catch {
                self.showHUDNotice(L("切换麦克风静音失败"))
            }
        }
    }

    func stop(reason: String? = nil) {
        guard state.isRecordingOrPaused else {
            if state.isPreparingOverlay {
                cancelPreparing()
            }
            return
        }
        stopRuntimeMonitors()
        stopwatch.stop()
        refreshElapsed()
        transition(to: .finishing)
        hudModel.state = .finishing
        hudPanel.resizeToFitIfNeeded()
        shotModel?.status = L("正在保存…")
        let saveScreen = activeTarget.flatMap { t in NSScreen.screens.first(where: { $0.frame.intersects(t.globalRect) }) } ?? NSScreen.main
        toastPanel.show(kind: .saving, text: L("正在保存…"), on: saveScreen, autoDismissAfter: nil)

        let rec = recorder
        let tempDir = tempSessionDir
        let target = activeTarget
        let settings = prefsStore.settings
        let saveDir = PreferencesStore.shared.recordingDirectoryURL

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.finishCleanup()
                RecordingExporter.cleanupDirectory(tempDir)
                if self.pendingTerminationReply {
                    self.pendingTerminationReply = false
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }

            let segments = await rec?.stop() ?? []
            let ext = rec?.resolvedFileExtension ?? settings.format.fileExtension
            let fileType = rec?.resolvedFileType ?? settings.format.avFileType
            let destination = RecordingFileNaming.uniqueURL(in: saveDir, fileExtension: ext)

            do {
                try FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
                let savedURL = try await RecordingExporter.finalizeSegments(segments, to: destination, fileType: fileType)
                let artifact = await RecordingExporter.inspectArtifact(at: savedURL)

                self.borderWindow.close()
                self.hudPanel.close()
                self.toastPanel.dismiss()
                self.transition(to: .idle)
                self.shotModel?.status = L("录屏已保存：{0}", savedURL.lastPathComponent)

                if let reason {
                    self.shotModel?.alert(L("录屏已自动停止并保存"), reason)
                }
                if !self.pendingTerminationReply {
                    if settings.revealInFinderAfterSave {
                        NSWorkspace.shared.activateFileViewerSelecting([savedURL])
                    }
                    if settings.showResultPanel {
                        let screen = target.flatMap { t in NSScreen.screens.first(where: { $0.frame.intersects(t.globalRect) }) }
                        self.resultPanel.show(artifact: artifact, on: screen)
                    } else {
                        self.toastPanel.show(kind: .saved, text: L("录屏已保存"), on: saveScreen, autoDismissAfter: 2.2)
                        if self.wasMainWindowVisibleBeforeRecording {
                            self.restoreWindowAndPins()
                        }
                    }
                }
            } catch {
                self.borderWindow.close()
                self.hudPanel.close()
                self.toastPanel.dismiss()
                self.restoreWindowAndPins()
                self.transition(to: .idle)
                self.shotModel?.status = L("保存录屏失败")
                if !self.pendingTerminationReply {
                    self.shotModel?.alert(L("停止录屏失败"), error.localizedDescription)
                }
            }
        }
    }

    private func handleUnexpectedStop(error: Error) {
        guard state.isRecordingOrPaused else { return }
        stop(reason: L("录制因系统或目标窗口变化中断，已保存已录制内容。（{0}）", error.localizedDescription))
    }

    private func finishCleanup() {
        stopRuntimeMonitors()
        borderWindow.close()
        hudPanel.close()
        countdownOverlay.close()
        setupOverlay.close()
        setupBar.close()
        recorder = nil
        tempSessionDir = nil
        activeTarget = nil
        micMuted = false
        hudModel.notice = nil
        if state != .idle {
            transition(to: .idle)
        }
    }

    // MARK: - Runtime Monitors (Stopwatch, Disk Space, Window Tracking, Sleep & Display)

    private func startRuntimeMonitors(for target: RecordingTarget) {
        stopRuntimeMonitors()

        uiTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshElapsed()
            }
        }

        diskTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state.isRecordingOrPaused else { return }
                let saveDir = PreferencesStore.shared.recordingDirectoryURL
                if let avail = RecordingExporter.availableDiskBytes(at: saveDir),
                   avail < RecordingExporter.minimumActiveDiskBytes {
                    self.stop(reason: L("磁盘可用空间过低，已自动停止并保存当前录屏。"))
                }
            }
        }

        if case .window(let windowID, _, _, _, _) = target {
            if mainDisplayHeight <= 0 {
                mainDisplayHeight = CGDisplayBounds(CGMainDisplayID()).height
            }
            windowTrackTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.state.isRecordingOrPaused else { return }
                    let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]] ?? []
                    guard let info = list.first,
                          let raw = info[kCGWindowBounds as String] as? [String: Any],
                          let cgBounds = CGRect(dictionaryRepresentation: raw as CFDictionary) else { return }
                    let appKitRect = WindowDetection.cgRectToAppKitGlobal(cgBounds, mainDisplayHeight: self.mainDisplayHeight)
                    if appKitRect.width >= 20, appKitRect.height >= 20 {
                        self.borderWindow.update(around: appKitRect)
                    }
                }
            }
        }

        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state.isRecordingOrPaused else { return }
                self.stop(reason: L("系统即将进入休眠，已自动停止并保存录屏。"))
            }
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.state.isRecordingOrPaused,
                      let targetDisplayID = self.activeTarget?.displayID else { return }
                let stillConnected = NSScreen.screens.contains { $0.displayID == targetDisplayID }
                if !stillConnected {
                    self.stop(reason: L("目标显示器已断开，已自动停止并保存已录内容。"))
                }
            }
        }
    }

    private func stopRuntimeMonitors() {
        uiTimer?.invalidate(); uiTimer = nil
        diskTimer?.invalidate(); diskTimer = nil
        windowTrackTimer?.invalidate(); windowTrackTimer = nil
        if let obs = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
            sleepObserver = nil
        }
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
    }

    private func refreshElapsed() {
        let secs = stopwatch.elapsed()
        elapsedSeconds = secs
        let text = RecordingStopwatch.format(secs)
        if text != elapsedText {
            elapsedText = text
            hudModel.elapsedText = text
        }
    }

    // MARK: - Screenshot Blocking Notice & App Termination

    func notifyScreenshotBlocked() {
        let message = L("录制中暂不支持截图，请先停止录制")
        shotModel?.status = message
        showHUDNotice(message)
    }

    private func showHUDNotice(_ text: String) {
        guard state.isRecordingOrPaused else { return }
        hudModel.notice = text
        hudPanel.resizeToFitIfNeeded()
        noticeClearWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.hudModel.notice = nil
            self.hudPanel.resizeToFitIfNeeded()
        }
        noticeClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6, execute: work)
    }

    func handleApplicationTermination() -> NSApplication.TerminateReply {
        if state.isPreparingOverlay {
            cancelPreparing()
            return .terminateNow
        }
        if state.isRecordingOrPaused || state == .finishing {
            pendingTerminationReply = true
            if state.isRecordingOrPaused {
                stop()
            }
            return .terminateLater
        }
        return .terminateNow
    }

    private func restoreWindowAndPins() {
        shotModel?.pins.forEach { $0.orderFrontRegardless() }
        if wasMainWindowVisibleBeforeRecording {
            wasMainWindowVisibleBeforeRecording = false
            shotModel?.showWindow()
        }
    }

    private var isFailedState: Bool {
        if case .failed = state { return true }
        return false
    }

    private func transition(to next: RecordingState) {
        state = next
    }
}
