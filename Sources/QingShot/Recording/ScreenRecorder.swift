import AppKit
import AVFoundation
import CoreMedia
import Foundation
@preconcurrency import ScreenCaptureKit

enum RecordingTarget: Equatable {
    case area(displayID: CGDirectDisplayID, globalRect: NSRect, displayFrame: NSRect, scale: CGFloat)
    case window(windowID: CGWindowID, title: String, owner: String, initialRect: NSRect, scale: CGFloat)
    case display(displayID: CGDirectDisplayID, displayFrame: NSRect, scale: CGFloat)

    var scopeMode: RecordingScopeMode {
        switch self {
        case .area: return .area
        case .window: return .window
        case .display: return .display
        }
    }

    var globalRect: NSRect {
        switch self {
        case .area(_, let rect, _, _): return rect
        case .window(_, _, _, let rect, _): return rect
        case .display(_, let frame, _): return frame
        }
    }

    var scale: CGFloat {
        switch self {
        case .area(_, _, _, let s): return s
        case .window(_, _, _, _, let s): return s
        case .display(_, _, let s): return s
        }
    }

    var displayID: CGDirectDisplayID? {
        switch self {
        case .area(let id, _, _, _): return id
        case .display(let id, _, _): return id
        case .window: return nil
        }
    }

    func estimatedPixelSize(resolution: RecordingResolution) -> (width: Int, height: Int) {
        RecordingGeometry.pixelDimensions(
            pointSize: globalRect.size,
            scale: scale,
            resolution: resolution
        )
    }
}

enum ScreenRecorderError: LocalizedError {
    case displayNotFound
    case windowNotFound
    case streamNotRunning
    case segmentFinishTimeout

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return L("未找到目标显示器，可能已断开连接。")
        case .windowNotFound:
            return L("未找到目标窗口，可能已被关闭或最小化。")
        case .streamNotRunning:
            return L("录屏流未在运行。")
        case .segmentFinishTimeout:
            return L("等待录屏片段写入完成超时。")
        }
    }
}

