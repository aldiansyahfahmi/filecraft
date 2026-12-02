import AppKit
import AVFoundation
import CoreGraphics
import UniformTypeIdentifiers

public enum AudioVideoProcessor {

    // MARK: - Mute Video (Remove Audio Track)
    /// Stream copy without audio: no re-encode, keeps rotation and every video/subtitle track.
    public static func muteVideo(inputURL: URL, outputURL: URL) async throws {
        try ToolRunner.ffmpeg(input: inputURL, output: ToolRunner.uniqueURL(outputURL), ["-map", "0:v", "-map", "0:s?", "-c", "copy"])
    }

    // MARK: - Video Snapshot (Extract Frame as Image)
    /// Writes a PNG frame. For audio-only input it writes a waveform picture instead.
    public static func extractSnapshot(inputURL: URL, outputURL: URL) async throws {
        let outputURL = ToolRunner.uniqueURL(outputURL)
        let asset = AVURLAsset(url: inputURL)
        let hasVideo = !((try? await asset.loadTracks(withMediaType: .video)) ?? []).isEmpty
        guard hasVideo else {
            try ToolRunner.ffmpeg(input: inputURL, output: outputURL,
                                  ["-filter_complex", "showwavespic=s=1600x400:colors=0xFF8C00", "-frames:v", "1"])
            return
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let seconds = CMTimeGetSeconds(try await asset.load(.duration))
        let time = CMTime(seconds: min(1.0, seconds.isFinite ? seconds / 2 : 0), preferredTimescale: 600)
        let cgImage = try await generator.image(at: time).image

        guard let destination = CGImageDestinationCreateWithURL(outputURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw NSError(domain: "AudioVideoProcessor", code: 4, userInfo: [NSLocalizedDescriptionKey: "Failed to create snapshot destination"])
        }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw NSError(domain: "AudioVideoProcessor", code: 5, userInfo: [NSLocalizedDescriptionKey: "Failed to finalize snapshot"])
        }
    }

    // MARK: - Extract Audio from Video / Convert Audio
    /// Codec follows `outputURL`'s extension (mp3, m4a, wav, aiff, flac…).
    public static func extractAudio(inputURL: URL, outputURL: URL) async throws {
        try transcode(inputURL: inputURL, outputURL: ToolRunner.uniqueURL(outputURL))
    }

    // MARK: - Compress Video
    public static func compressVideo(inputURL: URL, outputURL: URL) async throws {
        try compressMedia(inputURL: inputURL, outputURL: ToolRunner.uniqueURL(outputURL))
    }

