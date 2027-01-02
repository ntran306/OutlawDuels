import Foundation

/// Every named scalar (T) constant of PLAN.md, with the plan's starting value as default.
/// JSON keys in `tools/tuning.json` are the property names. The plan's SCREAMING_CASE
/// names map to camelCase here (`GUN_BASE_DAMAGE` -> `gunBaseDamage`).
/// Units are in the name suffix: M metres, S seconds, Ms milliseconds, Deg degrees,
/// Rad radians, Hz per second, Px pixels, Pct percent; a `...SpeedMs` is metres/second.
/// Unnamed or non-scalar (T) values (haptic patterns, enums, calibration fractions) are
/// added by the phase that first uses them.
public struct Tuning: Codable, Sendable, Equatable {
    /// Revision of the tuning file in use; shown on the HUD. 0 = built-in defaults.
    public var revision: Int = 0

    // §1B.6 dev tools
    public var devTuningPollS: Double = 2.0
    public var devLogUploadS: Double = 5.0

    // docs/GUI.md §2 motion tokens
    public var uiTransitionMs: Double = 450
    public var uiFadeOutMs: Double = 150
    public var uiFadeInMs: Double = 250
    public var uiStaggerMs: Double = 40
    public var uiLaunchMs: Double = 1600
    public var uiDuskMs: Double = 500

    // §13.1 Practice Range
    public var rangeRoundS: Double = 60
    public var rangeTargetRadiusM: Double = 0.25
    public var rangeNearM: Double = 3
    public var rangeMidM: Double = 5
    public var rangeFarM: Double = 8
    public var rangeHeightMinM: Double = 1.2
    public var rangeHeightMaxM: Double = 1.8
    public var rangeEyeHeightM: Double = 1.4
    public var rangeRespawnS: Double = 0.8
    public var rangeBearingDeg: Double = 40

    // docs/GUI.md §5.1 combat effects
    public var fxHitPulseBase: Double = 0.35
    public var fxHitPulseLowBoost: Double = 0.25
    public var fxLowHealthMax: Double = 0.6
    public var fxVignetteInner: Double = 0.55   // fraction of the half-diagonal where the red starts
    public var fxImpactDelayMs: Double = 60

    // §1A.3 health, damage, ammunition; §10.3 life state
    public var gunBaseDamage: Double = 10
    public var resistFloor: Double = 0.5
    public var gunMagSize: Int = 6
    public var reloadHandOffMs: Double = 300
    public var maxHp: Double = 100
    public var respawnWaitS: Double = 3.0
    public var spawnProtectS: Double = 2.0

    // §1A.4 bow accuracy circle; §9 bow
    public var bowSpreadMaxDeg: Double = 6.0
    public var bowFullAccuracyS: Double = 1.2
    public var bowGoldDeg: Double = 0.5
    public var drawFullM: Double = 0.35
    public var minFirePower: Double = 0.10

    // §7.3 trigger state machine. Ported 3D starting values; provisional for the 2D Vision
    // tracker (§7.6). Frame counts assume a 30 Hz tracker.
    public var gunTriggerPull: Double = 0.30
    public var gunTriggerReset: Double = 0.42
    public var gunTriggerGlitch: Double = 2.0
    public var gunStraightOn: Double = 0.85
    public var gunStraightOff: Double = 0.72
    public var gunCurlOn: Double = 1.40
    public var gunCurlOff: Double = 1.65
    public var gunArmFrames: Int = 3
    public var gunPullFrames: Int = 2
    public var gunRecockFrames: Int = 2
    public var gunMinRefireMs: Double = 150
    public var gunShapeLostFrames: Int = 6
    public var gunHandLostMs: Double = 300
    /// 30 samples cover the 250 ms lookback at 60 Hz (15 at 30 Hz in FletchFlow).
    public var gunAimHistory: Int = 30
    /// Fast pull (docs/FEEL.md §2.2): fire on one frame when the trigger fell by at least
    /// this since the previous frame. 9 = off, until recordings show it is safe; try 0.20.
    public var gunFastPullDrop: Double = 9
    /// docs/AIM_AND_VISUALS.md §3.2: one frame fires at or below this trigger value; 0 = off.
    public var gunDeepPull: Double = 0.22
    /// §3.2 #5: a cocked trigger within this band above `gunTriggerPull` for `gunNearPullMs`
    /// is logged as `near_pull`; rejected frames in a row while cocked as `rejected_run`.
    public var gunNearPullBand: Double = 0.08
    public var gunNearPullMs: Double = 100
    public var gunRejectRunFrames: Int = 5
    /// §3.2 #6: frames that may bounce back above the pull threshold without restarting the
    /// pull; a pull that comes back up before it is confirmed still fires (flick); and one
    /// pulled frame fires when the frame gap is at least `gunSlowFrameMs` (0 = off).
    public var gunPullGraceFrames: Int = 1
    /// §3.2 #7: pull and reset when the hand points come from Apple Vision (2D), which
    /// measures a cocked thumb at about 1.1, not 0.68. From the user's recording 2027-01-01
    /// (`drops_right`, 18 drops): the 0.30 / 0.42 pair caught 17, every pull from 0.33 to 0.70
    /// all 18. The weakest drop reached 0.30, a cocked thumb stayed above 0.8.
    public var gunVisionTriggerPull: Double = 0.45
    public var gunVisionTriggerReset: Double = 0.65
    public var gunFlickFire: Bool = true
    public var gunSlowFrameMs: Double = 45
    /// Track the hand on every camera frame while the gun is up (docs/FEEL.md §2.2).
    public var handFullRateWhenArmed: Bool = true
    public var gunAimLookbackMaxMs: Double = 250

