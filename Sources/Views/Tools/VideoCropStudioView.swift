import SwiftUI
import AVKit
import AVFoundation

public enum VideoCropRatio: String, CaseIterable, Identifiable {
    case square = "1:1 Square"
    case vertical = "9:16 Vertical (Reel / TikTok)"
    case widescreen = "16:9 Landscape"

    public var id: String { rawValue }

    public var targetAspect: CGFloat {
        switch self {
        case .square: return 1.0
        case .vertical: return 9.0 / 16.0
        case .widescreen: return 16.0 / 9.0
        }
    }
}

public struct VideoCropStudioView: View {
    @State private var videoURL: URL?
    @State private var player: AVPlayer?
    @State private var selectedRatio: VideoCropRatio = .square

    @StateObject private var exporter = VideoExportRunner()

    public init(videoURL: URL?) {
        _videoURL = State(initialValue: videoURL)
    }

    public var body: some View {
        HStack(spacing: 0) {
            // Player Preview (Left)
            VStack {
                if let p = player {
                    VideoPlayer(player: p)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .shadow(color: Color.black.opacity(0.15), radius: 10, y: 4)
                        .padding(24)
                } else {
                    VideoDropPlaceholder { url in
                        videoURL = url
                        loadPlayer()
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.6))

            Divider()

            // Controls (Right)
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image(systemName: "crop")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.orange)
                    Text("Crop Video")
                        .font(.system(size: 15, weight: .bold))
                }

                Divider()

                VStack(alignment: .leading, spacing: 8) {
                    Text("Select Aspect Ratio")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)

                    ForEach(VideoCropRatio.allCases) { r in
                        Button {
                            selectedRatio = r
                        } label: {
                            HStack {
                                Text(r.rawValue)
                                    .font(.system(size: 12))
                                Spacer()
                                if selectedRatio == r {
                                    Image(systemName: "checkmark")
                                        .foregroundColor(.orange)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(selectedRatio == r ? Color.orange.opacity(0.15) : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Text("Crops from the center of the frame.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)

                Spacer()

                VideoExportFooter(
                    exporter: exporter,
                    title: "Crop & Export Video",
                    disabled: videoURL == nil,
                    action: exportCroppedVideo
                )
            }
            .padding(18)
            .frame(width: 260)
            .background(Color(nsColor: .controlBackgroundColor))
        }
        .frame(minWidth: 780, minHeight: 520)
        .onAppear {
            loadPlayer()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    private func loadPlayer() {
        player?.pause()
        if let u = videoURL {
            self.player = AVPlayer(url: u)
        }
    }

    private func exportCroppedVideo() {
        guard let sourceURL = videoURL else { return }
        player?.pause()

        let dir = sourceURL.deletingLastPathComponent()
        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let outURL = ToolRunner.uniqueURL(dir.appendingPathComponent("\(baseName)_Cropped.mp4"))
        let targetAspect = selectedRatio.targetAspect

        exporter.run(to: outURL) {
            let asset = AVURLAsset(url: sourceURL)
            guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                throw ToolRunner.error("No video track found in \(sourceURL.lastPathComponent).")
            }
            let (naturalSize, preferredTransform, fps) = try await videoTrack.load(.naturalSize, .preferredTransform, .nominalFrameRate)
            let duration = try await asset.load(.duration)

            // Frame as displayed: rotated iPhone videos store landscape pixels plus a 90° transform.
            let displayRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
            var cropW = displayRect.width
            var cropH = displayRect.height
            if cropW / cropH > targetAspect {
                cropW = cropH * targetAspect
            } else {
                cropH = cropW / targetAspect
            }
            // H.264/HEVC encoders need even dimensions.
            cropW = floor(cropW / 2) * 2
            cropH = floor(cropH / 2) * 2

            let composition = AVMutableComposition()
            let timeRange = CMTimeRange(start: .zero, duration: duration)
            guard let compTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                throw ToolRunner.error("Could not prepare the video track.")
            }
            try compTrack.insertTimeRange(timeRange, of: videoTrack, at: .zero)

            if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first,
               let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                try compAudio.insertTimeRange(timeRange, of: audioTrack, at: .zero)
            }

            let videoComp = AVMutableVideoComposition()
            videoComp.renderSize = CGSize(width: cropW, height: cropH)
            videoComp.frameDuration = CMTime(value: 1, timescale: fps > 0 ? CMTimeScale(fps.rounded()) : 30)

            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = timeRange

            // Rotate upright, move to the origin, then center the crop window.
            let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compTrack)
            let transform = preferredTransform.concatenating(CGAffineTransform(
                translationX: -displayRect.minX - (displayRect.width - cropW) / 2,
                y: -displayRect.minY - (displayRect.height - cropH) / 2
            ))
            layerInstruction.setTransform(transform, at: .zero)
            instruction.layerInstructions = [layerInstruction]
            videoComp.instructions = [instruction]

            guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
                throw ToolRunner.error("This video can't be exported to MP4.")
            }
            session.videoComposition = videoComp
            return session
        }
    }
}
