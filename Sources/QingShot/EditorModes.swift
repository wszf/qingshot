import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum PostCaptureMode: String, CaseIterable, Identifiable {
    case editor, inline
    var id: String { rawValue }
    var title: String {
        switch self {
        case .editor: return L("居中小编辑器")
        case .inline: return L("在选区上直接标注")
        }
    }
    static let defaultsKey = "postCaptureMode.v1"
    static func stored(in defaults: UserDefaults = .standard) -> PostCaptureMode {
        PostCaptureMode(rawValue: defaults.string(forKey: defaultsKey) ?? "") ?? .editor
    }
    static func save(_ mode: PostCaptureMode, in defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: defaultsKey)
    }
}

enum PanelOCRState: Equatable {
    case idle, running, result, empty
    case error(String)
}

enum CaptureKeyAction: Equatable { case cancel, copy, save, undo, redo, tool(Int) }
enum CaptureKeyRouter {
    static func isTextInput(_ window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        return responder is NSText || responder is NSTextField
    }
    static func action(_ event: NSEvent) -> CaptureKeyAction? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { return .cancel }
        if event.keyCode == 36 || event.keyCode == 76 { return .copy }
        if flags.contains(.command), let key = event.charactersIgnoringModifiers?.lowercased() {
            switch key {
            case "z": return flags.contains(.shift) ? .redo : .undo
            case "c": return .copy
            case "s": return .save
            default: break
            }
        }
        if flags.isEmpty, let index = toolIndex(event.keyCode) { return .tool(index) }
        return nil
    }
    static func toolIndex(_ keyCode: UInt16) -> Int? {
        [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9][keyCode]
    }
}

enum PostCaptureLayout {
    static let horizontalChrome: CGFloat = 40
    static let verticalChrome: CGFloat = 146
    static let minWidth: CGFloat = 820
    static let minHeight: CGFloat = 300
    static let maxFraction: CGFloat = 0.7

    static func nativeSize(_ image: CGSize, pixelScale: CGFloat) -> CGSize {
        let scale = max(1, pixelScale)
        return CGSize(width: image.width / scale, height: image.height / scale)
    }
    static func canvasScale(image: CGSize, pixelScale: CGFloat, available: CGSize) -> CGFloat {
        let native = nativeSize(image, pixelScale: pixelScale)
        guard native.width >= 1, native.height >= 1 else { return 1 }
        return min(1, max(0, available.width / native.width), max(0, available.height / native.height))
    }
    static func panelSize(image: CGSize, pixelScale: CGFloat, screen: NSRect, maxFraction: CGFloat = maxFraction) -> CGSize {
        let maxSize = CGSize(width: screen.width * maxFraction, height: screen.height * maxFraction)
        let available = CGSize(width: max(120, maxSize.width - horizontalChrome), height: max(100, maxSize.height - verticalChrome))
        let native = nativeSize(image, pixelScale: pixelScale)
        let scale = canvasScale(image: image, pixelScale: pixelScale, available: available)
        let canvas = CGSize(width: native.width * scale, height: native.height * scale)
        return CGSize(
            width: min(maxSize.width, max(minWidth, canvas.width + horizontalChrome)),
            height: min(maxSize.height, max(minHeight, canvas.height + verticalChrome))
        )
    }
    static func centeredOrigin(size: CGSize, in screen: NSRect) -> NSPoint {
        let x = min(max(screen.minX, screen.midX - size.width / 2), screen.maxX - size.width)
        let y = min(max(screen.minY, screen.midY - size.height / 2), screen.maxY - size.height)
        return NSPoint(x: x, y: y)
    }
}

