import AppKit
import AVFoundation
import AVKit
import SwiftUI

@MainActor final class RecordingResultPanelController {
    private var panel: ResultNSPanel?
    private var player: AVPlayer?

    func show(artifact: RecordingArtifact, on screen: NSScreen? = nil) {
        close()

        let targetScreen = screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible = targetScreen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 356
        let height: CGFloat = 324
        let origin = NSPoint(
            x: visible.maxX - width - 20,
            y: visible.minY + 20
        )
        let frame = NSRect(origin: origin, size: CGSize(width: width, height: height))

        let view = RecordingResultView(
            artifact: artifact,
            onRevealInFinder: {
                NSWorkspace.shared.activateFileViewerSelecting([artifact.url])
            },
            onCopyFile: {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.writeObjects([artifact.url as NSURL])
            },
            onTrashFile: { [weak self] in
                self?.confirmAndTrash(artifact: artifact)
            },
            onClose: { [weak self] in
                self?.close()
            }
        )

        let p = ResultNSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isReleasedWhenClosed = false
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.onClose = { [weak self] in self?.close() }

        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: frame.size)
        p.contentView = host
        p.orderFrontRegardless()
        self.panel = p
    }

    private func confirmAndTrash(artifact: RecordingArtifact) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L("移到废纸篓？")
        alert.informativeText = L("将把录屏文件「{0}」移到废纸篓。", artifact.url.lastPathComponent)
        alert.addButton(withTitle: L("移到废纸篓"))
        alert.addButton(withTitle: L("取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try FileManager.default.trashItem(at: artifact.url, resultingItemURL: nil)
            close()
        } catch {
            let errAlert = NSAlert()
            errAlert.messageText = L("删除失败")
            errAlert.informativeText = error.localizedDescription
            errAlert.runModal()
        }
    }

    func close() {
        player?.pause()
        player = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class ResultNSPanel: NSPanel {
    var onClose: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onClose?(); return }
        super.keyDown(with: event)
    }
    override func cancelOperation(_ sender: Any?) { onClose?() }
}

struct RecordingResultView: View {
    @ObservedObject var languageStore = LanguageStore.shared
    let artifact: RecordingArtifact
    let onRevealInFinder: () -> Void
    let onCopyFile: () -> Void
    let onTrashFile: () -> Void
    let onClose: () -> Void

    @State private var isPlaying = false
    @State private var copiedFeedback = false
    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Theme.accentTint)
                        .frame(width: 24, height: 24)
                    Image(systemName: "video.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(L("录屏已保存"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                    Text(artifact.url.lastPathComponent)
                        .font(Theme.Typography.mono(10, weight: .medium))
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Button(action: {
                    player?.pause()
                    onClose()
                }) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 22, height: 22)
                        .background(Theme.control)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("关闭"))
            }

            // Video preview / thumbnail (also draggable as file URL!)
            ZStack {
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .fill(Color.black.opacity(0.88))

                if isPlaying, let player {
                    InlineVideoPlayerView(player: player)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                } else {
                    if let thumb = artifact.thumbnail {
                        Image(nsImage: thumb)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous))
                    } else {
                        Image(systemName: "film")
                            .font(.system(size: 28))
                            .foregroundStyle(.white.opacity(0.5))
                    }

                    Button {
                        startPlayback()
                    } label: {
                        ZStack {
                            Circle()
                                .fill(Color.black.opacity(0.56))
                                .frame(width: 44, height: 44)
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 1))
                            Image(systemName: "play.fill")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .offset(x: 1.5)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L("播放预览"))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 174)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.md, style: .continuous)
                    .strokeBorder(Theme.borderHairline, lineWidth: 0.5)
            )
            .overlay(alignment: .bottomTrailing) {
                if !isPlaying {
                    Text(artifact.durationText)
                        .font(Theme.Typography.mono(10.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.66))
                        .clipShape(Capsule())
                        .padding(8)
                }
            }
            .onDrag {
                NSItemProvider(object: artifact.url as NSURL)
            }

            // Metadata row + Drag chip
            HStack(spacing: 8) {
                Text(artifact.resolutionText)
                    .font(Theme.Typography.mono(10.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Text("·")
                    .foregroundStyle(Theme.textTertiary)
                Text(artifact.fileSizeText)
                    .font(Theme.Typography.mono(10.5, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: "hand.draw")
                        .font(.system(size: 10))
                    Text(L("拖出文件"))
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Theme.accentTint)
                .clipShape(Capsule())
                .onDrag {
                    NSItemProvider(object: artifact.url as NSURL)
                }
                .help(L("拖拽视频文件到其他应用"))
            }

            // Action bar
            HStack(spacing: 6) {
                Button {
                    if isPlaying {
                        player?.pause()
                        isPlaying = false
                    } else {
                        startPlayback()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 10.5))
                        Text(isPlaying ? L("停止预览") : L("播放"))
                    }
                }
                .buttonStyle(GhostButtonStyle(height: 28, horizontalPadding: 9, fontSize: 11.5))

                Button {
                    onCopyFile()
                    copiedFeedback = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                        copiedFeedback = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copiedFeedback ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 10.5))
                        Text(copiedFeedback ? L("已复制") : L("复制文件"))
                    }
                }
                .buttonStyle(AccentPrimaryButtonStyle(height: 28, horizontalPadding: 10, fontSize: 11.5))

                Spacer(minLength: 2)

                Button(action: onRevealInFinder) {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5))
                }
                .buttonStyle(GhostButtonStyle(height: 28, horizontalPadding: 8))
                .help(L("在 Finder 中显示"))

                Button {
                    player?.pause()
                    isPlaying = false
                    onTrashFile()
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.danger)
                }
                .buttonStyle(GhostButtonStyle(height: 28, horizontalPadding: 8))
                .help(L("移到废纸篓"))
            }
        }
        .padding(14)
        .frame(width: 356)
        .floatingGlassChrome(cornerRadius: Theme.Radius.xl, material: .hudWindow, fallback: Theme.panel)
        .tint(Theme.accent)
        .environment(\.locale, Locale(identifier: Localization.languageCode()))
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func startPlayback() {
        let p = AVPlayer(url: artifact.url)
        player = p
        isPlaying = true
        p.play()
    }
}

private struct InlineVideoPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .floating
        v.showsFullScreenToggleButton = false
        v.player = player
        return v
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
