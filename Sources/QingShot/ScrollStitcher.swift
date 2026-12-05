import AppKit
import CoreGraphics
import ScreenCaptureKit
import SwiftUI

enum ScrollOverlapResult: Equatable {
    case unchanged
    case matched(shift: Int, topFixed: Int, bottomFixed: Int, mad: Double)
    case noMatch
}

enum ScrollStitchEngine {
    static let maxHeight = 32_000
    static let maxPixels = 100_000_000

    private struct RowBuffer {
        let width: Int
        let height: Int
        let cols: Int
        // Flattened [height * cols] 8-bit luminance values sampled evenly across width
        let luma: [UInt8]
        let rowMean: [Double]

        init?(cgImage: CGImage, maxSampleCols: Int = 64) {
            let w = cgImage.width
            let h = cgImage.height
            guard w >= 4, h >= 8 else { return nil }
            let sampleCols = min(w, max(16, maxSampleCols))
            let bytesPerRow = sampleCols * 4
            var rgba = [UInt8](repeating: 0, count: h * bytesPerRow)
            let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: &rgba,
                width: sampleCols,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleCols, height: h))

            var luma = [UInt8](repeating: 0, count: h * sampleCols)
            var means = [Double](repeating: 0, count: h)
            for y in 0..<h {
                var sum = 0
                let rowBase = y * sampleCols
                let rgbaBase = y * bytesPerRow
                for x in 0..<sampleCols {
                    let i = rgbaBase + x * 4
                    // Rec. 709 integer luma approximation
                    let v = (Int(rgba[i]) * 54 + Int(rgba[i + 1]) * 183 + Int(rgba[i + 2]) * 19) >> 8
                    luma[rowBase + x] = UInt8(clamping: v)
                    sum += v
                }
                means[y] = Double(sum) / Double(sampleCols)
            }
            self.width = w
            self.height = h
            self.cols = sampleCols
            self.luma = luma
            self.rowMean = means
        }

        func rowMAD(y: Int, other: RowBuffer, otherY: Int) -> Double {
            let aBase = y * cols
            let bBase = otherY * other.cols
            var sum = 0
            for x in 0..<cols {
                sum += abs(Int(luma[aBase + x]) - Int(other.luma[bBase + x]))
            }
            return Double(sum) / Double(cols)
        }
    }

    /// Pure function: detects downward vertical scroll shift (in pixels) between two consecutive same-size frames.
    /// When `ignoreFixedMargins` is true, dynamically detects static sticky headers/footers at top/bottom edges
    /// and excludes them from overlap matching so fixed bars do not fool stitching.
    static func detectOverlap(
        previous: CGImage,
        next: CGImage,
        ignoreFixedMargins: Bool = true
    ) -> ScrollOverlapResult {
        guard previous.width == next.width, previous.height == next.height else { return .noMatch }
        guard let a = RowBuffer(cgImage: previous), let b = RowBuffer(cgImage: next) else { return .noMatch }
        let h = a.height
        guard h >= 32 else { return .noMatch }

        // 1. Check whether the scrollable middle content is unchanged (no scroll happened)
        let midStart = h / 6
        let midEnd = h - h / 6
        var unchangedSum = 0.0
        var unchangedCount = 0
        var y = midStart
        while y < midEnd {
            unchangedSum += a.rowMAD(y: y, other: b, otherY: y)
            unchangedCount += 1
            y += 2
        }
        if unchangedCount > 0 && (unchangedSum / Double(unchangedCount)) < 1.5 {
            return .unchanged
        }

        // 2. Dynamically detect fixed sticky top/bottom chrome if enabled
        var topFixed = 0
        var bottomFixed = 0
        if ignoreFixedMargins {
            let maxFixed = min(h / 4, 240)
            while topFixed < maxFixed && a.rowMAD(y: topFixed, other: b, otherY: topFixed) < 2.5 {
                topFixed += 1
            }
            while bottomFixed < maxFixed && a.rowMAD(y: h - 1 - bottomFixed, other: b, otherY: h - 1 - bottomFixed) < 2.5 {
                bottomFixed += 1
            }
            // Only treat as sticky chrome if there's at least 4px of static edge and enough scrollable area remains
            if topFixed < 4 { topFixed = 0 }
            if bottomFixed < 4 { bottomFixed = 0 }
            if h - topFixed - bottomFixed < 48 {
                topFixed = 0
                bottomFixed = 0
            }
        }

        let scrollH = h - topFixed - bottomFixed
        let minShift = max(4, min(12, scrollH / 40))
        let minOverlap = max(24, min(120, scrollH / 6))
        let maxShift = scrollH - minOverlap
        guard maxShift >= minShift else { return .noMatch }

        // Helper to evaluate a candidate downward scroll shift
        func score(shift: Int, rowStride: Int) -> (mad: Double, ncc: Double) {
            let overlap = scrollH - shift
            let step = max(1, rowStride)
            var absDiffSum = 0.0
            var count = 0
            var sumA = 0.0, sumB = 0.0
            var sumAA = 0.0, sumBB = 0.0, sumAB = 0.0

            var k = 0
            while k < overlap {
                let py = topFixed + shift + k
                let ny = topFixed + k
                let aBase = py * a.cols
                let bBase = ny * b.cols
                for x in 0..<a.cols {
                    let va = Double(a.luma[aBase + x])
                    let vb = Double(b.luma[bBase + x])
                    absDiffSum += abs(va - vb)
                    sumA += va
                    sumB += vb
                    sumAA += va * va
                    sumBB += vb * vb
                    sumAB += va * vb
                }
                count += a.cols
                k += step
            }
            guard count > 0 else { return (255, -1) }
            let n = Double(count)
            let mad = absDiffSum / n
            let num = n * sumAB - sumA * sumB
            let denA = max(0, n * sumAA - sumA * sumA)
            let denB = max(0, n * sumBB - sumB * sumB)
            let den = sqrt(denA * denB)
            let ncc = den > 1e-6 ? (num / den) : (mad < 3.0 ? 1.0 : 0.0)
            return (mad, ncc)
        }

        // 3. Coarse pass (step 4 shifts, row stride 4)
        var coarseCandidates: [(shift: Int, mad: Double)] = []
        var s = minShift
        while s <= maxShift {
            let overlap = scrollH - s
            let stride = max(2, overlap / 32)
            let res = score(shift: s, rowStride: stride)
            coarseCandidates.append((s, res.mad))
            s += 4
        }
        coarseCandidates.sort { $0.mad < $1.mad }

        // 4. Fine refinement around top 6 coarse candidates
        var tested = Set<Int>()
        var bestShift = -1
        var bestMAD = Double.greatestFiniteMagnitude
        var bestNCC = -1.0

        for cand in coarseCandidates.prefix(6) {
            let lo = max(minShift, cand.shift - 4)
            let hi = min(maxShift, cand.shift + 4)
            for candidateShift in lo...hi where !tested.contains(candidateShift) {
                tested.insert(candidateShift)
                let overlap = scrollH - candidateShift
                let stride = max(1, overlap / 64)
                let res = score(shift: candidateShift, rowStride: stride)
                if res.mad < bestMAD {
                    bestMAD = res.mad
                    bestNCC = res.ncc
                    bestShift = candidateShift
                }
            }
        }

        guard bestShift >= minShift else { return .noMatch }
        if bestMAD < 14.0 && (bestNCC >= 0.82 || bestMAD < 3.5) {
            return .matched(shift: bestShift, topFixed: topFixed, bottomFixed: bottomFixed, mad: bestMAD)
        }
        return .noMatch
    }

    /// Pure function: appends the newly revealed vertical slice of `next` onto `accumulated`,
    /// replacing the trailing `previousBottomFixed` footer with `next`'s latest `bottomFixed` footer.
    static func appendSlice(
        accumulated: CGImage,
        previousBottomFixed: Int,
        next: CGImage,
        shift: Int,
        bottomFixed: Int
    ) -> CGImage? {
        guard accumulated.width == next.width, shift > 0 else { return nil }
        let w = accumulated.width
        let keepTopH = max(0, accumulated.height - max(0, previousBottomFixed))
        let footerH = max(0, min(bottomFixed, next.height - shift))
        let sliceY = next.height - footerH - shift
        guard sliceY >= 0, keepTopH > 0 else { return nil }

        let newH = keepTopH + shift + footerH
        guard newH <= maxHeight, w * newH <= maxPixels else { return nil }

        let colorSpace = accumulated.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: newH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // CGImage.cropping uses top-left origin; CGContext.draw uses bottom-left origin.
        if let topPart = accumulated.cropping(to: CGRect(x: 0, y: 0, width: w, height: keepTopH)) {
            ctx.draw(topPart, in: CGRect(x: 0, y: newH - keepTopH, width: w, height: keepTopH))
        }
        if let newSlice = next.cropping(to: CGRect(x: 0, y: sliceY, width: w, height: shift)) {
            ctx.draw(newSlice, in: CGRect(x: 0, y: footerH, width: w, height: shift))
        }
        if footerH > 0, let footerPart = next.cropping(to: CGRect(x: 0, y: next.height - footerH, width: w, height: footerH)) {
            ctx.draw(footerPart, in: CGRect(x: 0, y: 0, width: w, height: footerH))
        }

        return ctx.makeImage()
    }

    /// Pure helper: progressively stitches a sequence of scroll frames into one tall CGImage.
    static func stitchSequence(
        _ frames: [CGImage],
        ignoreFixedMargins: Bool = true
    ) -> (image: CGImage, stitchedCount: Int)? {
        guard let first = frames.first else { return nil }
        var accumulated = first
        var lastFrame = first
        var lastBottomFixed = 0
        var count = 1
        for next in frames.dropFirst() {
            switch detectOverlap(previous: lastFrame, next: next, ignoreFixedMargins: ignoreFixedMargins) {
            case .matched(let shift, _, let bottomFixed, _):
                let prevBottomToStrip = count == 1 ? bottomFixed : lastBottomFixed
                if let merged = appendSlice(
                    accumulated: accumulated,
                    previousBottomFixed: prevBottomToStrip,
                    next: next,
                    shift: shift,
                    bottomFixed: bottomFixed
                ) {
                    accumulated = merged
                    lastFrame = next
                    lastBottomFixed = bottomFixed
                    count += 1
                }
            case .unchanged, .noMatch:
                continue
            }
        }
        return (accumulated, count)
    }
}