enum InlineToolbarLayout {
    static func frame(selection: NSRect, size: CGSize, screen: NSRect, gap: CGFloat = 12, margin: CGFloat = 8) -> NSRect {
        let width = min(size.width, max(1, screen.width - margin * 2))
        let height = min(size.height, max(1, screen.height - margin * 2))
        let x = min(max(selection.midX - width / 2, screen.minX + margin), max(screen.minX + margin, screen.maxX - margin - width))
        let below = selection.minY - gap - height
        if below >= screen.minY + margin { return NSRect(x: x, y: below, width: width, height: height) }
        let above = selection.maxY + gap + 28
        if above + height <= screen.maxY - margin { return NSRect(x: x, y: above, width: width, height: height) }
        let y = min(max(selection.minY + margin, screen.minY + margin), max(screen.minY + margin, screen.maxY - margin - height))
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

final class PostCapturePanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

@MainActor final class PostCaptureController: ObservableObject {
    private unowned let model: ShotModel
    private var panel: PostCapturePanel?
    private var monitor: Any?
    @Published private(set) var ocrState: PanelOCRState = .idle
    @Published private(set) var ocrNotice: String?
    private var ocrRequest = 0

    init(model: ShotModel) { self.model = model }

    func show() {
        close()
        guard let image = model.image, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let size = PostCaptureLayout.panelSize(image: image.pixelSize, pixelScale: screen.backingScaleFactor, screen: screen.visibleFrame)
        let panel = PostCapturePanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.onCancel = { [weak self] in self?.handleEscape() }
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let host = NSHostingView(rootView: PostCaptureEditorView(
            model: model,
            controller: self,
            close: { [weak self] in self?.close() },
            copyAndClose: { [weak self] in self?.copyAndClose() },
            openMain: { [weak self] in self?.openMain() }
        ))
        panel.contentView = host
        panel.setFrame(NSRect(origin: PostCaptureLayout.centeredOrigin(size: size, in: screen.visibleFrame), size: size), display: false)
        self.panel = panel
        model.quickPanel = panel
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible, event.window === panel else { return event }
            if event.keyCode == 53 { self.handleEscape(); return nil }
            if self.ocrState != .idle {
                // Return copies OCR text when OCR overlay is open
                if (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty && !CaptureKeyRouter.isTextInput(panel) {
                    self.copyOCR()
                    return nil
                }
                return event
            }
            guard CaptureKeyRouter.isTextInput(panel) == false, let action = CaptureKeyRouter.action(event) else { return event }
            switch action {
            case .cancel: self.handleEscape()
            case .copy: self.copyAndClose()
            case .save: self.model.save()
            case .undo: self.model.undo()
            case .redo: self.model.redo()
            case .tool(let n): if MarkTool.allCases.indices.contains(n - 1) { self.model.tool = MarkTool.allCases[n - 1] }
            }
            return nil
        }
    }

    func handleEscape() {
        if ocrState != .idle { dismissOCR() } else { close() }
    }

    func extractText(language: OCRLanguage? = nil) {
        guard model.image != nil, !model.busy, ocrState != .running else { return }
        if let language { PreferencesStore.shared.ocrLanguage = language }
        ocrRequest += 1
        let request = ocrRequest
        ocrState = .running
        ocrNotice = nil
        model.recognize(language: language ?? PreferencesStore.shared.ocrLanguage, showSheet: false) { [weak self] text, error in
            guard let self, self.ocrRequest == request else { return }
            if let error {
                self.ocrState = .error(error.localizedDescription)
                return
            }
            if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.ocrState = .empty
                return
            }
            self.ocrState = .result
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            self.ocrNotice = L("已自动复制到剪贴板")
            self.model.status = L("已复制识别文字")
        }
    }

    func dismissOCR() {
        ocrRequest += 1
        ocrState = .idle
        ocrNotice = nil
    }

    func copyOCR() {
        guard !model.ocrText.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(model.ocrText, forType: .string)
        ocrNotice = L("已复制识别文字")
        model.status = L("已复制识别文字")
    }

    func close() {
        ocrRequest += 1
        ocrState = .idle
        ocrNotice = nil
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        panel?.orderOut(nil)
        panel = nil
        if model.quickPanel?.isVisible == false { model.quickPanel = nil }
    }
    func copyAndClose() { model.copy(); model.status = L("已复制图片，可粘贴到其他应用"); close() }
    func openMain() { close(); model.showWindow() }
}

struct PostCaptureEditorView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var prefs = PreferencesStore.shared
    @ObservedObject var model: ShotModel
    @ObservedObject var watermarkStore: WatermarkStore
    @ObservedObject var controller: PostCaptureController
    let close: () -> Void
    let copyAndClose: () -> Void
    let openMain: () -> Void
    @State private var showWatermarkPopover = false

    init(
        model: ShotModel,
        controller: PostCaptureController,
        close: @escaping () -> Void,
        copyAndClose: @escaping () -> Void,
        openMain: @escaping () -> Void
    ) {
        self.model = model
        self.watermarkStore = model.watermarkStore
        self.controller = controller
        self.close = close
        self.copyAndClose = copyAndClose
        self.openMain = openMain
    }