@MainActor final class ScreenRecorder: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    private var stream: SCStream?
    private var streamConfiguration: SCStreamConfiguration?
    private var activeOutput: SCRecordingOutput?
    private var activeSegmentURL: URL?
    private var tempDirectory: URL?
    private var segmentIndex = 0
    private(set) var completedSegments: [URL] = []
    private(set) var resolvedFileType: AVFileType = .mp4
    private(set) var resolvedFileExtension: String = "mp4"
    private(set) var resolvedPixelSize: (width: Int, height: Int) = (0, 0)

    private var activeSettings: RecordingSettings = .defaultValue
    private var isPaused = false
    private var isStopping = false
    private var segmentContinuation: CheckedContinuation<Void, Error>?

    var onUnexpectedStop: ((Error) -> Void)?

    func start(
        target: RecordingTarget,
        settings: RecordingSettings,
        tempDirectory: URL
    ) async throws {
        self.tempDirectory = tempDirectory
        self.activeSettings = settings
        self.segmentIndex = 0
        self.completedSegments = []
        self.isPaused = false
        self.isStopping = false

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excludedApps = content.applications.filter { $0.processID == ownPID }

        let filter: SCContentFilter
        let config = SCStreamConfiguration()

        switch target {
        case .display(let displayID, let displayFrame, let fallbackScale):
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                throw ScreenRecorderError.displayNotFound
            }
            filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])
            let scale = max(1, CGFloat(filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : fallbackScale))
            let pointSize = CGSize(width: CGFloat(scDisplay.width), height: CGFloat(scDisplay.height))
            let dims = RecordingGeometry.pixelDimensions(
                pointSize: pointSize.width > 0 ? pointSize : displayFrame.size,
                scale: scale,
                resolution: settings.resolution
            )
            config.width = dims.width
            config.height = dims.height
            resolvedPixelSize = dims

        case .area(let displayID, let globalRect, let displayFrame, let fallbackScale):
            guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                throw ScreenRecorderError.displayNotFound
            }
            filter = SCContentFilter(display: scDisplay, excludingApplications: excludedApps, exceptingWindows: [])
            let scale = max(1, CGFloat(filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : fallbackScale))
            let sourceRect = RecordingGeometry.sourceRectInDisplay(globalSelection: globalRect, displayFrame: displayFrame)
            guard sourceRect.width >= 2, sourceRect.height >= 2 else {
                throw ScreenRecorderError.displayNotFound
            }
            let dims = RecordingGeometry.pixelDimensions(
                pointSize: sourceRect.size,
                scale: scale,
                resolution: settings.resolution
            )
            config.sourceRect = sourceRect
            config.width = dims.width
            config.height = dims.height
            resolvedPixelSize = dims

        case .window(let windowID, _, _, let initialRect, let fallbackScale):
            guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
                throw ScreenRecorderError.windowNotFound
            }
            filter = SCContentFilter(desktopIndependentWindow: scWindow)
            let scale = max(1, CGFloat(filter.pointPixelScale > 0 ? CGFloat(filter.pointPixelScale) : fallbackScale))
            let baseSize = (scWindow.frame.width > 0 && scWindow.frame.height > 0)
                ? scWindow.frame.size
                : (filter.contentRect.width > 0 ? filter.contentRect.size : initialRect.size)
            let dims = RecordingGeometry.pixelDimensions(
                pointSize: baseSize,
                scale: scale,
                resolution: settings.resolution
            )
            config.width = dims.width
            config.height = dims.height
            resolvedPixelSize = dims
        }

        config.captureResolution = (settings.resolution == .native) ? .best : .nominal
        config.scalesToFit = true
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(settings.frameRate.rawValue))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = settings.showsCursor
        config.showMouseClicks = settings.showMouseClicks
        config.capturesAudio = settings.capturesSystemAudio
        config.excludesCurrentProcessAudio = true
        config.captureMicrophone = settings.capturesMicrophone
        config.queueDepth = 6

        let outputConfig = makeOutputConfiguration(format: settings.format)
        let firstURL = nextSegmentURL(ext: resolvedFileExtension)
        outputConfig.outputURL = firstURL

        let output = SCRecordingOutput(configuration: outputConfig, delegate: self)
        let scStream = SCStream(filter: filter, configuration: config, delegate: self)
        self.stream = scStream
        self.streamConfiguration = config
        self.activeOutput = output
        self.activeSegmentURL = firstURL

        do {
            try scStream.addRecordingOutput(output)
            try await scStream.startCapture()
        } catch {
            self.activeOutput = nil
            self.activeSegmentURL = nil
            self.stream = nil
            self.streamConfiguration = nil
            throw error
        }
    }

    func pause() async throws {
        guard let stream, !isPaused, !isStopping else { return }
        guard let output = activeOutput else { return }
        isPaused = true
        do {
            try stream.removeRecordingOutput(output)
            try await waitForActiveSegmentFinish()
            if let url = activeSegmentURL {
                completedSegments.append(url)
            }
            activeOutput = nil
            activeSegmentURL = nil
        } catch {
            isPaused = false
            throw error
        }
    }

    func resume() async throws {
        guard let stream, isPaused, !isStopping else { return }
        let outputConfig = makeOutputConfiguration(format: activeSettings.format)
        let url = nextSegmentURL(ext: resolvedFileExtension)
        outputConfig.outputURL = url
        let output = SCRecordingOutput(configuration: outputConfig, delegate: self)
        try stream.addRecordingOutput(output)
        activeOutput = output
        activeSegmentURL = url
        isPaused = false
    }

    func setMicrophoneMuted(_ muted: Bool) async throws {
        guard let stream, let config = streamConfiguration, activeSettings.capturesMicrophone else { return }
        config.captureMicrophone = !muted
        try await stream.updateConfiguration(config)
    }

    /// Stops capture cleanly and returns all completed segment URLs.
    func stop() async -> [URL] {
        guard !isStopping else { return completedSegments }
        isStopping = true
        defer {
            stream = nil
            streamConfiguration = nil
            activeOutput = nil
            activeSegmentURL = nil
            isPaused = false
        }

        if let stream {
            if let output = activeOutput {
                do {
                    try stream.removeRecordingOutput(output)
                    try await waitForActiveSegmentFinish()
                    if let url = activeSegmentURL {
                        completedSegments.append(url)
                    }
                } catch {
                    // Fall through to stopCapture so the stream is always torn down cleanly.
                    if let url = activeSegmentURL, FileManager.default.fileExists(atPath: url.path) {
                        completedSegments.append(url)
                    }
                }
                activeOutput = nil
                activeSegmentURL = nil
            }
            try? await stream.stopCapture()
        }
        return completedSegments
    }

    func forceTeardown() {
        isStopping = true
        let cont = segmentContinuation
        segmentContinuation = nil
        cont?.resume(returning: ())
        let s = stream
        stream = nil
        streamConfiguration = nil
        activeOutput = nil
        activeSegmentURL = nil
        isPaused = false
        if let s {
            Task { try? await s.stopCapture() }
        }
    }

    private func makeOutputConfiguration(format: RecordingFormat) -> SCRecordingOutputConfiguration {
        let cfg = SCRecordingOutputConfiguration()
        let availableTypes = cfg.availableOutputFileTypes
        let availableCodecs = cfg.availableVideoCodecTypes

        if availableTypes.contains(format.avFileType) && availableCodecs.contains(format.avCodecType) {
            cfg.outputFileType = format.avFileType
            cfg.videoCodecType = format.avCodecType
            resolvedFileType = format.avFileType
            resolvedFileExtension = format.fileExtension
        } else {
            let fallbackType: AVFileType = availableTypes.contains(.mp4) ? .mp4 : (availableTypes.first ?? .mp4)
            let fallbackCodec: AVVideoCodecType = availableCodecs.contains(.h264) ? .h264 : (availableCodecs.first ?? .h264)
            cfg.outputFileType = fallbackType
            cfg.videoCodecType = fallbackCodec
            resolvedFileType = fallbackType
            resolvedFileExtension = (fallbackType == .mov) ? "mov" : "mp4"
        }
        return cfg
    }

    private func nextSegmentURL(ext: String) -> URL {
        segmentIndex += 1
        let dir = tempDirectory ?? FileManager.default.temporaryDirectory
        return dir.appendingPathComponent("seg-\(segmentIndex).\(ext)")
    }

    private func waitForActiveSegmentFinish(timeoutSeconds: Double = 8.0) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.segmentContinuation = cont
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                guard let self, let pending = self.segmentContinuation else { return }
                self.segmentContinuation = nil
                pending.resume(throwing: ScreenRecorderError.segmentFinishTimeout)
            }
        }
    }

    // MARK: - SCRecordingOutputDelegate & SCStreamDelegate

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in
            if let cont = self.segmentContinuation {
                self.segmentContinuation = nil
                cont.resume(returning: ())
            }
        }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in
            if let cont = self.segmentContinuation {
                self.segmentContinuation = nil
                cont.resume(throwing: error)
            } else if !self.isStopping {
                if let url = self.activeSegmentURL, FileManager.default.fileExists(atPath: url.path) {
                    self.completedSegments.append(url)
                }
                self.activeOutput = nil
                self.activeSegmentURL = nil
                self.onUnexpectedStop?(error)
            }
        }
    }

    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in
            if let cont = self.segmentContinuation {
                self.segmentContinuation = nil
                cont.resume(throwing: error)
            } else if !self.isStopping {
                if let url = self.activeSegmentURL, FileManager.default.fileExists(atPath: url.path) {
                    self.completedSegments.append(url)
                }
                self.activeOutput = nil
                self.activeSegmentURL = nil
                self.onUnexpectedStop?(error)
            }
        }
    }
}
