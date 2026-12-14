import AppKit
import SwiftUI

private final class SnapshotNoopHotkeys: HotkeyRegistering {
    func register(_ shortcut: CaptureShortcut, action: CaptureAction) -> OSStatus { noErr }
    func unregister(_ action: CaptureAction) {}
}

@MainActor enum UISnapshots {
    static func run(outputDir: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: outURL, withIntermediateDirectories: true)
        } catch {
            fputs("Failed to create snapshot directory: \(error)\n", stderr)
            exit(1)
        }

        // Isolated temporary stores so snapshots never touch user data or preferences
        let tempDir = fm.temporaryDirectory.appendingPathComponent("qingshot-snapshots-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempDir) }

        let recentStore = RecentCaptureStore(baseURL: tempDir)
        let wmDefaultsSuite = "qingshot.snapshots.wm.\(UUID().uuidString)"
        let wmDefaults = UserDefaults(suiteName: wmDefaultsSuite)!
        defer { wmDefaults.removePersistentDomain(forName: wmDefaultsSuite) }
        let wmStore = WatermarkStore(defaults: wmDefaults, baseDirectory: tempDir.appendingPathComponent("Watermark", isDirectory: true))
        wmStore.settings = WatermarkSettings(
            autoApply: true,
            text: "内部资料 · {date}",
            mode: .single,
            position: .bottomRight,
            margin: 0.03,
            opacity: 0.55,
            fontScale: 0.038,
            colorMode: .auto,
            colorHex: 0xFFFFFF,
            shadow: true,
            tileAngle: -30,
            tileSpacing: 1.2
        )
        let emblem = makeSampleEmblemLogo()
        let emblemURL = tempDir.appendingPathComponent("emblem.png")
        try? emblem.png?.write(to: emblemURL, options: .atomic)
        try? wmStore.importLogo(from: emblemURL)

        let demoImage = Renderer.demo()
        let darkCardDemo = makeDarkDemoImage()
        _ = recentStore.add(image: darkCardDemo, name: "Xcode 调试堆栈.png")
        _ = recentStore.add(image: demoImage, name: "产品迭代概览.png")

        let expStore = ExportPreferencesStore(defaults: wmDefaults)
        expStore.settings = ExportSettings(
            compressionEnabled: true,
            format: .jpeg,
            quality: 90,
            downscaleTo1x: false,
            clipboardKeepsPNG: false
        )

        let model = ShotModel(recentStore: recentStore, watermarkStore: wmStore, exportStore: expStore)
        model.load(demoImage, name: L("欢迎使用轻截图"), save: false)
        model.backdrop = .mint
        model.padding = 48
        model.marks = [
            Mark(
                tool: .rectangle,
                points: [CGPoint(x: 64, y: 310), CGPoint(x: 400, y: 585)],
                color: NSColor(hex: 0xFF4D4F),
                width: 5
            ),
            Mark(
                tool: .arrow,
                points: [CGPoint(x: 520, y: 450), CGPoint(x: 412, y: 420)],
                color: NSColor(hex: 0xFF4D4F),
                width: 5
            ),
            Mark(
                tool: .number,
                points: [CGPoint(x: 400, y: 310)],
                color: NSColor(hex: 0xFF4D4F),
                width: 5,
                text: "1"
            )
        ]
        model.scheduleExportEstimate(debounceNanoseconds: 0)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.25))

        let ocrBlocks: [OCRBlock] = [
            OCRBlock(text: "QING STUDIO / 工作空间", boundingBox: CGRect(x: 0.05, y: 0.83, width: 0.36, height: 0.05), confidence: 0.99),
            OCRBlock(text: "把想法，变成看得见的进展。", boundingBox: CGRect(x: 0.05, y: 0.72, width: 0.56, height: 0.08), confidence: 0.994),
            OCRBlock(text: "Capture ideas. Make them clear.", boundingBox: CGRect(x: 0.05, y: 0.65, width: 0.42, height: 0.05), confidence: 0.992),
            OCRBlock(text: "设计探索 · 原生体验 · 准备分享", boundingBox: CGRect(x: 0.05, y: 0.43, width: 0.85, height: 0.07), confidence: 0.988)
        ]
        model.ocrResult = OCRResultData(image: demoImage, blocks: ocrBlocks, confidence: 0.992, elapsedMs: 186)
        model.ocrText = "QING STUDIO / 工作空间\n把想法，变成看得见的进展。\nCapture ideas. Make them clear.\n\n1. 设计探索 — 清晰表达每一个细节\n2. 原生体验 — 让工具融入你的工作流\n3. 准备分享 — 用一张图，说清一件事"

        let defaultsSuite = "qingshot.snapshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        defer { defaults.removePersistentDomain(forName: defaultsSuite) }
        let shortcuts = ShortcutStore(defaults: defaults, system: SnapshotNoopHotkeys())
        let recPrefs = RecordingPreferencesStore(defaults: defaults)
        recPrefs.settings = RecordingSettings(
            capturesSystemAudio: true,
            capturesMicrophone: false,
            showsCursor: true,
            showMouseClicks: true,
            frameRate: .fps30,
            resolution: .native,
            format: .mp4H264,
            countdown: .three,
            showResultPanel: true,
            revealInFinderAfterSave: false
        )
        let controller = PostCaptureController(model: model)

        let pinState = PinWindowState()
        pinState.isHovered = true
        pinState.opacityLevel = 0.88
        pinState.scale = 1.0

        var generated: [String] = []

        for isDark in [false, true] {
            let suffix = isDark ? "dark" : "light"
            model.backdrop = isDark ? .ink : .mint
            model.scheduleExportEstimate(debounceNanoseconds: 0)
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))

            // 1. Menu Bar Popover
            let popoverView = MenuBarPopoverView(
                model: model,
                shortcuts: shortcuts,
                onCapture: { _ in },
                onScrollStitch: {},
                onStartRecord: {},
                onOpenMain: {},
                onOpenRecent: { _ in },
                onCopyRecent: { _ in true },
                onClearRecent: {},
                onStopRecord: {},
                onCheckUpdates: {},
                onOpenSettings: {},
                onQuit: {}
            )
            generated.append(render(popoverView, size: CGSize(width: 282, height: 568), isDark: isDark, to: outURL.appendingPathComponent("menubar-\(suffix).png")))

            // 2. Settings — General
            let settingsGeneral = SettingsShellView(store: shortcuts, watermarkStore: wmStore, initialTab: .general)
            generated.append(render(settingsGeneral, size: CGSize(width: 820, height: 674), isDark: isDark, to: outURL.appendingPathComponent("settings-general-\(suffix).png")))

            // 3. Settings — Shortcuts
            let settingsShortcuts = SettingsShellView(store: shortcuts, watermarkStore: wmStore, initialTab: .shortcuts)
            generated.append(render(settingsShortcuts, size: CGSize(width: 820, height: 674), isDark: isDark, to: outURL.appendingPathComponent("settings-shortcuts-\(suffix).png")))

            // 3b. Settings — Watermark
            let settingsWatermark = SettingsShellView(store: shortcuts, watermarkStore: wmStore, initialTab: .watermark)
            generated.append(render(settingsWatermark, size: CGSize(width: 820, height: 674), isDark: isDark, to: outURL.appendingPathComponent("settings-watermark-\(suffix).png")))

            // 3c. Watermark Popover Editor
            let wmPopover = WatermarkEditorPopover(
                store: wmStore,
                enabledForSession: .constant(true),
                onOpenSettings: {}
            )
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.specularRing, lineWidth: 0.5))
            generated.append(render(wmPopover, size: CGSize(width: 312, height: 516), isDark: isDark, to: outURL.appendingPathComponent("watermark-popover-\(suffix).png")))

            // 3d. Main Window (showing bottom bar Backdrop + Padding + Watermark button)
            let mainWindowView = ContentView(model: model)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
            generated.append(render(mainWindowView, size: CGSize(width: 1080, height: 700), isDark: isDark, to: outURL.appendingPathComponent("main-window-\(suffix).png")))

            // 4. Quick Editor Panel A (with demo image + annotations + backdrop + watermark)
            let editorView = PostCaptureEditorView(
                model: model,
                controller: controller,
                close: {},
                copyAndClose: {},
                openMain: {}
            )
            generated.append(render(editorView, size: CGSize(width: 980, height: 660), isDark: isDark, to: outURL.appendingPathComponent("quick-editor-\(suffix).png")))

            // 5. Annotation Toolbar (single-row + two-row showcase)
            let toolbarShowcase = VStack(spacing: 22) {
                InlineToolbarView(
                    model: model,
                    onCancel: {}, onCopy: {}, onSave: {}, onPin: {}, onOCR: {}, onMain: {}
                )
                .frame(width: 916, height: 42)
                InlineToolbarView(
                    model: model,
                    onCancel: {}, onCopy: {}, onSave: {}, onPin: {}, onOCR: {}, onMain: {}
                )
                .frame(width: 528, height: 78)
            }
            generated.append(render(toolbarShowcase, size: CGSize(width: 936, height: 164), isDark: isDark, to: outURL.appendingPathComponent("toolbar-\(suffix).png")))

            // 6. OCR Result Panel
            let ocrView = OCRResultView(
                text: Binding(get: { model.ocrText }, set: { model.ocrText = $0 }),
                state: .result,
                resultData: model.ocrResult,
                notice: L("已自动复制到剪贴板"),
                selectedLanguage: .auto,
                onLanguageChange: { _ in },
                onReRecognize: {},
                onCopyAll: {},
                onClose: {}
            )
            generated.append(render(ocrView, size: CGSize(width: 860, height: 580), isDark: isDark, to: outURL.appendingPathComponent("ocr-panel-\(suffix).png")))

            // 7. Pin Card (with hover HUD visible)
            let pinView = PinCardView(
                image: demoImage,
                state: pinState,
                onOpacityChange: { _ in },
                onResetZoom: {},
                onOCR: {},
                onCopy: {},
                onSave: {},
                onClose: {}
            )
            generated.append(render(pinView, size: CGSize(width: 460, height: 300), isDark: isDark, to: outURL.appendingPathComponent("pin-card-\(suffix).png")))

            // 8. Recording Setup Bar (area selected)
            let setupBarView = RecordingSetupBarView(
                scope: .area,
                pixelSizeText: "1600 × 1000",
                prefs: recPrefs,
                onSelectScope: { _ in },
                onToggleMicrophone: { _ in },
                onStart: {},
                onCancel: {}
            )
            generated.append(render(setupBarView, size: CGSize(width: 604, height: 48), isDark: isDark, to: outURL.appendingPathComponent("recording-setup-bar-\(suffix).png")))

            // 9. Recording HUD (active + paused showcase)
            let activeHUDModel = RecordingHUDModel()
            activeHUDModel.state = .recording
            activeHUDModel.elapsedText = "00:14"
            activeHUDModel.micEnabled = true
            activeHUDModel.micMuted = false

            let pausedHUDModel = RecordingHUDModel()
            pausedHUDModel.state = .paused
            pausedHUDModel.elapsedText = "01:08"
            pausedHUDModel.micEnabled = true
            pausedHUDModel.micMuted = true

            let hudShowcase = VStack(spacing: 18) {
                RecordingHUDView(hudModel: activeHUDModel, onTogglePause: {}, onToggleMicMute: {}, onStop: {})
                RecordingHUDView(hudModel: pausedHUDModel, onTogglePause: {}, onToggleMicMute: {}, onStop: {})
            }
            generated.append(render(hudShowcase, size: CGSize(width: 300, height: 120), isDark: isDark, to: outURL.appendingPathComponent("recording-hud-\(suffix).png")))

            // 10. Recording Result Panel
            let sampleArtifact = RecordingArtifact(
                url: tempDir.appendingPathComponent("QingShot-20261212-044500.mp4"),
                duration: 14.2,
                pixelWidth: 3024,
                pixelHeight: 1964,
                fileSizeBytes: 8_420_000,
                thumbnail: isDark ? darkCardDemo : demoImage
            )
            let resultView = RecordingResultView(
                artifact: sampleArtifact,
                onRevealInFinder: {},
                onCopyFile: {},
                onTrashFile: {},
                onClose: {}
            )
            generated.append(render(resultView, size: CGSize(width: 356, height: 324), isDark: isDark, to: outURL.appendingPathComponent("recording-result-\(suffix).png")))

            // 11. Settings Recording Card Showcase
            let recordingSettingsCard = RecordingSettingsSnapshotCard(prefs: PreferencesStore(defaults: defaults), recordingPrefs: recPrefs)
            generated.append(render(recordingSettingsCard, size: CGSize(width: 620, height: 360), isDark: isDark, to: outURL.appendingPathComponent("settings-recording-\(suffix).png")))

            // 12. Recording Overlay Top Banner + Red Inner Border + Always-On Bottom Hint
            let overlayPreviewImage = makeRecordingOverlayBannerPreview(base: isDark ? darkCardDemo : demoImage, isDark: isDark)
            let overlayPreviewView = Image(nsImage: overlayPreviewImage)
                .resizable()
                .scaledToFill()
                .frame(width: 960, height: 540)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            generated.append(render(overlayPreviewView, size: CGSize(width: 960, height: 540), isDark: isDark, to: outURL.appendingPathComponent("recording-overlay-banner-\(suffix).png")))

            // 13. Preparing Recording Capsule Toast
            let preparingToast = RecordingToastView(kind: .preparing, text: L("正在准备录屏…"))
            generated.append(render(preparingToast, size: CGSize(width: 196, height: 42), isDark: isDark, to: outURL.appendingPathComponent("recording-preparing-toast-\(suffix).png")))

            // 14. Recording Lifecycle Toasts Showcase (Start / Paused / Resumed / Saving / Warning)
            let toastsShowcase = VStack(spacing: 12) {
                RecordingToastView(kind: .recordingStarted, text: L("开始录制 · {0} 停止", "⌃⇧5"))
                RecordingToastView(kind: .paused, text: L("已暂停"))
                RecordingToastView(kind: .resumed, text: L("继续录制"))
                RecordingToastView(kind: .saving, text: L("正在保存…"))
                RecordingToastView(kind: .warning, text: L("正在进行截图或识别，请稍后再试"))
            }
            generated.append(render(toastsShowcase, size: CGSize(width: 280, height: 266), isDark: isDark, to: outURL.appendingPathComponent("recording-toasts-\(suffix).png")))

            // 15. Settings — Output Compression Card
            let outputSettingsCard = VStack(alignment: .leading, spacing: 10) {
                Text(L("输出"))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.textSecondary)
                    .padding(.leading, 4)
                OutputSettingsCardView(exportPrefs: expStore)
            }
            .padding(20)
            .background(Theme.window)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
            generated.append(render(outputSettingsCard, size: CGSize(width: 620, height: 392), isDark: isDark, to: outURL.appendingPathComponent("settings-output-\(suffix).png")))

            // 16. Export Compression Popover (from Quick Editor A capsule)
            let compressionPopover = ExportCompressionPopover(
                model: model,
                exportStore: expStore,
                estimator: model.exportEstimator
            )
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.specularRing, lineWidth: 0.5))
            generated.append(render(compressionPopover, size: CGSize(width: 276, height: 150), isDark: isDark, to: outURL.appendingPathComponent("compression-popover-\(suffix).png")))
        }

        print("Rendered \(generated.count) UI snapshots (2x) to \(outURL.path):")
        for path in generated { print("  \(path)") }
    }

    private static func render<V: View>(_ content: V, size: CGSize, isDark: Bool, to url: URL) -> String {
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)!
        NSApp.appearance = appearance

        let stagePad: CGFloat = 24
        let totalSize = CGSize(width: size.width + stagePad * 2, height: size.height + stagePad * 2)
        let stageBg = isDark ? Color(nsColor: NSColor(hex: 0x0E1013)) : Color(nsColor: NSColor(hex: 0xEAECEF))

        let wrapped = ZStack {
            stageBg
            content
                .frame(width: size.width, height: size.height)
                .shadow(color: Color.black.opacity(isDark ? 0.55 : 0.18), radius: 18, y: 8)
        }
        .frame(width: totalSize.width, height: totalSize.height)
        .environment(\.colorScheme, isDark ? .dark : .light)

        let window = NSWindow(
            contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: totalSize),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.isOpaque = true
        window.backgroundColor = isDark ? NSColor(hex: 0x0E1013) : NSColor(hex: 0xEAECEF)

        let host = NSHostingView(rootView: wrapped)
        host.appearance = appearance
        host.frame = NSRect(origin: .zero, size: totalSize)
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
        host.layoutSubtreeIfNeeded()

        let scale = 2
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(totalSize.width) * scale,
            pixelsHigh: Int(totalSize.height) * scale,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = totalSize

        appearance.performAsCurrentDrawingAppearance {
            host.cacheDisplay(in: host.bounds, to: rep)
        }

        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: url, options: .atomic)
        }
        window.orderOut(nil)
        return url.lastPathComponent
    }

    private static func makeDarkDemoImage() -> NSImage {
        Renderer.bitmap(size: CGSize(width: 960, height: 540)) {
            NSColor(hex: 0x181B22).setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: 960, height: 540)).fill()
            NSColor(hex: 0x222630).setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: 960, height: 42)).fill()
            for (i, c) in [NSColor(hex: 0xFF5F57), NSColor(hex: 0xFEBC2E), NSColor(hex: 0x28C840)].enumerated() {
                c.setFill()
                NSBezierPath(ovalIn: CGRect(x: 18 + i * 20, y: 15, width: 11, height: 11)).fill()
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 22, weight: .medium),
                .foregroundColor: NSColor(hex: 0x34D1B2)
            ]
            ("let filter = SCContentFilter(desktopIndependentWindow: win)" as NSString).draw(at: CGPoint(x: 40, y: 100), withAttributes: attrs)
            let attrs2: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 20, weight: .regular),
                .foregroundColor: NSColor(hex: 0x9CA3AF)
            ]
            ("config.ignoreShadowsSingleWindow = true" as NSString).draw(at: CGPoint(x: 40, y: 150), withAttributes: attrs2)
            ("config.shouldBeOpaque = false" as NSString).draw(at: CGPoint(x: 40, y: 190), withAttributes: attrs2)
        }
    }

    static func renderWatermarkSamples(outputDir: String) {
        let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        } catch {
            fputs("Failed to create sample directory: \(error)\n", stderr)
            exit(1)
        }

        let base = Renderer.demo()
        let logo = makeSampleEmblemLogo()
        let fixedDate = Date()

        let samples: [(name: String, backdrop: Backdrop, padding: CGFloat, wm: WatermarkSettings, logo: NSImage?)] = [
            (
                "01-single-text-bottom-right.png",
                .none, 0,
                WatermarkSettings(
                    text: "内部评审稿 · {date}",
                    mode: .single,
                    position: .bottomRight,
                    margin: 0.025,
                    opacity: 0.55,
                    fontScale: 0.036,
                    colorMode: .auto,
                    colorHex: 0x14161A,
                    shadow: true
                ),
                nil
            ),
            (
                "02-single-logo.png",
                .none, 0,
                WatermarkSettings(
                    text: "",
                    logoFileName: "logo.png",
                    logoScale: 0.14,
                    mode: .single,
                    position: .bottomRight,
                    margin: 0.03,
                    opacity: 0.72,
                    shadow: true
                ),
                logo
            ),
            (
                "03-tiled-diagonal.png",
                .none, 0,
                WatermarkSettings(
                    text: "CONFIDENTIAL · {date}",
                    logoFileName: "logo.png",
                    logoScale: 0.12,
                    mode: .tiled,
                    opacity: 0.22,
                    fontScale: 0.032,
                    colorMode: .manual,
                    colorHex: 0x0D8A72,
                    shadow: false,
                    tileAngle: -30,
                    tileSpacing: 1.2
                ),
                logo
            ),
            (
                "04-backdrop-padding-tiled.png",
                .ink, 64,
                WatermarkSettings(
                    text: "内部资料 · {date}",
                    mode: .tiled,
                    opacity: 0.28,
                    fontScale: 0.032,
                    colorMode: .manual,
                    colorHex: 0xFFFFFF,
                    shadow: true,
                    tileAngle: -28,
                    tileSpacing: 1.3
                ),
                nil
            )
        ]

        var written: [String] = []
        for s in samples {
            let img = Renderer.render(
                base,
                marks: [],
                backdrop: s.backdrop,
                padding: s.padding,
                watermark: s.wm,
                watermarkLogo: s.logo,
                watermarkNow: fixedDate
            )
            let url = outURL.appendingPathComponent(s.name)
            if let data = img.png {
                try? data.write(to: url, options: .atomic)
                written.append("\(s.name) (\(data.count / 1024) KB)")
            }
        }
        print("Rendered \(written.count) watermark samples to \(outURL.path):")
        for line in written { print("  \(line)") }
    }

    static func renderAutoColorSamples(outputDir: String) {
        let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        } catch {
            fputs("Failed to create auto-color sample directory: \(error)\n", stderr)
            exit(1)
        }

        let lightDemo = Renderer.demo()
        let darkDemo = makeDarkDemoImage()
        let splitDemo = makeSplitContrastDemoImage()
        let fixedDate = Date()

        let samples: [(name: String, image: NSImage, wm: WatermarkSettings)] = [
            (
                "01-light-canvas-auto-single.png",
                lightDemo,
                WatermarkSettings(
                    text: "内部评审稿 · {date}",
                    mode: .single,
                    position: .bottomRight,
                    margin: 0.025,
                    opacity: 0.45,
                    fontScale: 0.036,
                    colorMode: .auto,
                    shadow: true
                )
            ),
            (
                "02-dark-canvas-auto-single.png",
                darkDemo,
                WatermarkSettings(
                    text: "内部评审稿 · {date}",
                    mode: .single,
                    position: .bottomRight,
                    margin: 0.025,
                    opacity: 0.45,
                    fontScale: 0.04,
                    colorMode: .auto,
                    shadow: true
                )
            ),
            (
                "03-light-canvas-manual-white.png",
                lightDemo,
                WatermarkSettings(
                    text: "内部评审稿 · {date}",
                    mode: .single,
                    position: .bottomRight,
                    margin: 0.025,
                    opacity: 0.45,
                    fontScale: 0.036,
                    colorMode: .manual,
                    colorHex: 0xFFFFFF,
                    shadow: true
                )
            ),
            (
                "04-split-canvas-auto-single-br.png",
                splitDemo,
                WatermarkSettings(
                    text: "内部评审稿 · {date}",
                    mode: .single,
                    position: .bottomRight,
                    margin: 0.03,
                    opacity: 0.50,
                    fontScale: 0.04,
                    colorMode: .auto,
                    shadow: true
                )
            ),
            (
                "05-split-canvas-auto-tiled.png",
                splitDemo,
                WatermarkSettings(
                    text: "内部资料 · {date}",
                    mode: .tiled,
                    opacity: 0.35,
                    fontScale: 0.036,
                    colorMode: .auto,
                    shadow: true,
                    tileAngle: -30,
                    tileSpacing: 1.2
                )
            )
        ]

        var written: [String] = []
        for s in samples {
            let img = Renderer.render(
                s.image,
                marks: [],
                backdrop: .none,
                padding: 0,
                watermark: s.wm,
                watermarkLogo: nil,
                watermarkNow: fixedDate
            )
            let url = outURL.appendingPathComponent(s.name)
            if let data = img.png {
                try? data.write(to: url, options: .atomic)
                written.append("\(s.name) (\(data.count / 1024) KB)")
            }
        }
        print("Rendered \(written.count) auto-color samples to \(outURL.path):")
        for line in written { print("  \(line)") }
    }

    private static func makeSplitContrastDemoImage() -> NSImage {
        Renderer.bitmap(size: CGSize(width: 960, height: 540)) {
            // Top dark half (Y ≈ 0.015), bottom light half (Y ≈ 0.94)
            NSColor(hex: 0x181B22).setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: 960, height: 270)).fill()
            NSColor(hex: 0xF7F8FA).setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 270, width: 960, height: 270)).fill()
            let topAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 28, weight: .bold),
                .foregroundColor: NSColor(hex: 0xF2F4F8)
            ]
            (L("深色画面对照") as NSString).draw(at: CGPoint(x: 48, y: 64), withAttributes: topAttrs)
            NSColor(hex: 0x262B36).setFill()
            NSBezierPath(roundedRect: CGRect(x: 48, y: 120, width: 420, height: 18), xRadius: 6, yRadius: 6).fill()
            NSBezierPath(roundedRect: CGRect(x: 48, y: 156, width: 320, height: 18), xRadius: 6, yRadius: 6).fill()

            let botAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 28, weight: .bold),
                .foregroundColor: NSColor(hex: 0x14161A)
            ]
            (L("浅色画面对照") as NSString).draw(at: CGPoint(x: 48, y: 318), withAttributes: botAttrs)
            NSColor(hex: 0xE2E5EB).setFill()
            NSBezierPath(roundedRect: CGRect(x: 48, y: 374, width: 420, height: 18), xRadius: 6, yRadius: 6).fill()
            NSBezierPath(roundedRect: CGRect(x: 48, y: 410, width: 320, height: 18), xRadius: 6, yRadius: 6).fill()
        }
    }

    private static func makeSampleEmblemLogo() -> NSImage {
        Renderer.bitmap(size: CGSize(width: 128, height: 128)) {
            let bg = NSBezierPath(roundedRect: CGRect(x: 8, y: 8, width: 112, height: 112), xRadius: 28, yRadius: 28)
            NSColor(hex: 0x0D8A72).setFill()
            bg.fill()
            NSColor.white.setStroke()
            let corner = NSBezierPath()
            corner.lineWidth = 8
            corner.lineCapStyle = .round
            corner.lineJoinStyle = .round
            // Viewfinder 4 corners
            let pts: [(CGPoint, CGPoint, CGPoint)] = [
                (CGPoint(x: 34, y: 50), CGPoint(x: 34, y: 34), CGPoint(x: 50, y: 34)),
                (CGPoint(x: 78, y: 34), CGPoint(x: 94, y: 34), CGPoint(x: 94, y: 50)),
                (CGPoint(x: 94, y: 78), CGPoint(x: 94, y: 94), CGPoint(x: 78, y: 94)),
                (CGPoint(x: 50, y: 94), CGPoint(x: 34, y: 94), CGPoint(x: 34, y: 78))
            ]
            for (p1, p2, p3) in pts {
                corner.move(to: p1); corner.line(to: p2); corner.line(to: p3)
            }
            corner.stroke()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: CGRect(x: 54, y: 54, width: 20, height: 20)).fill()
        }
    }

    /// Hidden CLI verification runner (`--record-smoke-test <dir>`) that exercises the real ScreenCaptureKit
    /// recording pipeline for:
    /// 1) Main display native Retina full-screen (~3s)
    /// 2) Fixed 800x500pt area (~3s)
    /// 3) Pause/resume segment merge (2s -> pause 1s -> resume 2s -> stop)
    static func runRecordingSmokeTest(outputDir: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        } catch {
            fputs("Failed to create smoke-test output directory: \(error)\n", stderr)
            exit(1)
        }

        var done = false
        var exitCode: Int32 = 0

        Task { @MainActor in
            defer { done = true }
            guard let screen = NSScreen.screens.first(where: { $0.displayID == CGMainDisplayID() }) ?? NSScreen.main ?? NSScreen.screens.first,
                  let displayID = screen.displayID else {
                fputs("FAIL: No active display found\n", stderr)
                exitCode = 1
                return
            }
            let scale = screen.backingScaleFactor
            let baseSettings = RecordingSettings(
                capturesSystemAudio: false,
                capturesMicrophone: false,
                showsCursor: true,
                showMouseClicks: false,
                frameRate: .fps30,
                resolution: .native,
                format: .mp4H264,
                countdown: .off,
                showResultPanel: false,
                revealInFinderAfterSave: false
            )

            print("Display: id=\(displayID) frame=\(screen.frame) scale=\(scale)")

            // Case 1: Main display native Retina (~3s)
            do {
                let tempDir = try RecordingExporter.makeTemporarySessionDirectory()
                defer { RecordingExporter.cleanupDirectory(tempDir) }
                let recorder = ScreenRecorder()
                let target = RecordingTarget.display(displayID: displayID, displayFrame: screen.frame, scale: scale)
                try await recorder.start(target: target, settings: baseSettings, tempDirectory: tempDir)
                try await Task.sleep(nanoseconds: 3_000_000_000)
                let segments = await recorder.stop()
                let dst = outURL.appendingPathComponent("01-fullscreen-native.mp4")
                let saved = try await RecordingExporter.finalizeSegments(segments, to: dst, fileType: recorder.resolvedFileType)
                let art = await RecordingExporter.inspectArtifact(at: saved)
                print("PASS fullscreen: \(art.url.lastPathComponent) \(art.pixelWidth)x\(art.pixelHeight) duration=\(String(format: "%.2fs", art.duration)) size=\(art.fileSizeBytes)B")
            } catch {
                fputs("FAIL fullscreen: \(error)\n", stderr)
                exitCode = 1
            }

            // Case 2: Fixed area 800x500pt (~3s)
            let areaW = min(800, screen.frame.width - 40)
            let areaH = min(500, screen.frame.height - 40)
            let areaRect = NSRect(
                x: (screen.frame.midX - areaW / 2).rounded(),
                y: (screen.frame.midY - areaH / 2).rounded(),
                width: areaW.rounded(),
                height: areaH.rounded()
            )
            do {
                let tempDir = try RecordingExporter.makeTemporarySessionDirectory()
                defer { RecordingExporter.cleanupDirectory(tempDir) }
                let recorder = ScreenRecorder()
                let target = RecordingTarget.area(displayID: displayID, globalRect: areaRect, displayFrame: screen.frame, scale: scale)
                try await recorder.start(target: target, settings: baseSettings, tempDirectory: tempDir)
                try await Task.sleep(nanoseconds: 3_000_000_000)
                let segments = await recorder.stop()
                let dst = outURL.appendingPathComponent("02-area-800x500-native.mp4")
                let saved = try await RecordingExporter.finalizeSegments(segments, to: dst, fileType: recorder.resolvedFileType)
                let art = await RecordingExporter.inspectArtifact(at: saved)
                print("PASS area: \(art.url.lastPathComponent) \(art.pixelWidth)x\(art.pixelHeight) duration=\(String(format: "%.2fs", art.duration)) size=\(art.fileSizeBytes)B")
            } catch {
                fputs("FAIL area: \(error)\n", stderr)
                exitCode = 1
            }

            // Case 3: Pause/Resume merge (2s -> pause 1s -> resume 2s -> stop)
            do {
                let tempDir = try RecordingExporter.makeTemporarySessionDirectory()
                defer { RecordingExporter.cleanupDirectory(tempDir) }
                let recorder = ScreenRecorder()
                let target = RecordingTarget.area(displayID: displayID, globalRect: areaRect, displayFrame: screen.frame, scale: scale)
                try await recorder.start(target: target, settings: baseSettings, tempDirectory: tempDir)
                try await Task.sleep(nanoseconds: 2_000_000_000)
                try await recorder.pause()
                try await Task.sleep(nanoseconds: 1_000_000_000)
                try await recorder.resume()
                try await Task.sleep(nanoseconds: 2_000_000_000)
                let segments = await recorder.stop()
                let dst = outURL.appendingPathComponent("03-pause-resume-merged.mp4")
                let saved = try await RecordingExporter.finalizeSegments(segments, to: dst, fileType: recorder.resolvedFileType)
                let art = await RecordingExporter.inspectArtifact(at: saved)
                print("PASS pause-resume: \(art.url.lastPathComponent) segments=\(segments.count) \(art.pixelWidth)x\(art.pixelHeight) duration=\(String(format: "%.2fs", art.duration)) size=\(art.fileSizeBytes)B")
            } catch {
                fputs("FAIL pause-resume: \(error)\n", stderr)
                exitCode = 1
            }
        }

        let deadline = Date(timeIntervalSinceNow: 45)
        while !done && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        if !done {
            fputs("FAIL: Smoke test timed out\n", stderr)
            exit(1)
        }
        exit(exitCode)
    }

    private static func makeRecordingOverlayBannerPreview(base: NSImage, isDark: Bool) -> NSImage {
        let size = CGSize(width: 960, height: 540)
        return Renderer.bitmap(size: size) {
            let bounds = NSRect(origin: .zero, size: size)
            Renderer.drawImage(base, in: bounds)
            NSColor(hex: 0x05080C, alpha: 0.46).setFill()
            NSBezierPath(rect: bounds).fill()

            // Red 2pt inner border + prominent top banner drawn with the exact production helpers
            FrozenOverlayView.drawRecordingScreenBorder(in: bounds)
            FrozenOverlayView.drawRecordingTopBanner(in: bounds, mode: "area", isDark: isDark)

            // Bottom hint capsule (always visible even before mouse moves)
            let hintItems: [(String, String)] = [
                (L("拖动"), L("选择录制区域")),
                (L("单击"), L("窗口")),
                (L("双击"), L("录制整屏")),
                ("Esc", L("取消"))
            ]
            let keyAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 10.5, weight: .semibold),
                .foregroundColor: NSColor(hex: 0xF2F4F8)
            ]
            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11, weight: .regular),
                .foregroundColor: NSColor(hex: 0x9CA3AF)
            ]
            let keyPadX: CGFloat = 6, keyGap: CGFloat = 6, itemGap: CGFloat = 14
            var widths: [(CGFloat, CGFloat, CGFloat, CGFloat)] = []
            var totalW: CGFloat = 0
            for (idx, item) in hintItems.enumerated() {
                let ks = (item.0 as NSString).size(withAttributes: keyAttrs)
                let ls = (item.1 as NSString).size(withAttributes: labelAttrs)
                widths.append((ks.width, ls.width, ks.height, ls.height))
                totalW += (ks.width + keyPadX * 2) + keyGap + ls.width
                if idx < hintItems.count - 1 { totalW += itemGap }
            }
            let pillPadX: CGFloat = 14, pillH: CGFloat = 32
            let pillW = min(bounds.width - 24, totalW + pillPadX * 2)
            let pillRect = NSRect(x: (bounds.width - pillW) / 2, y: bounds.height - pillH - 22, width: pillW, height: pillH)
            let pillPath = NSBezierPath(roundedRect: pillRect, xRadius: pillH / 2, yRadius: pillH / 2)
            NSColor(hex: 0x16181D, alpha: 0.88).setFill()
            pillPath.fill()
            NSColor.white.withAlphaComponent(0.14).setStroke()
            pillPath.lineWidth = 0.75
            pillPath.stroke()

            var x = pillRect.minX + pillPadX
            for (idx, item) in hintItems.enumerated() {
                let m = widths[idx]
                let chipW = m.0 + keyPadX * 2
                let chipRect = NSRect(x: x, y: pillRect.midY - 10, width: chipW, height: 20)
                let chip = NSBezierPath(roundedRect: chipRect, xRadius: 5, yRadius: 5)
                NSColor.white.withAlphaComponent(0.11).setFill()
                chip.fill()
                NSColor.white.withAlphaComponent(0.16).setStroke()
                chip.lineWidth = 0.5
                chip.stroke()
                (item.0 as NSString).draw(at: NSPoint(x: chipRect.minX + keyPadX, y: chipRect.midY - m.2 / 2), withAttributes: keyAttrs)
                x += chipW + keyGap
                (item.1 as NSString).draw(at: NSPoint(x: x, y: pillRect.midY - m.3 / 2), withAttributes: labelAttrs)
                x += m.1 + itemGap
            }
        }
    }

    /// Hidden CLI verification runner (`--record-overlay-smoke-test <dir>`) that enters the real
    /// recording selection overlay, waits 1.5s, captures the live screen via `screencapture -x`,
    /// cancels cleanly, and exits without leaving any windows or preference changes.
    static func runRecordingOverlaySmokeTest(outputDir: String) {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        let shotURL = outURL.appendingPathComponent("live-recording-overlay.png")

        var done = false
        var exitCode: Int32 = 0
        var activeSession: FrozenCaptureSession?

        Task { @MainActor in
            defer {
                activeSession?.cancel()
                activeSession = nil
                done = true
            }
            do {
                let snapshot = try await FrozenCapture.take()
                let session = FrozenCaptureSession(
                    snapshot: snapshot,
                    purpose: .recording,
                    mode: "area",
                    autoDetectWindows: true
                ) { _, _ in }
                activeSession = session
                session.start()
                try? await Task.sleep(nanoseconds: 1_500_000_000)

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                proc.arguments = ["-x", shotURL.path]
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus == 0 && FileManager.default.fileExists(atPath: shotURL.path) {
                    print("PASS live overlay captured: \(shotURL.path)")
                } else {
                    fputs("WARN screencapture exit=\(proc.terminationStatus)\n", stderr)
                }
                session.cancel()
                activeSession = nil
            } catch {
                fputs("FAIL overlay smoke test: \(error)\n", stderr)
                exitCode = 1
            }
        }

        let deadline = Date(timeIntervalSinceNow: 15)
        while !done && Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        exit(exitCode)
    }

    /// Hidden CLI benchmark (`--export-size-report <outdir>`) measuring legacy PNG vs ImageExporter presets
    /// on synthetic UI, textured gradient, and transparent rounded-corner images at 3024x1964 and 1600x1000.
    static func runExportSizeReport(outputDir: String) {
        let outURL = URL(fileURLWithPath: outputDir, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)
        } catch {
            fputs("Failed to create export size report directory: \(error)\n", stderr)
            exit(1)
        }

        let cases: [(name: String, image: NSImage)] = [
            ("UI 浅色界面 (3024×1964)", makeBenchmarkUIImage(size: CGSize(width: 3024, height: 1964))),
            ("UI 浅色界面 (1600×1000)", makeBenchmarkUIImage(size: CGSize(width: 1600, height: 1000))),
            ("渐变纹理画布 (3024×1964)", makeBenchmarkGradientNoiseImage(size: CGSize(width: 3024, height: 1964))),
            ("渐变纹理画布 (1600×1000)", makeBenchmarkGradientNoiseImage(size: CGSize(width: 1600, height: 1000))),
            ("透明圆角窗口 (1600×1000)", makeBenchmarkTransparentWindowImage(size: CGSize(width: 1600, height: 1000)))
        ]

        let profiles: [(label: String, settings: ExportSettings)] = [
            ("新PNG(优化)", ExportSettings(compressionEnabled: false, format: .png, quality: 100)),
            ("JPEG 90%", ExportSettings(compressionEnabled: true, format: .jpeg, quality: 90)),
            ("JPEG 80%", ExportSettings(compressionEnabled: true, format: .jpeg, quality: 80)),
            ("JPEG 70%", ExportSettings(compressionEnabled: true, format: .jpeg, quality: 70)),
            ("HEIC 90%", ExportSettings(compressionEnabled: true, format: .heic, quality: 90)),
            ("JPEG 90%+1x", ExportSettings(compressionEnabled: true, format: .jpeg, quality: 90, downscaleTo1x: true))
        ]

        func fmtBytes(_ n: Int) -> String {
            ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
        }

        var lines: [String] = []
        let header = "| 样张 | 旧 PNG | " + profiles.map(\.label).joined(separator: " | ") + " |"
        let sep = "| --- | ---: | " + profiles.map { _ in "---:" }.joined(separator: " | ") + " |"
        lines.append(header)
        lines.append(sep)

        for (caseIdx, item) in cases.enumerated() {
            let legacyData = item.image.png ?? Data()
            try? legacyData.write(to: outURL.appendingPathComponent("case\(caseIdx + 1)-legacy.png"))
            var cols: [String] = [item.name, "\(fmtBytes(legacyData.count)) (\(legacyData.count))"]

            for (pIdx, prof) in profiles.enumerated() {
                if let enc = ImageExporter.encode(item.image, settings: prof.settings, purpose: .file) {
                    let fname = "case\(caseIdx + 1)-p\(pIdx + 1).\(enc.fileExtension)"
                    try? enc.data.write(to: outURL.appendingPathComponent(fname))
                    let pct = legacyData.count > 0 ? Int((Double(enc.data.count) / Double(legacyData.count) * 100).rounded()) : 100
                    let tag = enc.format.shortLabel
                    cols.append("\(tag) \(fmtBytes(enc.data.count)) (\(pct)%)")
                } else {
                    cols.append("N/A")
                }
            }
            lines.append("| " + cols.joined(separator: " | ") + " |")
        }

        let report = lines.joined(separator: "\n") + "\n"
        try? report.write(to: outURL.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        print(report)
    }

    private static func makeBenchmarkUIImage(size: CGSize) -> NSImage {
        let w = size.width
        let scale = w / 1200.0
        return Renderer.bitmap(size: size) {
            NSColor(hex: 0xF7F8FA).setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
            NSColor(hex: 0xECEEF2).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: w, height: 56 * scale)).fill()
            for (i, c) in [NSColor(hex: 0xFF5F57), NSColor(hex: 0xFEBC2E), NSColor(hex: 0x28C840)].enumerated() {
                c.setFill()
                NSBezierPath(ovalIn: NSRect(x: (24 + CGFloat(i) * 23) * scale, y: 22 * scale, width: 12 * scale, height: 12 * scale)).fill()
            }
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 38 * scale, weight: .bold),
                .foregroundColor: NSColor(hex: 0x14161A)
            ]
            ("把想法，变成看得见的进展 · Capture Ideas Clearly" as NSString)
                .draw(at: NSPoint(x: 64 * scale, y: 110 * scale), withAttributes: titleAttrs)
            let bodyAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 16 * scale, weight: .regular),
                .foregroundColor: NSColor(hex: 0x4B5563)
            ]
            for row in 0..<8 {
                let y = (200 + CGFloat(row) * 72) * scale
                NSColor.white.setFill()
                NSBezierPath(roundedRect: NSRect(x: 64 * scale, y: y, width: w - 128 * scale, height: 54 * scale), xRadius: 12 * scale, yRadius: 12 * scale).fill()
                ("Row \(row + 1): ImageExporter sRGB 8-bit · JPEG 90% vs Lossless PNG Benchmark" as NSString)
                    .draw(at: NSPoint(x: 88 * scale, y: y + 16 * scale), withAttributes: bodyAttrs)
            }
        }
    }

    private static func makeBenchmarkGradientNoiseImage(size: CGSize) -> NSImage {
        let w = Int(size.width), h = Int(size.height)
        return Renderer.bitmap(size: size) {
            NSGradient(colors: [
                NSColor(hex: 0x0D8A72),
                NSColor(hex: 0x1E3A8A),
                NSColor(hex: 0x7C3AED),
                NSColor(hex: 0xF59E0B)
            ])!.draw(in: NSRect(origin: .zero, size: size), angle: 35)
            var seed: UInt64 = 0xCAFEBABE12345678
            let step = max(2, w / 360)
            for y in stride(from: 0, to: h, by: step) {
                for x in stride(from: 0, to: w, by: step) {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let r = CGFloat((seed >> 16) & 0xFF) / 255.0
                    let g = CGFloat((seed >> 24) & 0xFF) / 255.0
                    let b = CGFloat((seed >> 32) & 0xFF) / 255.0
                    NSColor(calibratedRed: r, green: g, blue: b, alpha: 0.28).setFill()
                    NSBezierPath(rect: NSRect(x: x, y: y, width: step, height: step)).fill()
                }
            }
        }
    }

    private static func makeBenchmarkTransparentWindowImage(size: CGSize) -> NSImage {
        Renderer.bitmap(size: size) {
            NSColor.clear.setFill()
            NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
            let inset = NSRect(x: 24, y: 24, width: size.width - 48, height: size.height - 48)
            let path = NSBezierPath(roundedRect: inset, xRadius: 36, yRadius: 36)
            NSColor(hex: 0x181B22).setFill()
            path.fill()
            NSColor(hex: 0x34D1B2).setStroke()
            path.lineWidth = 3
            path.stroke()
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 32, weight: .semibold),
                .foregroundColor: NSColor(hex: 0x34D1B2)
            ]
            ("Transparent Rounded Window · Alpha Preserved" as NSString)
                .draw(at: NSPoint(x: 96, y: size.height / 2 - 20), withAttributes: attrs)
        }
    }
}

