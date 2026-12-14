import AppKit
import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return L("跟随系统")
        case .light: return L("浅色")
        case .dark: return L("深色")
        }
    }
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
    static let defaultsKey = "appearanceMode"
    static func stored(in defaults: UserDefaults = .standard) -> AppAppearance {
        AppAppearance(rawValue: defaults.string(forKey: defaultsKey) ?? "") ?? .system
    }
}

@MainActor final class AppearanceStore: ObservableObject {
    static let shared = AppearanceStore()
    private let defaults: UserDefaults
    @Published var selection: AppAppearance {
        didSet {
            defaults.set(selection.rawValue, forKey: AppAppearance.defaultsKey)
            apply()
        }
    }

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.selection = AppAppearance.stored(in: defaults)
        apply()
    }

    func apply() { NSApp.appearance = selection.appearance }
}

enum OCRLanguage: String, CaseIterable, Identifiable {
    case auto = "auto"
    case english = "en"
    case japanese = "ja"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return L("自动（中 / 英）")
        case .english: return L("仅英文")
        case .japanese: return L("日文")
        }
    }
    var recognitionLanguages: [String] {
        switch self {
        case .auto: return ["zh-Hans", "zh-Hant", "en-US"]
        case .english: return ["en-US"]
        case .japanese: return ["ja-JP", "en-US"]
        }
    }
    static let defaultsKey = "ocrLanguage.v1"
    static func stored(in defaults: UserDefaults = .standard) -> OCRLanguage {
        OCRLanguage(rawValue: defaults.string(forKey: defaultsKey) ?? "") ?? .auto
    }
    static func save(_ language: OCRLanguage, in defaults: UserDefaults = .standard) {
        defaults.set(language.rawValue, forKey: defaultsKey)
    }
}

@MainActor final class PreferencesStore: ObservableObject {
    static let shared = PreferencesStore()
    nonisolated static let recordingDirectoryKey = "recordingDirectory.v1"

    private let defaults: UserDefaults
    @Published var postCaptureMode: PostCaptureMode {
        didSet { PostCaptureMode.save(postCaptureMode, in: defaults) }
    }
    @Published var autoDetectWindows: Bool {
        didSet { WindowDetection.setEnabled(autoDetectWindows, in: defaults) }
    }
    @Published var ocrLanguage: OCRLanguage {
        didSet { OCRLanguage.save(ocrLanguage, in: defaults) }
    }
    @Published var recordingDirectoryPath: String {
        didSet {
            if recordingDirectoryPath.isEmpty {
                defaults.removeObject(forKey: Self.recordingDirectoryKey)
            } else {
                defaults.set(recordingDirectoryPath, forKey: Self.recordingDirectoryKey)
            }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.postCaptureMode = PostCaptureMode.stored(in: defaults)
        self.autoDetectWindows = WindowDetection.isEnabled(in: defaults)
        self.ocrLanguage = OCRLanguage.stored(in: defaults)
        self.recordingDirectoryPath = defaults.string(forKey: Self.recordingDirectoryKey) ?? ""
    }

    static var defaultRecordingDirectory: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies", isDirectory: true)
    }

