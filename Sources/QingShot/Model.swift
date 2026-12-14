import AppKit
import Combine
import SwiftUI
import Vision
import ScreenCaptureKit
import UniformTypeIdentifiers

struct EditState { let image: NSImage; let marks: [Mark] }
struct InlineBackup { let image:NSImage?; let marks:[Mark]; let name:String; let status:String; let undo:[EditState]; let redo:[EditState] }
struct OCRBlock: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let boundingBox: CGRect
    let confidence: Float
}
struct OCRResultData {
    let image: NSImage
    let blocks: [OCRBlock]
    let confidence: Float
    let elapsedMs: Int
}
@MainActor final class ShotModel: ObservableObject {
    static let shared = ShotModel()
    @Published var image: NSImage?
    @Published var marks: [Mark] = []
    @Published var tool: MarkTool = .arrow
    @Published var color: Color = Color(nsColor:NSColor(hex:0xFF4D4F))
    @Published var lineWidth: Double = 5
    @Published var backdrop: Backdrop = .none
    @Published var padding: Double = 64
    @Published var history: [RecentItem] = []
    @Published var status = L("准备好，捕捉一个好想法。")
    @Published var busy = false
    @Published var recording = false
    @Published var recordingPaused = false
    @Published var recordStarting = false
    @Published var recordingElapsedSeconds = 0
    @Published var recordingDurationText = "00:00"
    @Published var showOCR = false
    @Published var ocrText = ""
    @Published var ocrResult: OCRResultData?
    @Published var ocrSheetState: PanelOCRState = .idle
    @Published var ocrSheetNotice: String?
    @Published var name = L("未命名截图")
    @Published var revision = 0
    @Published var watermarkEnabledForSession: Bool = true
    @Published var exportQualityOverride: Int? = nil {
        didSet {
            if let q = exportQualityOverride {
                let clamped = ExportSettings.clampQuality(q)
                if clamped != q {
                    exportQualityOverride = clamped
                    return
                }
            }
            scheduleExportEstimate()
        }
    }
    var undoStack: [EditState] = [], redoStack: [EditState] = []
    var window: NSWindow?
    var quickPanel: NSPanel?
    lazy var postCapture = PostCaptureController(model:self)
    var pins: [NSWindow] = []
    var pinControllers: [PinWindowController] = []
    var ocrSourceImage: NSImage?
    var didRequestScreenAccess = false
    var captureSession: FrozenCaptureSession?
    var scrollStitchSession: ScrollStitchSession?
    var inlineBackup: InlineBackup?
    let recordingController: RecordingSessionController
    let recentStore: RecentCaptureStore
    let watermarkStore: WatermarkStore
    let exportStore: ExportPreferencesStore
    let exportEstimator = ExportSizeEstimator()
    private var recentSink: AnyCancellable?
    private var watermarkSink: AnyCancellable?
    private var exportSink: AnyCancellable?
    private var estimateTriggerSink: AnyCancellable?
    private var recordingStateSink: AnyCancellable?
    private var recordingElapsedSink: AnyCancellable?

    var effectiveExportSettings: ExportSettings {
        exportStore.settings.withQualityOverride(exportQualityOverride)
    }

    var effectiveFormatHeaderBadge: String {
        let pres = ExportCapsulePresenter.evaluate(settings: effectiveExportSettings, isOpaque: exportEstimator.isOpaque)
        switch pres.mode {
        case .losslessPNG, .transparentPNG: return "PNG"
        case .lossy(let fmt, _): return fmt.shortLabel
        }
    }

    var isWatermarkEffectivelyActive: Bool {
        watermarkEnabledForSession && !watermarkStore.isEffectivelyEmpty
    }

    var activeWatermarkSettings: WatermarkSettings? {
        isWatermarkEffectivelyActive ? watermarkStore.settings : nil
    }

