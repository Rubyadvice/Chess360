import AVFoundation
import os

/// Procedural tabletop foley for Analysis Mode.
///
/// Graph: 8 voices of `AVAudioPlayerNode → AVAudioUnitVarispeed → AVAudioUnitEQ (low-pass) →
/// AVAudioMixerNode (pan, gain)` plus the felt-drag `AVAudioSourceNode`, all into a submix,
/// then a small-room `AVAudioUnitReverb` (~10 % wet) and the main mixer.
///
/// Threading: every buffer is synthesised up front. Triggers only schedule those cached
/// buffers from `queue`. The one piece of code that runs on the real-time audio thread is
/// the felt-drag render block, which reads preallocated memory through raw pointers and
/// never allocates, locks or touches Swift reference counts.
final class TactileSoundEngine: @unchecked Sendable {
    static let shared = TactileSoundEngine()

    /// Tunables.
    struct Tuning {
        static let voices = 8
        static let reverbWetMix: Float = 10
        static let pitchJitter: Float = 0.03
        static let gainJitter: Float = 0.06
        static let filterJitter: Float = 0.15
        static let maxPan: Float = 0.35
        static let masterVolume: Float = 0.9
        /// Squares per second treated as a full-speed drag.
        static let fullDragSpeed: Float = 6
        /// Pencil speed (points per second) that gives full chalk friction.
        static let fullChalkSpeed: Float = 900
        /// Room reverb at full warmth.
        static let maxReverbWetMix: Float = 35
    }

    private struct Voice {
        let player = AVAudioPlayerNode()
        let varispeed = AVAudioUnitVarispeed()
        let filter = AVAudioUnitEQ(numberOfBands: 1)
        let mixer = AVAudioMixerNode()
    }

    // Everything below is owned by `queue`.
    private let queue = DispatchQueue(label: "com.viennachess.tactile-sound", qos: .userInitiated)
    private let engine = AVAudioEngine()
    private let submix = AVAudioMixerNode()
    private let reverb = AVAudioUnitReverb()
    private let format: AVAudioFormat
    private var voices: [Voice] = []
    private var felt: FeltVoice?
    private var chalk: FeltVoice?
    /// User settings (Phase 6): master gain and reverb wet mix, 0…100.
    private var masterVolume = Tuning.masterVolume
    private var muted = false
    private var reverbWet = Tuning.reverbWetMix
    private var themed: [AnalysisMaterialTheme: [Foley: [AVAudioPCMBuffer]]] = [:]
    private var mechanisms: [Foley: [AVAudioPCMBuffer]] = [:]
    private var theme: AnalysisMaterialTheme = .classicStudy
    private var nextVoice = 0
    private var variant = 0
    private var clients = 0
    private var graphBuilt = false
    private var running = false
    private var noise = FoleySynth.Noise(seed: 77)
    private var observers: [NSObjectProtocol] = []

    private init() {
        format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    }

    /// Synthesises every buffer on a background queue. Call once at launch; idempotent.
    func prepare() {
        queue.async { [self] in
            guard themed.isEmpty else { return }
            let started = CFAbsoluteTimeGetCurrent()
            let rate = Float(format.sampleRate)
            // Only the current theme at launch; the others are made the first time they're chosen,
            // so launch isn't spent synthesising sounds for two dozen tables nobody is using.
            ensureBank(theme)
            for foley in Foley.mechanisms {
                mechanisms[foley] = buffers(foley, theme: nil) { variant in
                    switch foley {
                    case .jogTick: FoleySynth.jogTick(variant: variant, sampleRate: rate)
                    case .toggle: FoleySynth.toggle(variant: variant, sampleRate: rate)
                    case .plunger: FoleySynth.plunger(variant: variant, sampleRate: rate)
                    case .needleTick: FoleySynth.needleTick(variant: variant, sampleRate: rate)
                    case .paperFlutter: FoleySynth.paperFlutter(variant: variant, sampleRate: rate)
                    case .penScratch: FoleySynth.penScratch(variant: variant, sampleRate: rate)
                    case .stampThump: FoleySynth.stampThump(variant: variant, sampleRate: rate)
                    case .piece, .captureClack, .velvetDrop: []
                    }
                }
            }
            felt = FeltVoice(samples: FoleySynth.feltLoop(sampleRate: rate), format: format, filter: .felt)
            chalk = FeltVoice(samples: FoleySynth.feltLoop(seconds: 1.1, seed: 6100, sampleRate: rate), format: format,
                              filter: .chalk)
            Logger.sound.debug("Synthesised foley in \(Int((CFAbsoluteTimeGetCurrent() - started) * 1000)) ms")
        }
    }

