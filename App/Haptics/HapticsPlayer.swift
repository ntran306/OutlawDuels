import CoreHaptics
import Core

/// The haptics of PLAN.md §1A.6 through one `CHHapticEngine` (§1B.5): patterns built once,
/// players reused. Haptics are independent of the silent switch.
@MainActor
final class HapticsPlayer {
    private var engine: CHHapticEngine?
    private var shotPlayer: CHHapticPatternPlayer?
    private var dryPlayer: CHHapticPatternPlayer?
    private var needsStart = false

    init() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else {
            Log.message("haptics_unsupported", "")
            return
        }
        do {
            let engine = try CHHapticEngine()
            engine.playsHapticsOnly = true
            engine.isAutoShutdownEnabled = false
            // CoreHaptics calls these on its own queue. `@Sendable` keeps them from inheriting
            // this class's main-actor isolation, which Swift 6 checks at run time (a crash
            // when the app goes to the background and the engine stops).
            engine.stoppedHandler = { @Sendable [weak self] reason in
                Task { @MainActor in
                    self?.needsStart = true
                    Log.event("haptics_stopped", ["reason": Double(reason.rawValue)])
                }
            }
            engine.resetHandler = { @Sendable [weak self] in
                Task { @MainActor in self?.rebuild() }
            }
            self.engine = engine
            rebuild()
        } catch {
            Log.message("haptics_failed", String(describing: error))
        }
    }

    /// Shot fired: one transient, intensity 0.8, sharpness 0.9.
    func shot() {
        play(shotPlayer)
    }

    /// Dry fire: one transient, intensity 0.3, sharpness 0.5.
    func dry() {
        play(dryPlayer)
    }

    /// Hit taken: continuous 0.30 s, the given intensity, sharpness 0.3.
    func hitTaken(intensity: Double) {
        guard let engine else { return }
        let pattern = Self.pattern(.hapticContinuous, intensity: intensity, sharpness: 0.3, duration: 0.30)
        play((try? pattern.map { try engine.makePlayer(with: $0) }) ?? nil)
    }

    private func rebuild() {
        guard let engine else { return }
        do {
            try engine.start()
            needsStart = false
            shotPlayer = try Self.pattern(.hapticTransient, intensity: 0.8, sharpness: 0.9).map { try engine.makePlayer(with: $0) }
            dryPlayer = try Self.pattern(.hapticTransient, intensity: 0.3, sharpness: 0.5).map { try engine.makePlayer(with: $0) }
        } catch {
            needsStart = true
            Log.message("haptics_start_failed", String(describing: error))
        }
    }

    private func play(_ player: CHHapticPatternPlayer?) {
        guard let engine, let player else { return }
        if needsStart {
            do {
                try engine.start()
                needsStart = false
            } catch {
                return
            }
        }
        try? player.start(atTime: CHHapticTimeImmediate)
    }

    private static func pattern(
        _ type: CHHapticEvent.EventType, intensity: Double, sharpness: Double, duration: Double = 0
    ) -> CHHapticPattern? {
        let event = CHHapticEvent(
            eventType: type,
            parameters: [
                CHHapticEventParameter(parameterID: .hapticIntensity, value: Float(intensity)),
                CHHapticEventParameter(parameterID: .hapticSharpness, value: Float(sharpness)),
            ],
            relativeTime: 0,
            duration: duration)
        return try? CHHapticPattern(events: [event], parameters: [])
    }
}
