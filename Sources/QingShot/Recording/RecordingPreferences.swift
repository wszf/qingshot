import AppKit
import AVFoundation
import Foundation

// MARK: - Recording Settings & Preferences

enum RecordingFrameRate: Int, Codable, CaseIterable, Identifiable {
    case fps30 = 30
    case fps60 = 60

    var id: Int { rawValue }
    var title: String { "\(rawValue) fps" }
}

enum RecordingResolution: String, Codable, CaseIterable, Identifiable {
    case native
    case standard1x

    var id: String { rawValue }
    var title: String {
        switch self {
        case .native: return L("原生 Retina")
        case .standard1x: return L("标准 1x")
        }
    }
}

enum RecordingFormat: String, Codable, CaseIterable, Identifiable {
    case mp4H264
    case movHEVC

    var id: String { rawValue }
    var title: String {
        switch self {
        case .mp4H264: return "MP4 (H.264)"
        case .movHEVC: return "MOV (HEVC)"
        }
    }
    var fileExtension: String {
        switch self {
        case .mp4H264: return "mp4"
        case .movHEVC: return "mov"
        }
    }
    var avFileType: AVFileType {
        switch self {
        case .mp4H264: return .mp4
        case .movHEVC: return .mov
        }
    }
    var avCodecType: AVVideoCodecType {
        switch self {
        case .mp4H264: return .h264
        case .movHEVC: return .hevc
        }
    }
}

enum RecordingCountdown: Int, Codable, CaseIterable, Identifiable {
    case off = 0
    case three = 3
    case five = 5

    var id: Int { rawValue }
    var title: String {
        switch self {
        case .off: return L("关闭")
        case .three: return L("3 秒")
        case .five: return L("5 秒")
        }
    }
}

enum RecordingScopeMode: String, Codable, CaseIterable, Identifiable {
    case area
    case window
    case display

    var id: String { rawValue }
    var title: String {
        switch self {
        case .area: return L("区域")
        case .window: return L("窗口")
        case .display: return L("全屏")
        }
    }
    var icon: String {
        switch self {
        case .area: return "viewfinder"
        case .window: return "macwindow"
        case .display: return "display"
        }
    }
}

struct RecordingSettings: Codable, Equatable {
    var capturesSystemAudio: Bool = false
    var capturesMicrophone: Bool = false
    var showsCursor: Bool = true
    var showMouseClicks: Bool = false
    var frameRate: RecordingFrameRate = .fps30
    var resolution: RecordingResolution = .native
    var format: RecordingFormat = .mp4H264
    var countdown: RecordingCountdown = .three
    var showResultPanel: Bool = true
    var revealInFinderAfterSave: Bool = false

    static let defaultValue = RecordingSettings()

    init(
        capturesSystemAudio: Bool = false,
        capturesMicrophone: Bool = false,
        showsCursor: Bool = true,
        showMouseClicks: Bool = false,
        frameRate: RecordingFrameRate = .fps30,
        resolution: RecordingResolution = .native,
        format: RecordingFormat = .mp4H264,
        countdown: RecordingCountdown = .three,
        showResultPanel: Bool = true,
        revealInFinderAfterSave: Bool = false
    ) {
        self.capturesSystemAudio = capturesSystemAudio
        self.capturesMicrophone = capturesMicrophone
        self.showsCursor = showsCursor
        self.showMouseClicks = showMouseClicks
        self.frameRate = frameRate
        self.resolution = resolution
        self.format = format
        self.countdown = countdown
        self.showResultPanel = showResultPanel
        self.revealInFinderAfterSave = revealInFinderAfterSave
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.defaultValue
        capturesSystemAudio = try c.decodeIfPresent(Bool.self, forKey: .capturesSystemAudio) ?? d.capturesSystemAudio
        capturesMicrophone = try c.decodeIfPresent(Bool.self, forKey: .capturesMicrophone) ?? d.capturesMicrophone
        showsCursor = try c.decodeIfPresent(Bool.self, forKey: .showsCursor) ?? d.showsCursor
        showMouseClicks = try c.decodeIfPresent(Bool.self, forKey: .showMouseClicks) ?? d.showMouseClicks
        frameRate = try c.decodeIfPresent(RecordingFrameRate.self, forKey: .frameRate) ?? d.frameRate
        resolution = try c.decodeIfPresent(RecordingResolution.self, forKey: .resolution) ?? d.resolution
        format = try c.decodeIfPresent(RecordingFormat.self, forKey: .format) ?? d.format
        countdown = try c.decodeIfPresent(RecordingCountdown.self, forKey: .countdown) ?? d.countdown
        showResultPanel = try c.decodeIfPresent(Bool.self, forKey: .showResultPanel) ?? d.showResultPanel
        revealInFinderAfterSave = try c.decodeIfPresent(Bool.self, forKey: .revealInFinderAfterSave) ?? d.revealInFinderAfterSave
    }
}

@MainActor final class RecordingPreferencesStore: ObservableObject {
    static let shared = RecordingPreferencesStore()
    nonisolated static let defaultsKey = "recordingPreferences.v1"

    private let defaults: UserDefaults
    private var suppressPersist = false