    // MARK: - Change Video Speed (2x Speed)
    public static func changeVideoSpeed(inputURL: URL, outputURL: URL, rate: Float = 2.0) async throws {
        let asset = AVURLAsset(url: inputURL)
        let composition = AVMutableComposition()

        let duration = try await asset.load(.duration)
        let timeRange = CMTimeRange(start: .zero, duration: duration)
        let scaledDuration = CMTimeMultiplyByFloat64(duration, multiplier: 1.0 / Float64(rate))

        if let videoTrack = try await asset.loadTracks(withMediaType: .video).first {
            let compTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
            try compTrack?.insertTimeRange(timeRange, of: videoTrack, at: .zero)
            compTrack?.scaleTimeRange(timeRange, toDuration: scaledDuration)
            compTrack?.preferredTransform = try await videoTrack.load(.preferredTransform)
        }

        if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first {
            let compTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
            try compTrack?.insertTimeRange(timeRange, of: audioTrack, at: .zero)
            compTrack?.scaleTimeRange(timeRange, toDuration: scaledDuration)
        }

        guard let exportSession = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "AudioVideoProcessor", code: 10, userInfo: [NSLocalizedDescriptionKey: "Failed to create speed export session"])
        }

        exportSession.outputURL = ToolRunner.uniqueURL(outputURL)
        exportSession.outputFileType = .mp4
        exportSession.audioTimePitchAlgorithm = .spectral // keep voice pitch natural
        await exportSession.export()

        if exportSession.status != .completed {
            throw exportSession.error ?? NSError(domain: "AudioVideoProcessor", code: 11, userInfo: [NSLocalizedDescriptionKey: "Speed change export failed"])
        }
    }

    // MARK: - Join Multiple Videos Sequentially
    // ponytail: clips are laid end to end at the first clip's size/orientation; mixed sizes need an AVVideoComposition.
    public static func joinVideos(inputURLs: [URL], outputURL: URL) async throws {
        guard inputURLs.count > 1 else {
            throw NSError(domain: "AudioVideoProcessor", code: 12, userInfo: [NSLocalizedDescriptionKey: "Select at least two videos to join"])
        }
        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "AudioVideoProcessor", code: 12, userInfo: [NSLocalizedDescriptionKey: "Failed to create composition tracks"])
        }

        var currentTime = CMTime.zero
        for (index, url) in inputURLs.enumerated() {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration)
            let timeRange = CMTimeRange(start: .zero, duration: duration)

            guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
                throw NSError(domain: "AudioVideoProcessor", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track in \(url.lastPathComponent)"])
            }
            try compVideo.insertTimeRange(timeRange, of: videoTrack, at: currentTime)
            if index == 0 {
                compVideo.preferredTransform = try await videoTrack.load(.preferredTransform)
            }
            if let audioTrack = try await asset.loadTracks(withMediaType: .audio).first {
                try compAudio.insertTimeRange(timeRange, of: audioTrack, at: currentTime)
            }
            currentTime = CMTimeAdd(currentTime, duration)
        }
        if compAudio.segments.isEmpty {
            composition.removeTrack(compAudio)
        }

        guard let exportSession = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw NSError(domain: "AudioVideoProcessor", code: 12, userInfo: [NSLocalizedDescriptionKey: "Failed to create join export session"])
        }

        exportSession.outputURL = ToolRunner.uniqueURL(outputURL)
        exportSession.outputFileType = .mp4
        await exportSession.export()

        if exportSession.status != .completed {
            throw exportSession.error ?? NSError(domain: "AudioVideoProcessor", code: 13, userInfo: [NSLocalizedDescriptionKey: "Join videos export failed"])
        }
    }

    // MARK: - Split Video into Halves
    public static func splitVideo(inputURL: URL, outputURL1: URL, outputURL2: URL) async throws {
        let asset = AVURLAsset(url: inputURL)
        let duration = try await asset.load(.duration)
        let totalSeconds = CMTimeGetSeconds(duration)
        guard totalSeconds > 1.0 else {
            throw NSError(domain: "AudioVideoProcessor", code: 18, userInfo: [NSLocalizedDescriptionKey: "Video is too short to split"])
        }

        let halfTime = CMTime(seconds: totalSeconds / 2.0, preferredTimescale: 600)
        let ranges = [
            (CMTimeRange(start: .zero, duration: halfTime), outputURL1),
            (CMTimeRange(start: halfTime, duration: CMTimeSubtract(duration, halfTime)), outputURL2)
        ]

        for (range, url) in ranges {
            guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
                throw NSError(domain: "AudioVideoProcessor", code: 19, userInfo: [NSLocalizedDescriptionKey: "Failed to create split export session"])
            }
            export.outputURL = ToolRunner.uniqueURL(url)
            export.outputFileType = .mp4
            export.timeRange = range
            await export.export()
            if export.status != .completed {
                throw export.error ?? NSError(domain: "AudioVideoProcessor", code: 20, userInfo: [NSLocalizedDescriptionKey: "Split export failed"])
            }
        }
    }

    // MARK: - Normalize Audio Loudness
    /// EBU R128 loudness normalization to -16 LUFS; codec follows `outputURL`'s extension.
    public static func normalizeAudio(inputURL: URL, outputURL: URL) async throws {
        let out = ToolRunner.uniqueURL(outputURL)
        try ToolRunner.ffmpeg(input: inputURL, output: out,
                              ["-vn", "-af", "loudnorm=I=-16:TP=-1.5:LRA=11", "-ar", "48000"] + audioCodecArgs(for: out))
    }

    // MARK: - Convert Audio to Mono
    public static func convertAudioToMono(inputURL: URL, outputURL: URL) async throws {
        let out = ToolRunner.uniqueURL(outputURL)
        try ToolRunner.ffmpeg(input: inputURL, output: out, ["-vn", "-ac", "1"] + audioCodecArgs(for: out))
    }

    // MARK: - Audio Visualizer (Audio → Video)
    /// Renders an animated waveform video (H.264 + AAC) for the audio file.
    public static func visualizeAudio(inputURL: URL, outputURL: URL) async throws {
        let out = ToolRunner.uniqueURL(outputURL)
        try ToolRunner.ffmpeg(input: inputURL, output: out, [
            "-filter_complex", "[0:a]showwaves=s=1280x720:mode=cline:colors=0xFF8C00,format=yuv420p[v]",
            "-map", "[v]", "-map", "0:a", "-shortest"
        ] + videoCodecArgs(for: out, quality: 60) + audioCodecArgs(for: out))
    }

    // MARK: - ffmpeg helpers (synchronous; callers must be off the main thread)

    /// Any audio/video → container implied by `outputURL` (mp4, mov, gif, mp3, m4a, wav, aiff…).
    static func transcode(inputURL: URL, outputURL: URL) throws {
        let ext = outputURL.pathExtension.lowercased()
        let args: [String]
        if ext == "gif" {
            args = ["-vf", "fps=12,scale='min(640,iw)':-1:flags=lanczos,split[a][b];[a]palettegen[p];[b][p]paletteuse", "-loop", "0"]
        } else if FileKind.audio.contains(ext) {
            args = ["-vn", "-map", "0:a:0"] + audioCodecArgs(for: outputURL)
        } else {
            args = videoCodecArgs(for: outputURL, quality: 65) + audioCodecArgs(for: outputURL)
        }
        try ToolRunner.ffmpeg(input: inputURL, output: outputURL, args)
    }

    /// Same container, lower bitrate.
    static func compressMedia(inputURL: URL, outputURL: URL) throws {
        let ext = outputURL.pathExtension.lowercased()
        let args = FileKind.audio.contains(ext)
            ? ["-vn"] + audioCodecArgs(for: outputURL, bitrate: "128k")
            : videoCodecArgs(for: outputURL, quality: 45) + audioCodecArgs(for: outputURL, bitrate: "128k")
        try ToolRunner.ffmpeg(input: inputURL, output: outputURL, args)
    }

    static func audioCodecArgs(for outputURL: URL, bitrate: String = "192k") -> [String] {
        switch outputURL.pathExtension.lowercased() {
        case "mp3": return ["-c:a", "libmp3lame", "-b:a", bitrate]
        case "wav": return ["-c:a", "pcm_s16le"]
        case "aif", "aiff": return ["-c:a", "pcm_s16be"]
        case "flac": return ["-c:a", "flac"]
        case "ogg": return ["-c:a", "vorbis", "-strict", "-2", "-b:a", bitrate]
        default: return ["-c:a", "aac", "-b:a", bitrate] // m4a, aac, mp4, mov, m4v, mkv, avi
        }
    }

    /// Hardware H.264 (VideoToolbox); `quality` is 1–100.
    static func videoCodecArgs(for outputURL: URL, quality: Int) -> [String] {
        var args = ["-c:v", "h264_videotoolbox", "-q:v", "\(quality)", "-pix_fmt", "yuv420p"]
        if ["mp4", "mov", "m4v"].contains(outputURL.pathExtension.lowercased()) {
            args += ["-movflags", "+faststart"]
        }
        return args
    }
}