// MARK: - Live Scrolling Capture Session UI & Controller

@MainActor final class ScrollStitchState: ObservableObject {
    @Published var isCapturing = false
    @Published var ignoreFixedMargins = true
    @Published var pixelWidth: Int
    @Published var pixelHeight: Int
    @Published var frameCount: Int = 1
    @Published var hintText: String = L("点击「开始」后向下滚动页面")

    init(pixelWidth: Int, pixelHeight: Int) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }
}

final class ScrollStitchControlPanel: NSPanel {
    var onCancel: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() } else { super.keyDown(with: event) }
    }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

private final class ScrollStitchBorderView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.clear.setFill()
        bounds.fill()
        let borderRect = bounds.insetBy(dx: 1.5, dy: 1.5)
        let halo = NSBezierPath(roundedRect: borderRect, xRadius: 4, yRadius: 4)
        NSColor.black.withAlphaComponent(0.42).setStroke()
        halo.lineWidth = 3.5
        halo.stroke()

        let path = NSBezierPath(roundedRect: borderRect, xRadius: 4, yRadius: 4)
        NSColor(hex: 0x34D1B2).setStroke()
        path.lineWidth = 2
        path.stroke()
    }
}

@MainActor final class ScrollStitchSession {
    private let selectionRect: NSRect
    private let onComplete: (NSImage?) -> Void
    private let state: ScrollStitchState