    @Published var settings: RecordingSettings {
        didSet {
            guard !suppressPersist else { return }
            persist()
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.suppressPersist = true
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode(RecordingSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = .defaultValue
        }
        self.suppressPersist = false
    }

    func resetToDefaults() {
        suppressPersist = true
        settings = .defaultValue
        defaults.removeObject(forKey: Self.defaultsKey)
        suppressPersist = false
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

// MARK: - Pure Geometry, File Naming, State Machine & Stopwatch

enum RecordingGeometry {
    /// Computes even pixel dimensions (minimum 2) from logical point size, display scale, and resolution mode.
    static func pixelDimensions(
        pointSize: CGSize,
        scale: CGFloat,
        resolution: RecordingResolution
    ) -> (width: Int, height: Int) {
        let factor: CGFloat = (resolution == .native) ? max(1, scale) : 1
        let rawW = max(0, pointSize.width) * factor
        let rawH = max(0, pointSize.height) * factor
        let w = max(2, (Int(rawW.rounded()) / 2) * 2)
        let h = max(2, (Int(rawH.rounded()) / 2) * 2)
        return (w, h)
    }

    /// Converts an AppKit global rectangle (origin bottom-left of main display, +Y up)
    /// into ScreenCaptureKit display-local point coordinates (origin top-left of `displayFrame`, +Y down),
    /// clipped to the display bounds.
    static func sourceRectInDisplay(globalSelection: NSRect, displayFrame: NSRect) -> CGRect {
        let clipped = globalSelection.intersection(displayFrame)
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return .zero }
        return CGRect(
            x: clipped.minX - displayFrame.minX,
            y: displayFrame.maxY - clipped.maxY,
            width: clipped.width,
            height: clipped.height
        )
    }

    /// Computes a non-overlapping exterior frame for a recording border window so a `borderWidth`
    /// stroke drawn inside it sits strictly outside `captureRect` with `gap` pt clearance.
    static func exteriorBorderFrame(for captureRect: NSRect, borderWidth: CGFloat = 2, gap: CGFloat = 1) -> NSRect {
        let outset = borderWidth + gap
        return captureRect.insetBy(dx: -outset, dy: -outset)
    }
}

enum RecordingFileNaming {
    /// Produces `QingShot-yyyyMMdd-HHmmss.<ext>` in `directory`, appending `-2`, `-3`, ... on collision.
    static func uniqueURL(
        in directory: URL,
        date: Date = Date(),
        timeZone: TimeZone = .current,
        fileExtension: String,
        fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }
    ) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let base = "QingShot-\(formatter.string(from: date))"
        let ext = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let first = directory.appendingPathComponent("\(base).\(ext)")
        if !fileExists(first) {
            return first
        }
        var suffix = 2
        while true {
            let candidate = directory.appendingPathComponent("\(base)-\(suffix).\(ext)")
            if !fileExists(candidate) {
                return candidate
            }
            suffix += 1
        }
    }
}

enum RecordingState: Equatable {
    case idle
    case selecting
    case setup
    case countdown(Int)
    case recording
    case paused
    case finishing
    case failed(String)

    var isRecordingOrPaused: Bool {
        switch self {
        case .recording, .paused: return true
        default: return false
        }
    }

    var isBusy: Bool {
        switch self {
        case .idle, .failed: return false
        default: return true
        }
    }

    var isPreparingOverlay: Bool {
        switch self {
        case .selecting, .setup, .countdown: return true
        default: return false
        }
    }

    func canTransition(to next: RecordingState) -> Bool {
        switch (self, next) {
        case (.idle, .selecting), (.idle, .setup), (.idle, .recording):
            return true
        case (.selecting, .setup), (.selecting, .idle), (.selecting, .failed):
            return true
        case (.setup, .selecting), (.setup, .countdown), (.setup, .recording), (.setup, .idle), (.setup, .failed):
            return true
        case (.countdown, .countdown), (.countdown, .recording), (.countdown, .idle), (.countdown, .failed):
            return true
        case (.recording, .paused), (.recording, .finishing), (.recording, .idle), (.recording, .failed):
            return true
        case (.paused, .recording), (.paused, .finishing), (.paused, .idle), (.paused, .failed):
            return true
        case (.finishing, .idle), (.finishing, .failed):
            return true
        case (.failed, .idle), (.failed, .selecting):
            return true
        default:
            return false
        }
    }
}

struct RecordingStopwatch {
    private let now: () -> TimeInterval
    private var accumulated: TimeInterval = 0
    private var activeStart: TimeInterval?

    init(clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = clock
    }

    var isRunning: Bool { activeStart != nil }

    mutating func reset() {
        accumulated = 0
        activeStart = nil
    }

    mutating func start() {
        accumulated = 0
        activeStart = now()
    }

    mutating func pause() {
        guard let start = activeStart else { return }
        accumulated += max(0, now() - start)
        activeStart = nil
    }

    mutating func resume() {
        guard activeStart == nil else { return }
        activeStart = now()
    }

    @discardableResult
    mutating func stop() -> TimeInterval {
        pause()
        return accumulated
    }

    func elapsed() -> TimeInterval {
        if let start = activeStart {
            return accumulated + max(0, now() - start)
        }
        return accumulated
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let mins = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, mins, secs)
        }
        return String(format: "%02d:%02d", mins, secs)
    }
}
