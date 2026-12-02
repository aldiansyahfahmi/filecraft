import AppKit

public final class SoundManager: @unchecked Sendable {
    public static let shared = SoundManager()

    private init() {}

    /// Mirrors the "Sound and Haptic Feedback" toggle in Settings (default on).
    private var isEnabled: Bool {
        UserDefaults.standard.object(forKey: "enableSoundAndHaptics") as? Bool ?? true
    }

    public func playPetalHover() {
        guard isEnabled else { return }
        // Subtle haptic tick
        NSHapticFeedbackManager.defaultPerformer.perform(
            .alignment,
            performanceTime: .now
        )
    }

    public func playActionComplete() {
        guard isEnabled else { return }
        // Strong haptic confirmation & system audio feedback
        NSHapticFeedbackManager.defaultPerformer.perform(
            .levelChange,
            performanceTime: .now
        )
        NSSound(named: "Pop")?.play()
    }

    public func playDropSuccess() {
        guard isEnabled else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(
            .levelChange,
            performanceTime: .now
        )
        NSSound(named: "Tink")?.play()
    }
}
