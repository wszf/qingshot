import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, watermark, shortcuts, appearance, updates
    var id: String { rawValue }
    var title: String {
        switch self {
        case .general: return L("通用与编辑")
        case .watermark: return L("水印")
        case .shortcuts: return L("快捷键")
        case .appearance: return L("外观")
        case .updates: return L("软件更新")
        }
    }
    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .watermark: return "drop.halffull"
        case .shortcuts: return "keyboard"
        case .appearance: return "circle.lefthalf.filled"
        case .updates: return "arrow.clockwise"
        }
    }
}

@MainActor final class SettingsNavigation: ObservableObject {
    @Published var selectedTab: SettingsTab
    init(initialTab: SettingsTab = .general) { self.selectedTab = initialTab }
}

struct SettingsShellView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var store: ShortcutStore
    @ObservedObject var updates = UpdateManager.shared
    @ObservedObject var appearance = AppearanceStore.shared
    @ObservedObject var prefs = PreferencesStore.shared
    @ObservedObject var recordingPrefs = RecordingPreferencesStore.shared
    @ObservedObject var exportPrefs = ExportPreferencesStore.shared
    @ObservedObject var watermarkStore: WatermarkStore
    @ObservedObject var nav: SettingsNavigation

    init(
        store: ShortcutStore,
        watermarkStore: WatermarkStore? = nil,
        navigation: SettingsNavigation? = nil,
        initialTab: SettingsTab = .general
    ) {
        self.store = store
        self.watermarkStore = watermarkStore ?? .shared
        self.nav = navigation ?? SettingsNavigation(initialTab: initialTab)
    }

    private var activeShortcutCount: Int {
        CaptureAction.allCases.filter { store.shortcut($0) != nil }.count
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 206)
            Rectangle().fill(Theme.borderHairline).frame(width: 0.5)
            VStack(spacing: 0) {
                detailPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Rectangle().fill(Theme.borderHairline).frame(height: 0.5)
                bottomFooterBar
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.settings)
        }
        .frame(width: 820, height: 674)
        .tint(Theme.accent)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
        .onChange(of: nav.selectedTab) { _, tab in
            if tab != .shortcuts { store.cancelRecording() }
        }
    }

    private var bottomFooterBar: some View {
        HStack(spacing: 10) {
            Button {
                confirmRestoreAllDefaults()
            } label: {
                Text(L("恢复默认…"))
            }
            .buttonStyle(GhostButtonStyle(height: 30, horizontalPadding: 12))

            if store.recording != nil {
                Button {
                    store.cancelRecording()
                } label: {
                    Text(L("取消录入"))
                }
                .buttonStyle(GhostButtonStyle(height: 30, horizontalPadding: 12))
            }

            Spacer()

            Text(L("自动保存 · 即时生效"))
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(.horizontal, 28)
        .frame(height: 52)
        .background(Theme.settings)
    }

    private func confirmRestoreAllDefaults() {
        store.cancelRecording()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("恢复全部默认设置？")
        alert.informativeText = L("将把全局快捷键、外观主题、界面语言、截图后编辑方式、窗口自动识别、OCR 语言、水印设置（含本地 Logo 副本）及自动检查更新恢复为默认值。已保存的最近截图不会被删除。")
        alert.addButton(withTitle: L("恢复默认"))
        alert.addButton(withTitle: L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let shortcutsRestored = prefs.resetAllToDefaults(
            shortcuts: store,
            appearance: appearance,
            language: languageStore,
            updates: updates,
            watermark: watermarkStore
        )
        if !shortcutsRestored {
            let notice = NSAlert()
            notice.alertStyle = .informational
            notice.messageText = L("其余设置已恢复默认")
            notice.informativeText = L("部分默认快捷键被其他应用占用，已保留原有快捷键。")
            notice.runModal()
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // App identity header below traffic lights
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Theme.accent)
                        .frame(width: 34, height: 34)
                    Image(systemName: "viewfinder")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Theme.textOnAccent)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("轻截图设置"))
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(Theme.appVersionString)
                        .font(Theme.Typography.mono(10.5, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 44)
            .padding(.bottom, 18)

            VStack(spacing: 3) {
                ForEach(SettingsTab.allCases) { tab in
                    SidebarTabItem(
                        tab: tab,
                        selected: nav.selectedTab == tab,
                        badge: tab == .shortcuts ? "\(activeShortcutCount)" : nil
                    ) {
                        nav.selectedTab = tab
                    }
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            Text(
                nav.selectedTab == .shortcuts
                    ? L("全局快捷键由 Carbon API 注册，关闭主窗口后依然随时响应。")
                    : L("所有设置自动保存并即时生效，截图与 OCR 均在本机处理。")
            )
            .font(.system(size: 10.5))
            .foregroundStyle(Theme.textTertiary)
            .lineSpacing(3)
            .padding(.horizontal, 16)
            .padding(.bottom, 18)
        }
        .background(VisualEffectView(material: .sidebar, blendingMode: .behindWindow))
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        switch nav.selectedTab {
        case .general:
            generalTab
        case .watermark:
            watermarkTab
        case .shortcuts:
            shortcutsTab
        case .appearance:
            appearanceTab
        case .updates:
            updatesTab
        }
    }

    // MARK: - Tab: Watermark

    private var watermarkTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                pageHeader(title: L("水印"), trailing: L("自动保存 · 即时生效"))

                SettingsCard {
                    WatermarkPreviewBox(
                        settings: watermarkStore.settings,
                        logo: watermarkStore.cachedLogo
                    )
                    .padding(12)
                }

                sectionLabel(L("自动添加"))
                SettingsCard {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("复制 / 保存 / 贴图 / 拖出时自动添加水印"))
                                .font(Theme.Typography.bodyMedium)
                                .foregroundStyle(Theme.textPrimary)
                            Text(L("未设置文字或 Logo 时不会添加任何内容；不影响最近截图原图、OCR 与录屏。"))
                                .font(Theme.Typography.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Toggle("", isOn: $watermarkStore.settings.autoApply)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                }

                sectionLabel(L("内容"))
                SettingsCard {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(L("水印文字"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Spacer()
                                WatermarkDateMenuButton { token in
                                    watermarkStore.insertToken(token)
                                }
                            }
                            ZStack(alignment: .topLeading) {
                                TextEditor(text: $watermarkStore.settings.text)
                                    .font(.system(size: 12.5))
                                    .scrollContentBackground(.hidden)
                                    .padding(6)
                                    .frame(height: 54)
                                    .background(Theme.cardSubtle)
                                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
                                    )
                                if watermarkStore.settings.text.isEmpty {
                                    Text(L("例如：内部资料 · {date}"))
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(Theme.textTertiary)
                                        .padding(.horizontal, 11)
                                        .padding(.vertical, 8)
                                        .allowsHitTesting(false)
                                }
                            }
                            Text(L("支持多行，导出时自动替换 {date}、{time}、{datetime}。"))
                                .font(Theme.Typography.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        cardDivider

                        WatermarkLogoControls(store: watermarkStore, compact: false)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                }

                sectionLabel(L("位置与样式"))
                SettingsCard {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 12) {
                            Text(L("布局模式"))
                                .font(Theme.Typography.bodyMedium)
                                .foregroundStyle(Theme.textPrimary)
                            Spacer()
                            Picker("", selection: $watermarkStore.settings.mode) {
                                ForEach(WatermarkMode.allCases) { m in
                                    Text(m.title).tag(m)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 170)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)

                        cardDivider

                        if watermarkStore.settings.mode == .single {
                            HStack(alignment: .center, spacing: 16) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(L("位置与边距"))
                                        .font(Theme.Typography.bodyMedium)
                                        .foregroundStyle(Theme.textPrimary)
                                    Text(L("按最终画布边缘定位（含背景留白）"))
                                        .font(Theme.Typography.caption)
                                        .foregroundStyle(Theme.textSecondary)
                                }
                                Spacer()
                                WatermarkNineGridPicker(position: $watermarkStore.settings.position, compact: false)
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(L("边距")).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
                                        Spacer()
                                        Text(verbatim: "\(Int((watermarkStore.settings.margin * 100).rounded()))%")
                                            .font(Theme.Typography.mono(11, weight: .medium))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    Slider(value: $watermarkStore.settings.margin, in: 0.0...0.15, step: 0.005)
                                        .controlSize(.small)
                                        .frame(width: 124)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                        } else {
                            HStack(spacing: 20) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(L("倾斜角度")).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                                        Spacer()
                                        Text(verbatim: "\(Int(watermarkStore.settings.tileAngle.rounded()))°")
                                            .font(Theme.Typography.mono(11, weight: .medium))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    Slider(value: $watermarkStore.settings.tileAngle, in: -80...80, step: 5)
                                        .controlSize(.small)
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(L("平铺间距")).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                                        Spacer()
                                        Text(verbatim: String(format: "%.1f×", watermarkStore.settings.tileSpacing))
                                            .font(Theme.Typography.mono(11, weight: .medium))
                                            .foregroundStyle(Theme.textTertiary)
                                    }
                                    Slider(value: $watermarkStore.settings.tileSpacing, in: 0.3...4.0, step: 0.1)
                                        .controlSize(.small)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                        }

                        cardDivider

                        HStack(spacing: 20) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(L("不透明度")).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                                    Spacer()
                                    Text(verbatim: "\(Int((watermarkStore.settings.opacity * 100).rounded()))%")
                                        .font(Theme.Typography.mono(11, weight: .medium))
                                        .foregroundStyle(Theme.textTertiary)
                                }
                                Slider(value: $watermarkStore.settings.opacity, in: 0.05...1.0, step: 0.05)
                                    .controlSize(.small)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(L("大小")).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.textPrimary)
                                    Spacer()
                                    Text(verbatim: String(format: "%.1f%%", watermarkStore.settings.fontScale * 100))
                                        .font(Theme.Typography.mono(11, weight: .medium))
                                        .foregroundStyle(Theme.textTertiary)
                                }
                                Slider(
                                    value: Binding(
                                        get: { watermarkStore.settings.fontScale },
                                        set: { watermarkStore.applyUnifiedSize($0) }
                                    ),
                                    in: 0.015...0.12,
                                    step: 0.005
                                )
                                .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)

                        cardDivider

                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(L("文字颜色"))
                                        .font(Theme.Typography.bodyMedium)
                                        .foregroundStyle(Theme.textPrimary)
                                    Text(L("根据画面明暗自动选择深色或浅色文字"))
                                        .font(Theme.Typography.caption)
                                        .foregroundStyle(Theme.textSecondary)
                                }
                                Spacer()
                                Toggle(L("轻阴影"), isOn: $watermarkStore.settings.shadow)
                                    .toggleStyle(.switch)
                                    .font(.system(size: 12, weight: .medium))
                            }
                            WatermarkColorPickerRow(
                                colorMode: $watermarkStore.settings.colorMode,
                                colorHex: $watermarkStore.settings.colorHex
                            )
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                    }
                }

                HStack {
                    Button {
                        watermarkStore.resetToDefaults()
                    } label: {
                        Text(L("恢复水印默认"))
                    }
                    .buttonStyle(GhostButtonStyle(height: 28, horizontalPadding: 11, fontSize: 12))
                    Spacer()
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 18)
        }
    }

    // MARK: - Tab 1: General & Editing

    private var generalTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                pageHeader(title: L("通用与编辑"), trailing: L("自动保存 · 即时生效"))

                sectionLabel(L("界面与外观"))
                SettingsCard {
                    VStack(spacing: 0) {
                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("界面语言"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Text(L("更改语言后立即生效。系统文件对话框跟随 macOS 的语言设置。"))
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer(minLength: 12)
                            Picker("", selection: $languageStore.selection) {
                                ForEach(AppLanguage.allCases) { lang in
                                    Text(lang.title).tag(lang)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .frame(width: 170)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10.5)

                        cardDivider

                        HStack(alignment: .center, spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("外观主题"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Text(L("支持浅色、深色或随系统自动切换"))
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer(minLength: 12)
                            HStack(spacing: 10) {
                                ForEach(AppAppearance.allCases) { mode in
                                    AppearanceVisualCard(
                                        mode: mode,
                                        selected: appearance.selection == mode,
                                        compact: true
                                    ) {
                                        appearance.selection = mode
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10.5)
                    }
                }

                sectionLabel(L("截图与标注体验"))
                SettingsCard {
                    VStack(alignment: .leading, spacing: 0) {
                        VStack(alignment: .leading, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("截图后编辑方式"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Text(L("仅影响区域截图和窗口截图；全屏截图使用居中小编辑器。"))
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            HStack(spacing: 12) {
                                PostCaptureModeCard(
                                    mode: .editor,
                                    badgeTitle: L("A · 居中小编辑器"),
                                    description: L("屏幕居中浮窗，支持标注、渐变背景美化、留白与拖拽分享"),
                                    selected: prefs.postCaptureMode == .editor
                                ) {
                                    prefs.postCaptureMode = .editor
                                }
                                PostCaptureModeCard(
                                    mode: .inline,
                                    badgeTitle: L("B · 在选区上直接标注"),
                                    description: L("保持冻结画面，工具栏贴选区下方，画完回车复制"),
                                    selected: prefs.postCaptureMode == .inline
                                ) {
                                    prefs.postCaptureMode = .inline
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)

                        cardDivider

                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("截图时自动识别窗口"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Text(L("移动鼠标自动高亮下方窗口，单击直接选中，拖动仍可自由框选。"))
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Toggle("", isOn: $prefs.autoDetectWindows)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10.5)

                        cardDivider

                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("自动检查更新（Sparkle）"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Text(L("每天自动检查一次；也可在应用菜单中手动检查。"))
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { updates.automaticallyChecksForUpdates },
                                set: { updates.setAutomaticChecks($0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10.5)
                    }
                }

                sectionLabel(L("输出"))
                OutputSettingsCardView(exportPrefs: exportPrefs)

                sectionLabel(L("屏幕录制"))
                SettingsCard {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L("录屏保存目录"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Text(prefs.recordingDirectoryDisplay)
                                    .font(Theme.Typography.mono(10.5, weight: .medium))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer()
                            if !prefs.recordingDirectoryPath.isEmpty {
                                Button {
                                    prefs.recordingDirectoryPath = ""
                                } label: {
                                    Image(systemName: "arrow.counterclockwise")
                                        .font(.system(size: 11))
                                }
                                .buttonStyle(GhostButtonStyle(height: 26, horizontalPadding: 7))
                                .help(L("恢复默认目录"))
                            }
                            Button {
                                chooseRecordingDirectory()
                            } label: {
                                Text(L("选择目录…"))
                            }
                            .buttonStyle(GhostButtonStyle(height: 26, horizontalPadding: 10, fontSize: 11.5))
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        cardDivider

                        // Audio & Pointer toggles
                        HStack(spacing: 20) {
                            Toggle(L("默认系统声音"), isOn: $recordingPrefs.settings.capturesSystemAudio)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(Theme.Typography.bodyMedium)
                            Spacer()
                            Toggle(L("默认麦克风"), isOn: Binding(
                                get: { recordingPrefs.settings.capturesMicrophone },
                                set: { wantOn in
                                    if !wantOn {
                                        recordingPrefs.settings.capturesMicrophone = false
                                    } else {
                                        Task { @MainActor in
                                            let granted = await MicrophonePermission.requestIfNeeded()
                                            recordingPrefs.settings.capturesMicrophone = granted
                                        }
                                    }
                                }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(Theme.Typography.bodyMedium)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        cardDivider

                        HStack(spacing: 20) {
                            Toggle(L("显示光标"), isOn: $recordingPrefs.settings.showsCursor)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(Theme.Typography.bodyMedium)
                            Spacer()
                            Toggle(L("点击高亮"), isOn: $recordingPrefs.settings.showMouseClicks)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(Theme.Typography.bodyMedium)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        cardDivider

                        // Frame rate & Resolution
                        HStack(spacing: 16) {
                            HStack(spacing: 8) {
                                Text(L("帧率"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Picker("", selection: $recordingPrefs.settings.frameRate) {
                                    ForEach(RecordingFrameRate.allCases) { fps in
                                        Text(fps.title).tag(fps)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 124)
                            }
                            Spacer()
                            HStack(spacing: 8) {
                                Text(L("清晰度"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Picker("", selection: $recordingPrefs.settings.resolution) {
                                    ForEach(RecordingResolution.allCases) { res in
                                        Text(res.title).tag(res)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 132)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        cardDivider

                        // Format & Countdown
                        HStack(spacing: 16) {
                            HStack(spacing: 8) {
                                Text(L("格式"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Picker("", selection: $recordingPrefs.settings.format) {
                                    ForEach(RecordingFormat.allCases) { fmt in
                                        Text(fmt.title).tag(fmt)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 138)
                            }
                            Spacer()
                            HStack(spacing: 8) {
                                Text(L("倒计时"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Picker("", selection: $recordingPrefs.settings.countdown) {
                                    ForEach(RecordingCountdown.allCases) { cd in
                                        Text(cd.title).tag(cd)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .frame(width: 150)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)

                        cardDivider

                        // Post-recording behaviors
                        HStack(spacing: 20) {
                            Toggle(L("录完后显示结果浮窗"), isOn: $recordingPrefs.settings.showResultPanel)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(Theme.Typography.bodyMedium)
                            Spacer()
                            Toggle(L("录完后在 Finder 中显示"), isOn: $recordingPrefs.settings.revealInFinderAfterSave)
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .font(Theme.Typography.bodyMedium)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 16)
        }
    }

    private func chooseRecordingDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = prefs.recordingDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            prefs.recordingDirectoryPath = url.path
        }
    }

    // MARK: - Tab 2: Shortcuts

    private var shortcutsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                pageHeader(title: L("全局快捷键"), trailing: L("美式键盘物理键位"))

                sectionLabel(L("截图触发键"))
                SettingsCard {
                    VStack(spacing: 0) {
                        ForEach(Array(CaptureAction.allCases.enumerated()), id: \.element.id) { idx, action in
                            shortcutRow(for: action)
                            if idx < CaptureAction.allCases.count - 1 {
                                cardDivider
                            }
                        }
                    }
                }

                // Status / Recording / Error Banner
                HStack(spacing: 9) {
                    Image(systemName: store.isError ? "exclamationmark.circle.fill" : (store.recording != nil ? "keyboard" : "checkmark.circle.fill"))
                        .font(.system(size: 13))
                    Text(store.message)
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(store.isError ? Theme.danger : Theme.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background(store.isError ? Theme.dangerTint : Theme.accentTint)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                        .strokeBorder(store.isError ? Theme.danger.opacity(0.35) : Theme.accentRing, lineWidth: 0.5)
                )

                sectionLabel(L("更新通道 (Sparkle)"))
                SettingsCard {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Theme.accentTint)
                                .frame(width: 34, height: 34)
                            Image(systemName: "arrow.clockwise")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.accent)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(L("轻截图 QingShot"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Text(Theme.appVersionString)
                                    .font(Theme.Typography.mono(10.5, weight: .semibold))
                                    .foregroundStyle(Theme.accent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Theme.accentTint)
                                    .clipShape(Capsule())
                            }
                            Text(updates.automaticallyChecksForUpdates ? L("自动检查更新已开启 · 每日静默检查") : L("自动检查更新已关闭 · 可手动检查"))
                                .font(Theme.Typography.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Button {
                            updates.checkForUpdates()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.clockwise").font(.system(size: 11.5))
                                Text(L("立即检查更新…"))
                            }
                        }
                        .buttonStyle(GhostButtonStyle(height: 30, horizontalPadding: 12))
                    }
                    .padding(14)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 26)
        }
    }

    private func shortcutSubtitle(for action: CaptureAction) -> String {
        switch action {
        case .area: return L("冻结屏幕并支持自动识别窗口或自由框选")
        case .window: return L("悬停高亮任意窗口并独立无遮挡截取")
        case .full: return L("截取光标所在显示器并进入居中编辑器")
        case .record: return L("选择区域、窗口或整屏录制，录制中再次按下停止")
        }
    }

    private func shortcutRow(for action: CaptureAction) -> some View {
        let isRecording = store.recording == action
        let error = store.errors[action.rawValue]
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.accentTint)
                    .frame(width: 34, height: 34)
                Image(systemName: action.icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.accent)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(action.title)
                    .font(Theme.Typography.bodyMedium)
                    .foregroundStyle(Theme.textPrimary)
                if let error {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.danger)
                } else if isRecording {
                    Text(L("正在等待输入新组合键，按 Esc 取消"))
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.accent)
                } else {
                    Text(shortcutSubtitle(for: action))
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            Spacer(minLength: 8)
            Button {
                store.beginRecording(action)
            } label: {
                Text(isRecording ? L("请按组合键…") : store.display(action))
                    .font(Theme.Typography.mono(13, weight: .semibold))
                    .foregroundStyle(isRecording ? Theme.accent : Theme.textPrimary)
                    .frame(width: 142, height: 32)
                    .background(isRecording ? Theme.accentTint : Theme.cardSubtle)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous)
                            .strokeBorder(isRecording ? Theme.accent : Theme.borderStrong, lineWidth: isRecording ? 1.5 : 0.75)
                    )
                    .shadow(color: isRecording ? Theme.accent.opacity(0.28) : .clear, radius: 5)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("设置{0}快捷键", action.title))
            .accessibilityValue(store.display(action))

            Button {
                store.clear(action)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 24, height: 24)
                    .background(Theme.control)
                    .clipShape(Circle())
                    .opacity(store.shortcut(action) == nil ? 0.35 : 1)
            }
            .buttonStyle(.plain)
            .help(L("停用{0}快捷键", action.title))
            .accessibilityLabel(L("停用{0}快捷键", action.title))
            .disabled(store.shortcut(action) == nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    // MARK: - Tab 3: Appearance

    private var appearanceTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                pageHeader(title: L("外观"), trailing: L("自动保存 · 即时生效"))

                sectionLabel(L("外观主题"))
                SettingsCard {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(L("支持浅色、深色或随系统自动切换"))
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.textSecondary)
                        HStack(spacing: 14) {
                            ForEach(AppAppearance.allCases) { mode in
                                AppearanceVisualCard(
                                    mode: mode,
                                    selected: appearance.selection == mode,
                                    compact: false
                                ) {
                                    appearance.selection = mode
                                }
                            }
                        }
                    }
                    .padding(18)
                }

                sectionLabel(L("界面语言"))
                SettingsCard {
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(L("界面语言"))
                                .font(Theme.Typography.bodyMedium)
                                .foregroundStyle(Theme.textPrimary)
                            Text(L("更改语言后立即生效。系统文件对话框跟随 macOS 的语言设置。"))
                                .font(Theme.Typography.caption)
                                .foregroundStyle(Theme.textSecondary)
                        }
                        Spacer()
                        Picker("", selection: $languageStore.selection) {
                            ForEach(AppLanguage.allCases) { lang in
                                Text(lang.title).tag(lang)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 170)
                    }
                    .padding(16)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 26)
        }
    }

    // MARK: - Tab 4: Updates

    private var updatesTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                pageHeader(title: L("软件更新"), trailing: Theme.appVersionString)

                sectionLabel(L("更新通道 (Sparkle)"))
                SettingsCard {
                    VStack(spacing: 0) {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Theme.accent)
                                    .frame(width: 42, height: 42)
                                Image(systemName: "viewfinder")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(Theme.textOnAccent)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(L("轻截图 QingShot"))
                                        .font(.system(size: 14.5, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    Text(Theme.appVersionString)
                                        .font(Theme.Typography.mono(11, weight: .semibold))
                                        .foregroundStyle(Theme.accent)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(Theme.accentTint)
                                        .clipShape(Capsule())
                                }
                                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "13"
                                Text("Build \(build)")
                                    .font(Theme.Typography.mono(11, weight: .medium))
                                    .foregroundStyle(Theme.textTertiary)
                            }
                            Spacer()
                            Button {
                                updates.checkForUpdates()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.clockwise").font(.system(size: 12))
                                    Text(L("立即检查更新…"))
                                }
                            }
                            .buttonStyle(AccentPrimaryButtonStyle(height: 32, horizontalPadding: 14))
                        }
                        .padding(16)

                        cardDivider

                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L("自动检查更新（Sparkle）"))
                                    .font(Theme.Typography.bodyMedium)
                                    .foregroundStyle(Theme.textPrimary)
                                Text(L("每天自动检查一次；也可在应用菜单中手动检查。"))
                                    .font(Theme.Typography.caption)
                                    .foregroundStyle(Theme.textSecondary)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { updates.automaticallyChecksForUpdates },
                                set: { updates.setAutomaticChecks($0) }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 26)
        }
    }

    // MARK: - Helpers

    private func pageHeader(title: String, trailing: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(Theme.Typography.pageTitle)
                .foregroundStyle(Theme.textPrimary)
            Spacer()
            Text(trailing)
                .font(Theme.Typography.caption)
                .foregroundStyle(Theme.textTertiary)
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .semibold))
            .foregroundStyle(Theme.textSecondary)
            .padding(.leading, 4)
            .padding(.bottom, -10)
    }

    private var cardDivider: some View {
        Rectangle()
            .fill(Theme.borderHairline)
            .frame(height: 0.5)
            .padding(.horizontal, 16)
    }
}

// MARK: - Supporting Components

private struct SettingsCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.04), radius: 2, y: 1)
    }
}

private struct SidebarTabItem: View {
    let tab: SettingsTab
    let selected: Bool
    let badge: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: tab.icon)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
                    .frame(width: 18)
                Text(tab.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.accent : Theme.textPrimary)
                Spacer()
                if let badge {
                    Text(badge)
                        .font(Theme.Typography.mono(10.5, weight: .semibold))
                        .foregroundStyle(selected ? Theme.accent : Theme.textTertiary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(selected ? Theme.accentTintStrong : Theme.control)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(selected ? Theme.accentTint : (hovering ? Theme.control : Color.clear))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.10), value: hovering)
    }
}

private struct AppearanceVisualCard: View {
    let mode: AppAppearance
    let selected: Bool
    let compact: Bool
    let action: () -> Void

    var body: some View {
        let w: CGFloat = compact ? 74 : 156
        let h: CGFloat = compact ? 44 : 88
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    switch mode {
                    case .system:
                        GeometryReader { geo in
                            ZStack {
                                Color(nsColor: NSColor(hex: 0xECEEF2))
                                Path { p in
                                    p.move(to: CGPoint(x: geo.size.width * 0.62, y: 0))
                                    p.addLine(to: CGPoint(x: geo.size.width, y: 0))
                                    p.addLine(to: CGPoint(x: geo.size.width, y: geo.size.height))
                                    p.addLine(to: CGPoint(x: geo.size.width * 0.36, y: geo.size.height))
                                    p.closeSubpath()
                                }
                                .fill(Color(nsColor: NSColor(hex: 0x16181D)))
                            }
                        }
                    case .light:
                        ZStack {
                            Color(nsColor: NSColor(hex: 0xECEEF2))
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.white)
                                .padding(compact ? 7 : 12)
                                .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                        }
                    case .dark:
                        ZStack {
                            Color(nsColor: NSColor(hex: 0x16181D))
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color(nsColor: NSColor(hex: 0x262930)))
                                .padding(compact ? 7 : 12)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                                        .padding(compact ? 7 : 12)
                                )
                        }
                    }
                }
                .frame(width: w, height: h)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(selected ? Theme.accent : Theme.borderStrong, lineWidth: selected ? 2 : 0.75)
                )

                Text(mode.title)
                    .font(.system(size: compact ? 11 : 12.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Theme.accent : Theme.textSecondary)
            }
        }
        .buttonStyle(.plain)
    }
}