    var recordingDirectoryURL: URL {
        if !recordingDirectoryPath.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: recordingDirectoryPath, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: recordingDirectoryPath, isDirectory: true)
            }
        }
        return Self.defaultRecordingDirectory
    }

    var recordingDirectoryDisplay: String {
        if recordingDirectoryPath.isEmpty {
            return L("影片 (~/Movies)")
        }
        return (recordingDirectoryPath as NSString).abbreviatingWithTildeInPath
    }

    static func resetStoredPreferences(in defaults: UserDefaults) {
        defaults.removeObject(forKey: AppAppearance.defaultsKey)
        defaults.removeObject(forKey: "appLanguage")
        defaults.removeObject(forKey: PostCaptureMode.defaultsKey)
        defaults.removeObject(forKey: WindowDetection.defaultsKey)
        defaults.removeObject(forKey: OCRLanguage.defaultsKey)
        defaults.removeObject(forKey: recordingDirectoryKey)
        defaults.removeObject(forKey: RecordingPreferencesStore.defaultsKey)
        defaults.removeObject(forKey: ExportPreferencesStore.defaultsKey)
        defaults.removeObject(forKey: WatermarkStore.defaultsKey)
        defaults.removeObject(forKey: WatermarkStore.hintSeenKey)
    }

    @discardableResult
    func resetAllToDefaults(
        shortcuts: ShortcutStore,
        appearance: AppearanceStore,
        language: LanguageStore,
        updates: UpdateManager,
        watermark: WatermarkStore,
        recordingPreferences: RecordingPreferencesStore? = nil,
        exportPreferences: ExportPreferencesStore? = nil
    ) -> Bool {
        appearance.selection = .system
        language.selection = .system
        postCaptureMode = .editor
        autoDetectWindows = true
        ocrLanguage = .auto
        recordingDirectoryPath = ""
        (recordingPreferences ?? RecordingPreferencesStore.shared).resetToDefaults()
        (exportPreferences ?? ExportPreferencesStore.shared).resetToDefaults()
        watermark.resetToDefaults()
        updates.setAutomaticChecks(true)
        return shortcuts.restoreDefaults()
    }
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255,
            alpha: alpha
        )
    }

    static func dynamicColor(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: NSColor.Name("QingShotDynamic-\(UUID().uuidString)"), dynamicProvider: { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }

    static func dynamicColor(lightHex: UInt32, darkHex: UInt32) -> NSColor {
        dynamicColor(light: NSColor(hex: lightHex), dark: NSColor(hex: darkHex))
    }

    static func dynamicColor(lightHex: UInt32, lightAlpha: CGFloat, darkHex: UInt32, darkAlpha: CGFloat) -> NSColor {
        dynamicColor(light: NSColor(hex: lightHex, alpha: lightAlpha), dark: NSColor(hex: darkHex, alpha: darkAlpha))
    }
}

enum Theme {
    // MARK: - Brand Accent (Qing Celadon)
    static let accentNS = NSColor.dynamicColor(lightHex: 0x0D8A72, darkHex: 0x34D1B2)
    static let accent = Color(nsColor: accentNS)
    static let accentHover = Color(nsColor: NSColor.dynamicColor(lightHex: 0x0A7560, darkHex: 0x4BE0C3))
    static let accentActive = Color(nsColor: NSColor.dynamicColor(lightHex: 0x08604F, darkHex: 0x24B89B))
    static let accentBrightNS = NSColor(hex: 0x34D1B2)
    static let accentBright = Color(nsColor: NSColor.dynamicColor(lightHex: 0x14B89A, darkHex: 0x3CE0C0))
    static let accentTint = Color(nsColor: NSColor.dynamicColor(lightHex: 0x0D8A72, lightAlpha: 0.11, darkHex: 0x34D1B2, darkAlpha: 0.15))
    static let accentTintStrong = Color(nsColor: NSColor.dynamicColor(lightHex: 0x0D8A72, lightAlpha: 0.18, darkHex: 0x34D1B2, darkAlpha: 0.24))
    static let accentRing = Color(nsColor: NSColor.dynamicColor(lightHex: 0x0D8A72, lightAlpha: 0.38, darkHex: 0x34D1B2, darkAlpha: 0.45))
    static let textOnAccent = Color(nsColor: NSColor.dynamicColor(lightHex: 0xFFFFFF, darkHex: 0x07221B))

    // MARK: - Semantic Status
    static let danger = Color(nsColor: NSColor.dynamicColor(lightHex: 0xE5484D, darkHex: 0xFF6467))
    static let dangerTint = Color(nsColor: NSColor.dynamicColor(lightHex: 0xE5484D, lightAlpha: 0.10, darkHex: 0xFF6467, darkAlpha: 0.14))
    static let warning = Color(nsColor: NSColor.dynamicColor(lightHex: 0xE5930E, darkHex: 0xF7B731))
    static let success = Color(nsColor: NSColor.dynamicColor(lightHex: 0x169C67, darkHex: 0x34D199))

