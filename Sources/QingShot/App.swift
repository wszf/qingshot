import AppKit
import SwiftUI
import Carbon
import Combine
import Sparkle

@main struct QingShotMain {
    static func main() {
        let app = NSApplication.shared
        if CommandLine.arguments.contains("--shortcut-self-test") {ShortcutTests.run();return}
        if CommandLine.arguments.contains("--localization-self-test") {LocalizationTests.run();return}
        if CommandLine.arguments.contains("--self-test") {SelfTest.run();return}
        if let idx = CommandLine.arguments.firstIndex(of: "--render-ui-snapshots") {
            let dir = CommandLine.arguments.indices.contains(idx + 1) ? CommandLine.arguments[idx + 1] : ".build/ui-snapshots"
            UISnapshots.run(outputDir: dir)
            return
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--render-watermark-samples") {
            let dir = CommandLine.arguments.indices.contains(idx + 1) ? CommandLine.arguments[idx + 1] : ".build/watermark-samples"
            UISnapshots.renderWatermarkSamples(outputDir: dir)
            return
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--render-auto-color-samples") {
            let dir = CommandLine.arguments.indices.contains(idx + 1) ? CommandLine.arguments[idx + 1] : ".build/watermark-auto-color"
            UISnapshots.renderAutoColorSamples(outputDir: dir)
            return
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--record-smoke-test") {
            let dir = CommandLine.arguments.indices.contains(idx + 1) ? CommandLine.arguments[idx + 1] : NSTemporaryDirectory() + "qingshot-record-smoke"
            UISnapshots.runRecordingSmokeTest(outputDir: dir)
            return
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--record-overlay-smoke-test") {
            let dir = CommandLine.arguments.indices.contains(idx + 1) ? CommandLine.arguments[idx + 1] : NSTemporaryDirectory() + "qingshot-record-overlay-smoke"
            UISnapshots.runRecordingOverlaySmokeTest(outputDir: dir)
            return
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--export-size-report") {
            let dir = CommandLine.arguments.indices.contains(idx + 1) ? CommandLine.arguments[idx + 1] : NSTemporaryDirectory() + "qingshot-export-size-report"
            UISnapshots.runExportSizeReport(outputDir: dir)
            return
        }
        let delegate = AppDelegate(); app.delegate = delegate; app.setActivationPolicy(.regular); app.run()
        withExtendedLifetime(delegate) {}
    }
}
@MainActor final class UpdateManager:ObservableObject {
    static let shared = UpdateManager()
    let controller:SPUStandardUpdaterController
    @Published private(set) var automaticallyChecksForUpdates:Bool

    private init() {
        let isAppBundle = Bundle.main.bundleURL.pathExtension == "app"
        controller = SPUStandardUpdaterController(startingUpdater: isAppBundle, updaterDelegate: nil, userDriverDelegate: nil)
        automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
    }
    func setAutomaticChecks(_ enabled:Bool) {
        controller.updater.automaticallyChecksForUpdates = enabled
        automaticallyChecksForUpdates = enabled
    }
    func checkForUpdates() {controller.checkForUpdates(nil)}
}