private struct PostCaptureModeCard: View {
    let mode: PostCaptureMode
    let badgeTitle: String
    let description: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                // Wireframe diagram
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Theme.control)
                        .frame(height: 42)
                    if mode == .editor {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Theme.card)
                            .frame(width: 64, height: 28)
                            .overlay(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .strokeBorder(Theme.accent, lineWidth: 1.25)
                            )
                            .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)
                    } else {
                        VStack(spacing: 3) {
                            Rectangle()
                                .fill(Theme.card.opacity(0.9))
                                .frame(width: 62, height: 20)
                                .overlay(
                                    Rectangle()
                                        .strokeBorder(Theme.accent, lineWidth: 1.25)
                                )
                            Capsule()
                                .fill(Color(nsColor: NSColor(hex: 0x262930)))
                                .frame(width: 76, height: 7)
                        }
                        .offset(x: -22)
                    }
                }

                HStack {
                    Text(badgeTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                    ZStack {
                        Circle()
                            .strokeBorder(selected ? Theme.accent : Theme.borderStrong, lineWidth: selected ? 1.75 : 1)
                            .frame(width: 15, height: 15)
                        if selected {
                            Circle()
                                .fill(Theme.accent)
                                .frame(width: 7.5, height: 7.5)
                        }
                    }
                }

                Text(description)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(selected ? Theme.accentTint.opacity(0.45) : Theme.cardSubtle)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .strokeBorder(selected ? Theme.accent : Theme.borderHairline, lineWidth: selected ? 1.5 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }
}

