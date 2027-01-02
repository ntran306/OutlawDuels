# OutlawDuels — PLAN

AR combat game for iPhone. Players stand in the same real room, on the same Wi-Fi.
Gun players aim a finger gun through the rear camera and fire by dropping the thumb.
Bow players (second) aim the phone and draw with a fist seen by the selfie camera.
Hits are decided on the shooter's phone against the other phones' tracked positions.

Written 2026-11-09. Predecessor and algorithm source: `D:\Projects\FletchFlow` (desktop
Python prototype, branch `dev`). Every constant quoted from it names its source file.

Legend used throughout:

- **(T)** = tunable; the number is the starting value.
- **(U)** = unverified on a device or against current documentation. Each (U) is covered
  by a feasibility test in §4 or a check in §16.
- **(P)** = ported unchanged from FletchFlow.

---

## 1. Settled decisions

| Topic | Decision |
|---|---|
| Dev machine | Windows 11 laptop. Builds run on a GitHub Actions macOS runner; the old Mac cannot build (§1A.1). |
| Test devices | iPhones only. First test phone: iPhone 12 Pro on iOS 26.6.1 (corrected 2027-01-02). |
| Engine | **Native Swift, decided 2026-11-13** (§1A.2): ARKit + RealityKit, Network.framework, Core Haptics, MediaPipe Tasks. The user wants to learn Swift. |
| Order | Gun mode first, bow second. |
| Shared coordinate frame | Every client scans a marker on the host's screen (§6). |
| Hit decision | Shooter's phone: ray through a 0.25 m sphere, target in frame, >= 30 % people-mask pixels at the target's range, excluding the shooter's own hand (§8). Host only sanity-checks and applies damage. |
| Network | One phone hosts over the LAN with Network.framework (UDP 7777 plus TCP 7778, §10). No dedicated server. |
| Modes for testing | `PracticeRange` (with calibration) and `TeamDeathmatch`. |
| Killcam | 5 s from both points of view on a kill (§11). |
| Rankings | Behind `ILeaderboardService`; backend swappable (§12). |
| Repo | `D:\Projects\OutlawDuels`, new, separate from FletchFlow. |

Not settled: see §15 (Open decisions).

---

## 1A. Design update, 2026-11-13

Decisions made by the user after the first draft. **Where this section conflicts with a
later section, this section wins.** The engine was chosen on 2026-11-13 (§1A.2, native
Swift) and the later sections were rewritten to match; where a later section still names
Unity, C# or Netcode it is a leftover to fix.

### 1A.1 Hardware and builds

| Item | Value | |
|---|---|---|
| Build machine | **Decided 2026-11-13:** GitHub Actions macOS runner (§2.1), unsigned `.ipa` | The spare Mac is out: it runs macOS 10.15 (Catalina) and Software Update offers nothing newer. Catalina's ceiling is Xcode 12.4, and the phone's iOS 26.6.1 needs Xcode 26 (U). |
| Install path | **Decided 2026-11-13:** Sideloadly on the Windows laptop signs the `.ipa` with a free Apple ID and installs over USB | Already installed. Free signing expires after 7 days (re-sign weekly), and the free account limits active apps and capabilities (U: 3 apps). The phone needs Developer Mode on. No debugger: debug from logs. |
| Release path | Apple Developer Program (US$99/year) when the user wants to release | Replaces the 7-day expiry with TestFlight. Not needed for development. |
| Spare Mac | Not a build machine | Revisit only if a Mac that runs macOS Sequoia 15.6 or newer (U) becomes available |
| Test phone | iPhone 12 Pro (`iPhone13,3`, A14, LiDAR), iOS 26.6.1 | Confirmed by the user 2027-01-02; written as iPhone 12 until then. What LiDAR adds: `docs/DEPTH.md`. The oldest supported phone is still without it |
| Minimum device | iPhone 12, iOS 17.0 | (T) replaces "iPhone 11" in §2 |
| Windows laptop | Editing, planning, and `swift test` on the pure-Swift `Core` package (§3, §13.2) | (U) the Swift Windows toolchain builds it; see §16 |

A macOS virtual machine on the Windows laptop is ruled out: Apple's licence does not allow
it, and the iPhone simulator has no camera or AR, so it could not test this game.

### 1A.2 Engine: native Swift, decided 2026-11-13

