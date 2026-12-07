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

        let model = ShotModel(recentStore: recentStore, watermarkStore: wmStore)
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
        let controller = PostCaptureController(model: model)

        let pinState = PinWindowState()
        pinState.isHovered = true
        pinState.opacityLevel = 0.88
        pinState.scale = 1.0

        var generated: [String] = []

        for isDark in [false, true] {
            let suffix = isDark ? "dark" : "light"
            model.backdrop = isDark ? .ink : .mint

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
}
