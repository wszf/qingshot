import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor private final class WatermarkColorPanelTarget: NSObject {
    var onColor: ((NSColor) -> Void)?
    @objc func colorChanged(_ sender: NSColorPanel) { onColor?(sender.color) }
}

struct WatermarkNineGridPicker: View {
    @Binding var position: WatermarkPosition
    var compact: Bool = false

    private let rows: [[WatermarkPosition]] = [
        [.topLeft, .top, .topRight],
        [.left, .center, .right],
        [.bottomLeft, .bottom, .bottomRight]
    ]

    var body: some View {
        let cellW: CGFloat = compact ? 22 : 26
        let cellH: CGFloat = compact ? 18 : 20
        VStack(spacing: 3) {
            ForEach(0..<3, id: \.self) { r in
                HStack(spacing: 3) {
                    ForEach(rows[r]) { pos in
                        let selected = position == pos
                        Button {
                            position = pos
                        } label: {
                            ZStack {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(selected ? Theme.accentTintStrong : Theme.control)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            .strokeBorder(selected ? Theme.accent : Theme.borderHairline, lineWidth: selected ? 1.2 : 0.5)
                                    )
                                Circle()
                                    .fill(selected ? Theme.accent : Theme.textTertiary.opacity(0.6))
                                    .frame(width: selected ? 6 : 4, height: selected ? 6 : 4)
                            }
                            .frame(width: cellW, height: cellH)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(4)
        .background(Theme.cardSubtle)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
        )
    }
}

struct WatermarkColorPickerRow: View {
    @Binding var colorMode: WatermarkColorMode
    @Binding var colorHex: UInt32
    @State private var target = WatermarkColorPanelTarget()

    private let presets: [UInt32] = [0xFFFFFF, 0x14161A, 0xFF4D4F, 0xF5A623, 0x0D8A72, 0x2F80ED]

    var body: some View {
        HStack(spacing: 6) {
            let autoSelected = colorMode == .auto
            Button {
                colorMode = .auto
            } label: {
                HStack(spacing: 4) {
                    ZStack {
                        Circle()
                            .fill(Color(nsColor: NSColor(hex: 0xF5F6F8)))
                        Circle()
                            .fill(Color(nsColor: NSColor(hex: 0x1A1D24)))
                            .mask(
                                HStack(spacing: 0) {
                                    Color.clear
                                    Color.black
                                }
                            )
                    }
                    .frame(width: 13, height: 13)
                    .overlay(Circle().stroke(Theme.borderStrong, lineWidth: 0.6))

                    Text(L("自动"))
                        .font(.system(size: 11, weight: autoSelected ? .semibold : .medium))
                        .foregroundStyle(autoSelected ? Theme.accent : Theme.textSecondary)
                }
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .fill(autoSelected ? Theme.accentTint : Theme.control)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                        .strokeBorder(autoSelected ? Theme.accent : Theme.borderHairline, lineWidth: autoSelected ? 1.2 : 0.5)
                )
                .padding(.vertical, 1)
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help(L("根据画面明暗自动选择深色或浅色文字"))

            Rectangle()
                .fill(Theme.borderHairline)
                .frame(width: 0.5, height: 14)
                .padding(.horizontal, 1)

            ForEach(presets, id: \.self) { hex in
                let selected = colorMode == .manual && colorHex == hex
                let swiftColor = Color(nsColor: NSColor(hex: hex))
                Button {
                    colorMode = .manual
                    colorHex = hex
                } label: {
                    ZStack {
                        if selected {
                            Circle()
                                .stroke(hex == 0xFFFFFF ? Theme.accent : swiftColor, lineWidth: 1.5)
                                .frame(width: 20, height: 20)
                            Circle()
                                .stroke(Theme.card, lineWidth: 2)
                                .frame(width: 17, height: 17)
                        }
                        Circle()
                            .fill(swiftColor)
                            .frame(width: 14, height: 14)
                            .overlay(Circle().stroke(Theme.borderStrong, lineWidth: 0.6))
                    }
                    .frame(width: 20, height: 22)
                }
                .buttonStyle(.plain)
            }

            let isCustom = colorMode == .manual && !presets.contains(colorHex)
            Button(action: openPanel) {
                ZStack {
                    if isCustom {
                        Circle()
                            .stroke(Color(nsColor: NSColor(hex: colorHex)), lineWidth: 1.5)
                            .frame(width: 21, height: 21)
                        Circle()
                            .stroke(Theme.card, lineWidth: 2)
                            .frame(width: 18, height: 18)
                    }
                    Circle()
                        .fill(AngularGradient(
                            colors: [
                                Color(nsColor: NSColor(hex: 0xFF4D4F)),
                                Color(nsColor: NSColor(hex: 0xF5A623)),
                                Color(nsColor: NSColor(hex: 0x18B87A)),
                                Color(nsColor: NSColor(hex: 0x2F80ED)),
                                Color(nsColor: NSColor(hex: 0x9B51E0)),
                                Color(nsColor: NSColor(hex: 0xFF4D4F))
                            ],
                            center: .center
                        ))
                        .frame(width: 15, height: 15)
                        .overlay(Circle().stroke(Color.black.opacity(0.18), lineWidth: 0.5))
                    Image(systemName: "plus")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 21, height: 22)
            }
            .buttonStyle(.plain)
            .help(L("更多颜色"))
        }
    }

    private func openPanel() {
        target.onColor = { color in
            guard let rgb = color.usingColorSpace(.sRGB) else { return }
            let r = UInt32((max(0, min(1, rgb.redComponent)) * 255).rounded())
            let g = UInt32((max(0, min(1, rgb.greenComponent)) * 255).rounded())
            let b = UInt32((max(0, min(1, rgb.blueComponent)) * 255).rounded())
            colorMode = .manual
            colorHex = (r << 16) | (g << 8) | b
        }
        let panel = NSColorPanel.shared
        panel.setTarget(target)
        panel.setAction(#selector(WatermarkColorPanelTarget.colorChanged(_:)))
        panel.color = NSColor(hex: colorHex)
        panel.isContinuous = true
        panel.orderFront(nil)
    }
}

struct WatermarkDateMenuButton: View {
    let onInsert: (String) -> Void

    var body: some View {
        Menu {
            Button(L("日期 ({date})")) { onInsert("{date}") }
            Button(L("时间 ({time})")) { onInsert("{time}") }
            Button(L("日期与时间 ({datetime})")) { onInsert("{datetime}") }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "calendar").font(.system(size: 10.5))
                Text(L("插入日期")).font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(Theme.control)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }
}

struct WatermarkLogoControls: View {
    @ObservedObject var store: WatermarkStore
    var compact: Bool = false
    @State private var importError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if let logo = store.cachedLogo {
                    Image(nsImage: logo)
                        .resizable()
                        .scaledToFit()
                        .frame(width: compact ? 30 : 38, height: compact ? 30 : 38)
                        .padding(3)
                        .background(Theme.thumb)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Theme.control)
                            .frame(width: compact ? 30 : 38, height: compact ? 30 : 38)
                        Image(systemName: store.logoMissing ? "exclamationmark.triangle" : "photo")
                            .font(.system(size: compact ? 12 : 14))
                            .foregroundStyle(store.logoMissing ? Theme.warning : Theme.textTertiary)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    if store.logoMissing {
                        Text(L("Logo 文件不可用，请重新选择"))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Theme.warning)
                    } else if store.cachedLogo != nil {
                        Text(L("已配置 Logo 图片"))
                            .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        if !compact, let logo = store.cachedLogo {
                            Text(verbatim: "\(Int(logo.pixelSize.width)) × \(Int(logo.pixelSize.height)) px")
                                .font(Theme.Typography.mono(10, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                        }
                    } else {
                        Text(L("Logo 图片（可选）"))
                            .font(.system(size: compact ? 11.5 : 12.5, weight: .medium))
                            .foregroundStyle(Theme.textPrimary)
                        if !compact {
                            Text(L("支持 PNG / JPG / PDF，自动保存本地副本"))
                                .font(.system(size: 11))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button {
                    chooseLogo()
                } label: {
                    Text(L("选择图片…"))
                }
                .buttonStyle(GhostButtonStyle(height: 26, horizontalPadding: 9, fontSize: 11.5))

                if store.settings.logoFileName != nil {
                    Button {
                        importError = nil
                        store.removeLogo()
                    } label: {
                        Text(L("移除"))
                    }
                    .buttonStyle(GhostButtonStyle(height: 26, horizontalPadding: 8, fontSize: 11.5))
                }
            }

            if let importError {
                Text(importError)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
            }
        }
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .pdf, .tiff, .heic]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.importLogo(from: url)
            importError = nil
        } catch {
            importError = error.localizedDescription
        }
    }
}

struct WatermarkPreviewBox: View {
    let settings: WatermarkSettings
    let logo: NSImage?
    private static let baseSample: NSImage = makePreviewSample()

    private var renderedPreview: NSImage {
        Renderer.render(
            Self.baseSample,
            marks: [],
            backdrop: .ink,
            padding: 36,
            watermark: settings,
            watermarkLogo: logo
        )
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Image(nsImage: renderedPreview)
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(maxWidth: .infinity)
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
                )

            if settings.isEffectivelyEmpty(hasAvailableLogo: logo != nil) {
                Text(L("未设置内容（导出时不添加）"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Color.black.opacity(0.55))
                    .clipShape(Capsule())
                    .padding(8)
            }
        }
    }

    private static func makePreviewSample() -> NSImage {
        Renderer.bitmap(size: CGSize(width: 640, height: 340)) {
            NSColor(hex: 0xF7F8FA).setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: 640, height: 340)).fill()
            NSColor(hex: 0xECEEF2).setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: 640, height: 36)).fill()
            for (i, c) in [NSColor(hex: 0xFF5F57), NSColor(hex: 0xFEBC2E), NSColor(hex: 0x28C840)].enumerated() {
                c.setFill()
                NSBezierPath(ovalIn: CGRect(x: 16 + i * 16, y: 13, width: 9, height: 9)).fill()
            }
            // Right dark split half so users see watermark contrast on BOTH light & dark content!
            NSColor(hex: 0x1A1D24).setFill()
            NSBezierPath(rect: CGRect(x: 320, y: 36, width: 320, height: 304)).fill()
            let leftAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 18, weight: .bold),
                .foregroundColor: NSColor(hex: 0x14161A)
            ]
            (L("浅色画面对照") as NSString).draw(at: CGPoint(x: 28, y: 74), withAttributes: leftAttrs)
            NSColor(hex: 0xE2E5EB).setFill()
            NSBezierPath(roundedRect: CGRect(x: 28, y: 120, width: 240, height: 14), xRadius: 5, yRadius: 5).fill()
            NSBezierPath(roundedRect: CGRect(x: 28, y: 148, width: 190, height: 14), xRadius: 5, yRadius: 5).fill()
            NSBezierPath(roundedRect: CGRect(x: 28, y: 184, width: 250, height: 96), xRadius: 10, yRadius: 10).fill()

            let rightAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 18, weight: .bold),
                .foregroundColor: NSColor(hex: 0xF2F4F8)
            ]
            (L("深色画面对照") as NSString).draw(at: CGPoint(x: 348, y: 74), withAttributes: rightAttrs)
            NSColor(hex: 0x2A2E38).setFill()
            NSBezierPath(roundedRect: CGRect(x: 348, y: 120, width: 240, height: 14), xRadius: 5, yRadius: 5).fill()
            NSBezierPath(roundedRect: CGRect(x: 348, y: 148, width: 190, height: 14), xRadius: 5, yRadius: 5).fill()
            NSBezierPath(roundedRect: CGRect(x: 348, y: 184, width: 250, height: 96), xRadius: 10, yRadius: 10).fill()
        }
    }
}