struct OutputSettingsCardView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var exportPrefs: ExportPreferencesStore

    private var qualityDisabled: Bool {
        !exportPrefs.settings.compressionEnabled || exportPrefs.settings.format == .png
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Compression master switch
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("压缩"))
                        .font(Theme.Typography.bodyMedium)
                        .foregroundStyle(Theme.textPrimary)
                    Text(L("关闭后以无损 PNG 输出"))
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Toggle("", isOn: $exportPrefs.settings.compressionEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            rowDivider

            // Format picker
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("格式"))
                        .font(Theme.Typography.bodyMedium)
                        .foregroundStyle(Theme.textPrimary)
                    Text(L("含透明区域的窗口截图会自动保存为 PNG，保留透明圆角。"))
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Picker("", selection: $exportPrefs.settings.format) {
                    ForEach(ExportImageFormat.allCases) { fmt in
                        Text(fmt.title).tag(fmt)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 174)
                .disabled(!exportPrefs.settings.compressionEnabled)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .opacity(exportPrefs.settings.compressionEnabled ? 1.0 : 0.52)

            rowDivider

            // Default quality percentage slider (10-100%, 100% = lossless PNG)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("默认质量"))
                            .font(Theme.Typography.bodyMedium)
                            .foregroundStyle(Theme.textPrimary)
                        Text(L("100% = 无损 PNG；也可在截图编辑窗口单次微调"))
                            .font(Theme.Typography.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    if exportPrefs.settings.clampedQuality >= 100 && exportPrefs.settings.compressionEnabled && exportPrefs.settings.format != .png {
                        Text(L("PNG（无损）"))
                            .font(Theme.Typography.mono(10.5, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Theme.accentTint)
                            .clipShape(Capsule())
                    }
                    Text(verbatim: "\(exportPrefs.settings.clampedQuality)%")
                        .font(Theme.Typography.mono(12, weight: .semibold))
                        .foregroundStyle(qualityDisabled ? Theme.textTertiary : Theme.accent)
                        .frame(width: 40, alignment: .trailing)
                }

                Slider(
                    value: Binding(
                        get: { Double(exportPrefs.settings.clampedQuality) },
                        set: { exportPrefs.settings.quality = ExportSettings.clampQuality(Int($0.rounded())) }
                    ),
                    in: 10...100
                )
                .controlSize(.small)
                .tint(Theme.accent)
                .disabled(qualityDisabled)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .opacity(qualityDisabled ? 0.52 : 1.0)

            rowDivider

            // Downscale to 1x (independent of compression toggle)
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("按 1x 导出"))
                        .font(Theme.Typography.bodyMedium)
                        .foregroundStyle(Theme.textPrimary)
                    Text(L("Retina 截图宽高缩小一半，体积更小"))
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Toggle("", isOn: $exportPrefs.settings.downscaleTo1x)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            rowDivider

            // Clipboard keeps PNG
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("剪贴板保持 PNG"))
                        .font(Theme.Typography.bodyMedium)
                        .foregroundStyle(Theme.textPrimary)
                    Text(L("只写入无损 PNG，兼容个别不识别 JPEG 的应用"))
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Toggle("", isOn: $exportPrefs.settings.clipboardKeepsPNG)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(Theme.card)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
        )
        .tint(Theme.accent)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(Theme.borderHairline)
            .frame(height: 0.5)
            .padding(.leading, 16)
    }
}
