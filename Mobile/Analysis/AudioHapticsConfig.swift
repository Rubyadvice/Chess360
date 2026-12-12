import Foundation

/// The user's sound and touch preferences for Analysis Mode, persisted in `UserDefaults`.
struct AudioHapticsConfig: Equatable, Sendable {
    /// Master gain, 0…1.
    var volume: Float = TactileSoundEngine.Tuning.masterVolume
    var muted = false
    /// Room reverb, 0 (dry) … 1 (a warm, wooden study).
    var warmth: Float = TactileSoundEngine.Tuning.reverbWetMix / TactileSoundEngine.Tuning.maxReverbWetMix
    var hapticsEnabled = true

    private enum Key {
        static let volume = "ChessMobile.analysis.volume"
        static let muted = "ChessMobile.analysis.muted"
        static let warmth = "ChessMobile.analysis.reverbWarmth"
        static let haptics = "ChessMobile.analysis.haptics"
    }

    static func load(from defaults: UserDefaults = .standard) -> AudioHapticsConfig {
        var config = AudioHapticsConfig()
        if defaults.object(forKey: Key.volume) != nil { config.volume = defaults.float(forKey: Key.volume) }
        if defaults.object(forKey: Key.warmth) != nil { config.warmth = defaults.float(forKey: Key.warmth) }
        config.muted = defaults.bool(forKey: Key.muted)
        if defaults.object(forKey: Key.haptics) != nil { config.hapticsEnabled = defaults.bool(forKey: Key.haptics) }
        return config
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(volume, forKey: Key.volume)
        defaults.set(muted, forKey: Key.muted)
        defaults.set(warmth, forKey: Key.warmth)
        defaults.set(hapticsEnabled, forKey: Key.haptics)
    }
}

/// Live, observable wrapper that applies every change to the audio and haptic engines.
@MainActor
final class AudioHapticsSettings: ObservableObject {
    static let shared = AudioHapticsSettings()

    @Published var config: AudioHapticsConfig {
        didSet {
            guard config != oldValue else { return }
            config.save()
            AnalysisFoley.shared.configure(config)
        }
    }

    private init() {
        config = .load()
        AnalysisFoley.shared.configure(config)
    }
}