// MARK: - Compact Watermark Popover Editor (Shared by A & B Modes)

struct WatermarkEditorPopover: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var store: WatermarkStore
    @Binding var enabledForSession: Bool
    var onOpenSettings: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Top session toggle
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("添加水印"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(L("设置里可更改自动添加"))
                        .font(.system(size: 10.5))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Toggle("", isOn: $enabledForSession)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            popoverDivider

            // Text content + Date token menu
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(L("水印文字"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                    Spacer()
                    WatermarkDateMenuButton { token in
                        store.insertToken(token)
                        enabledForSession = true
                    }
                }
                ZStack(alignment: .topLeading) {
                    TextEditor(text: $store.settings.text)
                        .font(.system(size: 12))
                        .scrollContentBackground(.hidden)
                        .padding(5)
                        .frame(height: 46)
                        .background(Theme.cardSubtle)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
                        )
                    if store.settings.text.isEmpty {
                        Text(L("例如：内部资料 · {date}"))
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .allowsHitTesting(false)
                    }
                }
            }

            // Logo row
            WatermarkLogoControls(store: store, compact: true)

            popoverDivider

            // Mode segmented control
            Picker("", selection: $store.settings.mode) {
                ForEach(WatermarkMode.allCases) { m in
                    Text(m.title).tag(m)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)

            // Position / Tiling controls
            if store.settings.mode == .single {
                HStack(alignment: .center, spacing: 12) {
                    WatermarkNineGridPicker(position: $store.settings.position, compact: true)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(L("边距")).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                            Spacer()
                            Text(verbatim: "\(Int((store.settings.margin * 100).rounded()))%")
                                .font(Theme.Typography.mono(10.5, weight: .medium))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        Slider(value: $store.settings.margin, in: 0.0...0.15, step: 0.005)
                            .controlSize(.small)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Text(L("倾斜角度")).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).frame(width: 48, alignment: .leading)
                        Slider(value: $store.settings.tileAngle, in: -80...80, step: 5).controlSize(.small)
                        Text(verbatim: "\(Int(store.settings.tileAngle.rounded()))°")
                            .font(Theme.Typography.mono(10.5, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 34, alignment: .trailing)
                    }
                    HStack(spacing: 8) {
                        Text(L("平铺间距")).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).frame(width: 48, alignment: .leading)
                        Slider(value: $store.settings.tileSpacing, in: 0.3...4.0, step: 0.1).controlSize(.small)
                        Text(verbatim: String(format: "%.1f×", store.settings.tileSpacing))
                            .font(Theme.Typography.mono(10.5, weight: .medium))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 34, alignment: .trailing)
                    }
                }
            }

            popoverDivider

            // Style: Opacity, Unified Size, Color, Shadow
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    Text(L("不透明度")).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).frame(width: 48, alignment: .leading)
                    Slider(value: $store.settings.opacity, in: 0.05...1.0, step: 0.05).controlSize(.small)
                    Text(verbatim: "\(Int((store.settings.opacity * 100).rounded()))%")
                        .font(Theme.Typography.mono(10.5, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 34, alignment: .trailing)
                }
                HStack(spacing: 8) {
                    Text(L("大小")).font(.system(size: 11)).foregroundStyle(Theme.textSecondary).frame(width: 48, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { store.settings.fontScale },
                            set: { store.applyUnifiedSize($0) }
                        ),
                        in: 0.015...0.12,
                        step: 0.005
                    )
                    .controlSize(.small)
                    Text(verbatim: String(format: "%.1f%%", store.settings.fontScale * 100))
                        .font(Theme.Typography.mono(10.5, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 34, alignment: .trailing)
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(L("文字颜色"))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                        Spacer()
                        Toggle(L("阴影"), isOn: $store.settings.shadow)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    WatermarkColorPickerRow(
                        colorMode: $store.settings.colorMode,
                        colorHex: $store.settings.colorHex
                    )
                    Text(L("根据画面明暗自动选择深色或浅色文字"))
                        .font(.system(size: 10))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let onOpenSettings {
                popoverDivider
                HStack {
                    Spacer()
                    Button(action: onOpenSettings) {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape").font(.system(size: 10.5))
                            Text(L("在设置中更多选项…")).font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .frame(width: 312)
        .background(Theme.panel)
        .tint(Theme.accent)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }

    private var popoverDivider: some View {
        Rectangle().fill(Theme.borderHairline).frame(height: 0.5)
    }
}

// MARK: - Shared Bottom-Bar Watermark Button (A Mode & Main Window)

struct WatermarkToolbarButton: View {
    @ObservedObject var model: ShotModel
    @ObservedObject var watermarkStore: WatermarkStore
    @Binding var isPresented: Bool
    var arrowEdge: Edge = .top

    var body: some View {
        let active = model.isWatermarkEffectivelyActive
        Button {
            watermarkStore.markHintSeen()
            isPresented.toggle()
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
        .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
            WatermarkEditorPopover(
                store: watermarkStore,
                enabledForSession: $model.watermarkEnabledForSession,
                onOpenSettings: {
                    isPresented = false
                    (NSApp.delegate as? AppDelegate)?.openWatermarkSettings()
                }
            )
        }
    }
}

