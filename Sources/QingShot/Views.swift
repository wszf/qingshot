import AppKit
import SwiftUI

let accent = Theme.accent

struct ContentView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var shortcuts = ShortcutStore.shared
    @ObservedObject var prefs = PreferencesStore.shared
    @ObservedObject var model: ShotModel
    @State private var showWatermarkPopover = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: Localization.languageCode() == "en" ? 248 : 220)
            Rectangle().fill(Theme.borderHairline).frame(width: 0.5)
            VStack(spacing: 0) {
                header
                Rectangle().fill(Theme.borderHairline).frame(height: 0.5)
                if model.image != nil {
                    tools
                    Rectangle().fill(Theme.borderHairline).frame(height: 0.5)
                    ZStack {
                        CanvasDotPatternView()
                        CanvasBridge(model: model)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Rectangle().fill(Theme.borderHairline).frame(height: 0.5)
                    bottom
                } else {
                    welcome.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Rectangle().fill(Theme.borderHairline).frame(height: 0.5)
                HStack(spacing: 8) {
                    Circle().fill(model.recording ? Theme.danger : Theme.accent).frame(width: 6, height: 6)
                    Text(model.status)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    if model.busy || model.recordStarting { ProgressView().controlSize(.small) }
                    Text(L("本地处理"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textTertiary)
                }
                .padding(.horizontal, 18)
                .frame(height: 32)
                .background(Theme.window)
            }
            .background(Theme.window)
        }
        .tint(Theme.accent)
        .frame(minWidth: 1080, minHeight: 700)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
        .sheet(isPresented: $model.showOCR) {
            OCRResultView(
                text: $model.ocrText,
                state: model.ocrSheetState,
                resultData: model.ocrResult,
                notice: model.ocrSheetNotice,
                selectedLanguage: prefs.ocrLanguage,
                onLanguageChange: { lang in
                    prefs.ocrLanguage = lang
                    if let src = model.ocrSourceImage {
                        model.recognize(image: src, language: lang, showSheet: true)
                    } else {
                        model.recognize(language: lang, showSheet: true)
                    }
                },
                onReRecognize: {
                    if let src = model.ocrSourceImage {
                        model.recognize(image: src, showSheet: true)
                    } else {
                        model.recognize(showSheet: true)
                    }
                },
                onCopyAll: { model.copyOCRText() },
                onClose: { model.showOCR = false }
            )
            .frame(width: 860, height: 580)
        }
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Theme.accent)
                        .frame(width: 36, height: 36)
                    Image(systemName: "viewfinder")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Theme.textOnAccent)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("轻截图"))
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Theme.textPrimary)
                    Text("QINGSHOT")
                        .font(Theme.Typography.mono(9, weight: .semibold))
                        .tracking(1.8)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 20)
            .padding(.bottom, 20)

            Button {
                model.capture("area")
            } label: {
                HStack {
                    Image(systemName: "viewfinder").font(.system(size: 13, weight: .semibold))
                    Text(L("新建截图"))
                    Spacer()
                    Text(shortcuts.display(.area))
                        .font(Theme.Typography.mono(10.5, weight: .medium))
                        .opacity(0.75)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(AccentPrimaryButtonStyle(height: 36, horizontalPadding: 12, cornerRadius: Theme.Radius.md, fontSize: 13))
            .padding(.horizontal, 14)
            .disabled(model.busy || model.recording || model.recordStarting)

            VStack(spacing: 2) {
                SidebarActionButton(title: L("窗口截图"), icon: "macwindow", key: shortcuts.display(.window), disabled: model.busy || model.recordStarting) {
                    model.capture("window")
                }
                SidebarActionButton(title: L("全屏截图"), icon: "display", key: shortcuts.display(.full), disabled: model.busy || model.recordStarting) {
                    model.capture("full")
                }
                SidebarActionButton(title: L("导入图片"), icon: "photo.on.rectangle", key: "⌘O", disabled: model.busy || model.recordStarting) {
                    model.openImage()
                }
                SidebarActionButton(title: L("拼接长图"), icon: "rectangle.split.1x2", key: "", disabled: model.busy || model.recordStarting) {
                    model.startScrollStitch()
                }
                .contextMenu {
                    Button(L("从图片拼接…")) { model.stitch() }
                }
                SidebarActionButton(
                    title: model.recording ? L("停止录屏") : L("屏幕录制"),
                    icon: model.recording ? (model.recordingPaused ? "pause.circle.fill" : "record.circle.fill") : "record.circle",
                    key: model.recording ? model.recordingDurationText : shortcuts.display(.record),
                    iconColor: model.recording ? (model.recordingPaused ? Theme.warning : Theme.danger) : Theme.accent,
                    disabled: model.busy || model.recordStarting
                ) {
                    model.recording ? model.stopRecording() : model.startRecording()
                }
                .contextMenu {
                    if model.recording {
                        Button(model.recordingPaused ? L("继续录制") : L("暂停录制")) {
                            model.togglePauseRecording()
                        }
                        Button(L("停止录屏")) { model.stopRecording() }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 12)

            HStack(spacing: 6) {
                Text(L("最近截图")).font(.system(size: 11, weight: .semibold))
                Spacer()
                if !model.history.isEmpty {
                    Button {
                        model.clearRecent(confirm: true)
                    } label: {
                        Text(L("清空")).font(.system(size: 10.5, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .help(L("清空最近截图"))
                }
                Text("\(model.history.count) / \(model.recentStore.maxCount)").font(Theme.Typography.mono(10, weight: .medium))
            }
            .foregroundStyle(Theme.textTertiary)
            .padding(.horizontal, 18)
            .padding(.top, 22)
            .padding(.bottom, 8)

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(model.history) { item in
                        Button {
                            model.openRecent(item)
                        } label: {
                            HStack(spacing: 10) {
                                Group {
                                    if let thumb = model.recentStore.thumbnail(for: item) {
                                        Image(nsImage: thumb)
                                            .resizable()
                                            .scaledToFill()
                                    } else {
                                        Color.gray.opacity(0.15)
                                    }
                                }
                                .frame(width: 50, height: 36)
                                .background(Theme.thumb)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
                                VStack(alignment: .leading, spacing: 2.5) {
                                    Text(item.name)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(Theme.textPrimary)
                                        .lineLimit(1)
                                    HStack(spacing: 4) {
                                        Text(item.date, format: .dateTime.hour().minute())
                                        Text("·")
                                        Text(verbatim: "\(item.pixelWidth) × \(item.pixelHeight)")
                                    }
                                    .font(Theme.Typography.mono(9, weight: .medium))
                                    .foregroundStyle(Theme.textTertiary)
                                    .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(7)
                            .background(Theme.card)
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(L("复制图片")) { _ = model.copyRecent(item) }
                            Button(L("从历史记录删除"), role: .destructive) { model.deleteHistory(item) }
                        }
                    }
                    if model.history.isEmpty {
                        Text(L("截图与导入图片会保存在这里\n标注后请保存导出"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textTertiary)
                            .lineSpacing(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                    }
                }
                .padding(.horizontal, 14)
            }

            Spacer(minLength: 8)
            Rectangle().fill(Theme.borderHairline).frame(height: 0.5).padding(.horizontal, 12)
            Button {
                (NSApp.delegate as? AppDelegate)?.settings()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape").font(.system(size: 12.5))
                    Text(L("设置与快捷键")).font(.system(size: 12))
                    Spacer()
                    Text("⌘,").font(Theme.Typography.mono(10.5, weight: .medium)).foregroundStyle(Theme.textTertiary)
                }
                .foregroundStyle(Theme.textSecondary)
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
            }
            .buttonStyle(.plain)
        }
        .background(VisualEffectView(material: .sidebar, blendingMode: .behindWindow))
    }

    var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(model.image == nil ? L("捕捉。标记。分享。") : model.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(model.image.map { "\(Int($0.pixelSize.width)) × \(Int($0.pixelSize.height)) px  ·  \(model.effectiveFormatHeaderBadge)" } ?? L("让每一次表达，都更清晰。"))
                    .font(Theme.Typography.mono(10.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            Spacer()
            Button { model.pin() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "pin").font(.system(size: 11.5))
                    Text(L("贴图"))
                }
            }
            .buttonStyle(GhostButtonStyle(height: 30, horizontalPadding: 10))
            .help(L("贴图置顶"))
            .disabled(model.image == nil)

            Button { model.recognize() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "text.viewfinder").font(.system(size: 11.5))
                    Text(L("提取文字"))
                }
            }
            .buttonStyle(GhostButtonStyle(height: 30, horizontalPadding: 10))
            .disabled(model.image == nil || model.busy)

            Button { model.copy() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.doc").font(.system(size: 11.5))
                    Text(L("复制"))
                }
            }
            .buttonStyle(GhostButtonStyle(height: 30, horizontalPadding: 10))
            .disabled(model.image == nil)

            Button { model.save() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.up").font(.system(size: 11.5))
                    Text(L("导出"))
                }
            }
            .buttonStyle(AccentPrimaryButtonStyle(height: 30, horizontalPadding: 12))
            .disabled(model.image == nil)
        }
        .padding(.horizontal, 20)
        .frame(height: 64)
        .background(Theme.window)
    }

    var tools: some View {
        HStack(spacing: 0) {
            AnnotationToolGroup(model: model, buttonSize: 30)
            ToolbarDivider()
            AnnotationColorControls(model: model, height: 30)
            ToolbarDivider()
            AnnotationWidthControls(model: model, buttonWidth: 26, buttonHeight: 30)
            ToolbarDivider()
            AnnotationUndoGroup(model: model, buttonSize: 30)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .frame(height: 48)
        .background(Theme.panel)
    }

    var bottom: some View {
        HStack(spacing: 10) {
            Text(L("背景"))
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Theme.textSecondary)
            HStack(spacing: 7) {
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
                    .frame(width: 88)
                Text("\(Int(model.padding))")
                    .font(Theme.Typography.mono(11, weight: .medium))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 28, alignment: .trailing)
            }
            ToolbarDivider(height: 16, horizontalPadding: 2)
            WatermarkToolbarButton(
                model: model,
                watermarkStore: model.watermarkStore,
                isPresented: $showWatermarkPopover,
                arrowEdge: .top
            )
            ToolbarDivider(height: 16, horizontalPadding: 2)
            ExportCompressionCapsule(model: model, style: .inlineBar, arrowEdge: .top)
            Spacer()
            Text(L("自适应预览"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 20)
        .frame(height: 50)
        .background(Theme.window)
    }

    var welcome: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "sparkle")
                Text(L("少一点操作，多一点专注")).tracking(1.6)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .padding(.bottom, 18)

            Text(L("好想法，\n一截即得。"))
                .font(.system(size: 48, weight: .bold))
                .tracking(-1)
                .lineSpacing(4)
                .foregroundStyle(Theme.textPrimary)

            Text(L("从屏幕上的灵感，到清晰的表达。\n截图、标注、提取文字，在一个轻巧的工具里完成。"))
                .font(.system(size: 14.5))
                .foregroundStyle(Theme.textSecondary)
                .lineSpacing(6)
                .padding(.top, 18)

            HStack(spacing: 12) {
                Button { model.capture("area") } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "viewfinder").font(.system(size: 13, weight: .semibold))
                        Text(L("开始截图"))
                    }
                }
                .buttonStyle(AccentPrimaryButtonStyle(height: 36, horizontalPadding: 16, cornerRadius: Theme.Radius.md, fontSize: 13))

                Button { model.demo() } label: {
                    Text(L("试用演示图"))
                }
                .buttonStyle(GhostButtonStyle(height: 36, horizontalPadding: 14, cornerRadius: Theme.Radius.md, fontSize: 13))
            }
            .padding(.top, 28)

            HStack(spacing: 20) {
                feature("viewfinder", L("快捷捕捉"), L("全局快捷键，随时截取"))
                feature("pencil.tip.crop.circle", L("清晰标注"), L("箭头、文字与重点遮盖"))
                feature("sparkles", L("轻松分享"), L("背景美化，一键复制"))
            }
            .padding(.top, 44)

            Text(L("首次截图需允许屏幕录制权限 · 最近 30 张原图保存在本机"))
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
                .padding(.top, 32)
        }
        .padding(44)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(Theme.welcome)
    }

    func feature(_ icon: String, _ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.accentTint)
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.textPrimary)
            Text(subtitle)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
    }
}

