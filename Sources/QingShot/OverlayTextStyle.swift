import AppKit
import Combine

/// Identifies static overlay label styles whose `NSAttributedString` and measured `NSSize`
/// can be safely cached across 120Hz redraws and invalidated on language/screen changes.
enum OverlayStaticLabelStyle: Hashable {
    case hintKey
    case hintLabel
    case recordingBannerDark
    case recordingBannerLight
}

struct MeasuredAttributedText {
    let attributedString: NSAttributedString
    let size: NSSize
}

/// Centralized, process-lifetime cache for overlay / HUD fonts, concrete sRGB colors,
/// prebuilt CoreText attribute dictionaries, and static measured labels.
///
/// Rationale: Long-running macOS sessions (35h–4d+) have triggered an intermittent CoreText
/// `NSInvalidArgumentException` (`attempt to insert nil object`) inside `TAttributes::ApplyFont`
/// when `FrozenOverlayView` allocated fresh `NSFont`s and attribute dictionaries on every redraw.
/// Caching fonts, concrete sRGB colors, and attribute dictionaries eliminates per-frame allocation
/// churn and ensures no dynamic catalog colors are copied by CoreText.
enum OverlayTextStyle {
    // MARK: - Font Validation & One-Time Creation

    private static func validatedFont(_ candidate: NSFont, fallbackSize: CGFloat, weight: NSFont.Weight) -> NSFont {
        if candidate.pointSize > 0, !candidate.fontName.isEmpty {
            return candidate
        }
        let weighted = NSFont.systemFont(ofSize: fallbackSize, weight: weight)
        if weighted.pointSize > 0, !weighted.fontName.isEmpty {
            return weighted
        }
        return NSFont.systemFont(ofSize: max(1, fallbackSize))
    }

