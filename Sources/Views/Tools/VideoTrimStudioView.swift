import SwiftUI
import AVKit
import AVFoundation

public struct VideoTrimStudioView: View {
    @State private var videoURL: URL?
    @State private var player: AVPlayer?
    @State private var timeObserver: Any?
    @State private var loadError: String?
    @State private var totalDuration: Double = 0.0

    @State private var startTime: Double = 0.0
    @State private var endTime: Double = 0.0
    @State private var isPlaying: Bool = false

    @StateObject private var exporter = VideoExportRunner()

    /// Audio files are trimmed to M4A; everything else to MP4.
    private var isAudio: Bool { FileKind.audio.contains(videoURL?.pathExtension.lowercased() ?? "") }

    public init(videoURL: URL?) {
        _videoURL = State(initialValue: videoURL)
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Video Player (Left)
            VStack(spacing: 12) {
                if let p = player {
                    VideoPlayer(player: p)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: Color.black.opacity(0.15), radius: 10, y: 4)
                        .padding(.horizontal, 20)
                        .padding(.top, 20)

                    HStack(spacing: 16) {
                        Button {
                            togglePlay()
                        } label: {
                            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 18))
                        }
                        .buttonStyle(.plain)
                        .help(isPlaying ? "Pause" : "Play Selection")

                        Text(formatTime(startTime) + " — " + formatTime(endTime))
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .padding(.bottom, 16)
                } else if videoURL == nil || loadError != nil {
                    VideoDropPlaceholder(message: loadError) { url in
                        videoURL = url
                        setupPlayer()
                    }
                } else {
                    Text("Loading video...")
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))

            Divider()

            // Trimming Controls (Right)
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image(systemName: "timeline.selection")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.orange)
                    Text(isAudio ? "Trim Audio" : "Trim Video")
                        .font(.system(size: 15, weight: .bold))
                }

                Divider()

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Start Time")
                            .font(.system(size: 12))
                        Spacer()
                        Text(formatTime(startTime))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Slider(value: $startTime, in: 0...max(0.1, endTime - 0.5)) { _ in
                        seekPlayer(to: startTime)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("End Time")
                            .font(.system(size: 12))
                        Spacer()
                        Text(formatTime(endTime))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    Slider(value: $endTime, in: min(totalDuration, startTime + 0.5)...max(0.1, totalDuration)) { _ in
                        seekPlayer(to: endTime)
                    }
                }

                Divider()

                HStack {
                    Text("Trimmed Duration:")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    Spacer()
                    Text(formatTime(max(0, endTime - startTime)))
                        .font(.system(size: 13, weight: .bold, design: .monospaced))
                        .foregroundColor(.orange)
                }

                Spacer()

                VideoExportFooter(
                    exporter: exporter,
                    title: isAudio ? "Export Trimmed Audio" : "Export Trimmed Video",
                    disabled: totalDuration == 0 || endTime <= startTime,
                    action: exportTrimmedVideo
                )
            }
            .padding(18)
            .frame(width: 260)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 780, minHeight: 520)
        .onAppear {
            setupPlayer()
        }
        .onDisappear {
            tearDownPlayer()
        }
    }

    private func setupPlayer() {
        guard let url = videoURL else { return }
        tearDownPlayer()
        loadError = nil
        let asset = AVURLAsset(url: url)
        Task {
            let durSec = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
            guard durSec.isFinite, durSec > 0 else {
                loadError = "Could not read \(url.lastPathComponent) as a video or audio file."
                return
            }
            totalDuration = durSec
            startTime = 0.0
            endTime = durSec
            let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            // Keeps the play button in sync with the built-in controls and stops playback at the trim end.
            timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { time in
                MainActor.assumeIsolated { playerTick(time) }
            }
            player = p
        }
    }

    private func tearDownPlayer() {
        player?.pause()
        if let observer = timeObserver {
            player?.removeTimeObserver(observer)
            timeObserver = nil
        }
        player = nil
        isPlaying = false
    }

    private func playerTick(_ time: CMTime) {
        guard let p = player else { return }
        if p.rate != 0, time.seconds >= endTime {
            p.pause()
            seekPlayer(to: startTime)
        }
        isPlaying = p.rate != 0
    }

    private func togglePlay() {
        guard let p = player else { return }
        if isPlaying {
            p.pause()
            isPlaying = false
        } else {
            let now = p.currentTime().seconds
            if now < startTime || now >= endTime {
                seekPlayer(to: startTime)
            }
            p.play()
            isPlaying = true
        }
    }

    private func seekPlayer(to seconds: Double) {
        player?.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func formatTime(_ seconds: Double) -> String {
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let ms = Int((seconds.truncatingRemainder(dividingBy: 1)) * 10)
        return String(format: "%02d:%02d.%d", mins, secs, ms)
    }

    private func exportTrimmedVideo() {
        guard let sourceURL = videoURL else { return }
        guard endTime > startTime else {
            exporter.errorMessage = "End time must be after start time."
            return
        }
        player?.pause()

        let dir = sourceURL.deletingLastPathComponent()
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let audioOnly = isAudio
        let outURL = ToolRunner.uniqueURL(dir.appendingPathComponent("\(baseName)_Trimmed.\(audioOnly ? "m4a" : "mp4")"))
        let timeRange = CMTimeRange(
            start: CMTime(seconds: startTime, preferredTimescale: 600),
            end: CMTime(seconds: endTime, preferredTimescale: 600)
        )

        exporter.run(to: outURL, fileType: audioOnly ? .m4a : .mp4) {
            let asset = AVURLAsset(url: sourceURL)
            let preset = audioOnly ? AVAssetExportPresetAppleM4A : AVAssetExportPresetHighestQuality
            guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
                throw ToolRunner.error("This file can't be exported to \(audioOnly ? "M4A" : "MP4").")
            }
            session.timeRange = timeRange
            return session
        }
    }
}