    /// Starts the audio graph. Reference-counted; balance with `stop()`.
    func start() {
        prepare()
        queue.async { [self] in
            clients += 1
            guard clients == 1 else { return }
            configureSession()
            buildGraphIfNeeded()
            startEngine()
        }
    }

    func stop() {
        queue.async { [self] in
            clients = max(clients - 1, 0)
            guard clients == 0, running else { return }
            felt?.setSpeed(0)
            chalk?.setSpeed(0)
            voices.forEach { $0.player.stop() }
            engine.stop()
            running = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Selects which theme's acoustic bank piece, clack and drop sounds come from.
    func setTheme(_ theme: AnalysisMaterialTheme) {
        queue.async { [self] in
            self.theme = theme
            if !themed.isEmpty || !mechanisms.isEmpty { ensureBank(theme) }
        }
    }

    /// Plays one sound. `pan` is -1…1 (scaled to ±0.35); `delay` schedules it on the
    /// audio clock so paired events stay tight.
    func play(_ foley: Foley, pan: Float = 0, gain: Float = 1, delay: TimeInterval = 0) {
        let when = delay > 0 ? mach_absolute_time() + AVAudioTime.hostTime(forSeconds: delay) : 0
        queue.async { [self] in
            guard running, !voices.isEmpty else { return }
            let bank = foley.themed ? themed[theme] : mechanisms
            guard let choices = bank?[foley], !choices.isEmpty else { return }
            variant = (variant + 1) % choices.count
            let voice = voices[nextVoice]
            nextVoice = (nextVoice + 1) % voices.count
            voice.varispeed.rate = 1 + noise.next() * Tuning.pitchJitter
            voice.mixer.volume = gain * (1 + noise.next() * Tuning.gainJitter)
            voice.mixer.pan = max(-1, min(1, pan)) * Tuning.maxPan
            let cutoff = foley == .velvetDrop ? 1_200 : theme.acoustics.brightness
            voice.filter.bands[0].frequency = min(cutoff * (1 + noise.next() * Tuning.filterJitter), 20_000)
            let time = when > 0 ? AVAudioTime(hostTime: when) : nil
            voice.player.scheduleBuffer(choices[variant], at: time, options: .interrupts, completionHandler: nil)
            if !voice.player.isPlaying { voice.player.play() }
        }
    }

    /// Chalk friction under the Pencil: `speed` in points per second.
    func setChalkSpeed(_ speed: Float) {
        chalk?.setSpeed(min(max(speed / Tuning.fullChalkSpeed, 0), 1))
    }

    /// Master gain (0…1), mute, and room-reverb warmth (0…1 maps to 0…35 % wet).
    func configure(volume: Float, muted: Bool, warmth: Float) {
        queue.async { [self] in
            masterVolume = volume
            self.muted = muted
            reverbWet = max(0, min(warmth, 1)) * Tuning.maxReverbWetMix
            applyMix()
        }
    }

    private func applyMix() {
        guard graphBuilt else { return }
        engine.mainMixerNode.outputVolume = muted ? 0 : masterVolume
        reverb.wetDryMix = reverbWet
    }

    /// Drives the felt-drag loop. `speed` is in board squares per second; 0 fades it out
    /// over ~25 ms. Safe to call from any thread, including SceneKit's render thread.
    func setDragSpeed(_ speed: Float) {
        felt?.setSpeed(min(max(speed / Tuning.fullDragSpeed, 0), 1))
    }

    // MARK: Graph

    /// Synthesises `theme`'s piece, capture and tray sounds if they aren't ready. Queue only.
    private func ensureBank(_ theme: AnalysisMaterialTheme) {
        guard themed[theme] == nil else { return }
        let rate = Float(format.sampleRate)
        var bank: [Foley: [AVAudioPCMBuffer]] = [:]
        let a = theme.acoustics
        for weight in PieceWeight.allCases {
            bank[.piece(weight)] = buffers(.piece(weight), theme: theme) {
                FoleySynth.piece(weight, acoustics: a, variant: $0, sampleRate: rate)
            }
        }
        bank[.captureClack] = buffers(.captureClack, theme: theme) {
            FoleySynth.captureClack(acoustics: a, variant: $0, sampleRate: rate)
        }
        bank[.velvetDrop] = buffers(.velvetDrop, theme: theme) {
            FoleySynth.velvetDrop(variant: $0, sampleRate: rate)
        }
        themed[theme] = bank
    }

    private func buffers(_ foley: Foley, theme: AnalysisMaterialTheme?, synth: (Int) -> [Float]) -> [AVAudioPCMBuffer] {
        if let override = loadOverride(foley, theme: theme) { return [override] }
        return (0..<FoleySynth.variants).compactMap { makeBuffer(synth($0)) }
    }

    private func makeBuffer(_ samples: [Float]) -> AVAudioPCMBuffer? {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { channel.update(from: $0.baseAddress!, count: samples.count) }
        return buffer
    }

    /// Hook for studio recordings: `Foley/<theme>_<name>.caf`, then `Foley/<name>.caf`.
    private func loadOverride(_ foley: Foley, theme: AnalysisMaterialTheme?) -> AVAudioPCMBuffer? {
        let names = [theme.map { "\($0.rawValue)_\(foley.assetName)" }, foley.assetName].compactMap { $0 }
        for name in names {
            guard let url = Bundle.main.url(forResource: name, withExtension: "caf", subdirectory: "Foley"),
                  let file = try? AVAudioFile(forReading: url),
                  let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                frameCapacity: AVAudioFrameCount(file.length)),
                  (try? file.read(into: source)) != nil
            else { continue }
            if source.format == format { return source }
            guard let converter = AVAudioConverter(from: source.format, to: format) else { continue }
            let ratio = format.sampleRate / source.format.sampleRate
            guard let output = AVAudioPCMBuffer(pcmFormat: format,
                                                frameCapacity: AVAudioFrameCount(Double(source.frameLength) * ratio) + 1)
            else { continue }
            var consumed = false
            _ = converter.convert(to: output, error: nil) { _, status in
                if consumed { status.pointee = .endOfStream; return nil }
                consumed = true
                status.pointee = .haveData
                return source
            }
            return output
        }
        return nil
    }

    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    private func buildGraphIfNeeded() {
        guard !graphBuilt else { return }
        graphBuilt = true
        engine.attach(submix)
        engine.attach(reverb)
        reverb.loadFactoryPreset(.smallRoom)
        reverb.wetDryMix = Tuning.reverbWetMix
        for _ in 0..<Tuning.voices {
            let voice = Voice()
            for node in [voice.player, voice.varispeed, voice.filter, voice.mixer] as [AVAudioNode] { engine.attach(node) }
            let band = voice.filter.bands[0]
            band.filterType = .lowPass
            band.frequency = 9_000
            band.bypass = false
            engine.connect(voice.player, to: voice.varispeed, format: format)
            engine.connect(voice.varispeed, to: voice.filter, format: format)
            engine.connect(voice.filter, to: voice.mixer, format: format)
            engine.connect(voice.mixer, to: submix, format: format)
            voices.append(voice)
        }
        for loop in [felt, chalk].compactMap({ $0 }) {
            engine.attach(loop.node)
            engine.connect(loop.node, to: submix, format: format)
        }
        let stereo = engine.mainMixerNode.outputFormat(forBus: 0)
        engine.connect(submix, to: reverb, format: stereo)
        engine.connect(reverb, to: engine.mainMixerNode, format: stereo)
        applyMix()

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                            queue: nil) { [weak self] _ in
            self?.queue.async { self?.restartIfNeeded() }
        })
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                            queue: nil) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt)
                .flatMap(AVAudioSession.InterruptionType.init)
            guard type == .ended else { return }
            self?.queue.async { self?.restartIfNeeded() }
        })
    }

    private func startEngine() {
        engine.prepare()
        do {
            try engine.start()
            voices.forEach { $0.player.play() }
            running = true
        } catch {
            running = false
            Logger.sound.error("Audio engine failed to start: \(error.localizedDescription)")
        }
    }

    private func restartIfNeeded() {
        guard clients > 0, !engine.isRunning else { return }
        configureSession()
        startEngine()
    }
}