private struct SidebarActionButton: View {
    let title: String
    let icon: String
    let key: String
    var iconColor: Color = Theme.accent
    var disabled: Bool = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 18)
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if !key.isEmpty {
                    Text(key)
                        .font(Theme.Typography.mono(10.5, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.vertical, 7.5)
            .padding(.horizontal, 9)
            .background(hovering ? Theme.control : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
    }
}

struct CanvasBridge: NSViewRepresentable {
    @ObservedObject var model: ShotModel
    var inset: CGFloat = 64
    var maxScale: CGFloat = .infinity
    func makeNSView(context: Context) -> EditorCanvas {
        let v = EditorCanvas(); v.model = model; v.inset = inset; v.maxScale = maxScale; return v
    }
    func updateNSView(_ view: EditorCanvas, context: Context) {
        view.model = model; view.inset = inset; view.maxScale = maxScale; view.preview = model.output(); view.needsDisplay = true
    }
}

final class EditorCanvas: NSView {
    var model: ShotModel!
    var preview: NSImage?
    var draft: Mark?
    var inset: CGFloat = 64
    var maxScale: CGFloat = .infinity
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    var outputRect: CGRect {
        guard let preview else { return .zero }
        let s = preview.pixelSize
        let available = CGSize(width: max(1, bounds.width - inset * 2), height: max(1, bounds.height - inset * 2))
        let scale = min(maxScale, available.width / s.width, available.height / s.height)
        let size = CGSize(width: s.width * scale, height: s.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
    var scale: CGFloat { guard let preview else { return 1 }; return outputRect.width / preview.pixelSize.width }
    var imageRect: CGRect { let pad = model.backdrop == .none ? 0 : model.padding * scale; return outputRect.insetBy(dx: pad, dy: pad) }
    override func draw(_ dirtyRect: NSRect) {
        guard let preview else { return }
        Renderer.drawImage(preview, in: outputRect)
        if let draft {
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(rect: imageRect).addClip()
            NSGraphicsContext.current!.cgContext.translateBy(x: imageRect.minX, y: imageRect.minY)
            NSGraphicsContext.current!.cgContext.scaleBy(x: scale, y: scale)
            Renderer.drawMark(draft)
            NSGraphicsContext.restoreGraphicsState()
        }
    }
    func imagePoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let s = model.image?.pixelSize ?? .zero
        return CGPoint(x: min(s.width, max(0, (p.x - imageRect.minX) / scale)), y: min(s.height, max(0, (p.y - imageRect.minY) / scale)))
    }
    override func mouseDown(with event: NSEvent) {
        guard imageRect.contains(convert(event.locationInWindow, from: nil)) else { return }
        window?.makeFirstResponder(self)
        let pt = imagePoint(event)
        var m = Mark(tool: model.tool, points: [pt], color: NSColor(model.color), width: model.lineWidth)
        if model.tool == .text {
            let a = NSAlert(); a.messageText = L("添加文字"); let field = NSTextField(string: ""); field.frame = NSRect(x: 0, y: 0, width: 300, height: 28); a.accessoryView = field
            a.addButton(withTitle: L("添加")); a.addButton(withTitle: L("取消")); a.window.initialFirstResponder = field
            if a.runModal() == .alertFirstButtonReturn, !field.stringValue.isEmpty { m.text = field.stringValue; model.add(m) }
        } else if model.tool == .number {
            m.text = "\(model.marks.filter { $0.tool == .number }.count + 1)"; model.add(m)
        } else {
            draft = m; needsDisplay = true
        }
    }
    override func mouseDragged(with event: NSEvent) {
        guard var m = draft else { return }
        let p = imagePoint(event)
        if m.tool == .pen || m.points.count == 1 { m.points.append(p) } else { m.points[m.points.count - 1] = p }
        draft = m; needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard let m = draft else { return }
        draft = nil
        if m.tool == .crop { model.crop(m.rect) } else if m.tool == .pen || m.rect.width + m.rect.height > 3 { model.add(m) }
        needsDisplay = true
    }
    override func keyDown(with event: NSEvent) { if event.keyCode == 53 { draft = nil; needsDisplay = true } else { super.keyDown(with: event) } }
    override func resetCursorRects() { addCursorRect(imageRect, cursor: .crosshair) }
}