// MARK: - Shared by the video trim & crop studios

/// Runs an AVAssetExportSession (MP4 by default) with progress, cancel and a readable result.
@MainActor
final class VideoExportRunner: ObservableObject {
    @Published var isExporting = false
    @Published var progress: Double = 0
    @Published var exportedURL: URL?
    @Published var errorMessage: String?
    private var session: AVAssetExportSession?

    func run(to outURL: URL, fileType: AVFileType = .mp4, makeSession: @escaping @MainActor () async throws -> AVAssetExportSession) {
        isExporting = true
        progress = 0
        exportedURL = nil
        errorMessage = nil

        Task {
            do {
                let s = try await makeSession()
                s.outputURL = outURL
                s.outputFileType = fileType
                session = s

                let poll = Task {
                    while !Task.isCancelled {
                        self.progress = Double(s.progress)
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
                await s.export()
                poll.cancel()

                switch s.status {
                case .completed:
                    exportedURL = outURL
                    SoundManager.shared.playActionComplete()
                    NSWorkspace.shared.activateFileViewerSelecting([outURL])
                case .cancelled:
                    try? FileManager.default.removeItem(at: outURL)
                default:
                    errorMessage = "Export failed: \(s.error?.localizedDescription ?? "unknown error")"
                }
            } catch {
                errorMessage = "Export failed: \(error.localizedDescription)"
            }
            session = nil
            isExporting = false
        }
    }

    func cancel() {
        session?.cancelExport()
    }
}

struct VideoExportFooter: View {
    @ObservedObject var exporter: VideoExportRunner
    let title: String
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let err = exporter.errorMessage {
                Text(err)
                    .font(.system(size: 11))
                    .foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if exporter.isExporting {
                HStack {
                    ProgressView(value: exporter.progress)
                    Button("Cancel") { exporter.cancel() }
                        .controlSize(.small)
                        .keyboardShortcut(.cancelAction)
                }
            } else if let out = exporter.exportedURL {
                Button("Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([out])
                }
                .controlSize(.small)
            }

            Button(action: action) {
                HStack {
                    if exporter.isExporting {
                        ProgressView().scaleEffect(0.7)
                    } else if exporter.exportedURL != nil {
                        Image(systemName: "checkmark.circle.fill")
                    }
                    Text(exporter.isExporting ? "Exporting..." : (exporter.exportedURL != nil ? "Saved!" : title))
                        .font(.system(size: 13, weight: .bold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(exporter.isExporting || disabled)
        }
    }
}

/// Empty state for the video studios: drop a video or pick one with Open….
struct VideoDropPlaceholder: View {
    var message: String?
    let onOpen: (URL) -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "film")
                .font(.system(size: 40))
                .foregroundColor(.secondary.opacity(0.5))

            Text(message ?? "Drop a video or audio file here")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(message == nil ? .secondary : .red)
                .multilineTextAlignment(.center)

            Button("Open File...") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.movie, .audio]
                if panel.runModal() == .OK, let url = panel.url {
                    onOpen(url)
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            Task {
                if let item = try? await provider.loadItem(forTypeIdentifier: "public.file-url"),
                   let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    onOpen(url)
                }
            }
            return true
        }
    }
}