    private var borderWindow: NSWindow?
    private var controlPanel: ScrollStitchControlPanel?
    private var keyMonitor: Any?
    private var captureTask: Task<Void, Never>?

    private var scFilter: SCContentFilter?
    private var scConfig: SCStreamConfiguration?

    private var accumulated: CGImage?
    private var lastFrame: CGImage?
    private var lastBottomFixed: Int = 0
    private var finished = false

    init(selectionRect: NSRect, initialImage: NSImage?, onComplete: @escaping (NSImage?) -> Void) {
        self.selectionRect = selectionRect
        self.onComplete = onComplete
        let initialCG = initialImage?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        self.accumulated = initialCG
        self.lastFrame = initialCG
        let screenScale = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: selectionRect.midX, y: selectionRect.midY)) })?.backingScaleFactor ?? 2
        let w = initialCG?.width ?? Int((selectionRect.width * screenScale).rounded())
        let h = initialCG?.height ?? Int((selectionRect.height * screenScale).rounded())
        self.state = ScrollStitchState(pixelWidth: w, pixelHeight: h)
    }

    func start() {
        showBorderOverlay()
        showControlPanel()
        installEscapeMonitor()
        Task { [weak self] in
            await self?.prepareCaptureFilter()
        }
    }

    func cancel() {
        finish(with: nil)
    }

    private func prepareCaptureFilter() async {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let center = NSPoint(x: selectionRect.midX, y: selectionRect.midY)
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main,
                  let displayID = screen.displayID,
                  let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
                state.hintText = L("无法获取显示器信息")
                return
            }
            let ownPID = ProcessInfo.processInfo.processIdentifier
            let excluded = content.applications.filter { $0.processID == ownPID }
            let filter = SCContentFilter(display: scDisplay, excludingApplications: excluded, exceptingWindows: [])

            let clipped = selectionRect.intersection(screen.frame)
            let localRect = CGRect(
                x: clipped.minX - screen.frame.minX,
                y: screen.frame.maxY - clipped.maxY,
                width: max(1, clipped.width),
                height: max(1, clipped.height)
            )
            let pixelScale = max(1, CGFloat(filter.pointPixelScale))
            let config = SCStreamConfiguration()
            config.sourceRect = localRect
            config.width = max(1, Int((localRect.width * pixelScale).rounded()))
            config.height = max(1, Int((localRect.height * pixelScale).rounded()))
            config.captureResolution = .best
            config.showsCursor = false

            self.scFilter = filter
            self.scConfig = config
        } catch {
            state.hintText = L("截图失败，请检查屏幕录制权限")
        }
    }

    private func toggleCapture() {
        if state.isCapturing {
            pauseCapture()
        } else {
            beginCaptureLoop()
        }
    }

    private func pauseCapture() {
        state.isCapturing = false
        captureTask?.cancel()
        captureTask = nil
        state.hintText = L("已暂停 · 点击继续或完成")
    }

    private func beginCaptureLoop() {
        guard !finished else { return }
        state.isCapturing = true
        state.hintText = L("请缓慢向下滚动页面…")
        captureTask?.cancel()
        captureTask = Task { [weak self] in
            guard let self else { return }
            if self.scFilter == nil {
                await self.prepareCaptureFilter()
            }
            while !Task.isCancelled && self.state.isCapturing && !self.finished {
                await self.captureAndStitchTick()
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
    }

    private func captureAndStitchTick() async {
        guard let filter = scFilter, let config = scConfig else { return }
        guard let nextCG = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
            return
        }
        guard !finished else { return }
        if accumulated == nil || lastFrame == nil {
            accumulated = nextCG
            lastFrame = nextCG
            lastBottomFixed = 0
            state.pixelWidth = nextCG.width
            state.pixelHeight = nextCG.height
            state.frameCount = 1
            return
        }

        let prev = lastFrame!
        let acc = accumulated!
        let prevBottom = lastBottomFixed
        let isFirstAppend = state.frameCount == 1
        let ignoreFixed = state.ignoreFixedMargins

        let outcome: (ScrollOverlapResult, CGImage?) = await Task.detached(priority: .userInitiated) {
            let result = ScrollStitchEngine.detectOverlap(previous: prev, next: nextCG, ignoreFixedMargins: ignoreFixed)
            if case .matched(let shift, _, let bottomFixed, _) = result {
                let stripBottom = isFirstAppend ? bottomFixed : prevBottom
                let merged = ScrollStitchEngine.appendSlice(
                    accumulated: acc,
                    previousBottomFixed: stripBottom,
                    next: nextCG,
                    shift: shift,
                    bottomFixed: bottomFixed
                )
                return (result, merged)
            }
            return (result, nil)
        }.value

        guard !finished else { return }
        switch outcome.0 {
        case .matched(_, _, let bottomFixed, _):
            if let merged = outcome.1 {
                accumulated = merged
                lastFrame = nextCG
                lastBottomFixed = bottomFixed
                state.pixelWidth = merged.width
                state.pixelHeight = merged.height
                state.frameCount += 1
                state.hintText = L("正在自动拼接 · 继续向下滚动")
            } else {
                state.hintText = L("已达最大高度限制，请点击完成")
                pauseCapture()
            }
        case .unchanged:
            break
        case .noMatch:
            state.hintText = L("滚动过快未匹配，请稍回调再慢速滚动")
        }
    }

    private func completeStitch() {
        guard !finished else { return }
        state.isCapturing = false
        captureTask?.cancel()
        captureTask = nil

        Task { [weak self] in
            guard let self else { return }
            if self.scFilter != nil {
                await self.captureAndStitchTick()
            }
            guard !self.finished else { return }
            let finalImage = self.accumulated.map { NSImage(pixelImage: $0) }
            self.finish(with: finalImage)
        }
    }

    private func finish(with image: NSImage?) {
        guard !finished else { return }
        finished = true
        state.isCapturing = false
        captureTask?.cancel()
        captureTask = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        borderWindow?.orderOut(nil); borderWindow = nil
        controlPanel?.orderOut(nil); controlPanel = nil
        onComplete(image)
    }

    private func showBorderOverlay() {
        // Draw 3pt outside selectionRect so the border frames the capture region cleanly
        let frame = selectionRect.insetBy(dx: -3, dy: -3)
        let win = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        win.contentView = ScrollStitchBorderView(frame: NSRect(origin: .zero, size: frame.size))
        win.orderFrontRegardless()
        borderWindow = win
    }

    private func showControlPanel() {
        let size = CGSize(width: 560, height: 46)
        let view = ScrollStitchHUDView(
            state: state,
            onToggle: { [weak self] in self?.toggleCapture() },
            onFinish: { [weak self] in self?.completeStitch() },
            onCancel: { [weak self] in self?.cancel() }
        )
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)

        let panel = ScrollStitchControlPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = host
        panel.onCancel = { [weak self] in self?.cancel() }

        let center = NSPoint(x: selectionRect.midX, y: selectionRect.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? NSScreen.main
        let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = InlineToolbarLayout.frame(selection: selectionRect, size: size, screen: screenFrame, gap: 12)
        panel.setFrame(frame, display: true)
        panel.orderFrontRegardless()
        controlPanel = panel
    }

    private func installEscapeMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 53 else { return event }
            self.cancel()
            return nil
        }
    }
}