    /// Minimum Vision confidence for the wrist, index finger and middle MCP (§1B.7 uses the same 0.3).
    public var handJointMinConf: Double = 0.3
    /// docs/AIM_AND_VISUALS.md §4: 1 = MediaPipe Hand Landmarker (3D points), 0 = Apple Vision
    /// (2D). MediaPipe falls back to Vision by itself if it cannot start.
    public var handTracker: Int = 1
    /// MediaPipe delegate: true = GPU, false = CPU (D7 picks the cheaper on the iPhone 12).
    public var handMpGpu: Bool = true
    public var handMpMinDetect: Double = 0.5
    /// Presence and tracking lowered from MediaPipe's 0.5 (2027-01-01, first MediaPipe test:
    /// the fingertip dropped out): below them MediaPipe drops the track and searches the
    /// whole picture again, which fast or blurred hands often fail.
    public var handMpMinPresence: Double = 0.4
    public var handMpMinTracking: Double = 0.3
    /// After the hand drops out, keep the crosshair where it was for this long (ms); 0 = off.
    public var aimCoastMs: Double = 250
    /// Length of one recording, seconds (§1B.6, §19.5).
    public var recDurationS: Double = 60
    public var recLeadInS: Double = 3

    // §1B.2 aim filter in room space
    /// `AimSpace` of §1B.2: true aims in room space (`RoomAimFilter`, the shot ray from the
    /// lookback sample's own camera pose); false keeps the viewport filter of §7.4. Off until
    /// the portrait camera mapping is checked on the device (docs/DEVICE_TEST.md §8).
    public var aimRoomSpace: Bool = false
    public var aimSigmaZRad: Double = 0.004
    public var aimSigmaARadS2: Double = 12
    public var aimV0RadS: Double = 1.5
    public var reticlePredictMaxMs: Double = 80

    // docs/AIM_AND_VISUALS.md §2: the finger ray and where the crosshair lands
    /// 1 = finger ray (falls back to the sight ray by itself, §2.6), 0 = always the sight ray.
    public var aimStyle: Int = 1
    public var aimFingerLineWeight: Double = 0.75
    public var aimFingerMinDepthM: Double = 0.12
    public var aimFingerMaxDepthM: Double = 0.90
    public var aimFingerMaxRmsPx: Double = 12
    /// +1: MediaPipe's world z grows away from the lens; -1 flips it ((U), device check D3).
    public var aimFingerZSign: Double = 1
    /// The finger ray's direction filter (the sight ray keeps `aimSigmaZRad`, `aimSigmaARadS2`).
    public var aimFingerSigmaZRad: Double = 0.010
    public var aimFingerSigmaARadS2: Double = 4
    /// The fingertip position filter, metres and metres / s^2.
    public var aimOriginSigmaZM: Double = 0.008
    public var aimOriginSigmaAMs2: Double = 3
    /// No surface found: the crosshair sits this far along the ray, or at the last surface's
    /// range if that is under `aimLandingHoldMs` old.
    public var aimLandingFallbackM: Double = 6
    public var aimLandingHoldMs: Double = 1000
    /// The dashed line from the fingertip to the crosshair while cocked.
    public var aimLine: Bool = true

    // §5.1 Kalman filters: measurement sigma and acceleration sigma per signal
    public var fingertipSigmaZ: Double = 0.004      // viewport units
    public var fingertipSigmaA: Double = 8          // viewport units / s^2
    public var remoteSigmaZM: Double = 0.01
    public var remoteSigmaAMs2: Double = 4          // m / s^2
    public var palmSigmaZM: Double = 0.02
    public var palmSigmaAMs2: Double = 6            // m / s^2
    public var gateSigma: Double = 5
    public var gateMaxSkips: Int = 3
    public var predictMaxMs: Double = 250

    // §1B.3 shot effects
    public var muzzleDistM: Double = 0.45
    public var tracerMaxM: Double = 30
    public var tracerSpeedMs: Double = 80           // m / s
    public var tracerFadeS: Double = 0.08
    public var tracerPool: Int = 12
    public var impactPool: Int = 8