private struct RecordingSettingsSnapshotCard: View {
    @ObservedObject var prefs: PreferencesStore
    @ObservedObject var recordingPrefs: RecordingPreferencesStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("屏幕录制"))
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .padding(.leading, 4)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L("录屏保存目录"))
                            .font(Theme.Typography.bodyMedium)
                            .foregroundStyle(Theme.textPrimary)
                        Text(prefs.recordingDirectoryDisplay)
                            .font(Theme.Typography.mono(10.5, weight: .medium))
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Text(L("选择目录…"))
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Theme.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Theme.control)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sm, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)

                Rectangle().fill(Theme.borderHairline).frame(height: 0.5).padding(.leading, 16)

                HStack(spacing: 20) {
                    Toggle(L("默认系统声音"), isOn: $recordingPrefs.settings.capturesSystemAudio)
                        .toggleStyle(.switch).controlSize(.small).font(Theme.Typography.bodyMedium)
                    Spacer()
                    Toggle(L("默认麦克风"), isOn: $recordingPrefs.settings.capturesMicrophone)
                        .toggleStyle(.switch).controlSize(.small).font(Theme.Typography.bodyMedium)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)

                Rectangle().fill(Theme.borderHairline).frame(height: 0.5).padding(.leading, 16)

                HStack(spacing: 20) {
                    Toggle(L("显示光标"), isOn: $recordingPrefs.settings.showsCursor)
                        .toggleStyle(.switch).controlSize(.small).font(Theme.Typography.bodyMedium)
                    Spacer()
                    Toggle(L("点击高亮"), isOn: $recordingPrefs.settings.showMouseClicks)
                        .toggleStyle(.switch).controlSize(.small).font(Theme.Typography.bodyMedium)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)

                Rectangle().fill(Theme.borderHairline).frame(height: 0.5).padding(.leading, 16)

                HStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Text(L("帧率")).font(Theme.Typography.bodyMedium).foregroundStyle(Theme.textPrimary)
                        Picker("", selection: $recordingPrefs.settings.frameRate) {
                            ForEach(RecordingFrameRate.allCases) { fps in Text(fps.title).tag(fps) }
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 124)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        Text(L("清晰度")).font(Theme.Typography.bodyMedium).foregroundStyle(Theme.textPrimary)
                        Picker("", selection: $recordingPrefs.settings.resolution) {
                            ForEach(RecordingResolution.allCases) { res in Text(res.title).tag(res) }
                        }.labelsHidden().pickerStyle(.menu).frame(width: 132)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)

                Rectangle().fill(Theme.borderHairline).frame(height: 0.5).padding(.leading, 16)

                HStack(spacing: 16) {
                    HStack(spacing: 8) {
                        Text(L("格式")).font(Theme.Typography.bodyMedium).foregroundStyle(Theme.textPrimary)
                        Picker("", selection: $recordingPrefs.settings.format) {
                            ForEach(RecordingFormat.allCases) { fmt in Text(fmt.title).tag(fmt) }
                        }.labelsHidden().pickerStyle(.menu).frame(width: 138)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        Text(L("倒计时")).font(Theme.Typography.bodyMedium).foregroundStyle(Theme.textPrimary)
                        Picker("", selection: $recordingPrefs.settings.countdown) {
                            ForEach(RecordingCountdown.allCases) { cd in Text(cd.title).tag(cd) }
                        }.labelsHidden().pickerStyle(.segmented).frame(width: 150)
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 10)

                Rectangle().fill(Theme.borderHairline).frame(height: 0.5).padding(.leading, 16)

                HStack(spacing: 20) {
                    Toggle(L("录完后显示结果浮窗"), isOn: $recordingPrefs.settings.showResultPanel)
                        .toggleStyle(.switch).controlSize(.small).font(Theme.Typography.bodyMedium)
                    Spacer()
                    Toggle(L("录完后在 Finder 中显示"), isOn: $recordingPrefs.settings.revealInFinderAfterSave)
                        .toggleStyle(.switch).controlSize(.small).font(Theme.Typography.bodyMedium)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
            }
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
        }
        .padding(20)
        .background(Theme.window)
        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous).strokeBorder(Theme.borderHairline, lineWidth: 0.5))
        .tint(Theme.accent)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }
}