    // MARK: - Neutral Gray Surfaces (Zero Green Tint)
    static let window = Color(nsColor: NSColor.dynamicColor(lightHex: 0xFFFFFF, darkHex: 0x1C1D21))
    static let sidebar = Color(nsColor: NSColor.dynamicColor(lightHex: 0xF5F6F8, darkHex: 0x18191D))
    static let canvas = Color(nsColor: NSColor.dynamicColor(lightHex: 0xEFEFF2, darkHex: 0x121316))
    static let welcome = Color(nsColor: NSColor.dynamicColor(lightHex: 0xF7F8FA, darkHex: 0x18191D))
    static let panel = Color(nsColor: NSColor.dynamicColor(lightHex: 0xFCFCFD, darkHex: 0x222429))
    static let settings = Color(nsColor: NSColor.dynamicColor(lightHex: 0xF6F7F9, darkHex: 0x1C1D21))
    static let card = Color(nsColor: NSColor.dynamicColor(lightHex: 0xFFFFFF, darkHex: 0x24262B))
    static let cardSubtle = Color(nsColor: NSColor.dynamicColor(lightHex: 0xF7F8FA, darkHex: 0x1F2126))
    static let thumb = Color(nsColor: NSColor.dynamicColor(lightHex: 0xF7F8FA, darkHex: 0x2A2C32))
    static let toolbar = Color(nsColor: NSColor.dynamicColor(lightHex: 0xFCFCFD, darkHex: 0x23252A))
    static let overlay = Color(nsColor: NSColor.dynamicColor(lightHex: 0xFFFFFF, darkHex: 0x1E2025))
    static let hudSolid = Color(nsColor: NSColor.dynamicColor(lightHex: 0xFCFCFD, darkHex: 0x23252A))
    static let control = Color(nsColor: NSColor.dynamicColor(lightHex: 0x000000, lightAlpha: 0.045, darkHex: 0xFFFFFF, darkAlpha: 0.065))
    static let controlHover = Color(nsColor: NSColor.dynamicColor(lightHex: 0x000000, lightAlpha: 0.075, darkHex: 0xFFFFFF, darkAlpha: 0.11))
    static let chip = control

    // MARK: - Text Hierarchy
    static let textPrimary = Color(nsColor: NSColor.dynamicColor(lightHex: 0x14161A, darkHex: 0xF2F4F8))
    static let title = textPrimary
    static let textSecondary = Color(nsColor: NSColor.dynamicColor(lightHex: 0x5A606B, darkHex: 0x9CA3AF))
    static let textTertiary = Color(nsColor: NSColor.dynamicColor(lightHex: 0x8C939E, darkHex: 0x6C7380))

    // MARK: - Borders & Specular Highlights
    static let borderHairline = Color(nsColor: NSColor.dynamicColor(lightHex: 0x000000, lightAlpha: 0.08, darkHex: 0xFFFFFF, darkAlpha: 0.09))
    static let borderStrong = Color(nsColor: NSColor.dynamicColor(lightHex: 0x000000, lightAlpha: 0.14, darkHex: 0xFFFFFF, darkAlpha: 0.15))
    static let borderSeparator = Color(nsColor: NSColor.dynamicColor(lightHex: 0x000000, lightAlpha: 0.09, darkHex: 0xFFFFFF, darkAlpha: 0.10))
    static let specularTop = Color(nsColor: NSColor.dynamicColor(lightHex: 0xFFFFFF, lightAlpha: 0.92, darkHex: 0xFFFFFF, darkAlpha: 0.14))
    static let specularRing = Color(nsColor: NSColor.dynamicColor(lightHex: 0x000000, lightAlpha: 0.10, darkHex: 0xFFFFFF, darkAlpha: 0.12))
    static let outerDarkRing = Color(nsColor: NSColor.dynamicColor(lightHex: 0x000000, lightAlpha: 0.0, darkHex: 0x000000, darkAlpha: 0.50))
    static let stroke = borderHairline
    static let shadow = Color(nsColor: NSColor.dynamicColor(lightHex: 0x0F172A, lightAlpha: 0.22, darkHex: 0x000000, darkAlpha: 0.62))

    // MARK: - Annotation Preset Palette (tokens.css)
    static let annotationPresets: [UInt32] = [0xFF4D4F, 0xF5A623, 0x18B87A, 0x2F80ED, 0x9B51E0]

    // MARK: - Radii
    enum Radius {
        static let xs: CGFloat = 5
        static let sm: CGFloat = 7
        static let md: CGFloat = 10
        static let lg: CGFloat = 12
        static let popover: CGFloat = 14
        static let xl: CGFloat = 16
        static let pill: CGFloat = 999
    }