    private static func makeMonospacedFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        validatedFont(NSFont.monospacedSystemFont(ofSize: size, weight: weight), fallbackSize: size, weight: weight)
    }

    private static func makeMonospacedDigitFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        validatedFont(NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight), fallbackSize: size, weight: weight)
    }

    private static func makeSystemFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        validatedFont(NSFont.systemFont(ofSize: size, weight: weight), fallbackSize: size, weight: weight)
    }

    static func concreteSRGB(_ color: NSColor, fallback: NSColor = NSColor(srgbRed: 0xF2 / 255.0, green: 0xF4 / 255.0, blue: 0xF8 / 255.0, alpha: 1)) -> NSColor {
        if color.type == .componentBased, color.colorSpace == .sRGB {
            return color
        }
        if let converted = color.usingColorSpace(.sRGB) {
            return converted
        }
        var resolved: NSColor?
        let appearance = NSApp?.effectiveAppearance ?? NSAppearance(named: .aqua)
        appearance?.performAsCurrentDrawingAppearance {
            resolved = color.usingColorSpace(.sRGB)
        }
        if let resolved {
            return resolved
        }
        return fallback
    }

    // MARK: - Cached Fonts (created once)

    static let loupeCoordFont: NSFont = makeMonospacedFont(size: 10, weight: .medium)
    static let loupeHexFont: NSFont = makeMonospacedFont(size: 10, weight: .semibold)
    static let hintKeyFont: NSFont = makeMonospacedFont(size: 10.5, weight: .semibold)
    static let hintLabelFont: NSFont = makeSystemFont(size: 11, weight: .regular)
    static let badgeMonoFont: NSFont = makeMonospacedFont(size: 11.5, weight: .semibold)
    static let badgeTitleFont: NSFont = makeSystemFont(size: 11.5, weight: .medium)
    static let badgeSubtitleFont: NSFont = makeSystemFont(size: 11, weight: .regular)
    static let recordingBannerFont: NSFont = makeSystemFont(size: 13, weight: .semibold)
    static let statusBarTimerFont: NSFont = makeMonospacedDigitFont(size: 12, weight: .semibold)

    // MARK: - Concrete sRGB Colors (resolved once)

    static let hudPrimary: NSColor = concreteSRGB(NSColor(hex: 0xF2F4F8))
    static let hudSecondary: NSColor = concreteSRGB(NSColor(hex: 0x9CA3AF))
    static let accent: NSColor = concreteSRGB(NSColor(hex: 0x34D1B2))
    static let recordingBannerTextDark: NSColor = concreteSRGB(NSColor(hex: 0xF2F4F8))
    static let recordingBannerTextLight: NSColor = concreteSRGB(NSColor(hex: 0x14161A))
    static let whiteSRGB: NSColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

    // MARK: - Prebuilt Attribute Dictionaries (created once)

    static let loupeCoordAttributes: [NSAttributedString.Key: Any] = [
        .font: loupeCoordFont,
        .foregroundColor: hudPrimary
    ]

    static let loupeHexAttributes: [NSAttributedString.Key: Any] = [
        .font: loupeHexFont,
        .foregroundColor: accent
    ]

    static let badgeLeadingPrimaryAttributes: [NSAttributedString.Key: Any] = [
        .font: badgeTitleFont,
        .foregroundColor: hudPrimary
    ]

    static let badgeLeadingAccentAttributes: [NSAttributedString.Key: Any] = [
        .font: badgeMonoFont,
        .foregroundColor: accent
    ]

    static let badgeTrailingAccentAttributes: [NSAttributedString.Key: Any] = [
        .font: badgeMonoFont,
        .foregroundColor: accent
    ]

    static let badgeTrailingSecondaryAttributes: [NSAttributedString.Key: Any] = [
        .font: badgeSubtitleFont,
        .foregroundColor: hudSecondary
    ]

    static let hintKeyAttributes: [NSAttributedString.Key: Any] = [
        .font: hintKeyFont,
        .foregroundColor: hudPrimary
    ]

    static let hintLabelAttributes: [NSAttributedString.Key: Any] = [
        .font: hintLabelFont,
        .foregroundColor: hudSecondary
    ]

    static let recordingBannerDarkAttributes: [NSAttributedString.Key: Any] = [
        .font: recordingBannerFont,
        .foregroundColor: recordingBannerTextDark
    ]

    static let recordingBannerLightAttributes: [NSAttributedString.Key: Any] = [
        .font: recordingBannerFont,
        .foregroundColor: recordingBannerTextLight
    ]

    static let recordingDimensionBadgeAttributes: [NSAttributedString.Key: Any] = [
        .font: badgeMonoFont,
        .foregroundColor: hudPrimary
    ]

    static func badgeLeadingAttributes(accentLeading: Bool) -> [NSAttributedString.Key: Any] {
        accentLeading ? badgeLeadingAccentAttributes : badgeLeadingPrimaryAttributes
    }

    static func badgeTrailingAttributes(accentLeading: Bool) -> [NSAttributedString.Key: Any] {
        accentLeading ? badgeTrailingSecondaryAttributes : badgeTrailingAccentAttributes
    }

    static func recordingBannerAttributes(isDark: Bool) -> [NSAttributedString.Key: Any] {
        isDark ? recordingBannerDarkAttributes : recordingBannerLightAttributes
    }

    // MARK: - Static Label Cache (NSAttributedString + NSSize, invalidated on language/screen change)

    private struct StaticLabelKey: Hashable {
        let style: OverlayStaticLabelStyle
        let language: String
        let text: String
    }

    private struct FontCacheKey: Hashable {
        let halfPoints: Int
        let weightRaw: Double
    }

    private struct StatusTimerKey: Hashable {
        let isPaused: Bool
        let isDark: Bool
    }

    private static let cacheLock = NSLock()
    private static var staticLabelCache: [StaticLabelKey: MeasuredAttributedText] = [:]
    private static var markFontCache: [FontCacheKey: NSFont] = [:]
    private static var markNumberAttributesCache: [Int: [NSAttributedString.Key: Any]] = [:]
    private static var statusTimerAttributesCache: [StatusTimerKey: [NSAttributedString.Key: Any]] = [:]
    private static var observersInstalled = false
    private static var languageCancellable: AnyCancellable?
    private static var screenObserver: NSObjectProtocol?

    private static func installObserversIfNeededLocked() {
        guard !observersInstalled else { return }
        observersInstalled = true

        languageCancellable = LanguageStore.shared.$selection
            .dropFirst()
            .sink { _ in
                invalidateDynamicCaches()
            }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            invalidateDynamicCaches()
        }
    }

    static func invalidateDynamicCaches() {
        cacheLock.lock()
        staticLabelCache.removeAll(keepingCapacity: true)
        statusTimerAttributesCache.removeAll(keepingCapacity: true)
        cacheLock.unlock()
    }

    static func attributes(for style: OverlayStaticLabelStyle) -> [NSAttributedString.Key: Any] {
        switch style {
        case .hintKey: return hintKeyAttributes
        case .hintLabel: return hintLabelAttributes
        case .recordingBannerDark: return recordingBannerDarkAttributes
        case .recordingBannerLight: return recordingBannerLightAttributes
        }
    }

    static func measuredStaticLabel(style: OverlayStaticLabelStyle, text: String) -> MeasuredAttributedText {
        let lang = Localization.languageCode()
        let key = StaticLabelKey(style: style, language: lang, text: text)

        cacheLock.lock()
        installObserversIfNeededLocked()
        if let cached = staticLabelCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let attrs = attributes(for: style)
        let attributed = NSAttributedString(string: text, attributes: attrs)
        let size = attributed.size()
        let entry = MeasuredAttributedText(attributedString: attributed, size: size)

        cacheLock.lock()
        if staticLabelCache.count >= 256 {
            staticLabelCache.removeAll(keepingCapacity: true)
        }
        staticLabelCache[key] = entry
        cacheLock.unlock()

        return entry
    }

    // MARK: - Inline / Canvas Annotation Text Caching

    static func markFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let clamped = max(1, size)
        let key = FontCacheKey(halfPoints: Int((clamped * 2).rounded()), weightRaw: Double(weight.rawValue))

        cacheLock.lock()
        if let cached = markFontCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let font = makeSystemFont(size: CGFloat(key.halfPoints) / 2.0, weight: weight)

        cacheLock.lock()
        if markFontCache.count >= 128 {
            markFontCache.removeAll(keepingCapacity: true)
        }
        markFontCache[key] = font
        cacheLock.unlock()
        return font
    }

    static func markTextAttributes(size: CGFloat, color: NSColor) -> [NSAttributedString.Key: Any] {
        [
            .font: markFont(size: size, weight: .semibold),
            .foregroundColor: concreteSRGB(color, fallback: whiteSRGB)
        ]
    }

    static func markNumberAttributes(size: CGFloat) -> [NSAttributedString.Key: Any] {
        let halfPoints = Int((max(1, size) * 2).rounded())

        cacheLock.lock()
        if let cached = markNumberAttributesCache[halfPoints] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: markFont(size: CGFloat(halfPoints) / 2.0, weight: .bold),
            .foregroundColor: whiteSRGB
        ]

        cacheLock.lock()
        if markNumberAttributesCache.count >= 64 {
            markNumberAttributesCache.removeAll(keepingCapacity: true)
        }
        markNumberAttributesCache[halfPoints] = attrs
        cacheLock.unlock()
        return attrs
    }

    // MARK: - Menu Bar Recording Timer (concrete sRGB resolved per appearance)

    static func statusBarTimerAttributes(isPaused: Bool, appearance: NSAppearance? = nil) -> [NSAttributedString.Key: Any] {
        let resolvedAppearance = appearance ?? NSApp?.effectiveAppearance
        let isDark = resolvedAppearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let key = StatusTimerKey(isPaused: isPaused, isDark: isDark)

        cacheLock.lock()
        installObserversIfNeededLocked()
        if let cached = statusTimerAttributesCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let baseColor: NSColor = isPaused ? .systemOrange : .systemRed
        let fallbackHex: UInt32 = isPaused ? 0xFF9F0A : 0xFF3B30
        var resolvedColor = NSColor(hex: fallbackHex)
        if let targetAppearance = resolvedAppearance ?? NSAppearance(named: isDark ? .darkAqua : .aqua) {
            targetAppearance.performAsCurrentDrawingAppearance {
                resolvedColor = concreteSRGB(baseColor, fallback: NSColor(hex: fallbackHex))
            }
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: statusBarTimerFont,
            .foregroundColor: resolvedColor
        ]

        cacheLock.lock()
        statusTimerAttributesCache[key] = attrs
        cacheLock.unlock()
        return attrs
    }
}