| Item | Value |
|---|---|
| Decision | Native Swift. The user chose it to learn Swift. Unity is dropped; §2, §3, §5, §6, §10, §11, §12, §13, §14.2 and §17 were rewritten on this date. Algorithms, constants, state machines and feasibility questions are unchanged. |
| Stack | SwiftUI shell, ARKit + RealityKit (`ARView`), Network.framework, Core Haptics, MediaPipe Tasks (Swift package, §1B.1 #8), Swift Testing |
| What it costs | No Android. No Xcode on the user's machine: no previews, no debugger, and compile errors appear only in the cloud build or in `swift test` on the Core package. Every device change goes through the §2.1 loop, 15–25 min (T). |
| How the cost is limited | All logic lives in the pure-Swift `Core` package (§3), tested on Windows in seconds. The app target holds only code that must touch Apple frameworks. |
| What it gives | Direct access to people segmentation with depth, collaborative sessions and Core Haptics. |

Networking (§10) uses Network.framework with the QR join. MultipeerConnectivity is a
possible later replacement that might remove the need for shared Wi-Fi (U); it is not
planned.

### 1A.3 Health, damage, ammunition

| Constant | Value | |
|---|---|---|
| `MAX_HP` | 100 | |
| `GUN_BASE_DAMAGE` | 10 | (T) replaces `GUN_DAMAGE` 25 in §8 |
| `BOW_BASE_DAMAGE` | `50 + 50 * firePower` | (T) unchanged from §9.3 |
| `RESIST_FLOOR` | 0.5 | (T) damage multiplier at 0 HP |
| `GUN_MAG_SIZE` | 6 | (T) |
| `RELOAD_HAND_OFF_MS` | 300 | (T) equals `GUN_HAND_LOST_MS` |
| Fire rate | No limit beyond the trigger's own re-cock rule (`GUN_MIN_REFIRE_MS` 150, §7.3) | "as fast as the player can handle" |

Resistance, applied by the host when it accepts a hit:

```
multiplier = RESIST_FLOOR + (1 - RESIST_FLOOR) * hpBefore / MAX_HP      1.0 at 100 HP, 0.5 at 0 HP
damage     = max(1, round_half_up(baseDamage * multiplier))
```

With the starting values a full-health player dies to the 14th gun hit (10, 10, 9, 9, 8,
8, 7, 7, 7, 6, 6, 6, 5, 5), not the 10th.

Magazine (gun only; the bow has unlimited arrows):

| From | To | Condition | Effect |
|---|---|---|---|
| LOADED(n), n >= 2 | LOADED(n-1) | `GunTrigger` emits a shot | Shot fires |
| LOADED(1) | EMPTY | `GunTrigger` emits a shot | Shot fires; event `empty` |
| EMPTY | EMPTY | `GunTrigger` emits a shot | No shot; event `dry` (click sound, dry-fire haptic) |
| LOADED(n) with n < 6, or EMPTY | LOADED(6) | Tracker reports no hand for >= 300 ms | Event `reload` (cock sound) |

Taking the hand out of frame is the reload, as in an arcade light-gun game. It also
reloads a partly used magazine.

### 1A.4 Bow: accuracy circle, walls

```
a         = clamp(drawHeldSec / BOW_FULL_ACCURACY_S, 0, 1)     drawHeldSec = time since NOCKED -> DRAWN (§9.2)
spreadDeg = BOW_SPREAD_MAX_DEG * (1 - a)
```

| Constant | Value | |
|---|---|---|
| `BOW_SPREAD_MAX_DEG` | 6.0 | (T) half-angle of the cone at the start of the draw |
| `BOW_FULL_ACCURACY_S` | 1.2 | (T) |
| `BOW_GOLD_DEG` | 0.5 | (T) the circle turns gold at or below this |

The arrow leaves along the aim direction deflected by a uniformly random point in the disc
of angular radius `spreadDeg`. The reticle is a circle whose on-screen radius is the
projection of `spreadDeg`: large at first, shrinking, gold when fully accurate. Arrow speed
still comes from `firePower` (§9.3).

Arrows pass through walls by design: bow hits use condition 1 of §8 only. This replaces
the "fallback" wording in §9.4. Whether the bow player gets a see-through view still
depends on F4.

### 1A.5 Screen layout during play

| Element | Position | Content |
|---|---|---|
| Camera view | Full screen | Rear camera passthrough |
| Health and ammunition | Top left | HP bar 0–100; gun: 6 pips; bow: infinity mark |
| Menu | Top right, 44 x 44 pt | Three-bar button; opens pause, leave, settings |
| Self view | Bottom right, 90 x 120 pt (T) | See below |
| Reticle | At the aim point | Gun: dot. Bow: accuracy circle of §1A.4 |
| Low-health effect | Screen edges | Red vignette, opacity `0.6 * (1 - hp / 100)^2` (T); plus a pulse on every hit taken. Drawing in `docs/GUI.md` §5.1: colour only, cartoony, no blood |

Nothing else is drawn except tracers, hit markers and the players' colour markers (§1B.8).

Self view (U): with the rear camera tracking the room, ARKit supplies the user's face
position and expression (`userFaceTrackingEnabled`, `ARFaceAnchor`) but no front-camera
picture. In gun mode the corner therefore shows a simple drawn face driven by the face
anchor, or is hidden. Feasibility test F5: on the iPhone 12, confirm
`ARWorldTrackingConfiguration.supportsUserFaceTracking` is true and that enabling it keeps
render >= 55 fps with hand tracking on. In bow mode the front camera is the live feed (F4).

### 1A.6 Haptics

| Event | Pattern | |
|---|---|---|
| Shot fired | One transient: intensity 0.8, sharpness 0.9 | (T) |
| Hit taken | Continuous 0.30 s: intensity `0.6 + 0.4 * (1 - hpAfter / 100)`, sharpness 0.3 | (T) stronger at low health |
| Dry fire | One transient: intensity 0.3, sharpness 0.5 | (T) |

(U) whether the vibration disturbs hand tracking or position tracking; measured in M1.

### 1A.7 Killcam clips

Unchanged from §11: memory only, dropped after playback, no save to the camera roll in
v1. Players who want a clip use the iPhone's own screen recording. Saving to Photos is
listed in §18.

### 1A.8 Network fallback

| Order | Path | |
|---|---|---|
| 1 | All phones on the same Wi-Fi | As §10 |
| 2 | Host turns on Personal Hotspot; clients join it; same join QR | (U) host address on its own hotspot, expected 172.20.10.1 |

Networks that block phone-to-phone traffic are out of scope for now.
MultipeerConnectivity may make both paths unnecessary (U), but is not planned (§1A.2).

### 1A.9 Tracking other players

| Layer | Method | Status |
|---|---|---|
| Position source | Each phone tracks itself and sends its pose (§5, §10) | Kept. The only method that works through walls, which the bow needs. |
| Frame alignment | Marker sync (§6) **or** ARKit collaborative session (`isCollaborationEnabled`, `ARParticipantAnchor`) | F1 now measures both and keeps the one with the lower p95 error. Apple advises up to 4 participants for collaborative sessions, so matches above 2 v 2 keep the marker. |
| At the shot | Depth-aware people check near the predicted position (§8 condition 3) | Kept |
| Between packets | Kalman prediction (§5.1) | Kept |
| During the match | Camera-based correction: body pose detection, matched to players, feeding a slow drift filter and a snap at the shot (§1B.7) | **Added 2026-11-13** |
| Ultra-wideband ranging | Not used | Direction between phones needs a stationary target |

### 1A.10 Feature sub-plans

Detailed plans per feature are written in separate sessions; this file stays the
high-level plan. None has been started. Candidates, in phase order (§17): toolchain,
recorder and live tuning (Phase 0, §1B.6); Kalman and room-space aim (Phase 1, §1B.2);
finger gun detection from recordings (Phase 1, §7); shot resolution and effects (Phase 1,
§1B.3); Practice Range with magazine and HUD (Phase 2); bot duel (Phase 3a, §1B.4);
networking and frame alignment (Phase 3b).

Written: **Feel, effects and latency** — `docs/FEEL.md` (2026-12-23): sound variants and sources, the revolver cylinder HUD, streaks, live hints, and a shot latency budget (about 50–90 ms from thumb drop to flash and sound (U)) reached with 60 Hz hand tracking while the gun is up.

Written: **Pointing aim, trigger, zoom and 3D models** — `docs/AIM_AND_VISUALS.md` (2026-12-31, after the user's first device run): the shot ray from the finger's own axis (MediaPipe 3D hand points placed by a closed-form fit) with the crosshair at the ray's landing point, 3D trigger measures and per-player calibration, the muzzle flash at the fingertip, digital camera zoom, Blender-made hand, dummy and targets with baked fall clips. Not built.

Written: **GUI, theme, animations and audio** — `docs/GUI.md` (2026-11-16, "High Noon"
direction chosen by the user; built before the remaining Phase 0 steps). Its audio list
replaces the FletchFlow sound export of §14.1.

---

## 1B. Review and phase order, 2026-11-13 (second pass)

Result of a review of the whole plan against the user's priorities: the Kalman filter, finger
gun detection, trajectory and effects first; then a basic minigame; then multiplayer finger
gun as the main goal. **Like §1A, this section wins over later sections on conflict.** The
phase order itself is in §17; what the user must do, pay for and install is in §19.

### 1B.1 What changed and why

| # | Change | Reason | Detail |
|---|---|---|---|
| 1 | The first device build is a recorder, not a game | No debugger and a 15–25 min build loop. Record hand and camera-pose data once, then build detection, filtering and trajectory on Windows against the recordings, in seconds per try. | §1B.6, Phase 0 |
| 2 | Live tuning and log upload exist from Phase 0 | The plan has dozens of (T) constants; changing one must not cost a build. | §1B.6 |
| 3 | Aim is filtered as a direction in the room, not a position on screen | The phone moves a lot. ARKit already knows the phone's rotation at 60 Hz, so only the hand's own jitter should be smoothed. | §1B.2 |
| 4 | A shot resolves to an impact point, and the effects are specified | "Trajectory and effects" had no specification. | §1B.3 |
| 5 | Bot opponent on the device, over `LoopbackTransport` | The user owns one iPhone. The whole multiplayer path (pose stream, prediction, hit test, damage, respawn) runs on one phone before a second is borrowed. | §1B.4 |
| 6 | Printed marker as a third alignment method | Yaw error scales inversely with marker size: a 190 mm print should give about 3x less than the 60 mm on-screen marker (U). It also needs no `CAMERA_TO_SCREEN` guess and no host holding still. | §1B.4 |
| 7 | First multiplayer target is 1 v 1 on two phones | Smallest slice that proves the idea; 4 phones come later. | Phase 3 |
| 8 | MediaPipe through Swift Package Manager, not CocoaPods | Google's setup guide now lists SwiftPM products. This removes CocoaPods, the `Podfile` and the Xcode workspace. (U) product name and a pinned revision. | §2 |
| 9 | The hand tracker is chosen by measurement | Apple Vision needs no dependency and is the lightest option but gives 2D points; MediaPipe gives 3D points. The recorder logs both on the same frames and the choice is made offline. | Phase 1 |
| 10 | People segmentation runs only in a live match against a human | It is the costliest ARKit feature, and solo and bot play do not need it. | §1B.5 |
| 11 | Camera-based correction of other players' positions | The phones' maps drift apart during a match; nothing corrected that during play. | §1B.7 |
| 12 | Players are marked by colour; the maximum is 10 players (5 v 5) | The user's decisions of 2026-11-13. | §1B.8 |
| 13 | Handshake with a version check, sender checks, shot validity window, separate channel for clips, state repair, screen-lock and permission handling | Gaps found in a system design review. | §1B.9 |

### 1B.2 Aim filter in room space

Replaces "fingertip viewport position smoothed" in §5.1 and §7.4. For each hand result `k`
(time `t_k` = `ARFrame.timestamp`, camera pose `C_k` of that frame, fingertip viewport point
`f_k`):

```
r_k     = unit ray through f_k in camera space (from the frame's intrinsics)
d_k     = rotation(C_k) * r_k                      direction in the phone's local AR frame
yaw_k   = atan2(-d_k.x, -d_k.z)                    §5 convention; unwrapped against yaw_(k-1)
pitch_k = asin(d_k.y)
state   = KalmanCv2D over (yaw, pitch), §5.1 equations
```

| Constant | Value | |
|---|---|---|
| `AIM_SIGMA_Z_RAD` | 0.004 | (T) about 0.23 degrees, 2 px of a 480 px input at a 60 degree field of view |
| `AIM_SIGMA_A_RAD_S2` | 12 | (T) |
| `AIM_V0_RAD_S` | 1.5 | (T) |
| `RETICLE_PREDICT_MAX_MS` | 80 | (T) as §5.1 |

- Reticle at render time `t`: the filter's prediction at `min(t, t_k + 80 ms)`, turned back
  into a direction and projected with the **current** camera pose. Phone shake between hand
  results therefore does not move the reticle off the target.
- Shot: direction = the filtered state stored at the lookback sample's time (§7.3); origin =
  the camera position of that sample. A shot never uses a prediction.
- `AimSpace { room, viewport }` (T) is switchable in the Practice Range next to
  `SmootherKind`, so both spaces and both filters can be compared with the same hand.

```swift
// Core/Sources/Core/Gun/AimSample.swift
public struct AimSample: Sendable {
    public var timeSec: Double        // ARFrame.timestamp
    public var cameraPose: Pose       // local frame, metres
    public var yawRad: Float          // filtered
    public var pitchRad: Float        // filtered
    public var trigger: Float         // §7.2 measure at this sample
}
```

**As built 2026-12-23** (`Core/Sources/Core/Gun/RoomAim.swift`, tests in `RoomAimTests.swift`):
`r_k` comes from `PortraitCamera.cameraRay(viewport:)`, which undoes the aspect-fill crop and
the portrait quarter turn (screen right = camera +Y, screen down = camera +X; (U) until the
device check) before the pinhole intrinsics. Yaw is unwrapped against the filter's own
prediction. `RoomAimFilter.reticleViewport(at:currentPose:camera:)` and `shotRay(nowSec:)`
implement the two bullets above; `RoomAimConfig(tuning:)` reads the `aim...` keys. Finding
from the tests: with `AIM_SIGMA_Z_RAD` 0.004 and `AIM_SIGMA_A_RAD_S2` 12 the steady-state gain
is about 0.9 at 30 Hz, so white noise of sigma_z is reduced only ~10 %; the Phase 1 jitter
criterion will likely need a lower `aimSigmaARadS2`, chosen from recording 7 of §19.5. Wired into
the App 2026-12-23 behind `Tuning.aimRoomSpace` (default false, live-switchable): the reticle is
the room direction projected with the hand result's own camera pose (not yet each rendered
frame's), and the Practice Range shot uses `shotRay(nowSec:)` instead of `ARView.ray(through:)`.

### 1B.3 Shot resolution and effects

The gun is hitscan: the hit is decided at the instant of the shot along a straight ray. The
tracer is drawn travelling for feel only.

```swift
// Core/Sources/Core/Combat/ShotResolver.swift
public enum ImpactKind: UInt8, Sendable { case none = 0, surface = 1, rangeTarget = 2, player = 3 }

public struct SurfaceHit: Sendable {          // supplied by the App from an ARKit raycast
    public var point: Vec3                    // local frame, metres
    public var normal: Vec3                   // unit
    public var rangeM: Float
}

public struct ShotResult: Sendable {
    public var ray: Ray                       // local frame; origin = camera position at the lookback sample
    public var muzzle: Vec3                   // local frame; where the tracer starts
    public var impact: Vec3                   // local frame; where the tracer ends
    public var impactNormal: Vec3             // unit; (0, 0, 0) when kind == .none
    public var kind: ImpactKind
    public var rangeM: Float                  // origin to impact
    public var targetId: UInt8                // range target index or player id; 255 = none
}

public func resolveShot(ray: Ray, targets: [TargetSphere], surface: SurfaceHit?, muzzleDistM: Float) -> ShotResult
```

| Step | Rule |
|---|---|
| 1 | Nearest `TargetSphere` (range target, bot or player) the ray passes through, by `HitMath` (§8 condition 1). For a human player, conditions 2 and 3 of §8 must also hold. |
| 2 | If none: the App's surface hit, from `ARSession.raycast(ARRaycastQuery(origin:direction:allowing: .estimatedPlane, alignment: .any))`, first result. (U) how far and how reliably this works on a phone without LiDAR. |
| 3 | If none: `impact = origin + direction * TRACER_MAX_M`, `kind = .none`. |
| Muzzle | `muzzle = origin + direction * muzzleDistM`; `muzzleDistM` = human depth at the fingertip pixel when people segmentation is on, clamped to 0.20–0.80 m, otherwise `MUZZLE_DIST_M`. |

Bots and range targets are not hidden by real surfaces in v1 (people are, by the camera's people maps, §8.1): the surface estimate on a non-LiDAR phone is
too coarse to trust for that.

| Constant | Value | |
|---|---|---|
| `MUZZLE_DIST_M` | 0.45 | (T) |
| `TRACER_MAX_M` | 30 | (T) equals `MAX_RANGE_M` |
| `TRACER_SPEED_MS` | 80 | (T) visual only |
| `TRACER_FADE_S` | 0.08 | (T) |
| `TRACER_POOL` | 12 | (T) |
| `IMPACT_POOL` | 8 | (T) |

| Effect | Specification |
|---|---|
| Tracer | Unlit emissive box 0.006 x 0.006 x L m, L = min(2.0, range); travels muzzle to impact at 80 m/s, then fades over 0.08 s. Pooled. |
| Muzzle flash | Unlit additive quad, 0.06 m, at the muzzle, 0.05 s. |
| Surface impact | Unlit ring facing along `impactNormal`, growing 0.05 m to 0.12 m over 0.15 s, then gone. Pooled. |
| Target hit | Screen-space hit marker at the reticle for 0.12 s; sound `hit`, or `bull` for the centre ring (§13.1). |
| Miss | Sound `ricochet` when `kind == .none` (`docs/GUI.md` §8; was `miss`). |
| Shot | Sound `shot`; haptic of §1A.6; the reticle kicks up 0.01 viewport and recovers in 0.10 s (T). The camera picture does not move. |

Budget (T): at most 30 effect entities alive, unlit materials only, no shadows.

**Look and the interim version (2026-11-26):** the effects are cartoony and never bloody;
their drawing, timing and the hit-taken effects (red screen edges, HUD shake, haptic) are
specified in `docs/GUI.md` §5.1. Until `ShotResolver` and ARKit raycasts exist they are
drawn in screen space at the fingertip and the lookback aim point.

### 1B.4 Bot opponent and printed marker

**Bot (rewritten 2026-12-24).** `Core/Sources/Core/Match/BotPlayer.swift` is a player like
any other: it drives the same `MatchClient` (§10.6) as a phone, over `LoopbackTransport`,
and moves along a scripted path in the shared frame. `BotDuel` (same folder) puts host,
local player, bot and director together; the app only draws and passes on shots.

| Path | Parameters (T) |
|---|---|
| `still` | position |
| `strafe` (the duel's) | centre 3.0 m in front of the player at the round's start, half-width 1.0 m, speed from the director |
| `walkSquare` | side 2.0 m |

The bot's gun, as a transition table. `due` is the time of its next shot:

| From | To | Condition | Effect |
|---|---|---|---|
| IDLE | WAIT | phase STANDOFF or LIVE, bot ALIVE, an enemy ALIVE | `due` = now + random 1.5–3.5 s, so the player can always draw first |
| WAIT | RAISE | now >= `due` - telegraph | Rolls hit or miss and locks the aim: at the enemy's head sphere as it is now, or 0.45–0.90 m from its centre for a miss. The arm comes up, on screen and as `isAiming` |
| RAISE | WAIT | now >= `due` | Fires along the locked line; `due` += interval x random 0.75–1.25, plus `BOT_RELOAD_S` after every 6th shot |
| any | IDLE | bot not ALIVE, or no enemy ALIVE, or another phase | |

The aim is locked when the arm comes up, so **stepping or ducking more than 0.25 m during
the telegraph dodges the shot**. That, not the dice alone, decides who is hit. The bot stands
still while dead and in every phase but STANDOFF and LIVE.

**Director (bot duels only, decided 2026-12-24).** `BotDirector` holds one number, `skill`
0...1, and turns it into the bot's settings by straight-line interpolation:

| Setting | skill 0 | skill 1 | |
|---|---|---|---|
| Interval between shots | 2.4 s | 0.9 s | (T) |
| Hit chance against a player who stands still | 0.25 | 0.70 | (T) |
| Telegraph | 0.80 s | 0.35 s | (T) |
| Strafe speed | 0.6 m/s | 1.4 m/s | (T) |

| Event | Change of `skill` (clamped to 0...1) |
|---|---|
| The player kills the bot | +0.10 (T) |
| The bot kills the player | -0.15 (T) |

It starts at 0.50 (T), is kept between duels (`UserDefaults` key `botSkill`), and the results
screen shows it as "BOT LEVEL 1–10", so nothing is hidden. **There is no director between
people:** quietly helping one friend against the other would make a win worth nothing. If
players of very different skill want to be even, that is an open handicap both see in the
lobby (fewer starting HP or a higher `resistFloor`), not planned before two phones can play.

| Constant | Value | |
|---|---|---|
| Loopback delay / jitter / loss | 20 ms / 10 ms / 2 % | (T) |
| `BOT_DISTANCE_M` | 3.0 | (T) |
| `BOT_RELOAD_S` | 1.8 | (T) the player's opening to press |
| `BOT_KILLCAM_S` | 1.5 | (T) replaces `KILLCAM_S` 5.0 in a bot duel, where there is no clip to watch |

On the device the app runs host, local player and one bot. The bot is drawn as a flat-shaded
outlaw whose head is exactly the 0.25 m hit sphere: what you see is what you can hit. Shots
at it use §8 conditions 1 and 2 only (there is no person to segment). Bots take damage, die
and respawn through the real `LifeStateMachine`. Pausing stops the clock that host, bot and
network share, so nothing moves on.

**Printed marker.** The same `sync_marker.png` printed at 190 mm x 190 mm on A4. The user
measures the printed width with a ruler and enters it in the app (default 0.190 m). Each
phone detects it with `ARWorldTrackingConfiguration.detectionImages` and takes the shared
frame from it directly:

| Marker pose | Rule | Shared +Z |
|---|---|---|
| Flat (floor or table) | `abs(normal . up) > 0.7` | the image's top-to-bottom edge direction, projected onto the horizontal plane |
| Upright (wall) | otherwise | the image's outward normal, projected onto the horizontal plane |

Origin = marker centre, +Y up. Acceptance constants are those of §6 without the host speed
limit. A player can re-sync at any time by looking at the sheet. F1 (§4) compares three
methods: on-screen marker (§6), printed marker, and collaborative session (§1A.9).

### 1B.5 Lightest setting per feature

| Feature | Setting | Why |
|---|---|---|
| AR session | `ARWorldTrackingConfiguration`; the 1280x720 at 60 fps entry of `supportedVideoFormats` (U: present on iPhone 12); `planeDetection = []`; `environmentTexturing = .none`; `isLightEstimationEnabled = false` | Smaller camera frames cut processing and heat. Nothing in the game uses lighting or reflections. |
| Rendering | `ARView.renderOptions = [.disableMotionBlur, .disableDepthOfField, .disableHDR, .disableGroundingShadows, .disableFaceMesh, .disablePersonOcclusion, .disableCameraGrain, .disableAREnvironmentLighting]`; unlit materials; pooled entities | The scene is a handful of overlays on the camera picture. |
| Hand tracking | One hand; every 2nd camera frame (30 Hz); 480x360 input (T); if the previous result has not returned, skip the frame, never queue | Queued frames add latency without adding information. |
| People segmentation | `frameSemantics = .personSegmentationWithDepth` only during a round (COUNTDOWN, STANDOFF, LIVE; the count gives it time to start) with at least one human enemy, §8.1 | §1B.1 #10 |
| Filters | 2-state Kalman per axis; a few dozen arithmetic operations per update | Already negligible; no optimisation needed. |
| Network | Fixed-size binary messages (§12), 28-byte poses at 20 Hz, reused buffers, no JSON on the wire | |
| Audio | One `AVAudioEngine`; buffers decoded once at launch; one `AVAudioPlayerNode` per sound family | No decoding during play. |
| Haptics | One `CHHapticEngine`; patterns built once, players reused | |
| Killcam | Not built until Phase 5 | Largest memory user (38.9 MB). |

Heat ladder, driven by `ProcessInfo.thermalState`:

| State | Action |
|---|---|
| `.nominal`, `.fair` | Full settings |
| `.serious` | Hand tracker 20 Hz; killcam capture off; tracer pool 6 |
| `.critical` | Hand tracker 15 Hz; people check uses the silhouette fallback of §8; on-screen warning |

### 1B.6 Recorder, live tuning and logs (Phase 0)

| Tool | Specification |
|---|---|
| Recorder | Writes `Application Support/OutlawDuels/telemetry/rec_<unixMs>.jsonl`. Line 1: `{"v":1,"intrinsics":[fx,fy,cx,cy],"imageSize":[w,h],"device":"..."}`. Then one line per hand-tracker frame: `{"t":sec,"cam":[px,py,pz,qx,qy,qz,qw],"mp":{"vp":[[x,y]x21],"w":[[x,y,z]x21],"score":s,"right":bool}|null,"vis":{"vp":[[x,y]x21],"conf":[c x21]}|null,"track":0|1|2}`. About 1.2 kB a line, 2.2 MB a minute at 30 Hz (T). |
| Recorder as built (2026-11-26) | Changes to the row above: the file is `Documents/telemetry/rec_<unixMs>_<slug>.jsonl` (Documents, so the Files app shows it; `<slug>` names the §19.5 recording). The header adds `viewAspect` (screen width / height, needed to rebuild the 2D measures), `label`, `app` and `os`. `vis` is `{"vp":[[x,y]x21],"conf":[c x21],"right":bool,"score":s}` with **all** 21 joints whatever their confidence, in viewport units; the confidence rule (`VisionHandRecord.sample`, `Tuning.handJointMinConf` 0.3 on the wrist, index finger and middle MCP) is applied on replay, so it can be retuned offline. `mp` is always null until step 0f. About 0.6 kB a line. Format and reader: `Core/Sources/Core/Hands/HandRecording.swift`. Laptop replay: `swift run --package-path Core odreplay build/device` prints lines, bad lines, duration, rate, hand %, shots, cocks and losses per recording (`--tuning tools/tuning.json` to try thresholds, `--times` for shot times). Controls: on the match screen with the Debug readout on: a chip that cycles the seven §19.5 recordings, and RECORD 60 S (3 s lead-in with ticks, `recLeadInS`, `recDurationS`); leaving the screen stops and keeps a partial file. |
| Dev server | `tools/devserver.py`, Python standard library only, port 8765. `GET /tuning.json` serves `tools/tuning.json`; `POST /telemetry/<name>` and `POST /log` save under `build/device/`. |
| App setting | "Dev server" field, e.g. `http://192.168.1.20:8765`. When set, the app polls `/tuning.json` every 2 s (T) and uploads logs every 5 s (T). Needs `NSAppTransportSecurity` > `NSAllowsLocalNetworking = true` for plain HTTP on the LAN. Without a server, recordings leave the phone through the share sheet (`UIFileSharingEnabled`). |
| Tuning | `Core/Sources/Core/Tuning/Tuning.swift`: one `Codable` struct with every named scalar (T) constant, defaults equal to this plan; JSON keys are the camelCase property names (`GUN_BASE_DAMAGE` is `gunBaseDamage`), plus `revision: Int`. Unnamed or non-scalar (T) values are added by the phase that first uses them. `TuningStore.apply(json:)` starts from the defaults and overrides fields present in the file, so a key removed from the file returns to its default; unknown keys are logged, not fatal; a file that is not a JSON object or gives a field the wrong type is rejected whole and the previous tuning stays. The HUD shows the tuning revision in use. |
| Log | `Core/Sources/Core/Log/Log.swift`. `Log.event(_ name: String, _ fields: [String: Double])` and `Log.message(_ name: String, _ text: String)` into a ring of 2,000 lines; one line is `{"e":name,"f":{...},"m":text?,"seq":n,"t":uptimeSec}`; overlay toggled with a three-finger tap; uploaded to the dev server. |

### 1B.7 Camera-based correction (decided 2026-11-13)

Each phone corrects where it believes the other players are, using what its own camera
sees. It runs on the viewer's phone only; nothing is sent. Detector: Vision
`VNDetectHumanBodyPoseRequest` on `ARFrame.capturedImage` (free, on-device, several people
per frame). Built in Phase 3b.

| Constant | Value | |
|---|---|---|
| `BODY_POSE_HZ` | 10 | (T) own serial queue; a frame is skipped if the previous one has not returned; the hand tracker has priority |
| `BODY_POSE_MAX_RANGE_M` | 12 | (T) runs only while at least one other living player is predicted on screen within this range |
| `BODY_JOINT_MIN_CONF` | 0.3 | (T) |
| `ASSOC_GATE_DEG` | 15 | (T) |
| `ASSOC_AMBIGUITY_RATIO` | 0.6 | (T) |
| `ASSOC_MAX_RESIDUAL_M` | 0.75 | (T) |
| `NECK_BELOW_PHONE_M` | 0.20 | (T)(U) a gun player holds the phone in front of the face, so the face is hidden and the neck is the anchor |
| `HEAD_ABOVE_NECK_M` | 0.20 | (T) |
| `DRIFT_Q_M2_PER_S` | 0.0004 | (T) offset random walk, 0.02 m per root second |
| `DRIFT_R_M` | 0.10 | (T) measurement standard deviation |
| `DRIFT_P0_M` | 0.30 | (T) initial standard deviation |
| `DRIFT_MAX_M` | 1.0 | (T) |
| `SNAP_MAX_AGE_MS` | 150 | (T) |

| Step | Rule |
|---|---|
| 1 Detect | Per person, anchor pixel = the neck joint if its confidence >= 0.3; else the midpoint of both shoulders if both >= 0.3; else the person is ignored. |
| 2 Predict | Per other player `i` on screen: expected neck `n_i = c_i + o_i - (0, 0.20, 0)`, where `c_i` is the phone position predicted by §5.1 for the frame time and `o_i` the current offset (below); project to a pixel; range `t_i`. |
| 3 Associate | Each detection takes the player with the smallest angular distance, if that distance <= 15 degrees and <= 0.6 x the second-smallest (or there is no second). A player takes at most one detection, the closest. Anything ambiguous is skipped for that frame. |
| 4 Measure | `z` = horizontal angular residual x `t_i`, in metres along `l`, the horizontal unit vector perpendicular to the line of sight. Rejected if `abs(z) > 0.75`. |
| 5 Update | Per player, a 2-state random-walk Kalman filter on `o_i = (ox, oz)` (`Core/Sources/Core/Filters/DriftOffsetFilter.swift`): `P += Q*dt*I`; `S = l^T P l + R^2`; `K = P l / S`; `o += K z`; `P = (I - K l^T) P`. Start `o = 0`, `P = 0.30^2 * I`. |
| 6 Use | The player's marker and the hit sphere of §8 use `c_i + o_i`. |
| 7 Snap at the shot | If player `i` has an associated detection no older than 150 ms at the firing frame, the head point for §8 is the point at range `t_i` on the ray through (anchor pixel raised by 0.20 m at that range), in place of `c_i + o_i`. |
| 8 Limit | `abs(o_i) > 1.0 m` for 5 s: the viewer is prompted to re-sync; the offset is clamped at 1.0 m. A re-sync by either phone resets `o_i` to 0 (§1B.9). |

Only the horizontal sideways error is corrected. Range error barely affects a ray test,
and both phones share gravity, so height agrees. The host's sanity check (§8) uses
`HOST_CHECK_RADIUS_M` 1.25 (T) = 0.25 + `DRIFT_MAX_M`, because the host does not know each
viewer's local offset.

(U) the detector's cost on an iPhone 12 next to hand tracking, and how well it finds a
person whose face is behind a phone. Both are measured in Phase 3b.

### 1B.8 Player colours and ten players (decided 2026-11-13)

Players are told apart by colour, not by name tag. `MAX_PLAYERS` = 10 (5 v 5). `playerId` is
0–9 and `colorIndex = playerId`.

| Index | Colour | Hex | Index | Colour | Hex |
|---|---|---|---|---|---|
| 0 | Blue | `#4E79A7` | 5 | Yellow | `#EDC948` |
| 1 | Orange | `#F28E2B` | 6 | Purple | `#B07AA1` |
| 2 | Red | `#E15759` | 7 | Pink | `#FF9DA7` |
| 3 | Teal | `#76B7B2` | 8 | Brown | `#9C755F` |
| 4 | Green | `#59A14F` | 9 | Grey | `#BAB0AC` |

| Item | Rule |
|---|---|
| Marker | Camera-facing disc, 0.12 m across, in the player's colour, 0.30 m above the corrected phone position (§1B.7). Shown for every other living player "for now" (T); whether enemies keep markers is a later balance decision. |
| Team play | A teammate's disc has a white outline 0.015 m wide; an enemy's has none. |
| States | Grey at 50 % opacity when UNTRACKED or DISCONNECTED; hidden when dead. |
| Own colour | A swatch beside the health bar (§1A.5). |
| Kill target | `TDM_KILL_TARGET = 5 x team size` (T): 10 at 2 v 2, 25 at 5 v 5. |
| Alignment | Collaborative sessions are advised for up to 4 participants, so above 4 players only the marker methods apply (§1B.4). |
| Hotspot | A Personal Hotspot may accept fewer than 9 clients (U); 5 v 5 assumes shared Wi-Fi. |

Load at 10 players: `PoseBatchMsg` is 4 + 28 x 10 = 284 bytes; the host sends
9 x (284 + 31) x 20 = about 57 kB/s (454 kbit/s) and receives 180 pose messages a second.

Ten phones are not available for testing, so 10 players are proven three ways (Phase 4): a
`Core` match with 10 `LoopbackTransport` players; the host iPhone serving 9 clients faked by
`tools/fakeclients.py` on the laptop (Python standard library, speaks `HelloMsg`,
`ClockPingMsg` and `DevicePoseMsg` along scripted paths over real Wi-Fi); and as many real
phones as can be borrowed.

### 1B.9 Robustness rules (system design review, 2026-11-13)

| Area | Rule |
|---|---|
| Version check | `PROTOCOL_VERSION: UInt16 = 1`, raised on any change to §12. Sideloaded phones can easily carry different builds; a mismatch is refused at join with a clear message on both screens. |
| Handshake | The client's first TCP message is `HelloMsg`. The host answers `WelcomeMsg`, or `JoinRejectMsg` and closes. Shapes below. The host reads `protocolVersion` before the rest, because another version's hello may not decode; so the type numbers of `hello` (1) and `joinReject` (3) and that first field never change in any version. |
| Join window | New players join in LOBBY only. Later, a `playerGuid` already in the match reconnects (§10.4); anyone else gets `matchInProgress`. |
| Datagram sender check | The host accepts a UDP message only from an address that holds an accepted TCP connection, and only if its `playerId` is that connection's slot. Others are dropped and counted. |
| Small-message latency | TCP connections set `NWProtocolTCP.Options.noDelay = true`, so a 17-byte `HitMsg` is not held back waiting to be batched. |
| Bulk data | Killcam clips (Phase 5) travel on a second TCP connection, port 7779, so a 1 MB clip never delays hits, health or state on port 7778. |
| Stalled client | If a client's unsent TCP data exceeds 256 kB (T) or is older than 3.0 s, the host drops that client; it then follows the reconnect rules of §10.4. |
| Shot validity | The host accepts a `ShotMsg` only if: the shooter was ALIVE or PROTECTED at `shot.serverTimeMs` (a PROTECTED player's shot counts and ends the protection, §10.3); the target was ALIVE at that time; `now - shot.serverTimeMs` is within -50 to +600 ms (T; see the next row); and (`shooterId`, `shotId`) is not among that shooter's last 64. A death counts from the moment the host applies the killing hit, not from that shot's own time, so a shot fired before the shooter heard of its death still counts and two players can kill each other. |
| Shot age (built 2026-12-24) | `serverTimeMs` is the lookback aim sample's time, up to 250 ms before the shot (§7.3), so a slow thumb pull left only 150 ms of the first limit, 400, for the network, less than one TCP retransmission. `NetConfig.shotMaxAgeMs` is 600 (T) = 250 lookback + 350 network; accepted at 590 ms, refused at 610 ms. Pose history stays 1.0 s, which covers it. |
| Health flicker (built 2026-12-24) | A `RosterMsg` sent just before a hit arrives by TCP after the hit's UDP copy and would raise the victim's health again until the next roster. For 300 ms (T) after applying a `HitMsg`, the client takes the lower of its own hp and the roster's for that target, unless a `LifeStateMsg` moved that player to PROTECTED in between. |
| Bad packets | Every decode is bounds-checked and throws; a bad message is dropped and counted, never a crash. |
| State repair | On connect and reconnect the host sends `WelcomeMsg`, `RosterMsg` and `MatchStateMsg`. During LIVE, `RosterMsg` (health, life state, score for everyone) is resent every 1.0 s, so any missed change heals within a second. |
| Re-sync | `DevicePoseMsg.flags` bits 1–3 carry the sender's alignment epoch (0–7, +1 on each accepted sync). When a receiver sees it change, it resets that player's position filter (§5.1) and drift offset (§1B.7). |
| Screen lock | `UIApplication.shared.isIdleTimerDisabled = true` from LOBBY to END. |
| Interruptions | `sessionWasInterrupted` (call, control centre) puts the player in UNTRACKED at once, without the 1.0 s wait. |
| Permissions | Camera or Local Network refused: a blocking screen with a button to Settings. Not built yet (2026-11-16): today a refused camera gives a black picture after the dusk; it is in GUI pass 2 because the Practice Range needs it too. |
| Cannot reach host | No TCP connection within 5.0 s of scanning: a message suggesting the same Wi-Fi or the host's hotspot (§1A.8). |
| Host loss | Unchanged: the match ends (§10.4). With 10 players this is the main weak point; the host should be the phone with the most battery. Host migration stays in §18. |
| Safety | Before COUNTDOWN each player taps through a "clear the space, watch your step" card. |
| Counters | Every drop and reject reason has a counter in the debug overlay (§1B.6). |

```swift
// Core/Sources/Core/Net/Messages.swift (additions)
public let PROTOCOL_VERSION: UInt16 = 1

// client -> host, TCP, first message. 27 + n bytes: 2+4+16+4+1+n; n = UTF-8 bytes of name, n <= 16.
public struct HelloMsg: Sendable {
    public var protocolVersion: UInt16
    public var matchId: UInt32             // from the join QR
    public var playerGuid: UUID            // 16 bytes
    public var appBuild: UInt32
    public var name: String                // UInt8 length, then UTF-8
}

// host -> client. 12 bytes: 1+1+1+1+4+4.
public struct WelcomeMsg: Sendable {
    public var playerId: UInt8             // 0...9
    public var team: Team
    public var colorIndex: UInt8           // §1B.8
    public var phase: MatchPhase
    public var serverTimeMs: UInt32
    public var tuningRevision: UInt32
}

// host -> client, then the connection closes. 1 byte.
public enum JoinRejectReason: UInt8, Sendable { case versionMismatch = 1, wrongMatch = 2, full = 3, matchInProgress = 4 }

// host -> all, TCP, on any change and every 1.0 s during LIVE.
// 1 + sum over players of (10 + n): count, then per player 1+1+1+1+1+1+1+1+1 (flags, §10.7)+1+n. 261 bytes at 10 players with 16-byte names.
public struct RosterEntry: Sendable {
    public var playerId: UInt8
    public var team: Team
    public var colorIndex: UInt8
    public var lifeState: LifeState
    public var hp: UInt8                   // 0...100
    public var kills: UInt8
    public var deaths: UInt8
    public var weapon: WeaponKind
    public var name: String                // UInt8 length, then UTF-8
}
public struct RosterMsg: Sendable { public var players: [RosterEntry] }
```

### 1B.10 Terms of Use screen (decided 2026-11-16)

A first-launch screen the player must accept before the menu, so the rules of use, the
safety advice and the privacy facts are on record. It is separate from the per-match safety
card of §1B.9, which stays. Drawing, flow and acceptance criteria are in `docs/GUI.md` §4,
§7 and §11 (`terms` screen).

| Item | Rule |
|---|---|
| When shown | After the launch animation, before the menu, whenever `UserDefaults` `termsAcceptedVersion` < `TERMS_VERSION`. Also readable at any time from Settings > Terms of Use (no Agree button there). |
| `TERMS_VERSION` | `1` (`Int`, in `Core/Sources/Core/UI/Terms.swift`). Raised on any change to the text; raising it shows the screen again on the next launch. |
| Accepting | "I AGREE" stores `termsAcceptedVersion = TERMS_VERSION` and `termsAcceptedAt` (ISO 8601 date) in `UserDefaults`, then goes to the menu. There is no decline button: the app has nothing usable behind the screen until it is accepted. |
| Text source | `App/Resources/Terms/terms_v1.txt`, plain text, bundled; the screen shows it in a scroll view. The same file is committed so a change is visible in review. |
| Agree enabled | Only after the text has been scrolled to its end (T), so it cannot be accepted unread by a single tap. |
| Nothing leaves the phone | Acceptance is stored only on the device. No account, no server. |

Sections of `terms_v1.txt` (draft wording, at most 350 words in total (T)):

| # | Section | Content |
|---|---|---|
| 1 | What the game is | A game of pretend duels with finger guns between people who have all chosen to play. |
| 2 | Play safely | Clear the space; watch your step, furniture, stairs, pets and other people; do not play near roads, water or heights; stop if you feel unwell. You play at your own risk. |
| 3 | Play considerately | Play only with people who agreed to play. Do not aim at strangers. Do not play where a pointing gesture could alarm people or be mistaken for a threat. |
| 4 | Camera and privacy | Camera pictures are processed on the phone and are not stored or uploaded. In a match, the phone's position and shots are sent to the other players' phones over the local network only. Killcam clips (Phase 5) exist in memory, travel only between the players' phones and are dropped after playback. Online leaderboards (Phase 7) will send a display name and score, and the text is revised before that ships. |
| 5 | Age | For players 13 and over (T); younger players only with an adult. |
| 6 | No warranty | The app is provided as is, without warranty; to the extent the law allows, the makers are not liable for injury, damage or loss from its use. |
| 7 | Changes | The terms can change; a changed version is shown again and must be accepted again. |

(U) The wording is a draft written without legal review. It must be reviewed by someone
qualified before any release outside the user's own testers (Phase 7), and the App Store
needs a privacy policy URL and privacy labels in addition to this screen.

---

## 2. Toolchain and versions

| Item | Pin | Note |
|---|---|---|
| Xcode | 26.6 (build 17F113), the default on the `macos-26` runner image; **verified 2026-11-14** in CI run 43634944589 | Pinned in `.github/workflows/ios.yml` with `xcode-select -s /Applications/Xcode_26.6.app`. iOS 26.6.1 on the test phone needs Xcode 26 to build for it. |
| Swift | 6.3.3 in Xcode 26.6 on the build runner (**verified 2026-11-14**, `swiftlang-6.3.3.1.3`); 6.4.2 on the Windows laptop; Swift 6 language mode | `Core` uses `swift-tools-version: 6.0`. Strict concurrency is on from day 1. |
| Deployment target | iOS 17.0 | (T) set from the oldest supported phone, §15 #4. People segmentation needs A12 or newer. |
| System frameworks | SwiftUI, ARKit, RealityKit (`ARView`), Network, CoreHaptics, AVFoundation, Vision, CoreImage, ImageIO | No third-party package for these. |
| MediaPipe Tasks Vision | Swift Package Manager product from `https://github.com/google-ai-edge/mediapipe`, pinned to one revision in `project.yml` | (U) product name, the revision, and that it links under Swift 6; same `hand_landmarker.task` model as FletchFlow. CocoaPods (`MediaPipeTasksVision` 0.10.x) is the fallback. May be dropped entirely if Apple Vision wins the Phase 1 comparison (§1B.1 #9). |
| CocoaPods | Not used (§1B.1 #8) | Fallback only, if the MediaPipe Swift package fails to build. |
| XcodeGen | 2.46.0 on the runner (`brew install xcodegen`, **verified 2026-11-14**) | `project.yml` generates `OutlawDuels.xcodeproj` on the runner, because no Xcode project can be authored on Windows. The generated project is not committed. |
| Test framework | Swift Testing (`import Testing`) in `Core/Tests/CoreTests/` | Swift Testing is present in the Windows toolchain (verified 2026-11-14, library version 6.4.2). |
| Windows toolchain | Swift 6.4.2 for Windows (installed 2026-11-14 with `winget`, id `Swift.Toolchain`), with Visual Studio 2022 Community 17.14 ("Desktop development with C++") and Windows SDK 10.0.26100 | **Verified 2026-11-14** on a throwaway package: `swift test` builds and runs a Swift Testing test; an edit-build-test cycle took 7 s. The laptop's Swift (6.4.2) is newer than the one in Xcode 26.6 (6.3.3), so `Core` must use only language features both accept; the Linux CI job uses the `swift:6.3` container and the `ios-ipa` job runs the `Core` tests under Xcode's own Swift to catch that. |
| QR | Encode with CoreImage `CIQRCodeGenerator`; decode with Vision `VNDetectBarcodesRequest` | Replaces ZXing.Net. |
| Orientation | Portrait, locked | (T) one hand holds the phone, the other makes the gun. |
| Frame rate | `ARView` at 60 fps (`preferredFramesPerSecond = 60`) | |
| Bundle id | `com.ntran306.outlawduels` | (T) Sideloadly rewrites it for free signing. |
| Info.plist keys | `NSCameraUsageDescription`, `NSLocalNetworkUsageDescription`, `UIRequiredDeviceCapabilities` = `arkit`, `NSAppTransportSecurity` > `NSAllowsLocalNetworking`, `UIFileSharingEnabled` | Set in `project.yml`. The last two serve the dev tools of §1B.6. |

Every dependency is pinned: the MediaPipe package by exact revision in `project.yml`, and,
if `Core` ever gains a package dependency, `Package.resolved`, committed. No floating versions.

### 2.1 Builds without a Mac

**Development path, decided 2026-11-13.** Workflow `.github/workflows/ios.yml`, run on every
push to `main` and on manual dispatch.

| Job | Runner | Steps | Expected time |
|---|---|---|---|
| 1 `core-tests` | `ubuntu-latest`, container `swift:6.3` | `swift test --package-path Core` | 45 s measured 2026-11-14 |
| (1b) | — | Folded into job 2 on 2026-12-23: it runs the `Core` tests under Xcode's Swift before the archive. One Mac runner per push instead of two, because GitHub cancels a job that waits 15 min for one (seen 2026-12-23) |
| 2 `ios-ipa` (needs 1) | `macos-26` | Select Xcode 26.x; `brew install xcodegen`; `xcodegen generate`; `xcodebuild archive -project OutlawDuels.xcodeproj -scheme OutlawDuels -destination 'generic/platform=iOS' -archivePath build/OutlawDuels.xcarchive CODE_SIGNING_ALLOWED=NO`; copy the `.app` from the archive into `Payload/` and `zip -r OutlawDuels.ipa Payload`; upload artifact `OutlawDuels-ipa` (retention 7 days (T)) | 1 min 24 s measured 2026-11-14 with no third-party package (run 43635433749; push to artifact 2 min 22 s, `.ipa` 24 kB) |

Swift package checkouts and build products are cached with `actions/cache`, keyed on
`project.yml`.

Install, on the Windows laptop: `tools/install.ps1` runs `gh run download --name OutlawDuels-ipa
--dir build\` for the latest successful run on `main`, then prints the path to open in
Sideloadly. Sideloadly signs it with the user's free Apple ID and installs it over USB.
Limits of free signing are in §1A.1. No Apple Developer Program, App Store Connect key or
TestFlight is needed for development.

Cost: the repo is public (decided 2026-11-13), and standard runners are not metered for
public repos (U — check the current GitHub billing page). If it is made private: 2,000 free
minutes a month with macOS billed at 10x, so a 12-minute build uses 120, about 16 device
builds a month (U).

**Release path** (later, with the Apple Developer Program): the same job signs with an App
Store Connect API key stored as GitHub secrets (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8`)
and uploads through `fastlane pilot` to TestFlight.

Because a device test takes 15–25 minutes (T) from push to running app, everything that can
run without a device must: all of `Core` is plain Swift with tests run on Windows by
`swift test` (§13.2).

---

## 3. Repo layout

```
D:\Projects\OutlawDuels\
  PLAN.md  CLAUDE.md
  .gitignore                      Xcode, Swift, Pods, build/, *.p8, *.mobileprovision
  .gitattributes                  LFS for *.png *.usdz *.task (not yet created). WAVs are committed directly: 3.2 MB in total
  .github/workflows/ios.yml       the two jobs of §2.1
  project.yml                     XcodeGen spec: one iOS app target, deployment target 17.0, MediaPipe package
  tools/install.ps1               download the latest .ipa, print the Sideloadly step
  tools/devserver.py              laptop endpoint for tuning, logs and recordings (§1B.6)
  tools/tuning.json               overrides for (T) constants, served to the phone
  tools/fakeclients.py            fakes up to 9 network clients from the laptop (§1B.8)
  tools/make_audio.py             synthesises every sound into App/Resources/Audio (docs/GUI.md §8); replaces the FletchFlow export of §14.1
  Core/                           Swift package, no dependencies
    Package.swift                 swift-tools-version 6.0; library product "Core"
    Sources/Core/
      Math/         Vec2 Vec3 Quat Pose Ray FrameAlignment HitMath
      Filters/      KalmanCv1D KalmanCv2D KalmanCv3D OneEuroFilter Smoother2D
      Hands/        HandPoseSample PalmDepth HandReplayReader
      Gun/          GunGesture GunTrigger
      Bow/          BowDraw
      Combat/       ArrowSim
      Calibration/  GunCalibrator BowCalibrator CalibrationProfile
      Range/        Scoring
      Net/          Messages MessageCodec ServerClock PoseHistory Transport LoopbackTransport
      Match/        MatchStateMachine LifeStateMachine GameMode
      Replay/       KillcamClipHeader ClipChunker
      Services/     LeaderboardService LocalLeaderboardService
      Tuning/       Tuning TuningStore (§1B.6)
      Log/          Log LogRing LogLine (§1B.6)
    Tests/CoreTests/              one test file per folder above
  App/                            the iOS app target; the only code that imports Apple frameworks
    OutlawDuelsApp.swift
    Tracking/       ARSessionController SharedFrame PeopleMask CoreBridging
    Hands/          MediaPipeHandTracker ReplayHandTracker NullHandTracker
    Weapons/        FingerGunWeapon BowWeapon HitTest
    Net/            NetworkHost NetworkClient MatchNetwork
    Modes/          PracticeRange TeamDeathmatch ModeRegistry
    Replay/         ClipRecorder ClipTransfer ClipPlayer
    Services/       Profile SupabaseLeaderboardService DevServerClient
    UI/             SwiftUI views, HUD, sync screen
    Haptics/        HapticsPlayer
    Resources/      hand_landmarker.task, Assets.xcassets (AR resource group "SyncMarkers"), Audio/, Art/
    Spikes/         throwaway feasibility screens F1–F4; deleted after §4 passes
```

### 3.1 Module dependency rule

`Core` imports `Foundation` only. It does **not** import `simd`, `ARKit`, `RealityKit`,
`Network`, `UIKit` or `CoreHaptics`, because those do not exist on Windows or Linux (U).
It has its own `Vec2`, `Vec3`, `Quat`, `Pose` and `Ray` (§12). `App/Tracking/CoreBridging.swift`
converts to and from `simd` and ARKit types at the boundary.

| App folder | May reference |
|---|---|
| `Tracking`, `Hands`, `Services`, `Haptics` | `Core` |
| `Weapons` | `Core`, `Tracking`, `Hands`, `Haptics` |
| `Net` | `Core` |
| `Replay` | `Core`, `Net`, `Tracking` |
| `Modes` | `Core`, `Weapons`, `Net`, `Replay`, `Services`, `Tracking` |
| `UI` | everything |

The App target is one Xcode target, so the compiler does not enforce the App rows; a review
checks them. `Core` is a separate package, so the compiler does enforce that it imports
nothing it should not.

`Core` holds every state machine, filter, formula, wire format and data shape in this plan.
It is the only place FletchFlow logic is ported to, and it is fully testable on Windows.

---

## 4. Feasibility tests (throwaway, before any milestone work beyond M0)

Each is one SwiftUI screen under `App/Spikes/`, installed on the iPhones through the §2.1
pipeline. F1 and F3 need two iPhones; the user has one (iPhone 12 Pro), so a second phone must
be borrowed for those two tests (U: whose). F1 is run once for each of the three alignment
methods of §1B.4 and the best is kept. F2 runs in Phase 1, F1 and F3 in Phase 3b, F4 in
Phase 6 (§17).

| ID | Question | Method | Pass | Fail action |
|---|---|---|---|---|
| F1 | Do two phones agree on position after a marker sync? | Sync per §6. Put phone B on a tape mark 5.00 m from phone A. Each phone logs the other's position in the shared frame for 3 min while both are carried around and returned to their marks every 30 s. | Distance error median <= 0.15 m, p95 <= 0.25 m, at 0 and at 3 min. Sync takes <= 5 s per client. | Switch §6 to an ARKit collaborative session (`ARWorldTrackingConfiguration.isCollaborationEnabled`, `ARParticipantAnchor`, collaboration data sent through `session(_:didOutputCollaborationData:)`) (U). |
| F2 | Does hand tracking run fast enough beside AR? | AR session on, rear camera, MediaPipe hand landmarker fed 480x360 frames, people stencil on. Log rates for 5 min. | Hand results >= 25 Hz, capture-to-result latency p95 <= 60 ms, render >= 55 fps, on the oldest test iPhone. No `ProcessInfo.thermalState` of serious within 10 min. | Drop input to 320x240; if still failing, use Apple Vision `VNDetectHumanHandPoseRequest` and re-derive 2D thresholds (§7.6). |
| F3 | Does the depth-aware people check separate "visible" from "behind a wall" with the shooter's own hand in the way? | Phone A aims at a person holding phone B at 2, 5 and 8 m, 20 trigger pulls each, **always with the finger gun raised and the fingertip over the target**; then the same with the person fully behind a door frame, finger gun still raised over where they are. Log per pull: `count(G)`, `own`, `target`, `fraction`, obscured or not, and the human depth read at the target and at the hand. Repeat the hidden trials with human depth disabled to test the silhouette fallback. | Visible: condition 3 true on >= 90 % of pulls at 2 m and 5 m, >= 75 % at 8 m; `obscured` on <= 10 % of pulls. Hidden: condition 3 false on >= 95 % of pulls, with depth and with the fallback. Human depth at a person at 5 m reads within 1.25 m of the tape distance on >= 90 % of pulls; at the hand it reads < 1.0 m on >= 95 %. | Tune the §8 constants and stencil/depth resolution; if depth is too poor, use the silhouette fallback as the primary rule; if 8 m fails only, set `MAX_RANGE_M` = 6. |
| F4 | (Bow only; run before M5) Can the selfie camera feed and 6-DoF tracking run together? | `ARFaceTrackingConfiguration` with `isWorldTrackingEnabled = true` (check `ARFaceTrackingConfiguration.supportsWorldTracking` on the iPhone 12) (U). Walk a 2 m square, return to start. | Front camera frames >= 30 fps, loop-closure position error <= 0.10 m, world origin unchanged across a rear -> front camera switch (error <= 0.10 m). | Bow aims by gyroscope from a fixed stance; see §9.4. |

---

## 5. Coordinates, time and identifiers

- Units: metres, seconds, radians unless a field name says otherwise.
- ARKit axes: right-handed, +X right, +Y up, a camera looks along -Z. `RotY(t)` is a
  counter-clockwise rotation about +Y seen from above: `x' = x cos t + z sin t`,
  `z' = -x sin t + z cos t`. The yaw of a horizontal direction `n` is
  `yaw(n) = atan2(-n.x, -n.z)`, so `yaw(RotY(t) * (0, 0, -1)) = t` (a round-trip test in
  `Core`). The Unity-era plan used left-handed axes; every formula below uses these.
- **Local frame**: each phone's ARKit world. Gravity-aligned (+Y up) on every phone.
- **Shared frame**: origin at the sync marker centre at sync time, +Y up, +Z = the marker's
  outward normal projected onto the horizontal plane. Local and shared frames differ only
  by a yaw and a translation: `struct FrameAlignment { var yawRad: Float; var translationM: Vec3 }`
  with `p_shared = RotY(yawRad) * p_local + translationM`.
- **Time**: the host's clock, `ProcessInfo.systemUptime` on the host (seconds, `Double`).
  Messages carry it as `UInt32 serverTimeMs` (host uptime in milliseconds, wraps after 49.7
  days, so compared with wrap-safe subtraction). Hand samples carry the local
  `ARFrame.timestamp` (also seconds of uptime) and are converted when a shot is built.
  `Core/Net/ServerClock.swift` keeps the offset `serverTime = localUptime + offset`: on join
  the client sends 8 `ClockPingMsg` 100 ms apart, each pong gives
  `offset = tServer - (t0 + rtt/2)`, and the **median** is used. Lost pings: the burst ends
  0.5 s (T) after the last ping with the pongs that arrived, and starts over if none did. It re-estimates every 5 s
  (T) from 1 ping and moves the offset by at most 2 ms per update (slew, never a jump).
  Target accuracy +/- 5 ms (T)(U); the host's own offset is 0.
- **Player id**: `UInt8` slot 0–9 assigned by the host; it is also the colour index (§1B.8). `UUID playerGuid` persists on the
  device for reconnects and leaderboards.
- Max players: 10 (5 v 5), decided 2026-11-13 (§1B.8). First test target: 2 phones.

### 5.1 Smoothing: constant-velocity Kalman filters

Players move a lot, so all tracking smoothing uses a Kalman filter with a constant-velocity
model. This **replaces** FletchFlow's One Euro filter (`vision/smoothing.py`, parameters
`ONE_EURO_MIN_CUTOFF` 1.5 Hz, `ONE_EURO_BETA` 0.3, `ONE_EURO_D_CUTOFF` 1.0 Hz in
`config.py`). One Euro is still ported, but only as a comparison baseline selectable in the
Practice Range (§13.1).

One filter type, `Core/Sources/Core/Filters/KalmanCv1D.swift`, run independently per axis:

```
state      x = [p, v]                      position and velocity of one axis
predict    p' = p + v*dt ;  v' = v
           P' = F P F^T + Q                F = [[1, dt], [0, 1]]
           Q  = sigma_a^2 * [[dt^4/4, dt^3/2], [dt^3/2, dt^2]]     white-noise acceleration
update     y = z - p'                      innovation;  H = [1, 0]
           S = P'[0,0] + sigma_z^2
           K = P'[:,0] / S ;  x = x' + K*y ;  P = (I - K H) P'
gate       if y^2 > GATE_SIGMA^2 * S: skip the update (outlier); after GATE_MAX_SKIPS
           consecutive skips, re-initialise on the next measurement
init       p = z, v = 0, P = diag(sigma_z^2, V0^2)
```

`dt` is always the difference of measurement timestamps, never an assumed frame time.
`Vec2` and `Vec3` wrappers (`KalmanCv2D`, `KalmanCv3D`) hold one `KalmanCv1D` per axis.

| Signal | Units | Update rate | `sigma_z` (measurement) | `sigma_a` (process) | `V0` | Reset |
|---|---|---|---|---|---|---|
| Index fingertip on screen (§7.4) | viewport, 0..1 | tracker rate, ~30 Hz | 0.004 (T) (~2 px of a 480 px input) | 8 /s^2 (T) | 1 /s | hand lost > 300 ms |
| Remote player position (§8, colour markers) | metres, shared frame | 20 Hz, on packet arrival | 0.01 m (T) | 4 m/s^2 (T) | 2 m/s | no packet for 3.0 s, or re-sync |
| Bow palm depth (§9.1) | metres | tracker rate, ~30 Hz | 0.02 m (T) | 6 m/s^2 (T) | 1 m/s | hand lost > 600 ms |

Shared constants: `GATE_SIGMA` 5 (T), `GATE_MAX_SKIPS` 3 (T).

The device's own pose is not filtered: ARKit already fuses camera and inertial data.

**Prediction between pose packets.** Remote poses are not delayed and interpolated; they
are predicted to the time they are needed.

| Query time `t` relative to the newest packet time `t_k` | Position used | Rotation used |
|---|---|---|
| `t <= t_k` (in the past, e.g. a shot's lookback time) | linear interpolation between the two stored filtered states that bracket `t`; history 1.0 s | slerp between the bracketing rotations |
| `t_k < t <= t_k + 250 ms` (`PREDICT_MAX_MS`, T) | `p + v * (t - t_k)` from the filter state | `q_k * exp(omega * (t - t_k))`, `omega` = angular velocity from the last two packets, low-passed with alpha 0.5 (T) |
| `t > t_k + 250 ms` | held at the 250 ms prediction; velocity treated as 0 | held |
| `t > t_k + 3.0 s` | player is DISCONNECTED (§10.4) | |

With packets at 20 Hz and typical LAN latency under 20 ms, a normal query predicts
50–70 ms ahead. Packets older than the newest one already applied are dropped.

**Fingertip latency.** The HUD reticle is drawn at the filter's prediction for the current
render time, capped at 80 ms (T) ahead of the last hand result. A shot never uses a
prediction: it uses the filtered estimate stored at the lookback sample's time (§7.3).

---

## 6. Shared frame: the sync marker

One scan both joins the match and aligns the frames.

The host's sync screen shows, in portrait:

| Element | Size on glass | Content |
|---|---|---|
| Tracking marker | 60 mm x 60 mm (T). Pixels = `60 / 25.4 * ppi`, with `ppi` from a model table in `Core/Math/DisplayTable.swift` (iPhone 12: 460 (U)), converted to points with `UIScreen.main.scale`. | Fixed image `App/Resources/sync_marker.png`, also in the asset catalog's AR resource group `SyncMarkers` with physical width 0.060 m, used by `ARImageTrackingConfiguration` / `ARWorldTrackingConfiguration.detectionImages`. |
| Join QR | 30 mm x 30 mm below the marker | `OD1|<hostIPv4>|7777|<matchId>` encoded with CoreImage `CIQRCodeGenerator`. |

The marker is a fixed image rather than the QR itself so ARKit can validate it at build
time; the QR only carries the address. Manual IP entry is the fallback for joining.

**Join code and where it is shown (2026-11-26).** The GUI spec puts the join QR on the
host's **lobby** screen, so joining and aligning are two scans: the QR in the lobby
(join), then the marker on the sync screen (align). The QR is not drawn on the sync screen.
`Core/Sources/Core/Net/JoinCode.swift`:

| Rule | Value |
|---|---|
| Text | `OD1|<IPv4>|<port>|<matchId>`, ASCII, `|` between exactly 4 fields, at most 40 characters |
| `OD1` | Join-code format version. A code starting `OD` with another version is reported as "made by a newer version" (`unsupportedVersion`); anything else as "not an Outlaw Duels code" (`notOurs`) |
| IPv4 | Dotted decimal, 4 parts of 1–3 digits, each 0–255. Rejected: `0.0.0.0`, `255.255.255.255`, `127.x.x.x`, `169.254.x.x` (link-local, means no DHCP) |
| Port | Decimal 1–65535; the UDP port of §10 (7777); TCP is port + 1 |
| `matchId` | Decimal `UInt32` 1–4294967295, random per hosted match (`UInt32.random(in: 1...)`), checked again in `HelloMsg` (§1B.9) |
| Host address | The phone's IPv4 on `en0` (Wi-Fi), else `bridge100` (its own Personal Hotspot, §1A.8), else the first other `en*`; never loopback or link-local. None found: the lobby says to join Wi-Fi or turn on Personal Hotspot |
| Scanning | Vision `VNDetectBarcodesRequest`, symbology `.qr`, on `ARFrame.capturedImage` at 5 Hz (T) while the `join` screen is up; hand and body detection are paused meanwhile |

Built 2026-11-26 without networking: the host lobby shows its code, the client scans it and
shows the host it found. Connecting is Phase 3.

Procedure:

1. Host holds the phone at chest height, screen toward the clients, rear camera seeing the
   room (so its own tracking stays normal). Leaning it upright against something also works.
2. Client decodes the QR from `ARFrame.capturedImage` with Vision `VNDetectBarcodesRequest`
   at 5 Hz, connects.
3. Client's `ARImageAnchor` (session delegate `session(_:didUpdate:)`) reports the marker
   pose. Host streams its own device pose at 20 Hz.
4. Client collects samples for `SYNC_WINDOW_S` and solves `FrameAlignment`.

Solve, client side, per sample: marker pose `M_c` in client-local; host device pose `H_h`
in host-local at the same server time (interpolated); marker pose in host-local
`M_h = H_h * CAMERA_TO_SCREEN`. Yaw of a pose = `yaw(n)` (§5) of its normal `n`
projected on the horizontal plane. The host is the reference:
`host.alignment` maps host-local to shared using `M_h` averaged over the host's first sync;
`client.yawRad = yaw(M_h in shared) - yaw(M_c)`, `client.translationM = pos(M_h in shared) - RotY(client.yawRad) * pos(M_c)`.
Yaw is averaged on the circle, position by arithmetic mean.

| Constant | Value | |
|---|---|---|
| `SYNC_WINDOW_S` | 1.0 | (T) |
| `SYNC_MIN_SAMPLES` | 20 | (T) |
| `SYNC_MAX_YAW_STD_DEG` | 1.0 | (T) 1 degree is 8.7 cm at 5 m |
| `SYNC_MAX_POS_STD_M` | 0.01 | (T) |
| `SYNC_HOST_MAX_SPEED_MS` | 0.05 | (T) host must hold still |
| `SYNC_MARKER_MAX_TILT_DEG` | 30 from vertical | (T) keeps the normal's horizontal projection well defined |
| `SYNC_RANGE_M` | 0.3–0.8 | (T) client distance from the marker |
| `CAMERA_TO_SCREEN` | translation (0.02, -0.06, 0) m, rotation 180 deg about Y | (T)(U) one value for all models to start; error is a few cm |

A sync is accepted when sample count, both standard deviations and the host speed limit all
pass; otherwise the window restarts. Re-sync is offered between rounds and forced by the
tracking-loss rule in §10.4.

All of §6 is (U) until F1 passes.

---

## 7. Finger gun

### 7.1 Hand tracker

`IHandTracker` (shape in §12) has three implementations:

| Class | Where | Use |
|---|---|---|
| `MediaPipeHandTracker` | `App/Hands/`, calls MediaPipe Tasks `HandLandmarker` directly from Swift | Device. Live-stream mode (`detectAsync`), 1 hand, confidences 0.5 / 0.5 / 0.5 (P, `config.py` `MIN_*_CONFIDENCE`). |
| `ReplayHandTracker` | `App/Hands/` | Plays `HandPoseSample` JSON-lines files on the phone; `Core/Hands/HandReplayReader.swift` reads the same files in tests on Windows. |
| `NullHandTracker` | `App/Hands/` | Menus. |

Input: `ARFrame.capturedImage` (a `CVPixelBuffer`) scaled to BGRA 480x360 (T), at most 30 Hz,
passed to MediaPipe as `MPImage(pixelBuffer:orientation:)` with `timestampInMilliseconds` from
`ARFrame.timestamp`, and tagged with the camera pose of that frame. Landmarks come back
normalised with a top-left origin; they are converted to viewport units with a bottom-left
origin through `ARFrame.displayTransform(for: .portrait, viewportSize:)` before leaving
`App/Hands/`.

### 7.2 Shape measures (P, `gun/gesture.py`)

From the 21 MediaPipe **world** landmarks `w` (metres), indices as in `config.py`
(`WRIST` 0, `THUMB_TIP` 4, `INDEX_MCP` 5, `INDEX_PIP` 6, `INDEX_DIP` 7, `INDEX_TIP` 8,
`MIDDLE_MCP` 9, `RING_MCP` 13, `RING_TIP` 16, `PINKY_MCP` 17, `PINKY_TIP` 20):

```
ref      = |w0 - w9|                                   reject the frame if ref < 1e-4 m
trigger  = dist(w4, segment w5->w8) / ref              cocked ~0.68, pulled ~0.18
straight = |w8 - w5| / (|w6-w5| + |w7-w6| + |w8-w7|)   1.0 = straight
curl     = mean(|w16-w0| / |w13-w0|, |w20-w0| / |w17-w0|)   curled ~0.9, open ~1.9
```

The thumb is measured against the index segment with the parameter clamped to [0, 1], not
the infinite line. Port: `Core/Sources/Core/Gun/GunGesture.swift`, function `GunGesture.measure(_ sample: HandPoseSample)`.

These are ratios of 3D distances, so they do not depend on which way the hand faces. They
were tuned with the finger pointing at a webcam; here the camera sees the back of the hand.
The thresholds below are therefore (U) for this viewpoint and FletchFlow's own comment
already marks them unvalidated on real hands. M1 logs every reading.

### 7.3 Trigger state machine (P, `gun/trigger.py`, constants from `config.py`)

Frame counts assume a 30 Hz tracker. At another rate use
`frames = max(1, round(ms * rateHz / 1000))` with the millisecond column.

| Constant | Value | ms at 30 Hz |
|---|---|---|
| `GUN_TRIGGER_PULL` | 0.30 | |
| `GUN_TRIGGER_RESET` | 0.42 | |
| `GUN_TRIGGER_GLITCH` | 2.0 | |
| `GUN_STRAIGHT_ON` / `GUN_STRAIGHT_OFF` | 0.85 / 0.72 | |
| `GUN_CURL_ON` / `GUN_CURL_OFF` | 1.40 / 1.65 | |
| `GUN_ARM_FRAMES` | 3 | 100 |
| `GUN_PULL_FRAMES` | 2 | 67 |
| `GUN_RECOCK_FRAMES` | 2 | 67 |
| `GUN_MIN_REFIRE_MS` | 150 | |
| `GUN_SHAPE_LOST_FRAMES` | 6 | 200 |
| `GUN_HAND_LOST_MS` | 300 | |
| `GUN_AIM_HISTORY` | 30 samples (was 15) | 500 at 60 Hz; raised 2026-12-23 so the lookback window still fits (`docs/FEEL.md` §2.2) |
| `GUN_AIM_LOOKBACK_MAX_MS` | 250 | |
| `GUN_FINGER_MIN_M` | 0.04 | |

`shapeOn = straight >= 0.85 AND curl <= 1.40`. `shapeOff = straight < 0.72 OR curl > 1.65`.

| From | To | Condition, per tracked frame | Output |
|---|---|---|---|
| NONE | COCKED | `shapeOn` AND `trigger >= 0.42` for 3 consecutive frames | event `cock` |
| COCKED | FIRED | `trigger <= 0.30` for 2 consecutive frames | `GunShot`, event `shot` |
| FIRED | COCKED | `trigger >= 0.42` for 2 consecutive frames AND >= 150 ms since the shot | event `cock` |
| COCKED or FIRED | NONE | `shapeOff` for 6 consecutive frames, OR no hand for > 300 ms | event `lost` |
| any | unchanged | `trigger > 2.0` (tracking spike): counts as "hand seen", advances and resets no counter | none |

Trigger travel for the HUD: `clamp((0.42 - trigger) / (0.42 - 0.30), 0, 1)`.

Lookback rule (P): a shot aims from the newest sample in the last 250 ms whose trigger is
in [0.42, 2.0] (fully cocked); failing that the oldest sample in the window; failing that
the current one. Dropping the thumb jerks the hand, so the firing frame is not used.

Port: `Core/Sources/Core/Gun/GunTrigger.swift`, struct `GunTrigger`, method `mutating func update(_ sample: HandPoseSample?, nowSec: Double) -> GunSnapshot`.
The two-hand pick logic of FletchFlow (`GUN_HAND_SWITCH_RADIUS` 0.15) is not ported: the
tracker runs with one hand.

### 7.4 Aim

The aim ray starts at the camera and passes through the index fingertip (landmark 8) as
seen on screen. What the fingertip covers on screen is what gets shot.

- Fingertip viewport position is smoothed with the constant-velocity Kalman filter of §5.1
  (`KalmanCv2D`, `sigma_z` 0.004, `sigma_a` 8 /s^2).
- Comparison baseline only: One Euro (P, `vision/smoothing.py`) with `min_cutoff` 1.5 Hz,
  `beta` 0.3, `d_cutoff` 1.0 Hz (`config.py` `ONE_EURO_*`; FletchFlow runs it on normalized
  coordinates, so the unit-dependent `beta` carries over to viewport units).
  `alpha(fc, dt) = 1 / (1 + (1 / (2*pi*fc)) / dt)`;
  `dx_hat = lerp(dx_prev, (x - x_prev)/dt, alpha(d_cutoff, dt))`;
  `fc = min_cutoff + beta * |dx_hat|`; `x_hat = lerp(x_prev, x, alpha(fc, dt))`.
  First sample and any sample with `t <= t_prev` pass through. Reset when the hand is lost.
  Port: `Core/Sources/Core/Filters/OneEuroFilter.swift`. Both conform to `Smoother2D` so the Practice Range
  can switch `SmootherKind { Kalman, OneEuro }` live.
- Each `AimSample` stores the fingertip viewport point **and the camera pose of its frame**.
  The shot ray is built from the lookback sample as in §1B.2 (room-space direction, camera
  position of that sample).
- `AimMode` (T): `Fingertip` (default) or `ScreenCentre` (ray through viewport 0.5, 0.5;
  the finger only pulls the trigger). Switchable in the Practice Range.

FletchFlow's finger-direction solve and blend mapping (`gun/aim.py`, `GUN_POS_GAIN` 1.3,
`GUN_DIR_GAIN` 0.8, `GUN_DIR_MAX_DEG` 60) are **not** ported: they map a hand in front of a
fixed webcam onto a screen, which is a different problem.

### 7.5 Gun calibration (Practice Range)

Routine structure and statistics ported from `input/calibration.py`; step lengths from
`config.py` `CALIB_STEP_S` (2.0 s each for the hold steps).

| Step | Prompt | Duration | Collects |
|---|---|---|---|
| 1 | "Make a finger gun, thumb up" | 2.0 s | `trigger` samples (cocked) |
| 2 | "Drop your thumb and hold" | 2.0 s | `trigger` samples (pulled) |
| 3 | "Shoot the centre dot 5 times" | until 5 shots or 15 s | fingertip viewport offset from the dot at each shot |

Result:

```
span          = median(cocked) - median(pulled)
triggerPull   = median(cocked) - 0.76 * span      (T) reproduces 0.30 on the canonical 0.677 / 0.180 hand
triggerReset  = median(cocked) - 0.52 * span      (T) reproduces 0.42
aimOffset     = median of the step-3 offsets, viewport units
```

Rejection (whole result falls back to defaults, never a partial mix — P):
fewer than 10 samples in step 1 or 2 (`CALIB_MIN_SAMPLES`); `span < 0.25` (T);
fewer than 5 shots; median absolute deviation of the step-3 offsets > 0.05 viewport (T).

### 7.6 Fallback if MediaPipe fails F2

Apple Vision gives 2D joints only. `straight` and `curl` become 2D ratios and `trigger`
becomes `dist2D(thumb tip, index segment) / dist2D(wrist, middle MCP)`. None of the §7.3
thresholds carry over; they are re-derived from Practice Range telemetry before M3.

**State 2026-11-16:** this is what is built. `App/Hands/VisionPipeline.swift` fills
`HandPoseSample.worldM` with the 2D points in isotropic screen units, so `GunGesture`
computes exactly these 2D ratios. The §7.3 thresholds are in `Tuning` (keys `gun...`) with
the 3D starting values and are provisional until re-derived from recordings (§17).

---

## 8. Hit test (shooter side)

Port target: `App/Weapons/HitTest.swift`, pure geometry in `Core/Sources/Core/Math/HitMath.swift`.

| Constant | Value | |
|---|---|---|
| `HIT_SPHERE_RADIUS_M` | 0.25 | (T) |
| `HEAD_BACK_OFFSET_M` | 0.15 | (T) sphere centre = phone position minus 0.15 m along the phone's rear-camera forward, so it covers phone and head |
| `MIN_RANGE_M` | 1.0 | (T) equals `OWN_HAND_MAX_M` below |
| `MAX_RANGE_M` | 30 | (T) |
| `MASK_MIN_FRACTION` | 0.30 | (T) |
| `MASK_MIN_RADIUS_PX` | 3 | (T) at stencil resolution |
| Stencil and depth | `ARWorldTrackingConfiguration.frameSemantics = .personSegmentationWithDepth`; read `ARFrame.segmentationBuffer` and `ARFrame.estimatedDepthData` (256x192) | (U) resolution. On only during a live match against a human (§1B.5). |
| `GUN_BASE_DAMAGE` | 10 | (T) with resistance, 14 hits from full health (§1A.3) |
| `PREDICT_MAX_MS` | 250 | (T) remote poses come from the Kalman filter of §5.1: interpolated for past times, predicted up to 250 ms ahead |

For a shot with ray origin `o`, unit direction `d` (from the lookback sample, shared frame)
and each living enemy `i` with sphere centre `c_i` (from §5.1: at the lookback time for
condition 1, predicted to the firing frame's time for conditions 2 and 3):

| # | Condition | Evaluated with |
|---|---|---|
| 1 | `t = (c_i - o) . d`, `1.0 <= t <= 30`, and `|c_i - (o + t d)| <= 0.25` | lookback sample |
| 2 | `c_i` projects inside the viewport: `0 <= u <= 1`, `0 <= v <= 1`, depth > 0 | firing frame camera pose |
| 3 | Depth-aware people check below returns `fraction >= 0.30` | firing frame stencil and human depth |

**Condition 3 in detail.** The shooter's own hand is a person in ARKit's human stencil, and
by §7.4 the fingertip sits on screen over the target. A plain stencil count would be
filled by the shooter's own finger and pass even with the target behind a wall. So the
check uses ARKit's estimated depth for people pixels (`ARFrame.estimatedDepthData`) to tell
the hand from the target.

Region `G`: the union of two circles in stencil pixels, the head circle (centre = projection
of `c_i`, radius `max(3, f_stencil * 0.25 / t)`) and a torso circle (centre = projection of
`c_i - 0.45 m * up`, radius `max(3, f_stencil * 0.30 / t)`). The torso is included because
the finger usually covers part of the head.

Each pixel of `G` is classed as:

| Class | Rule |
|---|---|
| `own` | stencil = human AND depth < `OWN_HAND_MAX_M` |
| `target` | stencil = human AND depth >= `OWN_HAND_MAX_M` AND `abs(depth - t) <= max(DEPTH_TOL_MIN_M, DEPTH_TOL_FRAC * t)` |
| `other` | everything else (background, or a person at the wrong range) |

```
visible  = count(G) - count(own)
fraction = count(target) / visible
```

| Case | Result |
|---|---|
| `visible >= OBSCURED_MIN_FRACTION * count(G)` | condition 3 = `fraction >= 0.30` |
| `visible` below that (own hand covers the region) | re-evaluate on each of the next `OBSCURED_RETRY_FRAMES` rendered frames with the target re-projected; if still obscured, the shot is a miss, logged as `obscured` (T) |
| Human depth texture missing on this frame | use the newest one no older than 100 ms |
| Human depth unavailable on the device or for > 100 ms | `own` is instead any stencil pixel inside the shooter's hand silhouette: the convex hull of the 21 hand landmarks dilated by 15 % of `|wrist - middle MCP|` on screen, plus a strip of that width from the wrist to the bottom screen edge (forearm). `target` is then any other human pixel; the range test is skipped. |

| Constant | Value | |
|---|---|---|
| `OWN_HAND_MAX_M` | 1.0 | (T) nothing nearer than this can be a target (`MIN_RANGE_M` is raised to 1.0 to match) |
| `DEPTH_TOL_MIN_M` | 0.75 | (T) |
| `DEPTH_TOL_FRAC` | 0.25 | (T) tolerance is 1.25 m at 5 m, 2.0 m at 8 m; ARKit's human depth is an estimate |
| `OBSCURED_MIN_FRACTION` | 0.20 | (T) |
| `OBSCURED_RETRY_FRAMES` | 3 | (T) 50 ms at 60 fps |

The range test also fixes the "wrong person in front" case of the first draft: a teammate
or bystander well short of the target's range no longer counts.

All three true = hit. If several enemies pass, the smallest `t` wins. Teammates are never
tested (no friendly fire). Practice Range targets skip condition 3.

**8.1 The check as built (2026-12-24; replaces the fraction rule and the retry above)**

Calculated for a fingertip on the head and the hand 0.5 m from the lens: at 5 m the hand hides
65 % of `G`, and of what is left a fully visible person fills only 19 %, so `fraction >= 0.30`
would refuse good shots; a head looking over a wall gives 5 %. A person behind a wall gives 0
pixels however large the hand is. So the measure is the **area of the person that is seen**, in
square metres at the target's distance, which does not depend on the hand.

| Item | Rule |
|---|---|
| Seen area | `count(target) * (z / fx) * (z / fy)`, `z` = the target's depth along the camera axis, `fx`, `fy` in stencil pixels |
| SEEN | seen area >= `coverMinAreaM2` 0.005 (T), a sixth of a head, and `count(target) >= coverMinPixels` 4 (T) |
| OBSCURED | not SEEN, and `visible < obscuredMinFraction` 0.20 of `count(G)`: the hand hides nearly everything |
| HIDDEN | otherwise, also when the target is outside the camera picture |
| `target` depth | ARKit's depth is along the camera axis, so it is compared with `z`, not with the range |
| When | On every camera frame with people data, for every living human enemy, with that frame's own camera pose and time. Nothing waits for a retry, so a shot keeps its latency |
| A shot | takes the frames from `coverWindowMs` 150 (T) before the moment it was aimed until now. Any SEEN: may hit. Else any frame at all: blocked. No frame in that time (no people data): not checked, may hit, logged |
| Blocked shot | A miss for the host. Its tracer ends at the ARKit raycast's surface when that is nearer than the target, else half-way. The shooter sees "COVER" |
| Runs | `personSegmentationWithDepth` in COUNTDOWN, STANDOFF and LIVE, against a human, once this phone is aligned; `Tuning.coverCheck` false turns it off from the next match |
| Not built | The silhouette fallback for a missing depth map (ARKit delivers both together on every phone with an A12 or newer); condition 2 as a test of its own (outside the picture = HIDDEN) |
| `ShotMsg.maskFraction` | `count(target) / visible` of the best frame, for the log; 255 when not checked |
| Bots | Never checked: they are not in the camera picture |

`Core/Combat/CoverCheck.swift` has the rule and the history (`CoverCheck`, `CoverLog`),
`App/Tracking/PeopleMask.swift` reads the two pixel buffers.

**F3 with one iPhone:** in the Practice Range with the Debug readout on, COVER TEST puts an
imaginary opponent at 2, 3, 5 or 8 m on the aim line and shows the verdict live. Any person
standing there, without a phone, is the target. `docs/DEVICE_TEST.md` §11.

Acceptance in `Core` (rendered pictures with a person, a hand at 0.5 m and a wall): open at 2, 5
and 8 m = SEEN with the head up to 0.15 m off its reported place; head only over a wall at 2 and
5 m = SEEN; behind a wall at 2, 5, 8 m = never SEEN; a bystander 2 m nearer = not SEEN.

Known limits, accepted for v1: the shooter decides, so it is cheatable; a person standing
in the line within the depth tolerance of the target still counts as the target being visible.

Host sanity check on a claimed hit (reject otherwise): match is LIVE, or in STANDOFF, where
the first accepted shot opens LIVE at its own time (§10.2); the life states of §1B.9; shooter
and target on different teams; >= 150 ms since the shooter's previous shot; host's own
recomputation of condition 1 from its pose history passes with radius `HOST_CHECK_RADIUS_M`
1.25 m (T, §1B.7); and the shot passes the validity rules of §1B.9.
The host keeps 1.0 s of poses per player (20 samples).

---

## 9. Bow (second weapon, M5)

The phone is the bow. The selfie camera watches the draw hand pull back toward the face.

### 9.1 Measures (P, `config.py` and `input/bow_input.py`)

```
fist_ratio = mean over index, middle, ring, pinky of dist(tip, wrist) / dist(mcp, wrist)
             open hand ~1.9–2.3, closed fist ~0.7–1.1
pull_m     = z - z0     z = palm depth from the camera, z0 = palm depth when the fist closed
power      = clamp(pull_m / DRAW_FULL_M, 0, 1)
firePower  = max(power) over the last FIRE_POWER_WINDOW tracked frames
```

Palm depth: weak-perspective fit of the five palm points (`POSE_PALM_POINTS` = wrist and
the four finger MCPs) between image and world landmarks, as in FletchFlow's
`input/hand_pose.py`; frames with fit residual above `POSE_MAX_RESIDUAL_PX` 25 are dropped,
depth clamped to `POSE_DEPTH_RANGE_M` (0.15, 2.5) (P), then smoothed with the Kalman
filter of §5.1 (`sigma_z` 0.02 m, `sigma_a` 6 m/s^2). FletchFlow smooths it with One Euro
(`POSE_DEPTH_MIN_CUTOFF` 0.8 Hz, `POSE_DEPTH_BETA` 1.0, `POSE_DEPTH_D_CUTOFF` 1.0 Hz); those
values are kept only as the comparison baseline.
The residual limit is in pixels of a 1280x720 frame and must be rescaled to the phone's
tracker input size.

| Constant | Value | Source |
|---|---|---|
| `FIST_ON` / `FIST_OFF` | 1.25 / 1.60 | (P) `config.py`, marked unvalidated there; calibration replaces |
| `FIST_ON_FRAMES` / `FIST_OFF_FRAMES` | 3 / 2 | (P) |
| `FIST_RATIO_GLITCH` | 3.0 | (P) |
| `HAND_LOST_GRACE_MS` | 600 | (P) |
| `COOLDOWN_MS` | 300 | (P) |
| `FIRE_POWER_WINDOW` | 5 frames | (P) |
| `DRAW_FULL_M` | 0.35 | (T) FletchFlow uses 0.15 at a desk; at arm's length the pull to the face is longer |
| `CALIB_DRAW_CLAMP_M` | (0.20, 0.60) | (T) FletchFlow: (0.08, 0.40) |
| `CALIB_DRAW_PERCENTILE` | 90 | (P) |
| `CALIB_ON_FRACTION` / `CALIB_OFF_FRACTION` | 0.65 / 0.30 | (P) thresholds placed inside the player's own open-to-closed span |
| `CALIB_MIN_SEPARATION` | 0.45 | (P) |
| `MIN_FIRE_POWER` | 0.10 | (T) weaker releases cancel |

### 9.2 Draw state machine

Simplified from FletchFlow's four-state table (`input/bow_input.py`): there is no bow hand
to grab or drop, because the phone is the bow.

| From | To | Condition | Output |
|---|---|---|---|
| IDLE | NOCKED | `fist_ratio < 1.25` for 3 consecutive frames | store `z0`; event `nock` |
| NOCKED | DRAWN | `pull_m >= 0.05` (T) | |
| DRAWN | RELEASED | `fist_ratio > 1.60` for 2 consecutive frames AND `firePower >= 0.10` | `BowShot(firePower)` |
| DRAWN | IDLE | `fist_ratio > 1.60` for 2 consecutive frames AND `firePower < 0.10` | cancel, no shot |
| NOCKED | IDLE | `fist_ratio > 1.60` for 2 consecutive frames | cancel |
| NOCKED or DRAWN | IDLE | hand missing > 600 ms | cancel; within the grace, power holds its last value |
| RELEASED | IDLE | 300 ms elapsed | |
| any | unchanged | `fist_ratio > 3.0` (glitch): advances no counter | |

### 9.3 Arrow flight (P, `game/physics.py`, constants `config.py`)

| Constant | Value | |
|---|---|---|
| `ARROW_SPEED_MIN_MS` / `ARROW_SPEED_MAX_MS` | 9.0 / 19.0 | (P) `speed = lerp(9, 19, firePower)` |
| `GRAVITY_MS2` | 1.6 | (P) arcade-light on purpose. At 5 m: drop 0.05 m at full power, 0.25 m at zero. |
| `PHYSICS_DT` | 1/120 s | (P) |
| `ARROW_LENGTH_M` | 0.55 | (P) |
| `ARROW_MAX_RANGE_M` | 45 | (P) `ARROW_MAX_DEPTH_M`; also despawn after 3.0 s (T) |
| `BOW_DAMAGE` | `50 + 50 * firePower` | (T) |

Integration is semi-implicit Euler, velocity first: `v.y -= 1.6 * dt; p += v * dt`.
Collision is a swept test per step, segment `p_prev -> p` against each enemy sphere of §8,
so arrows cannot tunnel (FletchFlow uses the same idea with a plane crossing). The shooter
simulates its own arrows and claims hits exactly as in §8.

### 9.4 Open problem for the bow

While the selfie camera feed is active the rear camera image is not available (U), so the
bow player has no see-through view and no people mask. Consequences to design in M5, after
F4: the bow screen shows a rendered scope view with enemy markers instead of the camera,
and bow hits use condition 1 of §8 only (they pass through walls). If F4 fails entirely,
the bow aims by gyroscope from a fixed stance with its position frozen at the last rear
camera fix. This is listed in §15.

---

## 10. Network

**Changed 2026-12-24: plain sockets instead of Network.framework, see §10.7.** Host mode. The host runs one listener for UDP on port 7777 (pose
stream and other unreliable messages) and one for TCP on port 7778 (everything reliable).
A client opens an `NWConnection` of each kind to the address in the join QR. All messages
are the structs of §12, encoded by `Core/Net/MessageCodec.swift`; `App/Net/NetworkTransport`
is the `Transport` (§12) that carries them. `App/Net/MatchNetwork` routes decoded messages
to the match code.

Reliable messages travel over TCP. Unreliable messages travel over UDP with a `UInt16`
sequence number per sender and type. For the messages marked "sequenced" in §10.1 (poses
only), a receiver drops any whose sequence is not newer than the last applied one
(`Int16(truncatingIfNeeded: seq &- last) > 0`); an older shot is a different shot, so shots and
hits are never dropped by sequence. `ShotMsg` and `HitMsg` go over UDP **and** TCP; the
receiver applies the first copy and drops the second by (`shooterId`, `shotId`)
(`ReliableDedupe`, `docs/FEEL.md` §2.2 #6).

iOS needs `NSLocalNetworkUsageDescription` and `NSCameraUsageDescription` in `Info.plist`
(set in `project.yml`, §2). The first connection triggers the system's Local Network
permission prompt. No Bonjour and no multicast entitlement: joining is by the QR of §6.

### 10.1 Messages

| Message | Direction | Delivery | Rate | Payload bytes |
|---|---|---|---|---|
| `DevicePoseMsg` | client -> host | UDP, sequenced | 20 Hz | 28 |
| `PoseBatchMsg` | host -> each client | UDP, sequenced | 20 Hz | 4 + 28 per player (284 at 10 players) |
| `HelloMsg` / `WelcomeMsg` / `JoinRejectMsg` | client -> host / host -> client | TCP | on join | 27 + n / 12 / 1 (§1B.9) |
| `RosterMsg` | host -> all | TCP | per change + every 1 s during LIVE | 1 + (10 + n) per player (§1B.9, §10.7) |
| `ShotMsg` | client -> host | UDP and TCP | per shot, <= 6.7 Hz | 46 |
| `HitMsg` | host -> all | UDP and TCP | per hit | 17 |
| `ShotFxMsg` (tracer for others) | host -> all but the shooter | UDP | per accepted shot | 32: `shotId` 2, `shooterId` 1, `weapon` 1, `serverTimeMs` 4, `origin` 12, `end` 12 |
| `LifeStateMsg` | host -> all | TCP | per change | 12 (fields in §12) |
| `MatchStateMsg` | host -> all | TCP | per change + every 1 s | 25 (fields in §12; flags bit 0 = `useCount`, §10.2) |
| `LobbyVoteMsg` (§10.7) | client -> host | TCP | per tap | 2 |
| `ClockPingMsg` / `ClockPongMsg` | client -> host / host -> client | UDP | 8 on join, then 1 every 5 s | 9 / 16 |
| `KillcamClipHeader` + `KillcamChunkMsg` | via host | TCP | on kill | 22 header; chunk = 4 + <= 32,000 |

Payload sizes are the field-by-field serialized sizes of §12 with no padding, excluding the
framing: a 1-byte message type, then on UDP a 2-byte sequence number, on TCP a 2-byte length.
A `KillcamChunkMsg` is `UInt16 clipId, UInt16 index, [UInt8] data`; TCP does the
retransmission and ordering, so there is no application-level reassembly beyond `index`.

Load at 10 players: the host sends 9 x (284 + 31 framing and UDP/IPv4 headers) x 20 = about
57 kB/s (454 kbit/s) and receives 9 x 20 = 180 pose messages a second. A killcam is a
1.0–1.5 MB burst (§11).

### 10.2 Match flow (host is the authority)

| From | To | Condition |
|---|---|---|
| MENU | LOBBY | Host taps Host; client scans the join QR and connects |
| LOBBY | SYNC | Host taps Start with >= 2 players and >= 1 per team (Practice Range: skip to COUNTDOWN or STANDOFF alone) |
| SYNC | COUNTDOWN | Every connected player has an accepted `FrameAlignment` (§6) AND `useCount` (below). A player unsynced after 60 s (T) is moved to spectators. |
| SYNC | STANDOFF | Every connected player has an accepted `FrameAlignment` AND NOT `useCount` |
| SYNC | LOBBY | After those 60 s a team has no synced player (added 2026-12-24) |
| COUNTDOWN | LIVE | 2.4 s elapsed; "3", "2", "1" at 0 / 0.8 / 1.6 s (P, `GUN_COUNTDOWN_S`); a thumb drop before 2.4 s fires nothing |
| STANDOFF | LIVE | The first accepted shot from any player; that shot counts and the match clock starts at its timestamp |
| LIVE | END | A team reaches `TDM_KILL_TARGET` = 5 x team size (T; 10 at 2 v 2, 25 at 5 v 5), OR `TDM_TIME_LIMIT_S` 300 (T) elapses, OR a team has 0 connected players for 15 s (this one also ends COUNTDOWN and STANDOFF, which would otherwise wait for ever) |
| END | LOBBY | Final killcam (§11) finishes and 8 s (T) of scoreboard, or host taps Continue |
| any | MENU | Host lost (§10.4) |

`useCount` (decided 2026-11-16, `docs/GUI.md` §7.1): each player has one lobby toggle,
default off; `useCount` = votes for a count > half of the connected players (T; a tie means
no count). The host computes it when Start is tapped and sends it in `MatchStateMsg`. In
STANDOFF weapons are live for everyone with no signal. In the Practice Range the briefing
toggle is the whole vote.

Killcam and respawn are per-player states (§10.3); the match stays LIVE for everyone else.

As built (2026-12-24, `MatchStateMachine`): the host knows a player has an accepted
alignment when its first `DevicePoseMsg` arrives, because a phone has nothing to send
before that; no extra message is needed. It counts until that player disconnects, so a
rematch needs no new scan. A spectator is a player with `Team.none`: it can neither shoot
nor be hit, and gets a team again in the next LOBBY. Entering COUNTDOWN or STANDOFF sets
scores, health and life states back. At the time limit the higher score wins; a tie is a
draw. When a team is empty the other one wins. Open for 3b: the lobby vote needs a message,
`LobbyVoteMsg { playerId: UInt8, wantsCount: Bool }`, 2 bytes, TCP, type 17; until then only
the host's own phone and bots vote (`MatchHost.setVote`).

### 10.3 Player life state (host is the authority)

| Constant | Value |
|---|---|
| `MAX_HP` | 100 (T) |
| `KILLCAM_S` | 5.0 |
| `RESPAWN_WAIT_S` | 3.0 (T) after the killcam |
| `SPAWN_PROTECT_S` | 2.0 (T) |

| From | To | Condition | Effect |
|---|---|---|---|
| ALIVE | DEAD_KILLCAM | HP <= 0 from an accepted hit | Killer's team +1; victim's weapon disabled; killcam exchange starts |
| DEAD_KILLCAM | RESPAWNING | 5.0 s elapsed (the killcam plays, or a "clip unavailable" card if it did not arrive within 2.0 s) | |
| RESPAWNING | PROTECTED | 3.0 s elapsed | HP = 100 |
| PROTECTED | ALIVE | 2.0 s elapsed, or the player fires | Cannot be hit while PROTECTED |
| any | UNTRACKED | AR tracking state not `Tracking` for > 1.0 s | Cannot shoot, cannot be hit, marker greyed for others |
| UNTRACKED | previous state | Tracking normal for 0.5 s | |
| any | DISCONNECTED | §10.4 | |

Dead players are not tested in §8. There is no physical respawn point in v1 (T).

As built (2026-12-24, `LifeStateMachine`): UNTRACKED and DISCONNECTED lie **over** the other
four states, whose timers run on underneath. Someone who loses tracking while dead therefore
comes back into the state the clock has reached, not into a killcam that restarts.
`TrackingQuality.none` (an interruption, §1B.9) means UNTRACKED at once, `limited` after 1.0 s.

### 10.4 Connection and tracking loss

| Event | Detection | Action |
|---|---|---|
| Client silent | In COUNTDOWN, STANDOFF and LIVE: the host receives no `DevicePoseMsg` from it for 3.0 s. In LOBBY and SYNC, where a phone has no shared frame to send poses in: no message of any kind for 15 s (T; clock pings come every 5 s). In every phase: its TCP connection closes. Built 2026-12-24 | Player -> DISCONNECTED: not hittable, slot, team and score kept. The host closes the connection, so there is one way back: the next row |
| Client returns | Reconnects with the same `playerGuid` within 30 s | Restored with its score, to RESPAWNING from COUNTDOWN on and to ALIVE before it; must pass a pose sanity check (position within 20 m of origin) or re-sync |
| Client gone | DISCONNECTED for > 30 s | Slot freed; team continues short-handed |
| Host silent | Client receives no host message for 3.0 s | "Reconnecting" overlay; 3 attempts 2.0 s apart |
| Host lost | All 10 attempts fail (about 23 s after the last message, §10.8) | `MatchEnd(reason = HostLost)`; show the last known scoreboard; return to MENU. No host migration in v1. |
| Tracking lost | UNTRACKED for > 10 s | Prompt that player to re-scan the host marker; the match continues |
| App backgrounded | SwiftUI `scenePhase` becomes `.background` | Treated as client silent; on resume the AR session relocalises, then the "client returns" row applies |

### 10.5 Dedicated host on the laptop (option, proposed 2026-11-26)

The user asked for a way to run the match from a local server on the same Wi-Fi, so it is
reliable for every player. The phone-hosted design stays the default (play anywhere with
no laptop); this adds the laptop as an optional host that runs the same host code.

| Item | Rule |
|---|---|
| Why | With a phone host, the match ends when that phone's battery dies, it overheats, takes a call or is backgrounded (§10.4, §1B.9 "Host loss"). A laptop host has none of those, steadier timing and no camera or AR load, and every phone is then just a player. |
| What | A Swift command-line program `OutlawHost`, an executable target in `Core/Package.swift` that depends on `Core`. It runs on Windows (the user's laptop), macOS or Linux. |
| Same code | The host role is written once as `Core/Sources/Core/Match/MatchHost.swift` (roster, handshake, shot validity, damage, life states, match state, pose batching), talking only through `Transport` (§12) and a clock. A host phone runs it over `NetworkTransport` (Network.framework); the laptop runs it over `SocketTransport` (plain sockets: Winsock through `WinSDK` on Windows, POSIX elsewhere), in a separate target so `Core` stays Foundation-only. **Rule from now:** no host logic in `App/`. |
| Join | `OutlawHost` prints its join code (§6) and `tools/join_qr.py` renders it as a QR on the laptop screen; phones scan it exactly like a phone host's lobby code. |
| Shared frame | There is no host screen to scan, so alignment uses the printed marker (§1B.4), which needs no host phone. Clock: the laptop's uptime is server time (§5). |
| Slots | All 10 slots are players. |
| What it does not fix | Networks that block device-to-device traffic (client isolation, many guest and campus networks): the phones must still reach the laptop. Only an internet relay (§18) gets past that. Personal Hotspot still works if the laptop joins the hotspot. |
| When | A first version with a bot and one player comes with §10.7; the full one (several phones, printed marker) in Phase 4, or in 3b if the host phone fails the heat or frame-rate criteria while hosting. |
| Acceptance | 2 phones plus the laptop host: a duel to 5 completes 3 times in a row; force-quitting one player's app does not end the match and it rejoins in <= 15 s; laptop host CPU < 10 %; pose loss < 2 %; the 10-player load test of Phase 4 passes against it. |
| (U) | Windows Firewall must allow inbound UDP 7777 and TCP 7778 for `OutlawHost` (Windows asks on first run); Swift socket code on Windows is untested here. |

### 10.6 The phone's side: `MatchClient` (2026-12-24)

`Core/Sources/Core/Match/MatchClient.swift` is the other half of `MatchHost`: every phone
and every bot runs one. Like the host it knows only a `Transport` and a clock.

```swift
public final class MatchClient {
    public init(transport: any Transport, time: any TimeSource, matchId: UInt32, playerGuid: UUID, name: String,
                sharesHostClock: Bool, tuning: Tuning)   // sharesHostClock: this phone is the host, offset 0 (§5)
    public func join()
    public func tick()                                   // every frame: clock pings, the 20 Hz pose
    public func setPose(_ pose: Pose, tracking: TrackingQuality, isAiming: Bool)      // shared frame
    public func shoot(_ ray: Ray, atSec: Double, surface: SurfaceHit?) -> ShotResult? // nil = may not shoot now
    public func pose(of: UInt8, atSec: Double) -> Pose?  // §5.1: interpolated, predicted <= 250 ms
    public var me: RosterEntry?
    public var players: [RosterEntry]                    // with the health flicker rule of §1B.9
    public var matchState: MatchStateMsg?
    public var onEvent: ((ClientEvent) -> Void)?         // joined, rejected, closed, hit, shotFx, life, match
}
```

The shooter's own hit test (§8 condition 1) runs in `shoot`, on every living enemy's head
sphere at `atSec`; the host repeats it from its own `PoseHistory` with radius 1.25 m, and with
the 1.0–30 m range widened by the same 1.0 m margin. Left for 3b: the three reconnect
attempts of §10.4 (they need a transport that can dial again) and §8 conditions 2 and 3.

### 10.7 Phone to phone: sockets, room sync, reconnect (built 2026-12-24)

First part of Phase 3b: two phones, or one phone and the laptop, play a whole duel over
Wi-Fi. Not in this part: the wall check of §8 conditions 2 and 3 (built right after, §8.1),
camera-based correction (§1B.7), more than 2 players in the app, the killcam.

**Changes to earlier sections**

| Earlier | Now | Why |
|---|---|---|
| §10: Network.framework on the phone, a second transport on the laptop | One `SocketTransport` on plain non-blocking sockets (BSD on iOS, macOS and Linux; Winsock on Windows), in the package target `CoreSockets`. The phone and the laptop use the same file | It is tested on the laptop and in CI with real sockets; Network.framework could only be tested on a phone |
| §10.5: the laptop host waits for Phase 4 | `odhost` now, with a bot: `swift run --package-path Core odhost` | There is one iPhone. This tests join, clock, poses, shots and reconnect over real Wi-Fi without a second one |
| §6: the shared frame has its origin at the marker | The shared frame **is** the host phone's AR frame; the host's alignment is the identity | One step less that can fail; nothing depends on where the origin is |
| §10.1: `SyncPoseMsg` | Dropped. The host sends `PoseBatchMsg` in SYNC too, and player 0 is the marker's holder | The same data on the path that is already tested |
| §10.3: `KILLCAM_S` 5.0 | `botKillcamS` 1.5 until the killcam exists (Phase 5) | 8 s of waiting for a clip nobody sees |

**`SocketTransport`** (`Core/Sources/CoreSockets/SocketTransport.swift`): no threads. The owner
calls `poll()` every frame. On a phone the match adds at most one frame (16.7 ms, 8 on
average) at the host per shot; a wait on the socket can replace that later.

| Rule | Value |
|---|---|
| Ports | UDP 7777, TCP 7778 (`JoinCode.port`, +1) |
| Which datagram belongs to whom | The client binds its UDP socket to the same local port number as its TCP connection; the host accepts a datagram only from the (address, port) of an open TCP connection (§1B.9) |
| TCP | no delay; output buffered while connecting or full; > 256 kB unsent closes it |
| `disconnect` | Send what is left, shut down writing, read until the other side closes or 1.0 s, then close; closing at once could destroy a `JoinRejectMsg` on its way |
| Limits | 32 connections; 64 kB read per connection and poll |

**`MatchClient` connection states**

| From | To | Condition |
|---|---|---|
| JOINING | JOINED | `WelcomeMsg` |
| JOINING | JOINING, dials again | The connection closed, 1.0 s ago; or 3.0 s after the attempt before (§10.8) |
| JOINING | CLOSED (`unreachable`) | 20 s without a welcome (§10.8, was 5) |
| any but CLOSED | CLOSED (`rejected`) | `JoinRejectMsg`; reason 5 `hostLeft` is sent to everyone when the host's owner leaves |
| JOINED | RECONNECTING, attempt 1 | Nothing from the host for 3.0 s, or the connection closed |
| RECONNECTING | attempt 2 to 10 | 2.0 s after the attempt before |
| RECONNECTING | JOINED | `WelcomeMsg`; clock and poses start over |
| RECONNECTING | CLOSED (`closed`) | 2.0 s after attempt 10: about 23 s after the last message (§10.8, was 9) |

**Messages** (`PROTOCOL_VERSION` 2): `LobbyVoteMsg { playerId: UInt8, wantsCount: Bool }`, type 17,
2 bytes, client -> host, TCP. `RosterEntry` gains `flags: UInt8` (bit 0 votes for the count, bit 1
synced, bit 2 bot), so an entry is 10 + n bytes and the largest roster 261. `MatchStateMsg.flags`
bit 1 `freeFrame`: the host has no marker, each phone's own AR frame is the shared one (the laptop
with a bot and one player).

**Room sync** (`Core/Math/FrameAlignment.swift`). Each camera frame in which ARKit tracks the
marker gives one sample: the marker's centre and normal in the client's frame, and the same in the
host's frame from the host's pose at that server time (`PoseHistory`).

| Item | Rule |
|---|---|
| Marker centre from the host's pose | ARKit's camera axes with the phone upright: +X down, +Y right (seen from the front), +Z out of the screen. Centre = position + rotation * (`-markerUpM`, `markerRightM`, 0) with `markerRightM` -0.022, `markerUpM` -0.045 (tunable, iPhone 12, (U)); normal = +Z |
| A sample counts | normal within 30 degrees of horizontal in both frames; distance 0.3–0.8 m; host speed <= 0.05 m/s |
| Accepted | in the last 1.0 s: >= 20 samples over >= 0.8 s, circular std of yaw <= 1.0 degree, std of position <= 0.01 m |
| Shown otherwise | "MOVE CLOSER", "MOVE BACK", "FACE THE SCREEN", "HOST: HOLD STILL", "HOLD STILL" (enough samples, too much spread) |
| Where the marker is drawn | In the middle of the host's screen: that is what `markerRightM` and `markerUpM` describe |
| Marker image | `App/Resources/sync_marker.png` from `tools/make_marker.py`, shown 60 mm wide at full brightness; `ppi` by model in `Core/Math/DisplayTable.swift` |

**`MatchSession`** (`Core/Match/MatchSession.swift`) is what the app runs, as `BotDuel` is for the bot:
it owns the client, on the host phone also the `MatchHost`, and turns local poses and rays into
shared ones. Both answer to one protocol, `DuelRun`, so the app has one duel mode.

| Screen | Match | Flow event |
|---|---|---|
| lobby | SYNC or later | `matchStarted` -> sync (starts the camera) |
| sync | COUNTDOWN | `allSynced` with the count -> countdown |
| sync | STANDOFF or LIVE, and this phone is aligned | `allSynced` without -> match |
| results | COUNTDOWN, STANDOFF or LIVE | `allSynced` -> countdown or match (the host tapped Again) |
| sync | LOBBY (the 60 s passed) | `backToLobby` |
| match, dead, pause | this phone lost its alignment | `realign` -> sync |
| match, dead | END; dead; back | as in §1B.4 |
| any after joining | CLOSED | `hostLost` -> menu, with the reason |

Leaving the app: a client loses its AR frame and its sockets, so it must scan again when it
returns (its slot waits 30 s). The host leaving the app ends the match: its frame was the
shared one. Pause is only a menu here; the match goes on.

**As built**

| Part | Where |
|---|---|
| Sockets | `Core/Sources/CoreSockets/` (`Socket.swift` the per-system shim, `SocketTransport.swift`) |
| Match on a phone | `Core/Match/MatchSession.swift`, `DuelRun.swift`; `App/Modes/DuelMode.swift` runs either kind of duel, `OpponentScene.swift` draws a person as the §1B.8 disc |
| Marker | `App/Tracking/MarkerTracker.swift`: ARKit searches for it only on the sync screen; `App/UI/Screens/SyncViews.swift` |
| Laptop host | `Core/Match/BotServer.swift`, `Core/Tools/odhost`; `python tools/bot_host.py` builds it, finds the laptop's address and shows the QR (own encoder, `tools/qr.py`). It starts 3 s after a phone joins and again 8 s after each result |
| Again | The host's button; nobody scans again. A client that lost its frame rejoins untracked, and after 3 s the host is offered SHOW THEM THE MARKER |
| Off by a bit | A client can open the menu and tap SCAN THE HOST AGAIN |
| Clock on Windows | `SystemTime` uses `SuspendingClock` there: `systemUptime` moves in steps of about 16 ms |

Known limits: 2 players; marker
offsets are taken from drawings of the iPhone 12, not measured on a device (U), and the test phone
is a 12 Pro with the same screen and body but another camera block: measure them there; a call or
leaving the app on the host's phone ends the match.

**Acceptance** (the first three are met, 2026-12-24)

- `Core`: every row of the two tables above has a test; the solver, fed 60 Hz samples with 0.3 degrees and 3 mm of noise, is within 0.5 degrees and 1 cm; with the noise doubled past the limits it does not accept.
- Real sockets on 127.0.0.1, on Windows, Linux and macOS: 2 clients play a duel to 5; a refused join gets its reason; a stranger's datagram is dropped; killing one client's sockets mid-duel is followed by a rejoin with its score in <= 3 s.
- `odhost` and a headless client in separate processes finish a duel on the laptop.
- On the iPhone 12 Pro (user): `docs/DEVICE_TEST.md` §9, one phone against `odhost`; §10, two phones.

### 10.8 Joining without trouble: names, permission, bad networks (2026-12-24)

Goal: tap, scan, play. Whatever can go wrong on the way mends itself or says what to do.

| Step | Guest | Host |
|---|---|---|
| First time only | Card "WHAT DO THEY CALL YOU?" with a suggestion filled in; one tap goes on | The same |
| 1 | JOIN A DUEL | HOST A DUEL |
| 2 | Scan the code | - |
| 3 | - | START |
| 4 | Point at the star for a second | Hold the phone still |

**Names.** `PlayerName` (`Core/Players`): one line, no invisible characters, at most 12 characters and
16 UTF-8 bytes. Kept in `UserDefaults` key `playerName`, changed in Settings. The host cleans every name
it is sent, calls a player without one "PLAYER n" and numbers a name that is taken. Shown in the lobby,
the HUD, DOWN and the results; nothing floats over people in the room (§1B.8 stays: colours).

| What goes wrong | What happens |
|---|---|
| iOS asks for the local network at the first connection, in the middle of joining | The question is brought up when Host or Join is tapped: `LocalNetwork.ask` connects a UDP socket, which sends nothing (Apple TN3179; the note promises no more than "best effort", (U)). The host needs the permission too: its UDP answers are outgoing |
| It is answered late | Joining goes on for `joinTimeoutSec` 20 s (was 5), a new attempt every `joinAttemptSec` 3 s; after `joinSlowSec` 4 s the lobby says what to check |
| Datagrams do not get through (blocked by the network, or the host has not allowed them) | No ping answered `datagramTrialSec` 2 s after the welcome: the client sends everything by TCP; the host sees a datagram message come by TCP and answers that player the same way (`MessageLink.streamOnly`). Tried anew at each connection |
| Wi-Fi drops during a match | Reconnecting for 3 + 10 x 2 = 23 s (was 9), inside the 30 s the host keeps the slot; the alignment and the score stay |
| It stays away longer, or nobody answers | The menu's card has TRY AGAIN: the last code, without a scan (`FlowEvent.tapRejoin`) |
| The host's port is taken | 7777, 7787, 7797, 7807 in turn; the code carries the port |
| The host's address changes, or it gets Wi-Fi only in the lobby | The lobby looks every 2 s and draws a new code; the match and its number stay |

The lobby shows each phone its connection: CONNECTING, CHECKING, or the round trip in ms
(`MatchClient.health`).

**Detection only where it is of use** (completes §1B.5)

| What | Rule |
|---|---|
| Hand | `HandRate` in `Core`: 60 Hz with the gun up, 30 Hz with a hand in view, 15 Hz after 1 s without one; at most 20 Hz in thermal state serious, 15 Hz in critical. Off on sync, pause, settings, dead and results |
| People (§8.1) | Read at 30 Hz and only with a hand in view; ARKit computes the maps itself during the round |
| QR code | 10 Hz, only on the scanner, where nothing else runs |
| Bodies | Off (`bodyPoseInPractice`) |
| Drawing | What changes with every hand result is in its own small views (`GunLive`), so the rest of the HUD is not rebuilt 60 times a second; hand dots and measures only with the debug readout on |
| Measured | Log lines every 5 s: `perf` (hand results a second, ms per hand, wanted rate, thermal state) and `perf_people` (ms per people check) |

Acceptance on the device: from the scan to both names in the lobby <= 2 s; from START to the first shot
<= 10 s; a guest's 15 s without Wi-Fi keeps the duel; hand <= 12 ms and people <= 2 ms on average (T);
render >= 55 fps; no thermal state of serious in 10 min.

---

## 11. Killcam

Each phone keeps the last 5 s of what its screen showed (camera plus overlays).

| Constant | Value | |
|---|---|---|
| `CLIP_SECONDS` | 5.0 | |
| `CLIP_FPS` | 15 | (T) |
| `CLIP_SIZE` | 270 x 480 px portrait | (T) |
| `CLIP_FRAMES` | 75 | |
| `CLIP_JPEG_QUALITY` | 0.60 (ImageIO `kCGImageDestinationLossyCompressionQuality`) | (T) about 12–18 kB a frame, 0.9–1.4 MB a clip |
| Ring buffer memory | 75 x 270 x 480 x 4 bytes = 38.9 MB BGRA | |
| `CLIP_CHUNK_BYTES` | 32,000 | (T) |

Capture: every 4th rendered frame is taken in the `ARView` post-process callback
(`ARView.renderCallbacks.postProcess`), scaled to 270x480 on the GPU
(`MPSImageBilinearScale`) and copied into a pre-allocated ring of 75 `CVPixelBuffer`s
(`App/Replay/ClipRecorder.swift`). (U) whether that callback exposes the camera plus
overlays at a cost under 2 fps; measured in M4. Nothing is encoded until a kill. On a
kill, both phones encode their ring to JPEG on a background queue (ImageIO
`CGImageDestination`) and send `KillcamClipHeader` plus chunks.

Routing: the killer's clip goes killer -> host -> victim. The victim's clip stays local.
The victim sees both side by side for 5.0 s, labelled KILLER and YOU, with the killer's
clip time-aligned by `endServerTimeMs`. The killer is not interrupted. For the kill that
ends the match, both clips are sent to every player and shown before the scoreboard.

Clips exist only in memory, travel only over the LAN and are dropped after playback.

---

## 12. Data shapes crossing module boundaries

All in `Core/Sources/Core/`. Plain Swift, `Foundation` only (§3.1). Every wire type has a
`write(to: inout ByteWriter)` and `init(from: inout ByteReader) throws` in
`Net/MessageCodec.swift`: fields are written one by one, little-endian, no padding, so the
byte counts below are exact. The wire form of every message is
`[UInt8 MsgType][payload]`; TCP adds a `UInt16` length in front, UDP adds a `UInt16`
sequence number after the type (§10.1). Payload sizes below exclude those.

```swift
import Foundation

public enum WeaponKind: UInt8, Sendable { case fingerGun = 0, bow = 1 }
public enum Team: UInt8, Sendable { case none = 0, red = 1, blue = 2 }
public enum LifeState: UInt8, Sendable { case alive, deadKillcam, respawning, protected, untracked, disconnected }
public enum MatchPhase: UInt8, Sendable { case menu, lobby, sync, countdown, live, end, standoff }   // standoff added 2026-11-16 (§10.2); appended so the other raw values keep their numbers
public enum TrackingQuality: UInt8, Sendable { case none = 0, limited = 1, normal = 2 }
public enum CameraFacing: UInt8, Sendable { case rear, front }

// Math, right-handed, metres, ARKit axes (§5): +X right, +Y up, -Z forward for a camera.
public struct Vec2: Sendable, Equatable { public var x: Float; public var y: Float }
public struct Vec3: Sendable, Equatable { public var x: Float; public var y: Float; public var z: Float }
public struct Quat: Sendable, Equatable { public var x: Float; public var y: Float; public var z: Float; public var w: Float }
public struct Pose: Sendable, Equatable { public var position: Vec3; public var rotation: Quat }
public struct Ray: Sendable, Equatable { public var origin: Vec3; public var direction: Vec3 }  // direction is unit length

// Hands -> Weapons. One per tracker result.
public struct HandPoseSample: Sendable {
    public var captureTimeSec: Double      // ARFrame.timestamp of the camera frame (seconds since boot)
    public var worldFromCamera: Pose       // local frame, metres; camera pose of that frame
    public var isRightHand: Bool
    public var score: Float                // 0...1 tracker confidence
    public var viewport: [Vec2]            // 21 points, viewport units 0...1, origin bottom-left
    public var worldM: [Vec3]              // 21 points, metres, hand-centred (MediaPipe world landmarks)
}

// Tracking -> Net, 28 bytes: 1 + 4 + 12 + 8 + 1 + 1 + 1.
public struct DevicePoseMsg: Sendable {
    public var playerId: UInt8
    public var serverTimeMs: UInt32
    public var position: Vec3              // shared frame; 3 x Float32
    public var qx: Int16, qy: Int16, qz: Int16, qw: Int16   // rotation, each component * 32767
    public var tracking: TrackingQuality
    public var weapon: WeaponKind
    public var flags: UInt8                // bit 0: aiming (gun COCKED or bow DRAWN); bits 1-3: alignment epoch (§1B.9)
}

// Host -> each client, 4 + 28 per player: a UInt8 count, 3 zero bytes, then the poses. Each
// pose carries its own time, so the header has none.
public struct PoseBatchMsg: Sendable { public var poses: [DevicePoseMsg] }

// Host -> all on each life-state change, 12 bytes: 1+1+1+1+4+4.
public struct LifeStateMsg: Sendable {
    public var playerId: UInt8
    public var state: LifeState
    public var hp: UInt8                   // 0...100
    public var killerId: UInt8             // 255 unless state is deadKillcam
    public var serverTimeMs: UInt32        // when the state began
    public var durationMs: UInt32          // how long it lasts by its timer (§10.3); 0 = no timer
}

// Host -> all on each change and every 1 s, 25 bytes: 1+4+4+4+4+2+2+1+1+1+1.
public enum MatchEndReason: UInt8, Sendable { case none = 0, killTarget, timeLimit, teamEmpty, hostLost }   // hostLost is set by a client for itself, never sent
public struct MatchStateMsg: Sendable {
    public var phase: MatchPhase
    public var matchId: UInt32
    public var serverTimeMs: UInt32
    public var phaseStartMs: UInt32        // in LIVE opened by a standoff: the first shot's time
    public var phaseDurationMs: UInt32     // 0 = no timer
    public var scoreRed: UInt16, scoreBlue: UInt16
    public var killTarget: UInt8
    public var winner: Team                // none until END, and for a draw
    public var endReason: MatchEndReason
    public var flags: UInt8                // bit 0: useCount (§10.2)
}

// Weapons -> Net, shooter -> host, 46 bytes: 2+1+1+4+12+12+4+1+4+4+1.
public struct ShotMsg: Sendable {
    public var shotId: UInt16              // per shooter, wraps
    public var shooterId: UInt8
    public var weapon: WeaponKind
    public var serverTimeMs: UInt32        // time of the lookback aim sample (gun) or impact (bow)
    public var origin: Vec3                // shared frame
    public var direction: Vec3             // unit; for the bow, the arrow direction at impact
    public var power: Float                // 0...1; 1 for the gun
    public var claimedTargetId: UInt8      // 255 = miss
    public var rangeM: Float               // t of section 8
    public var missDistanceM: Float        // closest approach to the sphere centre
    public var maskFraction: UInt8         // 0...255 = 0...1; section 8 condition 3 fraction
}

// Host -> all, 17 bytes: 2+1+1+1+1+1+4+6.
public struct HitMsg: Sendable {
    public var shotId: UInt16
    public var shooterId: UInt8
    public var targetId: UInt8
    public var damage: UInt8
    public var targetHpAfter: UInt8
    public var killed: Bool
    public var serverTimeMs: UInt32
    public var hitPoint: Vec3              // shared frame; sent as 3 x Int16 centimetres
}

// Persisted per player: Application Support/OutlawDuels/calibration.json (Codable, JSONEncoder).
public struct CalibrationProfile: Codable, Sendable {
    public var version: Int = 1
    public var playerGuid: UUID
    public var gunValid: Bool = false
    public var gunTriggerPull: Float = 0.30        // default
    public var gunTriggerReset: Float = 0.42       // default
    public var gunAimOffsetViewportX: Float = 0    // default 0
    public var gunAimOffsetViewportY: Float = 0    // default 0
    public var bowValid: Bool = false
    public var bowFistOn: Float = 1.25             // default
    public var bowFistOff: Float = 1.60            // default
    public var bowDrawFullM: Float = 0.35          // default
    public var savedUnixMs: Int64 = 0
}

// Replay -> Net, 22 bytes, precedes the chunks: 2+1+1+2+2+2+1+1+4+4+2.
public struct KillcamClipHeader: Sendable {
    public var clipId: UInt16
    public var ownerId: UInt8              // whose point of view
    public var victimId: UInt8
    public var shotId: UInt16
    public var widthPx: UInt16, heightPx: UInt16   // 270, 480
    public var fps: UInt8                  // 15
    public var frameCount: UInt8           // 75
    public var endServerTimeMs: UInt32     // time of the last frame
    public var totalBytes: UInt32
    public var chunkCount: UInt16
}

// Services.
public struct LeaderboardEntry: Codable, Sendable {
    public var boardId: String             // "range_gun_60s", "tdm_kills"
    public var playerGuid: UUID
    public var displayName: String         // at most 16 characters
    public var score: Int64
    public var rank: Int                   // 1-based; 0 when submitting
    public var submittedUnixMs: Int64
    public var appVersion: String
}

// Time sync (§5, §10.1). 9 and 16 bytes.
public struct ClockPingMsg: Sendable { public var playerId: UInt8; public var t0: Double }          // client uptime seconds
public struct ClockPongMsg: Sendable { public var t0: Double; public var serverTimeSec: Double }

// Changed 2026-11-16 from a polled `takeLatest()` to a pushed handler: a frame with no hand
// must be reported too (the reload and hand-lost timers of §1A.3 and §7.3 count them), and
// a push needs no second ticker beside the camera. Core/Sources/Core/Hands/HandTracker.swift.
public typealias HandResultHandler = @Sendable (_ sample: HandPoseSample?, _ frameTimeSec: Double) -> Void
public protocol HandTracker: AnyObject {
    // Called once per processed camera frame, on any thread; sample is nil when no hand was seen.
    func setHandHandler(_ handler: HandResultHandler?)
}

public protocol Weapon: AnyObject {
    var kind: WeaponKind { get }
    var requiredCamera: CameraFacing { get }
    func equip(_ profile: CalibrationProfile)
    func unequip()
    // Call once per rendered frame. Returns a ShotIntent on the frame a shot leaves.
    func tick(nowSec: Double, worldFromCamera: Pose) -> ShotIntent?
    var hud: WeaponHudState { get }                // trigger travel or draw power 0...1, aim point, state name
}

public struct ShotIntent: Sendable { public var rayLocal: Ray; public var power: Float; public var aimTimeSec: Double }

public protocol GameMode: AnyObject {
    var id: String { get }                         // "practice_range", "team_deathmatch"
    var minPlayers: Int { get }
    var maxPlayers: Int { get }
    var usesTeams: Bool { get }
    func enter(_ ctx: MatchContext)                // players, alignment, services
    func tick(serverTimeSec: Double)
    func onShot(_ shot: ShotMsg)                   // host: validate, apply
    func onHit(_ hit: HitMsg)                      // everyone: effects, score
    func isOver() -> MatchResult?
    func exit()
}

public protocol LeaderboardService: Sendable {
    func submit(_ entry: LeaderboardEntry) async throws -> Bool
    func top(boardId: String, count: Int) async throws -> [LeaderboardEntry]
    func mine(boardId: String, playerGuid: UUID) async throws -> LeaderboardEntry?
}

// Core/Net/Transport.swift. Core talks to the network only through this. Changed 2026-12-23:
// it addresses connections, not players, because a phone needs an address before it has a
// player id (hello, rejects, the 11th phone). `MatchHost` maps peers to slots. Typed messages
// go through `MessageLink`, which picks UDP, TCP or both from the message type.
public typealias PeerId = UInt8            // on a client the only peer is the host, 255
public protocol Transport: AnyObject {
    func send(_ frame: [UInt8], to peer: PeerId?, reliable: Bool)        // nil = every open connection
    func disconnect(_ peer: PeerId)                                      // after what was already sent reliably
    var onReceive: ((_ from: PeerId, _ frame: [UInt8], _ reliable: Bool) -> Void)? { get set }
    var onPeerClosed: ((_ peer: PeerId) -> Void)? { get set }
}
```

`WeaponHudState`, `MatchContext` and `MatchResult` are plain structs in `Core`. Future
modes (free-for-all, minigames) are new `GameMode` classes registered in
`App/Modes/ModeRegistry.swift`; nothing else changes.

Transport implementations: `LoopbackTransport` (`Core`, in-memory, with configurable delay,
loss and reordering, used by tests, §13.2) and `NetworkTransport` (`App/Net`,
Network.framework, §10).

Leaderboard implementations: `LocalLeaderboardService` (JSON in Application Support, from
M1) and `SupabaseLeaderboardService` (REST through `URLSession`, anonymous key, M6). Scores
come from the hosting phone and are forgeable; boards are for friends, not a ranked ladder.

---

## 13. Practice Range and editor testing

### 13.1 Practice Range (solo, offline)

| Item | Value | Source |
|---|---|---|
| Round length | 60 s | (P) `GUN_ROUND_SECONDS` |
| Countdown | 2.4 s, only when the briefing's "3-2-1 count" toggle is on (default on); with it off the round starts at the first shot (`docs/GUI.md` §7.1) | (P) `GUN_COUNTDOWN_S` |
| Targets | Discs of radius 0.25 m (T), 3 at a time | FletchFlow: 0.9 m at 9 / 14 / 20 m, too large for a room |
| Target distances | 3 / 5 / 8 m from where the player stood at round start | (T) |
| Target height | 1.2–1.8 m above the detected floor | (T) |
| Respawn | 0.8 s after a hit, at a new bearing within +/- 40 degrees | (P) `TARGET_RESPAWN_S`; bearing (T) |
| Scoring | Distance from centre as a fraction of radius: <= 0.28 -> 10, <= 0.60 -> 5, <= 1.00 -> 2 | (P) `SCORE_RINGS` |
| Bow round | 10 arrows or 90 s | (P) `ROUND_ARROWS`, `ROUND_SECONDS` |

**As built 2026-11-26** (`Core/Sources/Core/Range/PracticeRange.swift`, `App/Modes/PracticeRangeMode.swift`, not run on a device (U)):

| Item | Rule |
|---|---|
| Floor | No plane detection runs (§1B.5), so the floor is taken `rangeEyeHeightM` 1.4 m (T) below the phone at round start; target centres are 1.2–1.8 m above it |
| Placement | One target per distance (3 / 5 / 8 m), bearing uniform within +/- 40° of the way the camera faced at round start, live targets >= 12° apart (T), a respawn >= 12° from where its slot last stood; seeded `SplitMix64` so a round replays in a test |
| Hit test | Ray-disc: the plane of the disc, facing the player, radius 0.25 m; distance from the centre over the radius scores the rings. `MIN_RANGE_M` 1.0 and `MAX_RANGE_M` 30 apply. Discs are not hidden by real surfaces (§1B.3) |
| Shot ray | `ARView.ray(through:)` at the shot's lookback screen point with the **current** camera pose. Interim: §1B.2 asks for the lookback sample's own camera pose, which comes with the room-space aim filter (U: error from phone motion in <= 250 ms) |
| Clock | With a count, targets appear when the count starts and the clock starts at DRAW; without one they appear at the dusk and the first shot starts the clock and counts. Pause stops the clock; shots while paused are ignored |
| End | At 60 s the targets are removed and the results screen shows score, shots, hits and accuracy; the best score is kept in `UserDefaults` key `practiceBest` (a stand-in for `LocalLeaderboardService`) and shown on the briefing |
| Sounds | `hit`, `bull` on the centre ring, `ricochet` on a miss with nothing hit |
| Not yet | Calibration (§7.5), `AimMode` and `SmootherKind` switches, surface impacts from ARKit raycasts, the telemetry toggle (the recorder covers it) |

The range also hosts the calibration routines (§7.5, bow equivalent in M5), the `AimMode`
switch, the `SmootherKind` switch (Kalman or the One Euro baseline, §5.1) with a readout of
rest jitter and sweep lag for each, and a telemetry toggle that writes every `HandPoseSample`, trigger reading and shot
to `Application Support/OutlawDuels/telemetry/*.jsonl` for retuning the (U) thresholds.

### 13.2 Working on Windows

| Need | Tool |
|---|---|
| State machines, filters, hit maths, wire codec, match flow | Swift Testing tests in `Core/Tests/CoreTests/`, run with `swift test --package-path Core` on Windows and on the Linux CI job (no device) |
| Hand input | `HandReplayReader` in `Core` feeds recorded `.jsonl` (from the phone, or converted from FletchFlow telemetry) into `GunTrigger`, `BowDraw` and the filters |
| AR camera and motion | Device only. The iPhone simulator has no camera or ARKit (§1A.1). Net and match tests use scripted device poses instead. |
| Multiplayer | `LoopbackTransport` in `Core`: up to 10 virtual players, each with a scripted pose path, configurable delay, loss and reordering. The real `NetworkTransport` is tested on phones from M2. |
| People mask | `FakePeopleMask` (a `PeopleMask` protocol in `Core`) returning a configurable fraction |

---

## 14. What comes over from FletchFlow

### 14.1 Files to copy

| Source (`D:\Projects\FletchFlow\`) | Destination (`D:\Projects\OutlawDuels\`) | Notes |
|---|---|---|
| `assets\models\FletchFlow_BowArrow.obj` | `App\Resources\Art\FletchFlow_BowArrow.usdz` | Original work, no credit owed. Objects `Bow` (380 tris) and `Arrow` (114 tris), no string. It is git-ignored in FletchFlow, so copy from disk. RealityKit loads USD, not OBJ: export a `.usdz` from Blender (it can do so on Windows) (U). Used from M5. |
| `assets\models\hand_landmarker.task` | `App\Resources\hand_landmarker.task` | Google MediaPipe, Apache-2.0. Also downloaded rather than committed in FletchFlow. Loaded with `Bundle.main.path(forResource:ofType:)`. |
| Output of `tools/export_fletchflow_audio.py` | `App\Resources\Audio\Sfx\{shot,hit,bull,miss,cock,crack,shatter,tier,boot,over}.wav` | FletchFlow synthesises these at runtime (`gun/audio.py` `synth_sfx(seed=7)`); the export script does not exist yet and is an M1 task. 44,100 Hz, 16-bit. Played with `AVAudioEngine`. |
| same script | `App\Resources\Audio\Music\layer_{0..4}.wav` | `synth_music(seed=11)`: five phase-locked loops at 100 BPM. Layer volumes 0.35 / 0.45 / 0.30 / 0.28 / 0.30 (`GUN_MUSIC_LAYER_VOL`). |

**Superseded 2026-11-16:** the two audio rows above are not used. Every sound is
synthesised by `tools/make_audio.py` to the list in `docs/GUI.md` §8, and
`tools/export_fletchflow_audio.py` will not be written. The volumes below are FletchFlow's
and are kept only for reference; the playback gains in use are the "Vol" column of GUI.md §8.

SFX volumes to carry (`GUN_SFX_VOL`): shot 0.55, hit 0.6, bull 0.8, miss 0.25, cock 0.35,
crack 0.7, shatter 0.8, tier 0.6, boot 0.6, over 0.6.

### 14.2 Logic to port

| FletchFlow source | OutlawDuels destination | Section |
|---|---|---|
| `vision/smoothing.py` `OneEuroFilter` | `Core/Sources/Core/Filters/OneEuroFilter.swift` (baseline only; replaced by the new `Filters/KalmanCv1D.swift`) | §5.1, §7.4 |
| `gun/gesture.py` `measure_gun` (shape measures only) | `Core/Sources/Core/Gun/GunGesture.swift` | §7.2 |
| `gun/trigger.py` `GunTrigger` | `Core/Sources/Core/Gun/GunTrigger.swift` | §7.3 |
| `input/calibration.py` `Calibrator`, `_thresholds`, `_percentile` | `Core/Sources/Core/Calibration/GunCalibrator.swift`, `BowCalibrator.swift` | §7.5, §9.1 |
| `input/bow_input.py` fist ratio, glitch rule, grace rules | `Core/Sources/Core/Bow/BowDraw.swift` | §9.2 |
| `input/hand_pose.py` palm depth fit | `Core/Sources/Core/Hands/PalmDepth.swift` | §9.1 |
| `game/physics.py` `step_arrows`, `score_for` | `Core/Sources/Core/Combat/ArrowSim.swift`, `Range/Scoring.swift` | §9.3, §13.1 |
| FletchFlow `tests/` cases for the above | `Core/Tests/CoreTests/` | same inputs, same expected outputs |

Not ported: `gun/aim.py` mapping, `input/mapping.py` bow sight, all pygame rendering, the
neon background and effects.

---

## 15. Open decisions (the user's)

| # | Decision | Default in this plan | Alternative |
|---|---|---|---|
| 0 | Engine (§1A.2) | **Decided 2026-11-13:** native Swift (the user wants to learn it), built in the cloud | None |
| 1 | How iOS builds are produced | **Decided 2026-11-13:** GitHub Actions macOS runner producing an unsigned `.ipa`; the spare Mac failed the Xcode gate (§1A.1) | None |
| 2 | Apple Developer Program, US$99/year | **Decided 2026-11-13:** not for development; Sideloadly with a free Apple ID (7-day re-sign). Enrol when releasing. | Enrol earlier if the free account's limits block a feature |
| 3 | Repo visibility | **Decided 2026-11-13:** public, so macOS build minutes are not metered (U) | Private: about 16 device builds a month free |
| 4 | Oldest iPhone to support | **Decided 2026-11-13:** iPhone 12, iOS 17 | Other testers' phone models still to be listed |
| 5 | Bow without a see-through view (§9.4) | Arrows through walls is **decided** (§1A.4); the scope view is decided after F4 | Drop the selfie-camera draw and use a different draw gesture |
| 9 | Self view in gun mode (§1A.5) | Drawn face from the face anchor, after F5 | Hide the corner in gun mode |
| 6 | Leaderboard backend | Supabase free tier over `URLSession` (works with free signing) | Game Center: needs the Apple Developer Program |
| 7 | Hand tracker | **Working tracker since 2026-11-16:** Apple Vision `VNDetectHumanHandPoseRequest` (2D, no dependency), thresholds provisional (§7.6). Still chosen by measurement (§1B.1 #9), in the order of §17: Vision is measured first | MediaPipe Tasks (3D points, Swift package (U)), added only if Vision fails the Phase 1 detection criteria |
| 8 | Respawn rule | Timer only (§10.3) | Walk back to a team base marker |
| 10 | Who hosts a match (§10.5) | A player's phone (play anywhere) | The laptop as a dedicated host on the same Wi-Fi, for reliability; built in Phase 4 as an option |

---

## 16. Unverified items

| Item | Section | Verified by |
|---|---|---|
| The MediaPipe Swift package's product name and revision. (**Verified 2026-11-14** in CI: Xcode 26.6, Swift 6.3.3, XcodeGen 2.46.0.) | §2 | Step 0f, if reached (§17) |
| ARKit raycast against estimated planes on a phone without LiDAR: range and reliability | §1B.3 | Phase 1 |
| 1280x720 at 60 fps video format on the iPhone 12 | §1B.5 | The `video_format` log line of the first device run (the app asks for it and falls back to the default) |
| Printed marker gives lower yaw error than the on-screen marker | §1B.4 | F1 |
| Free Apple ID signing on a second person's phone | §19.5 | Phase 3b |
| An unsigned `.ipa` from `xcodebuild archive` is re-signed by Sideloadly with a free Apple ID and launches on iOS 26.6.1; ARKit, camera and Local Network permission work under free signing; limits on apps and App IDs per week; GitHub minute quotas | §2.1, §1A.1 | M0 |
| The Swift Windows toolchain builds and tests a package and has Swift Testing: **verified 2026-11-14** (Swift 6.4.2). `Core` itself builds and passes its tests on the laptop (6.4.2), on Linux (6.3.3) and under Xcode's Swift (6.3.3): **verified 2026-11-16** | §2, §3.1, §13.2 | Done |
| Marker sync accuracy with a 60 mm on-screen marker; `CAMERA_TO_SCREEN` offset | §6 | F1 |
| MediaPipe Tasks iOS linking under Swift 6 as a Swift package; its speed beside ARKit | §7.1 | F2 |
| Clock offset accuracy of +/- 5 ms from the ping scheme | §5 | M2 |
| Gun thresholds with the camera behind the hand | §7.2, §7.3 | M1 telemetry |
| Human stencil resolution, range and behaviour behind obstacles | §8 | F3 |
| Human depth texture: available on every supported iPhone, same resolution as the stencil, accurate enough to separate the shooter's hand (< 1.0 m) from a target at 2–8 m; segmentation quality with a hand close to the lens | §8 condition 3 | F3 |
| How often the shooter's own hand covers the whole target region (`obscured`) | §8 condition 3 | F3 |
| Front camera frames with 6-DoF tracking; origin continuity across a camera switch; no rear image meanwhile | §9.4 | F4 |
| `ARView` post-process callback gives camera plus overlays; killcam copy and JPEG cost on device | §11 | M4 |

---

## 17. Phases

Order set 2026-11-13 (§1B). The Kalman filter, finger gun detection, trajectory and effects
come first; then a basic minigame; then multiplayer finger gun, which is the main goal and
is reached before team play, killcam, bow or leaderboards. Each phase ends with an
installable `.ipa` from the §2.1 pipeline, installed with Sideloadly. A phase is done only
when every criterion is measured.

Older sections still name milestones: M0 = Phase 0; M1 = Phases 1 and 2; M2 and M3 =
Phases 3 and 4; M4 = Phase 5; M5 = Phase 6; M6 = Phase 7.

| Phase | Goal | Devices and people | Feasibility tests inside |
|---|---|---|---|
| 0 | Toolchain, recorder, live tuning | 1 iPhone, the user | — |
| 1 | Finger gun core: detection, Kalman aim, trajectory, effects | 1 iPhone, the user | F2 |
| 2 | Basic minigame: Practice Range | 1 iPhone, the user, 1 first-time tester | F5 (optional) |
| 3 | Multiplayer finger gun, 1 v 1 | Bot on 1 iPhone first; then 2 iPhones and 2 people | F1, F3 |
| 4 | Team Deathmatch: 2 v 2 on phones, 5 v 5 by load test | 4 iPhones, 4 people, the laptop | — |
| 5 | Killcam | 2 iPhones | — |
| 6 | Bow | 2 iPhones | F4 |
| 7 | Leaderboards and release | Apple Developer Program | — |

Work order inside every phase: `Core` code and tests on Windows first, device build last.

### Progress and order, as of 2026-12-24

The build order left the table above in two places, by the user's decision: the GUI was
built before the remaining Phase 0 steps, and a first live version of Phase 1 step 1f (hand
and player detection) was built before the recorder.

| Item | State |
|---|---|
| 0a, 0b | Done and verified (laptop, Linux CI, Xcode's Swift) |
| 0c, 0d | Built; compile in CI; **not run on a device** |
| GUI pass 1 (`docs/GUI.md` §10) | Built; compiles in CI; not run on a device |
| Hand and player detection, first version | Built on Apple Vision; compiles in CI; not run on a device. `KalmanCv1D`/`KalmanCv2D`, `GunGesture`, `GunTrigger`, `Magazine` and the §1B.7 step 1 anchor rule are in `Core` with tests. Aim is filtered in viewport space, not yet the room space of §1B.2. |
| Combat effects (`docs/GUI.md` §5.1) | Built 2026-11-26 in screen space: muzzle flash and smoke at the fingertip, impact puff, recoil, hit-taken pulse and low-health vignette, haptics, `Health` with the §1A.3 resistance in `Core`; a HIT ME debug button stands in for incoming fire. Not run on a device |
| `ShotResolver`, `HitMath`, Practice Range round | Built 2026-11-26: §1B.3 resolver with the six Phase 1 test cases, the §13.1 round (rings, 0.8 s respawn, 60 s, pause, first-shot start) in `Core` with tests; targets as RealityKit discs, results screen, best score. Not run on a device |
| Room-space aim filter (§1B.2, step 1d) | Built 2026-12-23: `RoomAimFilter`, `AimSample`, `PortraitCamera` (viewport to camera ray and back), the §7.3 lookback on room-space samples with the sample's own camera pose, tests. In the app behind `Tuning.aimRoomSpace`, default off; the portrait camera mapping is (U) until checked on the device (`docs/DEVICE_TEST.md` §8) |
| 0e recorder | Built 2026-11-26 (row "Recorder as built" of §1B.6), with `odreplay` on the laptop; not run on a device |
| QR join, without networking | Built 2026-11-26: `JoinCode` in `Core` with tests; host lobby shows its QR (CoreImage); `join` screen scans with Vision at 5 Hz; `tools/join_qr.py` makes a test code on the laptop. Not run on a device |
| Feel pass 1 and sound pass (`docs/FEEL.md`) | Built 2026-12-23: 60 Hz hand tracking while the gun is up, cylinder HUD, streaks, stamp, hints; 36 synthesised sounds with variants, 5 ms audio buffer. Not run on a device; nobody has listened to the sounds in play |
| Networking core (part of Phase 3a) | Built 2026-12-23 in `Core/Net` and `Core/Match`: codec, `Transport`, `MessageLink`, `LoopbackTransport`, `ServerClock`, `MatchHost` (handshake, roster, shot validity, damage, reconnect). In the app only through the bot duel, inside one phone |
| Bot, match and life rules (rest of Phase 3a) | Built 2026-12-24, 282 tests in `Core` in all: `LifeStateMachine`, `MatchStateMachine`, `PoseHistory`, `MatchClient` (§10.6), `ShotFxMsg`, `PoseBatchMsg` at 20 Hz, the host's check of the hit ray, the "client silent" rule, `BotPlayer` and `BotDirector` (§1B.4). A test plays ten bots to a finished team deathmatch over a lossy network. **Moved to 3b**, where the second phone needs them: `SyncPoseMsg`, `LobbyVoteMsg`, the client's reconnect attempts, §8 conditions 2–3, the 20 m pose sanity check. `KillcamChunkMsg` waits for Phase 5 |
| Bot duel in the app | Built 2026-12-24: menu "DUEL THE BOT", `BotDuelMode`, `DuelScene`, HUD, dead and result screens (`docs/GUI.md` §5.3). A shot counts where the bot was when it was aimed (`GunSnapshot.shotAimSec`). Not run on a device (`docs/DEVICE_TEST.md` §5b) |
| Phone to phone, first part of Phase 3b (§10.7) | Built 2026-12-24, 314 tests in all on Linux and under Xcode's Swift, those of `CoreSockets` over real sockets: `SocketTransport`, `MatchSession`, room sync by marker, reconnect, lobby votes, lobby and sync screens, `odhost` with a bot on the laptop. Two separate programs played a duel to 5 on the laptop. Not run on a device (`docs/DEVICE_TEST.md` §9 needs one phone, §10 two) |
| Wall check (§8.1, conditions 2–3) | Built 2026-12-24: `CoverCheck` and `CoverLog` in `Core` with rendered test pictures, `PeopleMask` and COVER TEST in the app. Not run on a device: what ARKit's people and depth maps look like with a hand at the lens is (U) until F3 (`docs/DEVICE_TEST.md` §11, one phone and a bystander) |
| Easy joining and lighter detection (§10.8) | Built 2026-12-24: names, the local-network question asked early, 20 s of joining, TCP when datagrams fail, 23 s of reconnecting, TRY AGAIN, spare ports, a code that follows the host's address; `HandRate`, detection off where nobody can shoot, `perf` log lines. The costs in ms are (U) until the device test (`docs/DEVICE_TEST.md` §2, §9, §10) |
| 20 m pose check (§10.4) | Built 2026-12-29: the host drops a `DevicePoseMsg` more than `NetConfig.poseMaxRadiusM` (20 m, T) from the shared frame's origin and counts it as `HostDrop.poseOutOfRoom`; that phone stays unsynced, unhittable, and after `poseSilentSec` in a round is dropped to reconnect and scan again. Test in `MatchHostTests` |
| GUI pass 2, first part (§1B.9) | Built 2026-12-29: `cameraDenied` (asked with `AVCaptureDevice.requestAccess` before the camera starts; refused now or earlier shows the screen, never a black picture; Back to the briefing, or to the menu from Join or a lobby) and the `safety` card once per Practice Range or bot duel match, between the dusk and the count or standoff (Again skips it). Not yet: the card between phones, the Terms of Use screen (draft wording, no legal review). Not run on a device |
| Rest of Phase 3b | F1 and F3 measurements, printed marker |
| Depth sensor (`docs/DEPTH.md`) | Planned 2027-01-02. L0 built on branch `depth-probe`: DEPTH TEST in the debug controls, changes nothing in the game, not run on a device (`docs/DEVICE_TEST.md` §18). To come: L0's results, then L1 room mesh (real walls, objects behind furniture), L2 wall check with measured distance, L3 hand distance. After the test of build `8d2d9dc` |
| 0f, 0g | Not started |
| First device run (2026-12-30, the user) | Look and sounds liked. Thumb drop late or missed at times; no visible flash at the finger; the crosshair should follow where the finger points. Wall check with a second person not tried. Plan for all of it: `docs/AIM_AND_VISUALS.md` |
| Aim and visuals, steps A–G of `docs/AIM_AND_VISUALS.md` (2026-12-31) | Built on stacked branches `aim-step-a` ... `aim-step-f` (the last holds all): flash at the fingertip with a tracer, deep pull and thumb-miss logging; MediaPipe Hand Landmarker (0f) as the default tracker with Vision as fallback, trigger calibration; the finger ray with the crosshair where it lands; camera zoom in Settings; Blender-made outlaw cut-out, dummy and hand outlines built by a CI job; targets fall when shot. AIM CHECK (step D) too. Not run on a device (`docs/DEVICE_TEST.md` §12–§16) |
| Dropouts and missed drops (2027-01-01) | After the user's first MediaPipe run (fingertip dropping out, some thumb drops not firing), on `aim-step-f`: MediaPipe presence 0.4 and tracking 0.3, the crosshair held 250 ms through a dropout, dropout logging and a `drop` count in the readout; trigger pull grace (1 frame), flick fire and one-frame fire at 20 Hz and below (`docs/AIM_AND_VISUALS.md` §3.2 #6, §4.4). Not run on a device (`docs/DEVICE_TEST.md` §17) |
| MediaPipe start fix and Vision thresholds (2027-01-01) | The user's recording `drops_right` was all Apple Vision: `MPImage` takes only 32BGRA and ARKit gives YCbCr, so frames now go through Core Image (960 px). That was not why it never started, which is still unknown: `HandEngineLadder` steps from GPU to CPU to Vision, and the readout and recordings carry the error text. A pause no longer resets the trigger to the wrong thresholds. Vision results use pull 0.45 / reset 0.65 (replay: 18 of 18 drops, against 14 with the old rules; 0.36 / 0.55 until 2027-01-02); calibrations apply only to the tracker they were made on (§3.2 #7, §4.5). Not run on a device |

Order from here (each step only after the one before it):

| # | Step | Why here |
|---|---|---|
| 1 | Device test of the current build: signing with the separate Apple ID (§19.2), launch, GUI pass 1, camera, F2-style rates with Vision (hand results >= 25 Hz, render >= 55 fps, no `thermalState` of serious in 10 min), the `video_format` log line | Four builds are stacked untested; signing or heat can block everything after |
| 2 | Step 0e, the recorder, on the Vision tracker, including camera intrinsics per recording | Thresholds are then tuned on the laptop in seconds instead of one build per try |
| 3 | Step 0g recordings; re-derive the 2D thresholds (§7.6); measure the Phase 1 detection criteria on Vision | Decides whether MediaPipe is needed at all |
| 4 | Step 0f (MediaPipe): **no longer conditional** (2026-12-31), because the finger ray of `docs/AIM_AND_VISUALS.md` §2 needs 3D hand points that Vision does not give. Its build order (§11 there) replaces steps 2–5 here once the user agrees | It is the only third-party dependency and its Swift package is unverified on the Intel runner |
| 5 | Room-space aim filter (§1B.2), `ShotResolver` and effects (§1B.3), then Phase 2 | As planned |

Carried into those steps: body detection must run only when another player is expected on
screen (§1B.7), not in the Practice Range; a `Tuning` flag gates it. GUI pass 2 adds the
Terms of Use screen (§1B.10), the camera-refused screen and the safety card (§1B.9).

### Phase 0 — Toolchain, recorder, live tuning

`Core` package and `App/` layout of §3, an `ARView` showing the rear camera, `project.yml`,
CI of §2.1, `tools/install.ps1`, and the three tools of §1B.6. Both hand trackers
(MediaPipe and Apple Vision) run in the recorder.

Step order, smallest proof first, so a failure points at one thing:

| Step | Work | Proves |
|---|---|---|
| 0a | `Core/Package.swift`, `Vec3`, one test; `swift test` on the laptop | The laptop loop (toolchain verified 2026-11-14) |
| 0b | `.github/workflows/ios.yml` job `core-tests` | Tests run in the cloud; records the Swift version inside Xcode 26.6 |
| 0c | `project.yml`, a SwiftUI app with one `ARView`, job `ios-ipa`, `tools/install.ps1`, Sideloadly install | The whole build-and-install path, with no third-party code in it |
| 0d | `Tuning`, `Log`, `tools/devserver.py`, dev-server setting | Live tuning and logs |
| 0e | Recorder with the Apple Vision hand tracker only | Recording format, upload, `HandReplayReader` |
| 0f | MediaPipe added as a Swift package, second tracker in the recorder | The one third-party dependency (U); if it will not build, Phase 1 proceeds on Vision alone |
| 0g | The user makes the seven recordings of §19.5 | Data for Phase 1 |

- A push to `main` produces an `.ipa` artifact with no manual step; push to artifact <= 25 min (T).
- `tools/install.ps1` plus Sideloadly puts that build on the iPhone 12 in <= 5 min, and it launches on iOS 26.6.1 with the camera working.
- The app shows the rear camera at >= 55 fps for 5 min on the iPhone 12.
- `swift test --package-path Core` passes on the Windows laptop and in the Linux CI job; >= 1 test per `Core` folder.
- Every version in §2 replaced by the exact installed number.
- Recorder: a 60 s recording holds >= 1,500 frame lines (>= 25 Hz), reaches the laptop through the dev server in <= 10 s, and `HandReplayReader` parses 100 % of its lines in a `Core` test on Windows.
- Tuning: a value changed in `tools/tuning.json` shows in the app's readout within 3 s, with no rebuild.
- The seven recordings of §19.5 exist under `build/device/` on the laptop.

### Phase 1 — Finger gun core

| Step | Work | Where it is developed |
|---|---|---|
| 1a | `KalmanCv1D`, `KalmanCv2D`, `KalmanCv3D`, `OneEuroFilter` (§5.1) | Windows, unit tests |
| 1b | `GunGesture`, `GunTrigger` (§7.2, §7.3) ported with FletchFlow's tests; thresholds re-derived from the recordings, because the camera is now behind the hand | Windows, against recordings |
| 1c | Hand tracker choice: MediaPipe or Apple Vision, from the same recordings | Windows, against recordings |
| 1d | Room-space aim filter (§1B.2), `AimSample`, lookback rule | Windows, against recordings |
| 1e | `ShotResolver` (§1B.3) | Windows, unit tests |
| 1f | Live on the phone: tracker, trigger, reticle, tracer, flash, impact, sound, haptic | Device |

- Kalman tests: a constant-velocity input with Gaussian noise of `sigma_z` converges to within 10 % of the true velocity in <= 0.5 s; a single 10-sigma outlier moves the estimate by 0; after 3 gated skips the filter re-initialises.
- Ported tests: 100 % of the FletchFlow `GunTrigger` and `OneEuroFilter` cases pass.
- Detection, offline on the recordings of §19.5: the "50 thumb drops" recordings each give 47–51 shots; "hold cocked 60 s" gives <= 1 shot; "other gestures 60 s" gives 0 shots.
- F2 on the device: hand results >= 25 Hz, capture-to-result latency p95 <= 60 ms, render >= 55 fps, no `thermalState` of serious within 10 min.
- Tracker choice written into §15 #7 with the measured rate, latency and detection counts of both trackers.
- Aim smoothing, for Kalman and for the One Euro baseline, in room space and in viewport space: jitter with hand and phone held still <= 0.15 degrees (standard deviation over 3 s); lag behind the raw fingertip during a 30 degrees/s sweep <= 35 ms. Kalman in room space stays the default only if it meets both; the measured numbers go into §5.1.
- Phone-shake test: hand resting on a fixed object, phone rocked +/- 5 degrees at about 2 Hz for 10 s; the reticle stays within 0.5 degrees (standard deviation) of the fixed point.
- `ShotResolver` tests: ray through a sphere, grazing miss, sphere behind the origin, nearest of two spheres, surface only, nothing hit.
- Surface impact on the device: aiming at a wall 3 m away, the impact ring lands within 0.15 m of the spot the fingertip covered in >= 8 of 10 shots (U: depends on ARKit's plane estimate without LiDAR; if it fails, impacts on surfaces are dropped and tracers end at `TRACER_MAX_M`).
- Latency: time from the camera frame of the lookback-ending hand result to the first rendered tracer frame, from the app's own log, p95 <= 120 ms over 50 shots.
- Effects cost: render >= 55 fps while firing 5 shots a second for 10 s; never more than 30 effect entities alive.
- Haptic fires on every shot; the jitter test repeated with haptics on is at most 10 % worse.

### Phase 2 — Basic minigame: Practice Range

Targets, scoring and 60 s round of §13.1; magazine and reload (§1A.3); HUD (§1A.5) with
health shown full; gun calibration (§7.5); sounds (`docs/GUI.md` §8); local scores
(`LocalLeaderboardService`); `SmootherKind` and `AimSpace` switches.

- Trigger, live: of 50 deliberate thumb drops, >= 47 fire; <= 1 unintended shot in 60 s of holding the gun cocked.
- Accuracy after calibration: >= 9 of 10 shots within 0.10 m of the aimed point on a 5 m target.
- Calibration finishes in <= 20 s and survives an app restart.
- Reload: taking the hand out of frame for 300 ms refills the magazine in 10 of 10 tries; no reload happens while the hand stays in view for 60 s.
- A round lasts 60.0 s +/- 0.1 s; the score on screen equals the score a `Core` test recomputes from that round's telemetry file.
- 10 min of rounds: no `thermalState` of serious; battery use <= 8 %.
- One first-time player finishes a round with a score above 0 after only the on-screen instructions.

### Phase 3 — Multiplayer finger gun, 1 v 1

`Duel` game mode: first to `DUEL_KILL_TARGET` 5 (T) or `DUEL_TIME_LIMIT_S` 180 (T). Health,
resistance and hit-taken effects of §1A.3, §1A.5 and §1A.6.

**3a — on one phone, against the bot (§1B.4).** `LoopbackTransport`, `BotPlayer`,
`PoseHistory`, Kalman prediction (§5.1), `HitMath`, `LifeStateMachine`,
`MatchStateMachine`, message codec.

- Every transition in §10.2, §10.3 and §10.4 has a `Core` test with simulated players on `LoopbackTransport` at 50 ms delay, 5 % loss and 5 % reordering.
- Codec: every message of §12 and §1B.9 round-trips, and its encoded size equals the byte count stated there.
- Bad input: 10,000 random buffers and 1,000 truncated valid messages decode with 0 crashes; each truncated one is dropped and counted, and each random one is either dropped and counted or, if it happens to be a valid message, re-encodes to the same bytes.
- Handshake tests: version mismatch, wrong match id, full match (11th player) and join during LIVE are each refused with the right `JoinRejectReason`; a known `playerGuid` reconnects during LIVE.
- Shot validity tests (§1B.9): a shot timestamped before the shooter's death counts; one after does not; a shot 500 ms old is refused; a repeated `shotId` is applied once; two players can kill each other.
- A `Core` match with 10 loopback players (5 v 5) runs to the kill target with every phone's roster identical at the end.
- Against a bot strafing at 1 m/s, 3 m away: >= 8 of 10 well-aimed shots register.
- With 2 consecutive pose packets dropped (150 ms gap, injected), the predicted bot position error at 1 m/s stays <= 0.10 m.
- Ten bot kill-and-respawn cycles complete; the bot's return fire produces the hit haptic and the vignette each time it lands.

**3b — on two phones.** `NetworkTransport` (§10), QR join, clock sync (§5), frame alignment,
depth-aware people check (§8), colour markers (§1B.8), camera-based correction (§1B.7),
handshake and device rules of §1B.9. Run F1 and F3 here.

- F1 passes for one of the three alignment methods (median <= 0.15 m, p95 <= 0.25 m at 5 m, at 0 and at 3 min); the chosen method is written into §6.
- Each phone joins and reaches an accepted sync in <= 10 s.
- Clock offset: standard deviation <= 3 ms over 60 s, from the app's ping log.
- The colour marker stays within 0.20 m of the real phone at 5 m while its holder walks at 1 m/s, and within 0.30 m during a sidestep (stand to 2 m/s in under 0.5 s).
- Pose stream: 20 Hz +/- 2 received; loss < 2 % on home Wi-Fi, and the same over the host's Personal Hotspot (§1A.8).
- F3 passes (§4).
- Camera-based correction: with a 0.30 m sideways offset injected into phone B's alignment, B's marker on phone A returns to within 0.10 m in <= 10 s of B being in view, and >= 8 of 10 well-aimed shots still register.
- Its cost: with correction running, hand results stay >= 25 Hz and render >= 55 fps; the body pose request returns in <= 60 ms p95.
- A person holding a phone in front of the face is detected (anchor found) in >= 80 % of frames at 2–8 m in room light.
- Two phones on different builds: the join is refused with the version message on both screens.
- The screen does not dim or lock during a 5 min duel; refusing the Local Network prompt shows the Settings screen.
- Hit registration: at 5 m, >= 8 of 10 well-aimed shots at a visible opponent register; 0 of 10 register on an opponent fully behind a wall or door.
- Shot to health change on the victim's screen: p95 <= 200 ms.
- A duel to 5 kills completes 3 times in a row without a crash or desync.
- A client force-quit and relaunched rejoins in <= 15 s; after a host force-quit the client is back at the menu in <= 12 s.

### Phase 4 — Team Deathmatch: 2 v 2 on phones, 5 v 5 by load test

Teams, `TeamDeathmatch` mode (§10.2), scoreboard, teammate outlines (§1B.8),
`tools/fakeclients.py`.

- 4 phones join and all reach an accepted sync in <= 30 s total.
- Position agreement meets F1's numbers with 4 phones over a 5 min session.
- Crossing test with 3 phones: two players cross paths 10 times in front of the third; their colour markers never swap for longer than 0.5 s.
- Ten-player load: the host iPhone serves 9 clients from `tools/fakeclients.py` for 5 min while its owner plays: render >= 55 fps, hand results >= 25 Hz, pose loss < 2 %, no `thermalState` of serious, and 10 markers drawn.
- 2 v 2 completes a full match to 10 kills without a crash or desync, 3 times in a row.
- Host force-quit: every client is back at the menu with the last scoreboard shown in <= 12 s.
- 10 min match: no `thermalState` of serious, battery use <= 8 % on the oldest phone.

### Phase 5 — Killcam

`ClipRecorder`, transfer, side-by-side playback, end-of-match final kill.

- Both clips are playing on the victim's phone <= 2.0 s after the kill, in 9 of 10 kills.
- Clips are 5.0 s +/- 0.2 s and aligned to within 0.2 s of each other.
- Recording costs <= 2 fps of render rate (measured with it on and off).
- Clip size <= 1.5 MB; memory growth after 20 kills <= 10 MB.

### Phase 6 — Bow

F4 first, then `BowDraw`, `PalmDepth`, `ArrowSim`, bow calibration, weapon choice in the lobby.

- F4 passes or its fallback is chosen and §9.4 is resolved in this file.
- Draw: of 30 draw-and-release attempts, >= 27 fire; 0 unintended fires in 60 s of holding a closed fist.
- Power repeatability: 10 full draws give `firePower` >= 0.90 on >= 8.
- Practice Range: >= 7 of 10 arrows hit a 0.25 m target at 5 m after calibration.
- A mixed 2 v 2 (one bow, one gun per team) completes a full match.

### Phase 7 — Leaderboards and release

`SupabaseLeaderboardService`, display names, TestFlight external testers (needs the Apple
Developer Program, §15 #2).

- A Practice Range score submitted on phone A appears in the top list on phone B in <= 5 s.
- With no internet the game is fully playable and scores queue locally, uploading within 10 s of reconnecting.
- External TestFlight build approved and installed by >= 3 testers outside the dev account.
- The release build has no "Dev server" setting, sends nothing to a dev server, and its `Info.plist` has no `NSAllowsLocalNetworking` exception (checked in the built `.ipa`).
- The Terms of Use text (§1B.10) has been reviewed by someone qualified, and a privacy policy URL exists for the App Store listing.

---

## 18. Later, not planned here

Free-for-all and minigames (new `GameMode` classes), internet play through a relay for
networks that block device-to-device traffic, host migration, LiDAR depth as a second
occlusion check, an Android port of gun mode.

---

## 19. What the user handles

### 19.1 Money

| Item | Cost | When |
|---|---|---|
| Development through Phase 6 | US$0 | — |
| Apple Developer Program | US$99 a year | Phase 7, or earlier only if free signing blocks something (§15 #2) |
| Printed marker (one A4 sheet) | A few cents | Phase 3 |
| Second iPhone for Phase 3 | Borrowed | Phase 3 |

### 19.2 Accounts

| Account | Purpose | Note |
|---|---|---|
| GitHub (`ntran306`) | Repo and cloud builds | The repo is public, so macOS build minutes are not metered (U: check the billing page). |
| Apple ID for signing | Sideloadly signs each build with it | **Changed 2026-11-14:** the user's main Apple ID is flagged. After sideloading a modified Spotify, every install with it fails with `0xe8008024 (The provisioning profile is banned.)`, OutlawDuels included, and once with `0xe8008018 (The identity used to sign the executable is no longer valid.)`. OutlawDuels is now signed with a **separate free Apple ID used for nothing else**: no modified or third-party apps are installed with it except LiveContainer (below). The phone stays signed in to the main Apple ID; only Sideloadly's Apple ID field changes. A new Apple ID needs a phone number for two-factor, and the user's own number can be reused. If the second Apple ID also gets `0xe8008024`, the flag is probably on the device: enrol in the Apple Developer Program early (§15 row 2). |
| Supabase | Online leaderboard | Phase 7 only; free tier. |

### 19.3 Installs on the Windows laptop (all free)

| Tool | Purpose | State on 2026-11-13 |
|---|---|---|
| Swift toolchain for Windows, with Visual Studio 2022 ("Desktop development with C++") and the Windows SDK | `swift test` on `Core` | **Installed and verified 2026-11-14:** Swift 6.4.2 |
| GitHub CLI, then `gh auth login` | `tools/install.ps1` downloads the build with it; Claude reads build logs with it | **Installed and signed in 2026-11-14:** 2.104.0, token scopes include `repo` and `workflow`. |
| iTunes and iCloud from apple.com, not the Microsoft Store | Sideloadly needs them to reach the phone | Both desktop versions present (checked 2026-11-14) |
| Sideloadly | Signs and installs the `.ipa` | Installed |
| Python 3 | `tools/devserver.py`, audio export | Present (FletchFlow uses it) |

### 19.4 On the iPhone

| Step | How often |
|---|---|
| Turn on Developer Mode (Settings > Privacy & Security) | Once |
| Trust the signing profile (Settings > General > VPN & Device Management) | Once per Apple ID |
| Allow Camera and Local Network when the app asks | Once per install |
| Re-sign and reinstall with Sideloadly | Every 7 days |
| Keep at most 3 sideloaded apps on the phone | Always (free-account limit) |
| Install LiveContainer once with Sideloadly (signed by the OutlawDuels Apple ID), and run every other sideloaded app (Spotify and the like) inside it, never as its own Sideloadly install. Apps inside LiveContainer are re-signed with LiveContainer's certificate, so their bundle ids never reach Apple and use no App IDs (10 per 7 days per free account), which avoids another provisioning ban. OutlawDuels itself is always installed directly, never inside LiveContainer: camera, entitlements and Local Network can behave differently there and would spoil device tests. (U: LiveContainer support for iOS 26.6.1; check its GitHub releases before installing.) | Once, then re-sign every 7 days with OutlawDuels |

### 19.5 Tests only the user can run

Recording set for Phase 0 (each 60 s, with the recorder build, phone in one hand and the
finger gun in the other, held in front of the rear camera):

How, with the build of 2026-11-26: on the laptop run `python tools/devserver.py` and type
the address it prints into Settings > Dev server. Turn on Settings > Debug readout. Start
the Practice Range; on the match screen tap the recording chip until it shows the
recording you want, tap RECORD 60 S, and get into position during the 3 s lead-in. It
stops by itself, plays a confirm sound and sends the file to `build/device/` on the
laptop. Without a dev server the files stay in Files > On My iPhone > OutlawDuels >
telemetry. Then run `swift run --package-path Core odreplay build/device`.

| # | Recording | Used for |
|---|---|---|
| 1 | 50 thumb drops at a steady pace, right hand, good light | Trigger detection |
| 2 | The same, left hand | Left-handed play |
| 3 | Gun held cocked, no thumb drops | False shots |
| 4 | Other gestures: open hand, fist, pointing without the thumb up, hand entering and leaving the frame | False shots, reload |
| 5 | 50 thumb drops while walking | Movement |
| 6 | 50 thumb drops with lamps only (dim room) | Low light |
| 7 | Fingertip tracing a taped 1 m square on a wall 3 m away, twice slowly, twice fast | Aim smoothing and lag |

| Phase | Test | Needs |
|---|---|---|
| 1 | F2 ten-minute run; phone-shake test; wall impact test | Tape measure, a wall 3 m away |
| 2 | 50-drop trigger test; accuracy at 5 m; reload test; one first-time tester | Tape measure, a room with 5 m clear, one other person |
| 3a | Bot duels | Nothing extra |
| 3b | F1, F3, duels | A second iPhone (iPhone XS or newer, iOS 17 or newer; an iPhone 12 or newer preferred) and its owner; the printed marker; a tape measure; 6 m of clear space; a doorway |
| 4 | 2 v 2 matches; crossing test; ten-player load test | Four iPhones and four people; the laptop on the same Wi-Fi for the fake clients |

The second phone is signed with its owner's own free Apple ID, or with the user's signing
Apple ID if free accounts allow a second device (U).

### 19.6 Free components

| Component | Purpose | Licence or terms | Cost |
|---|---|---|---|
| ARKit, RealityKit, Vision, Network, Core Haptics, AVFoundation, Core Image, ImageIO, SwiftUI, Metal Performance Shaders | Tracking, rendering, hand pose (Vision), networking, haptics, audio, QR, JPEG, interface, clip scaling | Part of iOS | Free |
| MediaPipe Tasks Vision and `hand_landmarker.task` | Hand landmarks with 3D points | Apache-2.0 (Google) | Free |
| Swift toolchain and Swift Testing | Building and testing `Core` on Windows and Linux | Apache-2.0 | Free |
| XcodeGen | Generates the Xcode project on the build runner | MIT | Free |
| GitHub Actions, `macos-26` runner with Xcode 26.6 | Cloud builds | Free for public repos (U) | Free |
| GitHub CLI | Downloads the build | MIT | Free |
| Sideloadly | Signs and installs | Freeware, closed source | Free |
| Supabase | Leaderboard, Phase 7 | Free tier | Free |

No Kalman filter library is used: the filter of §5.1 is about 60 lines of `Core` code, which
keeps `Core` free of dependencies and testable on Windows.
