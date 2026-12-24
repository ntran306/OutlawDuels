import AVFoundation
import Core

/// Plays the synthesised sounds of docs/GUI.md §8 and docs/FEEL.md §3. The session category
/// is `.ambient`, so the silent switch mutes everything and the user's own music keeps playing.
/// Pass 1: effects only; the ambience loop and volume sliders come in pass 2.
@MainActor
final class AudioPlayer {
    enum Sound: String, CaseIterable {
        case shot, ricochet, hit, bull, cock, dry, hurt
        /// Follows every `.shot` by itself; callers do not play it.
        case cylinder
        /// Six ratchet clicks and the hammer, 0.5 s. Replaces `.cock` when the magazine refills.
        case reload
        /// Practice target struck. Pass `semitones` for the rising streak pitch.
        case hitWood = "hit_wood"
        case uiTap = "ui_tap"
        case uiConfirm = "ui_confirm"
        case uiBack = "ui_back"
        case uiWhoosh = "ui_whoosh"
        case countTick = "count_tick"
        case countDraw = "count_draw"
        case stingLaunch = "sting_launch"
        case stingResults = "sting_results"
        case stingDown = "sting_down"

        /// Playback gain (T). The shot leads: file peak plus gain is -1.9 dBFS for it and at
        /// least 6 dB lower for every other effect; `cylinder` is 10 dB lower (FEEL.md §3.3).
        var volume: Float {
            switch self {
            case .shot: return 0.90
            case .cylinder: return 0.50
            case .ricochet: return 0.30
            case .hit: return 0.55
            case .hitWood: return 0.55
            case .bull: return 0.55
            case .cock: return 0.70
            case .reload: return 0.60
            case .dry: return 0.70
            case .hurt: return 0.55
            case .uiTap: return 0.50
            case .uiConfirm: return 0.50
            case .uiBack: return 0.45
            case .uiWhoosh: return 0.35
            case .countTick: return 0.60
            case .countDraw: return 0.55
            case .stingLaunch: return 0.60
            case .stingResults: return 0.60
            case .stingDown: return 0.55
            }
        }

        /// Files `<rawValue>_1.wav` ... `_<n>.wav`; 1 means the single file `<rawValue>.wav`.
        /// Must match `recipes()` in tools/make_audio.py.
        var variantCount: Int {
            switch self {
            case .shot: return 4
            case .cylinder, .cock, .hit, .hitWood, .ricochet: return 3
            case .dry, .reload, .bull: return 2
            default: return 1
            }
        }

        /// Silence put in front of the sound when it is loaded, seconds (T). It times a sound
        /// against the shot without a timer: the ratchet at 40 ms, what the bullet struck at
        /// 60 ms (the same delay as `Tuning.fxImpactDelayMs`).
        var leadInSec: Double {
            switch self {
            case .cylinder: return 0.040
            case .hit, .hitWood, .bull, .ricochet: return 0.060
            default: return 0
            }
        }

        /// Countdown and music are tuned notes; a random pitch would sound like a mistake.
        var hasRandomPitch: Bool {
            switch self {
            case .countTick, .countDraw, .stingLaunch, .stingResults, .stingDown: return false
            default: return true
            }
        }
    }

    /// One playback chain: player -> varispeed -> main mixer.
    private struct Voice {
        let player: AVAudioPlayerNode
        let varispeed: AVAudioUnitVarispeed
    }

    /// Random pitch per play, as a fraction of the playback rate (T).
    private static let pitchJitter: Float = 0.03
    /// A streak stops rising here.
    private static let maxSemitones = 6
    /// A shot is three voices (shot, cylinder, hit) of up to 0.7 s, so 12 covers 4 fast shots.
    private static let voiceCount = 12
    private static let preferredBufferSec = 0.005

    private let engine = AVAudioEngine()
    private var voices: [Voice] = []
    private var buffers: [Sound: [AVAudioPCMBuffer]] = [:]
    private var lastVariant: [Sound: Int] = [:]
    private var nextVoice = 0