    private var shouldShowFirstTimeWatermarkHint: Bool {
        watermarkStore.settings.autoApply
            && watermarkStore.isEffectivelyEmpty
            && !watermarkStore.hintSeen
            && !showWatermarkPopover
            && controller.ocrState == .idle
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar.frame(height: 52)
            Rectangle().fill(Theme.borderHairline).frame(height: 0.5)
            ZStack {
                CanvasDotPatternView()
                CanvasBridge(model: model, inset: 0, maxScale: 1)
                    .padding(20)
                if let img = model.image, controller.ocrState == .idle {
                    VStack {
                        Spacer()
                        HStack(alignment: .bottom) {
                            if shouldShowFirstTimeWatermarkHint {
                                firstTimeWatermarkHint
                            }
                            Spacer()
                            canvasInfoBadge(for: img)
                        }
                    }
                    .padding(12)
                }
                if controller.ocrState != .idle {
                    OCRResultView(
                        text: $model.ocrText,
                        state: controller.ocrState,
                        resultData: model.ocrResult,
                        notice: controller.ocrNotice,
                        selectedLanguage: prefs.ocrLanguage,
                        onLanguageChange: { lang in controller.extractText(language: lang) },
                        onReRecognize: { controller.extractText() },
                        onCopyAll: { controller.copyOCR() },
                        onClose: { controller.dismissOCR() }
                    )
                    .padding(14)
                    .shadow(color: Theme.shadow, radius: 18, y: 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.16), value: controller.ocrState != .idle)

            Rectangle().fill(Theme.borderHairline).frame(height: 0.5)
            bottomBar.frame(height: 54)
        }
        .floatingGlassChrome(cornerRadius: Theme.Radius.xl, material: .hudWindow, fallback: Theme.panel)
        .tint(Theme.accent)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }

    private func canvasInfoBadge(for image: NSImage) -> some View {
        let sizeText = "\(Int(image.pixelSize.width)) × \(Int(image.pixelSize.height)) px"
        let fullText = model.backdrop == .none ? sizeText : "\(sizeText) · \(model.backdrop.label)"
        return Text(fullText)
            .font(Theme.Typography.mono(10.5, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Theme.hudSolid.opacity(0.86))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
            )
    }