private struct ScrollStitchHUDView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    @ObservedObject var state: ScrollStitchState
    let onToggle: () -> Void
    let onFinish: () -> Void
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(state.isCapturing ? Theme.accent : Theme.warning)
                .frame(width: 8, height: 8)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: "\(state.pixelWidth) × \(state.pixelHeight) px")
                        .font(Theme.Typography.mono(11.5, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    Text("·")
                        .foregroundStyle(Theme.textTertiary)
                    Text(L("{0} 帧", "\(state.frameCount)"))
                        .font(Theme.Typography.mono(11, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
                Text(state.hintText)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Toggle(L("忽略固定栏"), isOn: $state.ignoreFixedMargins)
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .foregroundStyle(Theme.textSecondary)
                .fixedSize()

            ToolbarDivider(height: 18, horizontalPadding: 2)

            Button(action: onToggle) {
                HStack(spacing: 4) {
                    Image(systemName: state.isCapturing ? "pause.fill" : "play.fill")
                        .font(.system(size: 10.5))
                    Text(state.isCapturing ? L("暂停") : L("开始"))
                }
            }
            .buttonStyle(GhostButtonStyle(height: 28, horizontalPadding: 10))

            ToolbarIconButton(icon: "xmark", tooltip: L("取消"), size: 28, iconSize: 12, action: onCancel)

            Button(action: onFinish) {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    Text(L("完成"))
                }
            }
            .buttonStyle(AccentPrimaryButtonStyle(height: 28, horizontalPadding: 11))
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .floatingGlassChrome(cornerRadius: Theme.Radius.lg, material: .hudWindow, fallback: Theme.toolbar)
        .tint(Theme.accent)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
    }
}