    init() {
        configureSession()

        var loaded = 0
        for sound in Sound.allCases {
            let names = sound.variantCount == 1
                ? [sound.rawValue]
                : (1...sound.variantCount).map { "\(sound.rawValue)_\($0)" }
            let variants = names.compactMap { Self.load($0, leadInSec: sound.leadInSec) }
            buffers[sound] = variants
            loaded += variants.count
        }
        let expected = Sound.allCases.reduce(0) { $0 + $1.variantCount }
        Log.event("audio_loaded", ["count": Double(loaded), "expected": Double(expected)])

        guard let format = buffers.values.lazy.compactMap(\.first).first?.format else { return }
        for _ in 0..<Self.voiceCount {
            let voice = Voice(player: AVAudioPlayerNode(), varispeed: AVAudioUnitVarispeed())
            engine.attach(voice.player)
            engine.attach(voice.varispeed)
            engine.connect(voice.player, to: voice.varispeed, format: format)
            engine.connect(voice.varispeed, to: engine.mainMixerNode, format: format)
            voices.append(voice)
        }
        startEngine()
    }

    /// The buffer size is only a request; `audio_latency` logs what the phone granted.
    private func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.ambient, mode: .default, options: [])
        } catch {
            Log.message("audio_session_failed", String(describing: error))
        }
        do {
            try session.setPreferredIOBufferDuration(Self.preferredBufferSec)
        } catch {
            Log.message("audio_buffer_failed", String(describing: error))
        }
        do {
            try session.setActive(true)
        } catch {
            Log.message("audio_session_failed", String(describing: error))
        }
    }

    /// Reads one bundled WAV into memory, after `leadInSec` of silence.
    private static func load(_ name: String, leadInSec: Double) -> AVAudioPCMBuffer? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav"),
              let file = try? AVAudioFile(forReading: url),
              let sound = AVAudioPCMBuffer(
                  pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: sound)) != nil
        else {
            Log.message("audio_missing", name)
            return nil
        }
        let lead = Int(leadInSec * sound.format.sampleRate)
        guard lead > 0 else { return sound }

        let count = Int(sound.frameLength)
        guard let padded = AVAudioPCMBuffer(
                  pcmFormat: sound.format, frameCapacity: AVAudioFrameCount(lead + count)),
              let from = sound.floatChannelData, let to = padded.floatChannelData
        else { return sound }
        padded.frameLength = AVAudioFrameCount(lead + count)
        for channel in 0..<Int(sound.format.channelCount) {
            to[channel].update(repeating: 0, count: lead)
            (to[channel] + lead).update(from: from[channel], count: count)
        }
        return padded
    }

    private func startEngine() {
        do {
            try engine.start()
        } catch {
            Log.message("audio_engine_failed", String(describing: error))
            return
        }
        let session = AVAudioSession.sharedInstance()
        Log.event("audio_latency", [
            "ioBufferMs": session.ioBufferDuration * 1000,
            "outputLatencyMs": session.outputLatency * 1000,
            "preferredBufferMs": Self.preferredBufferSec * 1000,
            "sampleRate": session.sampleRate,
        ])
    }

    /// Plays a random variant, never the one played last for that sound, at a random pitch
    /// within `pitchJitter`. `semitones` raises the pitch by exact steps instead (capped at
    /// `maxSemitones`): the jitter spans a whole semitone, so it would hide a one-step rise.
    /// `gain` scales the sound's own volume, for something further away.
    func play(_ sound: Sound, semitones: Int = 0, gain: Float = 1) {
        guard let variants = buffers[sound], !variants.isEmpty, !voices.isEmpty else { return }
        if !engine.isRunning { startEngine() }
        guard engine.isRunning else { return }

        let voice = voices[nextVoice]
        nextVoice = (nextVoice + 1) % voices.count
        voice.varispeed.rate = rate(for: sound, semitones: semitones)
        voice.player.volume = sound.volume * gain
        voice.player.scheduleBuffer(
            variants[pickVariant(of: sound, count: variants.count)],
            at: nil, options: .interrupts, completionHandler: nil)
        voice.player.play()

        // Only one's own revolver is close enough to hear the ratchet.
        if sound == .shot, gain == 1 { play(.cylinder) }
    }

    private func rate(for sound: Sound, semitones: Int) -> Float {
        if semitones != 0 {
            let steps = max(-12, min(Self.maxSemitones, semitones))
            return powf(2, Float(steps) / 12)
        }
        guard sound.hasRandomPitch else { return 1 }
        return Float.random(in: (1 - Self.pitchJitter)...(1 + Self.pitchJitter))
    }

    private func pickVariant(of sound: Sound, count: Int) -> Int {
        var index = 0
        if count > 1 {
            if let last = lastVariant[sound] {
                index = Int.random(in: 0..<(count - 1))
                if index >= last { index += 1 }
            } else {
                index = Int.random(in: 0..<count)
            }
        }
        lastVariant[sound] = index
        return index
    }
}