    var topBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    AnnotationToolGroup(model: model, buttonSize: 30)
                    ToolbarDivider()
                    AnnotationColorControls(model: model, height: 30)
                    ToolbarDivider()
                    AnnotationWidthControls(model: model, buttonWidth: 26, buttonHeight: 30)
                    ToolbarDivider()
                    AnnotationUndoGroup(model: model, buttonSize: 30)
                }
                .fixedSize()
            }
            Spacer(minLength: 4)
            ToolbarIconButton(icon: "xmark", tooltip: L("关闭"), size: 30, iconSize: 13, action: close)
        }
        .padding(.horizontal, 14)
    }

    private var firstTimeWatermarkHint: some View {
        HStack(spacing: 7) {
            Button {
                watermarkStore.markHintSeen()
                showWatermarkPopover = true
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "drop.halffull")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text(L("点这里设置水印文字或 Logo，之后每次复制/保存都会自动加上"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)

            Button {
                watermarkStore.markHintSeen()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .help(L("关闭"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Theme.hudSolid.opacity(0.95))
        .clipShape(Capsule())
        .overlay(Capsule().strokeBorder(Theme.accentRing, lineWidth: 0.75))
        .shadow(color: Color.black.opacity(0.16), radius: 8, y: 3)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    var bottomBar: some View {
        HStack(spacing: 8) {
            backgrounds.fixedSize()
            ToolbarDivider(height: 16, horizontalPadding: 1)
            watermarkButton
            Spacer(minLength: 6)
            HStack(spacing: 6) {
                ImageDragChip(model: model)
                Button {
                    controller.extractText()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "text.viewfinder").font(.system(size: 11.5))
                        Text(L("提取文字"))
                    }
                }
                .buttonStyle(GhostButtonStyle())
                .fixedSize()

                Button {
                    model.pin()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "pin").font(.system(size: 11.5))
                        Text(L("贴图"))
                    }
                }
                .buttonStyle(GhostButtonStyle())
                .fixedSize()

                Button {
                    model.save()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.to.line").font(.system(size: 11.5))
                        Text(L("保存"))
                    }
                }
                .buttonStyle(GhostButtonStyle())
                .fixedSize()

                Button(action: openMain) {
                    Image(systemName: "macwindow").font(.system(size: 12))
                }
                .buttonStyle(GhostButtonStyle(height: 28, horizontalPadding: 7))
                .help(L("主窗口"))

                Button(action: copyAndClose) {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.on.doc").font(.system(size: 11.5))
                        Text(L("复制"))
                        Text("⏎").font(Theme.Typography.mono(10.5, weight: .semibold)).opacity(0.75)
                    }
                }
                .buttonStyle(AccentPrimaryButtonStyle())
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
    }

    private var watermarkButton: some View {
        let active = model.isWatermarkEffectivelyActive
        return Button {
            watermarkStore.markHintSeen()
            showWatermarkPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "drop.halffull")
                    .font(.system(size: 11.5, weight: .medium))
                Text(L("水印"))
                    .font(.system(size: 11.5, weight: active ? .semibold : .medium))
            }
            .foregroundStyle(active ? Theme.accent : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(active ? Theme.accentTint : Theme.control)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                    .strokeBorder(active ? Theme.accentRing : Theme.borderHairline, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(L("设置或开关导出水印"))
        .popover(isPresented: $showWatermarkPopover, arrowEdge: .top) {
            WatermarkEditorPopover(
                store: watermarkStore,
                enabledForSession: $model.watermarkEnabledForSession,
                onOpenSettings: {
                    showWatermarkPopover = false
                    (NSApp.delegate as? AppDelegate)?.openWatermarkSettings()
                }
            )
        }
    }

    var backgrounds: some View {
        HStack(spacing: 7) {
            Text(L("背景"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 6) {
                ForEach(Backdrop.allCases) { bg in
                    BackdropSwatchButton(backdrop: bg, selected: bg == model.backdrop) {
                        model.backdrop = bg
                    }
                }
            }
            if model.backdrop != .none {
                ToolbarDivider(height: 16, horizontalPadding: 4)
                Text(L("留白"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Slider(value: $model.padding, in: 24...160, step: 8)
                    .controlSize(.small)
                    .tint(Theme.accent)
                    .frame(width: 72)
                Text("\(Int(model.padding))")
                    .font(Theme.Typography.mono(11, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 24, alignment: .trailing)
            }
        }
    }
}

struct BackdropSwatchButton: View {
    let backdrop: Backdrop
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if selected {
                    Circle()
                        .stroke(Theme.accent, lineWidth: 1.5)
                        .frame(width: 24, height: 24)
                    Circle()
                        .stroke(Theme.hudSolid, lineWidth: 2)
                        .frame(width: 21, height: 21)
                }
                if backdrop == .none {
                    CheckerboardCircle()
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Theme.borderStrong, lineWidth: 0.5))
                } else {
                    Circle()
                        .fill(LinearGradient(
                            colors: backdrop.colors.map { Color(nsColor: $0) },
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 18, height: 18)
                        .overlay(Circle().stroke(Color.black.opacity(0.15), lineWidth: 0.5))
                }
            }
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .help(backdrop.label)
    }
}

private struct CheckerboardCircle: View {
    var body: some View {
        Canvas { context, size in
            let cell: CGFloat = 4.5
            let cols = Int(ceil(size.width / cell))
            let rows = Int(ceil(size.height / cell))
            for r in 0..<rows {
                for c in 0..<cols {
                    let dark = (r + c).isMultiple(of: 2)
                    let rect = CGRect(x: CGFloat(c) * cell, y: CGFloat(r) * cell, width: cell, height: cell)
                    context.fill(Path(rect), with: .color(dark ? Color.gray.opacity(0.28) : Color.gray.opacity(0.08)))
                }
            }
        }
        .clipShape(Circle())
    }
}

struct ImageDragChip: View {
    @ObservedObject var model: ShotModel
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.up.right.square")
                .font(.system(size: 11))
            Text(L("拖出"))
                .font(.system(size: 11.5, weight: .medium))
        }
        .foregroundStyle(hovering ? Theme.textPrimary : Theme.textSecondary)
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(hovering ? Theme.control : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [3, 2.5]))
                .foregroundStyle(hovering ? Theme.borderStrong : Theme.borderHairline)
        )
        .help(L("拖到其他应用"))
        .onHover { hovering = $0 }
        .onDrag {
            guard let data = model.output()?.png else { return NSItemProvider() }
            return NSItemProvider(item: data as NSData, typeIdentifier: UTType.png.identifier)
        }
    }
}

final class InlineToolbarPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