    init(
        recentStore: RecentCaptureStore? = nil,
        watermarkStore: WatermarkStore? = nil,
        exportStore: ExportPreferencesStore? = nil
    ) {
        let store = recentStore ?? RecentCaptureStore()
        let wmStore = watermarkStore ?? WatermarkStore.shared
        let expStore = exportStore ?? ExportPreferencesStore.shared
        self.recentStore = store
        self.watermarkStore = wmStore
        self.exportStore = expStore
        self.recordingController = RecordingSessionController()
        self.watermarkEnabledForSession = wmStore.settings.autoApply
        self.history = store.items
        self.recordingController.shotModel = self
        self.recentSink = store.$items.receive(on: RunLoop.main).sink { [weak self] items in
            self?.history = items
        }
        self.watermarkSink = wmStore.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.revision += 1
        }
        self.exportSink = expStore.$settings.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
            self?.scheduleExportEstimate()
        }
        self.estimateTriggerSink = Publishers.Merge4(
            $revision.map { _ in () },
            $backdrop.map { _ in () },
            $padding.map { _ in () },
            $watermarkEnabledForSession.map { _ in () }
        )
        .dropFirst()
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in
            self?.scheduleExportEstimate()
        }
        self.recordingStateSink = recordingController.$state.receive(on: RunLoop.main).sink { [weak self] state in
            guard let self else { return }
            self.recording = state.isRecordingOrPaused
            self.recordingPaused = (state == .paused)
            self.recordStarting = state.isPreparingOverlay || state == .finishing
        }
        self.recordingElapsedSink = recordingController.$elapsedText.receive(on: RunLoop.main).sink { [weak self] text in
            guard let self else { return }
            self.recordingDurationText = text
            self.recordingElapsedSeconds = Int(self.recordingController.elapsedSeconds)
        }
    }

    func scheduleExportEstimate(debounceNanoseconds: UInt64 = 180_000_000) {
        exportEstimator.schedule(
            image: output(),
            settings: effectiveExportSettings,
            debounceNanoseconds: debounceNanoseconds
        )
    }
    func loadHistory() {
        recentStore.load()
        history = recentStore.items
    }
    func remember(_ img: NSImage, name: String? = nil) {
        _ = recentStore.add(image: img, name: name ?? self.name)
    }
    func openRecent(_ item: RecentItem) {
        guard let img = item.loadFullImage() else {
            status = L("无法读取历史记录：{0}", item.name)
            return
        }
        load(img, name: item.name, save: false)
        showWindow()
    }
    func copyRecent(_ item: RecentItem) -> Bool {
        if let encoded = recentStore.copyToPasteboardEncoded(item, settings: exportStore.settings) {
            status = L("已复制图片（{0}）", encoded.summaryLabel)
            return true
        }
        return false
    }
    func clearRecent(confirm: Bool = true) {
        guard !history.isEmpty else { return }
        if confirm {
            let a = NSAlert()
            a.alertStyle = .warning
            a.messageText = L("清空最近截图？")
            a.informativeText = L("将永久删除本机保存的 {0} 条最近截图记录，无法恢复。", "\(history.count)")
            a.addButton(withTitle: L("清空"))
            a.addButton(withTitle: L("取消"))
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        recentStore.clearAll()
        status = L("已清空最近截图")
    }
    func load(_ img:NSImage, name:String, save:Bool = true) {
        image = img; marks = []; undoStack = []; redoStack = []; backdrop = .none; self.name = name
        watermarkEnabledForSession = watermarkStore.settings.autoApply
        exportQualityOverride = nil
        revision += 1
        status = L("拖动进行标注 · ⌘Z 撤销 · ⌘C 复制 · ⌘S 保存")
        if save { remember(img, name: name) }
        scheduleExportEstimate(debounceNanoseconds: 60_000_000)
    }
    func demo() { load(Renderer.demo(),name:L("欢迎使用轻截图"),save:false) }
    func checkpoint() { guard let image else {return}; undoStack.append(EditState(image:image,marks:marks)); if undoStack.count > 40 {undoStack.removeFirst()}; redoStack = []; revision += 1 }
    func add(_ mark:Mark) { checkpoint(); marks.append(mark) }
    func undo() { guard let state = undoStack.popLast(), let image else {return}; redoStack.append(EditState(image:image,marks:marks)); self.image = state.image; marks = state.marks; revision += 1 }
    func redo() { guard let state = redoStack.popLast(), let image else {return}; undoStack.append(EditState(image:image,marks:marks)); self.image = state.image; marks = state.marks; revision += 1 }
    func crop(_ rect:CGRect) { guard let image,rect.width >= 4,rect.height >= 4 else {return}; checkpoint(); self.image = Renderer.crop(Renderer.render(image,marks:marks),rect:rect); marks = []; status = L("已裁剪 · ⌘Z 可撤销") }
    func output() -> NSImage? {
        guard let image else { return nil }
        let wm = activeWatermarkSettings
        return Renderer.render(
            image,
            marks: marks,
            backdrop: backdrop,
            padding: padding,
            watermark: wm,
            watermarkLogo: wm != nil ? watermarkStore.cachedLogo : nil
        )
    }
    @discardableResult
    func copy(pasteboard: NSPasteboard = .general) -> EncodedImage? {
        guard let img = output(),
              let encoded = ImageExporter.writeToPasteboard(
                image: img,
                settings: effectiveExportSettings,
                purpose: .clipboard,
                pasteboard: pasteboard
              ) else { return nil }
        status = L("已复制图片（{0}）", encoded.summaryLabel)
        return encoded
    }
    func save(elevated:Bool = false) {
        guard let img = output() else { return }
        let settings = effectiveExportSettings
        let spec = ImageExporter.savePanelSpec(for: img, settings: settings)
        let panel = NSSavePanel()
        panel.allowedContentTypes = spec.allowedContentTypes
        panel.nameFieldStringValue = "QingShot-\(Int(Date().timeIntervalSince1970)).\(spec.fileExtension)"
        if elevated { panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 2) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let requestedFormat = ExportImageFormat.from(fileExtension: url.pathExtension)
        let overrideFmt: ExportImageFormat? = (requestedFormat != nil && requestedFormat != spec.primaryFormat) ? requestedFormat : nil
        guard let encoded = ImageExporter.encode(img, settings: settings, purpose: .file, overrideFormat: overrideFmt) else { return }
        do {
            try encoded.data.write(to: url, options: .atomic)
            status = L("已保存到 {0}（{1}）", url.lastPathComponent, encoded.summaryLabel)
        } catch {
            alert(L("保存失败"), error.localizedDescription)
        }
    }
    func makeDragProvider() -> NSItemProvider {
        guard let img = output() else { return NSItemProvider() }
        return ImageExporter.makeDragItemProvider(for: img, settings: effectiveExportSettings, suggestedBaseName: name)
    }
    func openImage() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.png,.jpeg,.tiff,.heic]; panel.allowsMultipleSelection = false
        if panel.runModal() == .OK,let url = panel.url,let img = NSImage(contentsOf:url) { load(img,name:url.deletingPathExtension().lastPathComponent) }
    }
    func paste() { guard let img = NSImage(pasteboard:NSPasteboard.general) else {status = L("剪贴板中没有图片");return}; load(img,name:L("剪贴板图片")) }
    func showWindow() { NSApp.unhide(nil); NSApp.activate(ignoringOtherApps:true); window?.makeKeyAndOrderFront(nil) }
    func capture(_ mode:String) {
        if recordingController.isBusy {
            recordingController.notifyScreenshotBlocked()
            return
        }
        guard !busy else {return}
        guard ensureScreenCaptureAccess() else {return}
        busy = true; postCapture.close(); let wasVisible = window?.isVisible ?? false
        let mouse = NSEvent.mouseLocation
        window?.orderOut(nil); pins.forEach {$0.orderOut(nil)}; NSApp.hide(nil)
        status = L("正在冻结屏幕…")
        Task { [weak self] in
            // Let the hidden panels and the closing menu leave the screen before freezing.
            try? await Task.sleep(nanoseconds:250_000_000)
            guard let self else {return}
            do {
                let snapshot = try await FrozenCapture.take()
                CaptureDebug.begin(snapshot,mode:mode)
                NSApp.unhide(nil); NSApp.activate(ignoringOtherApps:true)
                if mode == "full" {
                    let frame = snapshot.frames.first {$0.frame.contains(mouse)} ?? snapshot.frames.first
                    CaptureDebug.finish(selection:frame?.frame,output:frame?.image)
                    self.presentCapture(frame?.image, mode:mode, wasVisible:wasVisible)
                    return
                }
                if mode == "ocr" {
                    let session = FrozenCaptureSession(snapshot: snapshot, mode: "area") { [weak self] image in
                        self?.presentCapture(image, mode: "ocr", wasVisible: wasVisible)
                    }
                    self.captureSession = session
                    self.status = L("拖动选择区域或单击窗口以提取文字 · Esc 取消")
                    session.start()
                    return
                }
                if mode != "full", PostCaptureMode.stored() == .inline {
                    let session = FrozenCaptureSession(snapshot:snapshot, mode:mode, model:self) { [weak self] kept in
                        guard let self else {return}
                        self.captureSession = nil; self.busy = false
                        self.pins.forEach {$0.orderFrontRegardless()}
                        if kept {self.finishInlineCapture()}
                        else {self.cancelInlineCapture();if wasVisible {self.showWindow()}}
                    }
                    self.captureSession = session
                    self.status = L("在选区上直接标注 · 回车复制 · Esc 取消")
                    session.start()
                    return
                }
                let session = FrozenCaptureSession(snapshot:snapshot, mode:mode) { [weak self] image in
                    self?.presentCapture(image, mode:mode, wasVisible:wasVisible)
                }
                self.captureSession = session
                self.status = mode == "window" ? L("点击选择窗口 · Esc 取消") : L("拖动选择区域 · Esc 取消")
                session.start()
            } catch {
                CaptureDebug.fail(error)
                NSApp.unhide(nil)
                self.presentCapture(nil, mode:mode, wasVisible:wasVisible, failed:true)
            }
        }
    }
    func beginInlineCapture(_ image:NSImage, name:String) {
        inlineBackup = InlineBackup(image:image,marks:marks,name:self.name,status:status,undo:undoStack,redo:redoStack)
        load(image,name:name,save:false)
    }
    func updateInlineImage(_ image:NSImage) {
        guard inlineBackup != nil,marks.isEmpty else {return}
        self.image = image;undoStack = [];redoStack = [];revision += 1
    }
    func finishInlineCapture() {
        guard inlineBackup != nil else {return}
        inlineBackup = nil
        if let image {remember(image)}
        status = L("标注完成 · 可在主窗口继续美化或保存")
    }
    func cancelInlineCapture() {
        if let backup = inlineBackup {
            image = backup.image;marks = backup.marks;name = backup.name;status = backup.status
            undoStack = backup.undo;redoStack = backup.redo;revision += 1
        }
        inlineBackup = nil
        status = L("已取消截图")
    }
    func presentCapture(_ image:NSImage?, mode:String, wasVisible:Bool, failed:Bool = false) {
        busy = false; captureSession = nil
        pins.forEach {$0.orderFrontRegardless()}
        if let image {
            let title = mode == "window" ? L("窗口截图") : mode == "full" ? L("全屏截图") : mode == "ocr" ? L("文字识别截图") : L("区域截图")
            load(image, name: title)
            showQuickPanel()
            if mode == "ocr" {
                postCapture.extractText()
            }
        } else {
            status = failed ? L("截图失败，请检查屏幕录制权限") : L("已取消截图")
            if wasVisible {showWindow()}
        }
    }
    func showQuickPanel() {postCapture.show()}
    func pin() {
        guard let img = output() else { return }
        pin(image: img)
    }

    func pin(image img: NSImage) {
        let controller = PinWindowController(
            image: img,
            onOCR: { [weak self] pinnedImage in
                guard let self else { return }
                self.showWindow()
                self.recognize(image: pinnedImage, showSheet: true)
            },
            onClosed: { [weak self] closed in
                guard let self else { return }
                self.pinControllers.removeAll { $0 === closed }
                self.pins = self.pinControllers.map(\.panel)
            }
        )
        pinControllers.removeAll { !$0.panel.isVisible }
        pinControllers.append(controller)
        pins = pinControllers.map(\.panel)
        status = L("图片已置顶，可拖动或缩放")
    }

    func recognize(language: OCRLanguage? = nil, showSheet: Bool = true, completion: ((String, Error?) -> Void)? = nil) {
        guard let img = image else {
            completion?("", NSError(domain: "QingShot", code: 1, userInfo: [NSLocalizedDescriptionKey: L("文字识别失败")]))
            return
        }
        let rendered = Renderer.render(img, marks: marks)
        recognize(image: rendered, language: language, showSheet: showSheet, completion: completion)
    }

    func recognize(image sourceImage: NSImage, language: OCRLanguage? = nil, showSheet: Bool = true, completion: ((String, Error?) -> Void)? = nil) {
        guard !busy, let cg = sourceImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion?("", NSError(domain: "QingShot", code: 1, userInfo: [NSLocalizedDescriptionKey: L("文字识别失败")]))
            return
        }
        let effectiveLanguage = language ?? PreferencesStore.shared.ocrLanguage
        busy = true
        ocrSourceImage = sourceImage
        status = L("正在本机识别文字…")
        if showSheet {
            ocrSheetState = .running
            ocrSheetNotice = nil
            ocrResult = OCRResultData(image: sourceImage, blocks: [], confidence: 0, elapsedMs: 0)
            showOCR = true
        }
        let startedAt = CFAbsoluteTimeGetCurrent()
        let recognitionLanguages = effectiveLanguage.recognitionLanguages
        DispatchQueue.global(qos: .userInitiated).async {
            let req = VNRecognizeTextRequest()
            req.recognitionLevel = .accurate
            req.recognitionLanguages = recognitionLanguages
            req.usesLanguageCorrection = true
            do {
                try VNImageRequestHandler(cgImage: cg, options: [:]).perform([req])
                let elapsedMs = max(1, Int(((CFAbsoluteTimeGetCurrent() - startedAt) * 1000).rounded()))
                let observations = req.results ?? []
                var blocks: [OCRBlock] = []
                var lines: [String] = []
                var confSum: Float = 0
                for obs in observations {
                    guard let top = obs.topCandidates(1).first else { continue }
                    lines.append(top.string)
                    confSum += top.confidence
                    blocks.append(OCRBlock(text: top.string, boundingBox: obs.boundingBox, confidence: top.confidence))
                }
                let text = lines.joined(separator: "\n")
                let avgConf = blocks.isEmpty ? 0 : confSum / Float(blocks.count)
                let resultData = OCRResultData(image: sourceImage, blocks: blocks, confidence: avgConf, elapsedMs: elapsedMs)
                Task { @MainActor in
                    self.busy = false
                    self.ocrText = text
                    self.ocrResult = resultData
                    if showSheet {
                        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            self.ocrSheetState = .empty
                            self.ocrSheetNotice = nil
                        } else {
                            self.ocrSheetState = .result
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(text, forType: .string)
                            self.ocrSheetNotice = L("已自动复制到剪贴板")
                        }
                        self.showOCR = true
                    }
                    self.status = text.isEmpty ? L("没有识别到文字") : L("文字识别完成，可编辑后复制")
                    completion?(text, nil)
                }
            } catch {
                Task { @MainActor in
                    self.busy = false
                    self.status = L("文字识别失败")
                    if showSheet {
                        self.ocrSheetState = .error(error.localizedDescription)
                        self.ocrSheetNotice = nil
                        self.showOCR = true
                    }
                    completion?("", error)
                }
            }
        }
    }

    func copyOCRText() {
        guard !ocrText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(ocrText, forType: .string)
        ocrSheetNotice = L("已复制识别文字")
        status = L("已复制识别文字")
    }
    func startScrollStitch() {
        if recordingController.isBusy {
            recordingController.notifyScreenshotBlocked()
            return
        }
        guard !busy, scrollStitchSession == nil else { return }
        guard ensureScreenCaptureAccess() else { return }
        busy = true
        postCapture.close()
        let wasVisible = window?.isVisible ?? false
        window?.orderOut(nil)
        pins.forEach { $0.orderOut(nil) }
        NSApp.hide(nil)
        status = L("请选择需要滚动拼接的区域 · Esc 取消")

        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            do {
                let snapshot = try await FrozenCapture.take()
                NSApp.unhide(nil)
                NSApp.activate(ignoringOtherApps: true)
                let session = FrozenCaptureSession(snapshot: snapshot) { [weak self] rect, initialImage in
                    guard let self else { return }
                    self.captureSession = nil
                    guard rect.width >= 20, rect.height >= 20 else {
                        self.busy = false
                        self.pins.forEach { $0.orderFrontRegardless() }
                        self.status = L("已取消截图")
                        if wasVisible { self.showWindow() }
                        return
                    }
                    let stitcher = ScrollStitchSession(selectionRect: rect, initialImage: initialImage) { [weak self] stitched in
                        guard let self else { return }
                        self.scrollStitchSession = nil
                        self.busy = false
                        self.pins.forEach { $0.orderFrontRegardless() }
                        if let stitched {
                            self.load(stitched, name: L("拼接长图"))
                            self.showQuickPanel()
                            self.status = L("长图拼接完成")
                        } else {
                            self.status = L("已取消拼接长图")
                            if wasVisible { self.showWindow() }
                        }
                    }
                    self.scrollStitchSession = stitcher
                    self.status = L("点击「开始」后向下滚动页面")
                    stitcher.start()
                }
                self.captureSession = session
                session.start()
            } catch {
                NSApp.unhide(nil)
                self.busy = false
                self.pins.forEach { $0.orderFrontRegardless() }
                self.status = L("截图失败，请检查屏幕录制权限")
                if wasVisible { self.showWindow() }
            }
        }
    }

    func stitch() {
        let p = NSOpenPanel(); p.allowedContentTypes = [.png,.jpeg]; p.allowsMultipleSelection = true; p.message = L("选择至少两张图片，按文件名升序从上到下拼接。")
        guard p.runModal() == .OK,p.urls.count >= 2 else {return}
        let urls = p.urls.sorted {$0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending}
        let alert = NSAlert(); alert.messageText = L("拼接长图"); alert.informativeText = L("顺序：\n") + urls.map(\.lastPathComponent).joined(separator:" → ") + L("\n\n输入相邻图片的重叠像素（统一宽度后计算）。0 表示直接拼接。")
        let field = NSTextField(string:"0"); field.frame = NSRect(x:0,y:0,width:260,height:28); alert.accessoryView = field; alert.addButton(withTitle:L("拼接")); alert.addButton(withTitle:L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else {return}
        guard let overlap = Double(field.stringValue),overlap >= 0 else {self.alert(L("重叠值无效"),L("请输入大于等于 0 的数字。"));return}
        let images = urls.compactMap {NSImage(contentsOf:$0)}
        guard images.count == urls.count,let result = Renderer.stitch(images,overlap:overlap) else {self.alert(L("无法拼接"),L("图片无法读取，或结果超过 1 亿像素 / 32000 像素高度。请减少图片数量。"));return}
        load(result,name:L("拼接长图")); status = L("已按文件名顺序拼接 {0} 张图片" ,"\(images.count)")
    }
    func deleteHistory(_ item: RecentItem) { recentStore.delete(item) }
    func startRecording() {
        recordingController.startFlow(initialMode: "area")
    }

    func stopRecording() {
        recordingController.stop()
    }

    func togglePauseRecording() {
        recordingController.togglePause()
    }

    func ensureScreenCaptureAccess() -> Bool {
        if CGPreflightScreenCaptureAccess() {return true}
        // Request once per process; the request itself can grant access immediately.
        if !didRequestScreenAccess {
            didRequestScreenAccess = true
            if CGRequestScreenCaptureAccess() || CGPreflightScreenCaptureAccess() {return true}
        }
        showScreenCapturePermissionAlert()
        return false
    }
    func showScreenCapturePermissionAlert() {
        let a = NSAlert()
        a.messageText = L("需要屏幕录制权限")
        a.informativeText = L("点击「打开系统设置」，在「录屏与系统录音」中允许 QingShot，然后完全退出并重新打开应用。\n\n如果开关已经开启仍提示未授权，可能是旧开发版本的签名记录：请在设置中移除旧 QingShot 条目，再通过 + 添加当前应用并开启权限。\n\n当前应用：{0}" ,"\(Bundle.main.bundleURL.path)")
        a.addButton(withTitle:L("打开系统设置"))
        a.addButton(withTitle:L("稍后"))
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
        if !NSWorkspace.shared.open(url) {
            alert(L("无法打开系统设置"),L("请手动打开系统设置 → 隐私与安全性 → 屏幕与系统音频录制，允许 QingShot。"))
        }
    }
    func alert(_ title:String,_ message:String) { let a = NSAlert(); a.messageText = title; a.informativeText = message; a.runModal() }
}