// MARK: - Felt drag voice

/// Loops a pink-noise buffer through a state-variable band-pass whose gain and centre
/// follow the drag speed, smoothed per sample (~25 ms) so it never clicks.
private final class FeltVoice: @unchecked Sendable {
    /// Band-pass character: centre = `centre` × (0.75 + `sweep` × speed).
    struct Filter {
        var centre: Float
        var sweep: Float
        var q: Float
        var level: Float
        static let felt = Filter(centre: 1_100, sweep: 0.6, q: 1.4, level: 0.55)
        /// Dry chalk: brighter, broader, grainier.
        static let chalk = Filter(centre: 2_900, sweep: 0.5, q: 0.8, level: 0.35)
    }

    /// Filter and envelope memory, owned by the render thread.
    struct State {
        var gain: Float = 0
        var speed: Float = 0
        var ic1: Float = 0
        var ic2: Float = 0
        var position: Int = 0
    }

    let node: AVAudioSourceNode
    private let state: UnsafeMutablePointer<State>
    /// The one value other threads write: a single aligned 32-bit store, atomic on Apple
    /// silicon. Kept apart from `State` so the render thread never writes over it.
    private let target: UnsafeMutablePointer<Float>
    private let samples: UnsafeMutablePointer<Float>
    private let count: Int