struct InlineToolbarView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var model: ShotModel
    @ObservedObject var watermarkStore: WatermarkStore
    let onCancel: () -> Void
    let onCopy: () -> Void
    let onSave: () -> Void
    let onPin: () -> Void
    let onOCR: () -> Void
    let onMain: () -> Void
    @State private var showWatermarkPopover = false

    init(
        model: ShotModel,
        onCancel: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onPin: @escaping () -> Void,
        onOCR: @escaping () -> Void,
        onMain: @escaping () -> Void
    ) {
        self.model = model
        self.watermarkStore = model.watermarkStore
        self.onCancel = onCancel
        self.onCopy = onCopy
        self.onSave = onSave
        self.onPin = onPin
        self.onOCR = onOCR
        self.onMain = onMain
    }

    var body: some View {
        GeometryReader { geometry in
            if geometry.size.width >= 900 {
                singleRow
            } else {
                twoRows
            }
        }
        .floatingGlassChrome(cornerRadius: Theme.Radius.lg, material: .hudWindow, fallback: Theme.toolbar)
        .tint(Theme.accent)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }

    var actionGroup: some View {
        HStack(spacing: 2) {
            ToolbarIconButton(
                icon: "drop.halffull",
                tooltip: L("水印（单击开关 · ⌥单击或右键编辑）"),
                isActive: model.isWatermarkEffectivelyActive,
                size: 30,
                iconSize: 13.5
            ) {
                watermarkStore.markHintSeen()
                if watermarkStore.isEffectivelyEmpty || NSEvent.modifierFlags.contains(.option) {
                    showWatermarkPopover = true
                } else {
                    model.watermarkEnabledForSession.toggle()
                }
            }
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.35).onEnded { _ in
                    watermarkStore.markHintSeen()
                    showWatermarkPopover = true
                }
            )
            .contextMenu {
                Button(L("编辑水印…")) {
                    watermarkStore.markHintSeen()
                    showWatermarkPopover = true
                }
                if !watermarkStore.isEffectivelyEmpty {
                    Button(model.watermarkEnabledForSession ? L("本次关闭水印") : L("本次开启水印")) {
                        model.watermarkEnabledForSession.toggle()
                    }
                }
            }
            .popover(isPresented: $showWatermarkPopover, arrowEdge: .top) {
                WatermarkEditorPopover(
                    store: watermarkStore,
                    enabledForSession: $model.watermarkEnabledForSession
                )
            }

            ToolbarIconButton(icon: "pin", tooltip: L("贴图"), size: 30, iconSize: 13.5, action: onPin)
            ToolbarIconButton(icon: "text.viewfinder", tooltip: L("提取文字"), size: 30, iconSize: 13.5, action: onOCR)
            ToolbarIconButton(icon: "arrow.down.to.line", tooltip: L("保存"), size: 30, iconSize: 13.5, action: onSave)
            ToolbarIconButton(icon: "macwindow", tooltip: L("主窗口"), size: 30, iconSize: 13.5, action: onMain)
        }
        .fixedSize()
    }

    var endGroup: some View {
        HStack(spacing: 4) {
            ToolbarIconButton(icon: "xmark", tooltip: L("取消"), size: 30, iconSize: 12.5, action: onCancel)
            Button(action: onCopy) {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark").font(.system(size: 11.5, weight: .bold))
                    Text(L("复制"))
                }
            }
            .buttonStyle(AccentPrimaryButtonStyle())
        }
        .fixedSize()
    }

    var singleRow: some View {
        HStack(spacing: 0) {
            AnnotationToolGroup(model: model, buttonSize: 30)
            ToolbarDivider(horizontalPadding: 5)
            AnnotationColorControls(model: model, height: 30)
            ToolbarDivider(horizontalPadding: 5)
            AnnotationWidthControls(model: model, buttonWidth: 26, buttonHeight: 30)
            ToolbarDivider(horizontalPadding: 5)
            AnnotationUndoGroup(model: model, buttonSize: 30)
            ToolbarDivider(horizontalPadding: 5)
            actionGroup
            ToolbarDivider(horizontalPadding: 5)
            Spacer(minLength: 2)
            endGroup
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    var twoRows: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                AnnotationToolGroup(model: model, buttonSize: 30)
                ToolbarDivider()
                AnnotationColorControls(model: model, height: 30)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: 38.5)

            Rectangle()
                .fill(Theme.borderHairline)
                .frame(height: 0.5)
                .padding(.horizontal, 10)

            HStack(spacing: 0) {
                AnnotationWidthControls(model: model, buttonWidth: 26, buttonHeight: 30)
                ToolbarDivider()
                AnnotationUndoGroup(model: model, buttonSize: 30)
                ToolbarDivider()
                actionGroup
                Spacer(minLength: 4)
                endGroup
            }
            .padding(.horizontal, 8)
            .frame(height: 38.5)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