@MainActor final class AppDelegate:NSObject,NSApplicationDelegate {
    let model = ShotModel.shared
    var statusItem:NSStatusItem!
    let statusPopover = MenuBarPopoverController()
    let shortcuts = ShortcutStore.shared
    lazy var settingsController = SettingsController(shortcuts:shortcuts)
    var shortcutObserver:AnyCancellable?
    var handler:EventHandlerRef?
    var recordObserver:AnyCancellable?
    var recordPauseObserver:AnyCancellable?
    var recordTimerObserver:AnyCancellable?
    var languageObserver:AnyCancellable?
    func applicationDidFinishLaunching(_ notification:Notification) {
        AppearanceStore.shared.apply()
        let w = NSWindow(contentRect:NSRect(x:0,y:0,width:1180,height:790),styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        w.title = L("轻截图 QingShot"); w.titlebarAppearsTransparent = true; w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView:ContentView(model:model)); w.minSize = CGSize(width:1040,height:730);w.center();model.window = w
        setupMenu(); setupStatus(); setupHotkeys();model.showWindow()
        _ = UpdateManager.shared
        languageObserver = LanguageStore.shared.$selection.dropFirst().receive(on:RunLoop.main).sink { [weak self] _ in
            guard let self else {return}
            self.setupMenu();self.setupStatus();self.settingsController.refreshLanguage();self.shortcuts.refreshLanguage()
            self.model.window?.title = L("轻截图 QingShot")
            if !self.model.busy && !self.model.recordStarting {
                self.model.status = self.model.recording
                    ? (self.model.recordingPaused ? L("录屏已暂停 · 点击继续或停止保存") : L("正在录制屏幕 · 点击浮条或菜单栏可暂停/停止"))
                    : L("准备好，捕捉一个好想法。")
            }
        }
        if CommandLine.arguments.contains("--demo") {model.demo()}
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication) -> Bool {false}
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows:Bool) -> Bool {statusPopover.close();model.showWindow();return true}
    func applicationShouldTerminate(_ sender:NSApplication) -> NSApplication.TerminateReply {
        model.captureSession?.cancel()
        model.scrollStitchSession?.cancel()
        return model.recordingController.handleApplicationTermination()
    }
    func item(_ title:String,_ action:Selector,_ key:String = "") -> NSMenuItem {let i = NSMenuItem(title:title,action:action,keyEquivalent:key);i.target = self;return i}
    func setupMenu() {
        let main = NSMenu()
        let appRoot = NSMenuItem();let app = NSMenu();appRoot.submenu = app;main.addItem(appRoot)
        app.addItem(item(L("关于轻截图"),#selector(about)));app.addItem(item(L("检查更新…"),#selector(checkForUpdates)));app.addItem(item(L("设置…"),#selector(settings),","));app.addItem(.separator());app.addItem(item(L("退出轻截图"),#selector(quit),"q"))
        let fileRoot = NSMenuItem(title:L("文件"),action:nil,keyEquivalent:"");let file = NSMenu(title:L("文件"));fileRoot.submenu = file;main.addItem(fileRoot)
        file.addItem(item(L("区域截图"),#selector(area),"n"));file.addItem(item(L("导入图片…"),#selector(openImage),"o"));file.addItem(item(L("导出图片…"),#selector(save),"s"));file.addItem(item(L("拼接长图…"),#selector(scrollStitch)));file.addItem(item(L("从图片拼接…"),#selector(stitch)));file.addItem(.separator());file.addItem(item(L("关闭窗口"),#selector(closeWindow),"w"))
        let editRoot = NSMenuItem(title:L("编辑"),action:nil,keyEquivalent:"");let edit = NSMenu(title:L("编辑"));editRoot.submenu = edit;main.addItem(editRoot)
        edit.addItem(item(L("撤销标注 / 裁剪"),#selector(undo),"z"));let redo = item(L("重做"),#selector(redoAction),"z");redo.keyEquivalentModifierMask = [.command,.shift];edit.addItem(redo)
        edit.addItem(.separator());edit.addItem(item(L("复制图片"),#selector(copyImage),"c"));edit.addItem(item(L("粘贴图片"),#selector(paste),"v"));edit.addItem(NSMenuItem(title:L("全选"),action:#selector(NSText.selectAll(_:)),keyEquivalent:"a"))
        let windowRoot = NSMenuItem(title:L("窗口"),action:nil,keyEquivalent:"");let win = NSMenu(title:L("窗口"));windowRoot.submenu = win;main.addItem(windowRoot);win.addItem(item(L("显示编辑器"),#selector(show)));win.addItem(item(L("贴图置顶"),#selector(pin)));win.addItem(item(L("试用演示图"),#selector(demo)))
        NSApp.mainMenu = main
    }
    func setupStatus() {
        if statusItem == nil { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: model.recording ? "record.circle.fill" : "viewfinder", accessibilityDescription: L("轻截图"))
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem.menu = nil
        shortcutObserver = shortcuts.$bindings.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self else { return }
            if !self.shortcuts.errors.isEmpty { self.model.status = L("部分快捷键被占用，请到设置中更换。") }
        }
        recordObserver = model.$recording.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.refreshStatusBarRecordingState()
        }
        recordPauseObserver = model.$recordingPaused.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.refreshStatusBarRecordingState()
        }
        recordTimerObserver = model.$recordingDurationText.receive(on: RunLoop.main).sink { [weak self] _ in
            guard let self, self.model.recording else { return }
            self.refreshStatusBarRecordingState()
        }
        refreshStatusBarRecordingState()
    }

    private func refreshStatusBarRecordingState() {
        guard let button = statusItem?.button else { return }
        if model.recording {
            statusItem.length = NSStatusItem.variableLength
            let isPaused = model.recordingPaused
            let symbol = isPaused ? "pause.circle.fill" : "record.circle.fill"
            let tint: NSColor = isPaused ? .systemOrange : .systemRed
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: L("正在录屏，点击菜单停止"))
            button.imagePosition = .imageLeading
            button.contentTintColor = tint
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                .foregroundColor: tint
            ]
            button.attributedTitle = NSAttributedString(string: " " + model.recordingDurationText, attributes: attrs)
        } else {
            statusItem.length = NSStatusItem.squareLength
            button.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: L("轻截图"))
            button.imagePosition = .imageOnly
            button.contentTintColor = nil
            button.title = ""
        }
    }

    @objc func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true)
        if isRightClick {
            statusPopover.close()
            let menu = buildContextMenu()
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
            return
        }
        statusPopover.toggle(
            relativeTo: sender,
            model: model,
            shortcuts: shortcuts,
            onCapture: { [weak self] mode in self?.model.capture(mode) },
            onScrollStitch: { [weak self] in self?.scrollStitch() },
            onStartRecord: { [weak self] in self?.record() },
            onOpenMain: { [weak self] in self?.show() },
            onOpenRecent: { [weak self] item in self?.model.openRecent(item) },
            onCopyRecent: { [weak self] item in self?.model.copyRecent(item) ?? false },
            onClearRecent: { [weak self] in self?.model.clearRecent(confirm: true) },
            onTogglePauseRecord: { [weak self] in self?.togglePauseRecord() },
            onStopRecord: { [weak self] in self?.stopRecord() },
            onCheckUpdates: { [weak self] in self?.checkForUpdates() },
            onOpenSettings: { [weak self] in self?.settings() },
            onQuit: { [weak self] in self?.quit() }
        )
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        if model.recording {
            menu.addItem(item(model.recordingPaused ? L("继续录制") : L("暂停录制"), #selector(togglePauseRecord)))
            menu.addItem(item(L("停止录屏"), #selector(stopRecord)))
            menu.addItem(.separator())
        } else {
            menu.addItem(item(L("屏幕录制") + "   " + shortcuts.display(.record), #selector(record)))
            menu.addItem(.separator())
        }
        menu.addItem(item(L("区域截图") + "   " + shortcuts.display(.area), #selector(area)))
        menu.addItem(item(L("窗口截图") + "   " + shortcuts.display(.window), #selector(windowCapture)))
        menu.addItem(item(L("全屏截图") + "   " + shortcuts.display(.full), #selector(full)))
        menu.addItem(.separator())
        menu.addItem(item(L("设置…"), #selector(settings)))
        menu.addItem(item(L("退出轻截图"), #selector(quit)))
        return menu
    }
    func setupHotkeys() {
        var spec = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(),{ _,event,context in
            guard let event,let context else {return noErr}
            var id = EventHotKeyID();GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&id)
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                guard delegate.shortcuts.recording == nil,
                      let action = CaptureAction.allCases.first(where: { $0.hotkeyID == id.id }) else { return }
                delegate.statusPopover.close()
                if action == .record {
                    if delegate.model.recording { delegate.model.stopRecording() }
                    else { delegate.model.startRecording() }
                } else {
                    delegate.model.capture(action.rawValue)
                }
            }
            return noErr
        },1,&spec,Unmanaged.passUnretained(self).toOpaque(),&handler)
        shortcuts.activate()
        if !shortcuts.errors.isEmpty {model.status = L("部分快捷键被占用，请到设置中更换。")}
    }
    @objc func settings() {statusPopover.close();settingsController.show()}
    func openWatermarkSettings() {statusPopover.close();settingsController.show(tab: .watermark)}
    @objc func checkForUpdates() {statusPopover.close();UpdateManager.shared.checkForUpdates()}

    @objc func about() {statusPopover.close();let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.3.0";model.alert(L("轻截图 QingShot") + " \(version)",L("原生 macOS 截图工具\n截图 · 标注 · 文字识别 · 美化 · 拼接 · 录屏\n截图与识别均在本机处理。\nQingShot Self-Signed 签名开发预览版，未进行 Apple 公证。"))}
    @objc func quit() {statusPopover.close();NSApp.terminate(nil)}
    @objc func area() {statusPopover.close();model.capture("area")}
    @objc func windowCapture() {statusPopover.close();model.capture("window")}
    @objc func full() {statusPopover.close();model.capture("full")}
    @objc func show() {statusPopover.close();model.showWindow()}
    @objc func openImage() {statusPopover.close();model.openImage()}
    @objc func save() {statusPopover.close();model.save()}
    @objc func copyImage() {if let text = NSApp.keyWindow?.firstResponder as? NSTextView {text.copy(nil)} else {model.copy()}}
    @objc func paste() {if let text = NSApp.keyWindow?.firstResponder as? NSTextView {text.paste(nil)} else {model.paste()}}
    @objc func undo() {model.undo()}
    @objc func redoAction() {model.redo()}
    @objc func scrollStitch() {statusPopover.close();model.startScrollStitch()}
    @objc func stitch() {statusPopover.close();model.stitch()}
    @objc func pin() {statusPopover.close();model.pin()}
    @objc func demo() {statusPopover.close();model.demo()}
    @objc func record() {statusPopover.close();model.startRecording()}
    @objc func togglePauseRecord() {statusPopover.close();model.togglePauseRecording()}
    @objc func stopRecord() {statusPopover.close();model.stopRecording()}
    @objc func closeWindow() {NSApp.keyWindow?.performClose(nil)}
}