    // §1B.4 bot opponent and loopback transport
    public var loopbackDelayMs: Double = 20
    public var loopbackJitterMs: Double = 10
    public var loopbackLossPct: Double = 2
    public var botDistanceM: Double = 3.0
    public var botStrafeHalfM: Double = 1.0
    public var botReloadS: Double = 1.8
    public var botKillcamS: Double = 1.5
    public var botDrawMinS: Double = 1.5
    public var botDrawMaxS: Double = 3.5
    // The director's ends: `Easy` at skill 0, `Hard` at skill 1.
    public var botIntervalEasyS: Double = 2.4
    public var botIntervalHardS: Double = 0.9
    public var botHitEasy: Double = 0.25
    public var botHitHard: Double = 0.70
    public var botTelegraphEasyS: Double = 0.80
    public var botTelegraphHardS: Double = 0.35
    public var botSpeedEasyMs: Double = 0.6         // m / s
    public var botSpeedHardMs: Double = 1.4         // m / s
    public var botSkillStart: Double = 0.50
    public var botSkillUp: Double = 0.10            // the player killed the bot
    public var botSkillDown: Double = 0.15          // the bot killed the player

    // §1B.7 camera-based correction
    public var bodyPoseHz: Double = 10
    /// Body detection in the Practice Range, where nobody else plays (§1B.7: off). Set
    /// true to test player detection there.
    public var bodyPoseInPractice: Bool = false
    public var bodyPoseMaxRangeM: Double = 12
    public var bodyJointMinConf: Double = 0.3
    public var assocGateDeg: Double = 15
    public var assocAmbiguityRatio: Double = 0.6
    public var assocMaxResidualM: Double = 0.75
    public var neckBelowPhoneM: Double = 0.20
    public var headAboveNeckM: Double = 0.20
    public var driftQM2PerS: Double = 0.0004
    public var driftRM: Double = 0.10
    public var driftP0M: Double = 0.30
    public var driftMaxM: Double = 1.0
    public var snapMaxAgeMs: Double = 150
    public var hostCheckRadiusM: Double = 1.25

    // §6 sync marker
    public var syncWindowS: Double = 1.0
    public var syncMinSamples: Int = 20
    public var syncMaxYawStdDeg: Double = 1.0
    public var syncMaxPosStdM: Double = 0.01
    public var syncHostMaxSpeedMs: Double = 0.05    // m / s
    public var syncMarkerMaxTiltDeg: Double = 30
    public var syncRangeMinM: Double = 0.3
    public var syncRangeMaxM: Double = 0.8
    public var syncMinSpanS: Double = 0.8
    /// The marker's centre from the rear camera, phone upright, seen from the front (iPhone 12).
    public var markerRightM: Double = -0.022
    public var markerUpM: Double = -0.045

    // §8 hit test
    public var hitSphereRadiusM: Double = 0.25
    public var headBackOffsetM: Double = 0.15
    public var minRangeM: Double = 1.0
    public var maxRangeM: Double = 30
    /// The wall check against people (§8.1).
    public var coverCheck: Bool = true
    public var coverMinAreaM2: Double = 0.005
    public var coverMinPixels: Int = 4
    public var coverWindowMs: Double = 150
    public var ownHandMaxM: Double = 1.0
    public var depthTolMinM: Double = 0.75
    public var depthTolFrac: Double = 0.25
    public var obscuredMinFraction: Double = 0.20

    // §10.2 match flow; §17 Phase 3 duel
    public var tdmTimeLimitS: Double = 300
    public var duelKillTarget: Int = 5
    public var duelTimeLimitS: Double = 180

    // §11 killcam
    public var clipFps: Double = 15
    public var clipJpegQuality: Double = 0.60
    public var clipChunkBytes: Int = 32_000

    public init() {}
}

/// Holds the tuning in use and applies override files to it (PLAN.md §1B.6).
public struct TuningStore: Sendable {
    public struct ApplyResult: Sendable, Equatable {
        /// False when the file was rejected; `current` is then unchanged.
        public var applied: Bool
        /// Keys in the file that are not `Tuning` properties. Logged, not fatal.
        public var unknownKeys: [String]
        /// Why the file was rejected, or nil.
        public var error: String?
    }

    public private(set) var current = Tuning()

    public init() {}

    /// Replaces `current` with the built-in defaults overridden by every known key in
    /// `json` (a JSON object). A key absent from the file is back at its default.
    /// A file that is not a JSON object, or that gives a known key a value of the wrong
    /// type (e.g. 2.5 for an integer field), is rejected whole.
    public mutating func apply(json: Data) -> ApplyResult {
        do {
            guard let overrides = try JSONSerialization.jsonObject(with: json) as? [String: Any] else {
                return ApplyResult(applied: false, unknownKeys: [], error: "top level is not a JSON object")
            }
            let defaultsData = try JSONEncoder().encode(Tuning())
            guard var merged = try JSONSerialization.jsonObject(with: defaultsData) as? [String: Any] else {
                return ApplyResult(applied: false, unknownKeys: [], error: "defaults did not encode to an object")
            }
            var unknown: [String] = []
            for (key, value) in overrides {
                if merged[key] == nil {
                    unknown.append(key)
                } else {
                    merged[key] = value
                }
            }
            let mergedData = try JSONSerialization.data(withJSONObject: merged)
            current = try JSONDecoder().decode(Tuning.self, from: mergedData)
            return ApplyResult(applied: true, unknownKeys: unknown.sorted(), error: nil)
        } catch {
            return ApplyResult(applied: false, unknownKeys: [], error: String(describing: error))
        }
    }
}