    // MARK: - Spacing Grid (4 / 8pt)
    enum Space {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 12
        static let xl: CGFloat = 16
        static let xxl: CGFloat = 20
        static let xxxl: CGFloat = 24
    }

    // MARK: - Typography
    enum Typography {
        static let pageTitle = Font.system(size: 18, weight: .semibold)
        static let panelHeading = Font.system(size: 13.5, weight: .semibold)
        static let body = Font.system(size: 13, weight: .regular)
        static let bodyMedium = Font.system(size: 13, weight: .medium)
        static let caption = Font.system(size: 11.5, weight: .regular)
        static func mono(_ size: CGFloat = 11.5, weight: Font.Weight = .medium) -> Font {
            Font.system(size: size, weight: weight, design: .monospaced)
        }
    }

    static var appVersionString: String {
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.4.0-dev"
        return "v\(ver)"
    }
}

// MARK: - Native macOS Material & Chrome Components

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .hudWindow
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

struct GlassBackground: View {
    var material: NSVisualEffectView.Material = .hudWindow
    var cornerRadius: CGFloat = Theme.Radius.lg
    var fallback: Color = Theme.hudSolid
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack {
            if reduceTransparency || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                fallback
            } else {
                VisualEffectView(material: material, blendingMode: .behindWindow, state: .active)
                fallback.opacity(0.45)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

struct FloatingChromeModifier: ViewModifier {
    var cornerRadius: CGFloat
    var material: NSVisualEffectView.Material = .hudWindow
    var fallback: Color = Theme.hudSolid

    func body(content: Content) -> some View {
        content
            .background(GlassBackground(material: material, cornerRadius: cornerRadius, fallback: fallback))
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.specularRing, lineWidth: 0.5)
            )
            .overlay(alignment: .top) {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .inset(by: 0.5)
                    .stroke(
                        LinearGradient(
                            colors: [Theme.specularTop, .clear],
                            startPoint: .top,
                            endPoint: UnitPoint(x: 0.5, y: 0.08)
                        ),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius + 0.5, style: .continuous)
                    .stroke(Theme.outerDarkRing, lineWidth: 1)
                    .padding(-0.5)
                    .allowsHitTesting(false)
            )
    }
}

extension View {
    func floatingGlassChrome(
        cornerRadius: CGFloat = Theme.Radius.lg,
        material: NSVisualEffectView.Material = .hudWindow,
        fallback: Color = Theme.hudSolid
    ) -> some View {
        modifier(FloatingChromeModifier(cornerRadius: cornerRadius, material: material, fallback: fallback))
    }
}

struct CanvasDotPatternView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 16
            let dotColor = colorScheme == .dark
                ? Color.white.opacity(0.055)
                : Color.black.opacity(0.065)
            let cols = Int(size.width / step) + 1
            let rows = Int(size.height / step) + 1
            var path = Path()
            for r in 0..<rows {
                let y = CGFloat(r) * step + 8
                for c in 0..<cols {
                    let x = CGFloat(c) * step + 8
                    path.addEllipse(in: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5))
                }
            }
            context.fill(path, with: .color(dotColor))
        }
        .background(Theme.canvas)
        .allowsHitTesting(false)
    }
}

struct AccentPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 28
    var horizontalPadding: CGFloat = 11
    var cornerRadius: CGFloat = Theme.Radius.sm
    var fontSize: CGFloat = 12.5
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .semibold))
            .foregroundStyle(Theme.textOnAccent)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                configuration.isPressed
                    ? Theme.accentActive
                    : (hovering ? Theme.accentHover : Theme.accent)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.14), radius: 2, y: 1)
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

struct GhostButtonStyle: ButtonStyle {
    var height: CGFloat = 28
    var horizontalPadding: CGFloat = 9
    var cornerRadius: CGFloat = Theme.Radius.sm
    var fontSize: CGFloat = 12
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: fontSize, weight: .medium))
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, horizontalPadding)
            .frame(height: height)
            .background(
                configuration.isPressed
                    ? Theme.controlHover
                    : (hovering ? Theme.controlHover : Theme.control)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
            )
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}