    init(samples source: [Float], format: AVAudioFormat, filter: Filter) {
        // Build everything in locals first: the render block captures only raw pointers and
        // values, so it never touches Swift reference counts on the audio thread.
        let count = source.count
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: count)
        source.withUnsafeBufferPointer { samples.initialize(from: $0.baseAddress!, count: count) }
        let state = UnsafeMutablePointer<State>.allocate(capacity: 1)
        state.initialize(to: State())
        let target = UnsafeMutablePointer<Float>.allocate(capacity: 1)
        target.initialize(to: 0)
        let sampleRate = Float(format.sampleRate)
        self.count = count
        self.samples = samples
        self.state = state
        self.target = target
        node = AVAudioSourceNode(format: format) { isSilence, _, frameCount, bufferList in
            FeltVoice.render(state: state, target: target, samples: samples, count: count, sampleRate: sampleRate,
                             filter: filter, frames: Int(frameCount), isSilence: isSilence, output: bufferList)
        }
    }

    deinit {
        samples.deallocate()
        state.deallocate()
        target.deallocate()
    }

    func setSpeed(_ normalized: Float) {
        target.pointee = normalized
    }

    /// Real-time safe: no allocation, locks, Objective-C messaging or reference counting.
    private static func render(state: UnsafeMutablePointer<State>, target: UnsafeMutablePointer<Float>, samples: UnsafeMutablePointer<Float>, count: Int,
                               sampleRate: Float, filter: Filter, frames: Int, isSilence: UnsafeMutablePointer<ObjCBool>,
                               output: UnsafeMutablePointer<AudioBufferList>) -> OSStatus {
        let buffers = UnsafeMutableAudioBufferListPointer(output)
        guard let first = buffers.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
        var s = state.pointee
        let goal = target.pointee
        if goal == 0, s.gain < 0.0001 {
            s.gain = 0
            s.speed = 0
            state.pointee = s
            for index in 0..<frames { first[index] = 0 }
            isSilence.pointee = true
            return noErr
        }
        // ~8 ms time constant: 95 % of the way in 25 ms.
        let smoothing = 1 - exp(-1 / (0.008 * sampleRate))
        var index = 0
        while index < frames {
            let block = min(32, frames - index)
            s.speed += (goal - s.speed) * min(smoothing * Float(block), 1)
            let cutoff = filter.centre * (0.75 + filter.sweep * s.speed)
            let g = tan(Float.pi * cutoff / sampleRate)
            let k: Float = 1 / filter.q
            let a1 = 1 / (1 + g * (g + k))
            let a2 = g * a1
            let a3 = g * a2
            let targetGain = filter.level * pow(s.speed, 0.7)
            for offset in 0..<block {
                let x = samples[s.position]
                s.position += 1
                if s.position >= count { s.position = 0 }
                let v3 = x - s.ic2
                let v1 = a1 * s.ic1 + a2 * v3
                let v2 = s.ic2 + a2 * s.ic1 + a3 * v3
                s.ic1 = 2 * v1 - s.ic1
                s.ic2 = 2 * v2 - s.ic2
                s.gain += (targetGain - s.gain) * smoothing
                first[index + offset] = v1 * s.gain * 2.2
            }
            index += block
        }
        state.pointee = s
        for buffer in buffers.dropFirst() {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            data.update(from: first, count: frames)
        }
        return noErr
    }
}

extension Logger {
    static let sound = Logger(subsystem: "com.viennachess.mobile", category: "TactileSound")
}
