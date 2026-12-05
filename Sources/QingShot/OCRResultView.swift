import AppKit
import SwiftUI

struct OCRResultView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @Binding var text: String
    let state: PanelOCRState
    let resultData: OCRResultData?
    let notice: String?
    var selectedLanguage: OCRLanguage = .auto
    var onLanguageChange: ((OCRLanguage) -> Void)? = nil
    let onReRecognize: () -> Void
    let onCopyAll: () -> Void
    let onClose: () -> Void

    @FocusState private var editorFocused: Bool
    @State private var selectedBlockID: UUID?

    private var lineCount: Int {
        guard !text.isEmpty else { return 0 }
        return text.components(separatedBy: .newlines).count
    }

    private var charCount: Int {
        text.count
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(Theme.borderHairline).frame(height: 0.5)

            switch state {
            case .running:
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text(L("正在本机识别文字…"))
                        .font(Theme.Typography.body)
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.window)

            case .empty:
                VStack(spacing: 10) {
                    Image(systemName: "text.magnifyingglass")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Theme.textTertiary)
                    Text(L("没有识别到文字"))
                        .font(Theme.Typography.panelHeading)
                        .foregroundStyle(Theme.textPrimary)
                    Text(L("可尝试重新识别或检查截图清晰度"))
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.window)

            case .error(let message):
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Theme.warning)
                    Text(L("文字识别失败"))
                        .font(Theme.Typography.panelHeading)
                        .foregroundStyle(Theme.textPrimary)
                    Text(message)
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.window)

            case .result, .idle:
                splitContent
            }

            Rectangle().fill(Theme.borderHairline).frame(height: 0.5)
            footerBar
        }
        .background(Theme.window)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
                .strokeBorder(Theme.specularRing, lineWidth: 0.5)
        )
        .tint(Theme.accent)
        .onAppear {
            if case .result = state { editorFocused = true }
        }
        .onChange(of: state) { _, newState in
            if case .result = newState { editorFocused = true } else { editorFocused = false }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Theme.accentTint)
                    .frame(width: 24, height: 24)
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
            Text(L("提取文字"))
                .font(Theme.Typography.panelHeading)
                .foregroundStyle(Theme.textPrimary)

            Spacer(minLength: 8)

            // Centered OCR Language Segmented Control (Stage 2)
            HStack(spacing: 2) {
                ForEach(OCRLanguage.allCases) { lang in
                    let isSelected = selectedLanguage == lang
                    Button {
                        guard lang != selectedLanguage else { return }
                        onLanguageChange?(lang)
                    } label: {
                        Text(lang.title)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Theme.textPrimary : Theme.textSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(isSelected ? Theme.card : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .shadow(color: isSelected ? Color.black.opacity(0.10) : .clear, radius: 1.5, y: 0.5)
                    }
                    .buttonStyle(.plain)
                    .disabled(state == .running)
                }
            }
            .padding(2.5)
            .background(Theme.control)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 6, height: 6)
                Text(L("Apple Vision 本机离线"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Theme.control)
            .clipShape(Capsule())
            .overlay(Capsule().strokeBorder(Theme.borderHairline, lineWidth: 0.5))

            ToolbarIconButton(icon: "xmark", tooltip: L("关闭"), size: 28, iconSize: 12.5, action: onClose)
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .background(Theme.panel)
    }

    private var splitContent: some View {
        GeometryReader { geo in
            let leftWidth = max(210, min(320, geo.size.width * 0.36))
            HStack(spacing: 0) {
                // Left Pane: Source Image + Bounding Boxes
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L("识别区域对照"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        let count = resultData?.blocks.count ?? 0
                        Text(L("{0} 处文本块", "\(count)"))
                            .font(Theme.Typography.mono(11, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }

                    ZStack {
                        RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                            .fill(Theme.canvas)
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                                    .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
                            )

                        if let data = resultData {
                            OCRPreviewOverlay(
                                image: data.image,
                                blocks: data.blocks,
                                selectedBlockID: $selectedBlockID
                            )
                            .padding(10)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if let data = resultData {
                        HStack {
                            Text(L("耗时 {0} ms", "\(data.elapsedMs)"))
                                .font(Theme.Typography.mono(10.5, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                            Spacer()
                            let pct = String(format: "%.1f%%", data.confidence * 100)
                            Text(L("置信度 {0}", pct))
                                .font(Theme.Typography.mono(10.5, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    }
                }
                .padding(16)
                .frame(width: leftWidth)
                .background(Theme.cardSubtle)

                Rectangle().fill(Theme.borderHairline).frame(width: 0.5)

                // Right Pane: Editable Result Text
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text(L("可直接编辑、局部选中或一键复制全部"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Text(L("{0} 行 · {1} 字符", "\(lineCount)", "\(charCount)"))
                            .font(Theme.Typography.mono(11, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                    }

                    TextEditor(text: $text)
                        .font(.system(size: 13.5))
                        .scrollContentBackground(.hidden)
                        .padding(12)
                        .background(Theme.card)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                                .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
                        )
                        .focused($editorFocused)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.window)
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            if let notice, !notice.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                    Text(notice)
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Theme.accentTint)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Theme.accentRing, lineWidth: 0.5))
            }

            Spacer()

            Button {
                editorFocused = true
                DispatchQueue.main.async {
                    NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "selection.pin.in.out")
                        .font(.system(size: 11.5))
                    Text(L("全选"))
                    Text("⌘A")
                        .font(Theme.Typography.mono(10.5, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .buttonStyle(GhostButtonStyle())
            .disabled(text.isEmpty || state == .running)

            Button(action: onReRecognize) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5))
                    Text(L("重新识别"))
                }
            }
            .buttonStyle(GhostButtonStyle())
            .disabled(state == .running)

            Button(action: onCopyAll) {
                HStack(spacing: 5) {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11.5))
                    Text(L("复制全部"))
                    Text("⏎")
                        .font(Theme.Typography.mono(10.5, weight: .semibold))
                        .opacity(0.75)
                }
            }
            .buttonStyle(AccentPrimaryButtonStyle())
            .disabled(text.isEmpty || state == .running)
        }
        .padding(.horizontal, 16)
        .frame(height: 52)
        .background(Theme.panel)
    }
}

private struct OCRPreviewOverlay: View {
    let image: NSImage
    let blocks: [OCRBlock]
    @Binding var selectedBlockID: UUID?

    var body: some View {
        GeometryReader { geo in
            let imgSize = image.pixelSize
            let aspect = imgSize.height > 0 ? imgSize.width / imgSize.height : 1
            let containerAspect = geo.size.height > 0 ? geo.size.width / geo.size.height : 1
            let drawSize: CGSize = aspect > containerAspect
                ? CGSize(width: geo.size.width, height: geo.size.width / max(0.01, aspect))
                : CGSize(width: geo.size.height * aspect, height: geo.size.height)
            let offsetX = (geo.size.width - drawSize.width) / 2
            let offsetY = (geo.size.height - drawSize.height) / 2

            ZStack(alignment: .topLeading) {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: drawSize.width, height: drawSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .offset(x: offsetX, y: offsetY)

                ForEach(blocks) { block in
                    let box = block.boundingBox
                    let x = offsetX + box.minX * drawSize.width
                    let y = offsetY + (1 - box.maxY) * drawSize.height
                    let w = max(4, box.width * drawSize.width)
                    let h = max(4, box.height * drawSize.height)
                    let isSelected = selectedBlockID == block.id

                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Theme.accent.opacity(isSelected ? 0.28 : 0.12))
                        .overlay(
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .stroke(Theme.accent.opacity(isSelected ? 1 : 0.78), lineWidth: isSelected ? 1.5 : 1)
                        )
                        .frame(width: w, height: h)
                        .offset(x: x, y: y)
                        .onTapGesture {
                            selectedBlockID = block.id
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(block.text, forType: .string)
                        }
                        .help(block.text)
                }
            }
        }
    }
}
