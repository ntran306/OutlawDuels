# OutlawDuels — Pointing aim, trigger, zoom and 3D models

Written 2026-12-31. Sub-plan of `PLAN.md` §1A.10, after the user's first device run
(2026-12-30). Nothing here is built yet. Legend as in `PLAN.md`: **(T)** tunable starting
value, **(U)** unverified on a device.

## 0. What the user asked for, and what the device run showed

| # | Ask or finding (2026-12-30) | Section |
|---|---|---|
| 1 | The crosshair sits on the index fingertip. It should sit where the finger **points**: a ray out of the finger into the room, the crosshair where that ray lands | §2 |
| 2 | Thumb drop feels delayed and sometimes does not fire | §3 |
| 3 | Hand tracking is decent but not good enough | §3, §4 |
| 4 | No effect comes out of the index finger | §5 |
| 5 | Camera zoom, adjustable in Settings | §6 |
| 6 | Models made in Blender: a real hand silhouette and a real training dummy | §7 |
| 7 | 3D animations of the target falling when shot | §8 |
| — | Liked: the look and the sound effects. Not tried yet: the wall check with another person (`docs/DEVICE_TEST.md` §11) | §10 |

Reading of ask 6 (U, to confirm with the user): "hand silhouette" is a real-proportioned 3D
hand in the finger-gun pose, used as the outline guide on the calibration and briefing
screens and as the animated "how to shoot" demo; "dummy" is the target you shoot in the
Practice Range and the body of the bot in the bot duel.

## 1. Why the current aim feels wrong

Today the shot ray goes from the **camera** through the **fingertip** (`PLAN.md` §1B.2:
`r_k` = the camera ray through the fingertip pixel). With the fingertip ~0.3 m in front of
the lens, that ray and the finger's own axis cross at the fingertip and then part:

| Hand 0.30 m in front of the lens, 0.10 m to the right, finger pointing straight ahead | At 2 m | At 5 m |
|---|---|---|
| Camera-through-fingertip ray lands | 0.67 m right | 1.67 m right |
| The finger's own ray lands | 0.10 m right | 0.10 m right |

So turning the finger barely moves the crosshair, and sliding the hand sideways swings it a
lot. That is the opposite of a gun.

What the research says about pointing rays (Mayer et al., CHI 2018, 20 people, motion
capture, targets 2 m away):

| Ray | Mean offset, no correction | After their correction model |
|---|---|---|
| Eye through fingertip (what a person "sights") | 9.3 cm | 8.2 cm (−11 %) |
| Index finger's own axis | 28.1 cm | ~14 cm (−50 %) |
| Forearm | ~65 cm | 28.6 cm (−56 %) |

And: showing a cursor cut the remaining offset by about 82 % (6.7 cm → 1.2 cm). Two
conclusions shape the design: (1) the finger's axis alone is a sloppy pointer, so the
crosshair must always be drawn at the ray's real landing point (the cursor closes the
loop); (2) a per-player offset correction is worth about half the error of a finger ray, so
it is in the plan (§2.7).

Sources: [Mayer et al. 2018](https://www.medien.ifi.lmu.de/pubdb/publications/pub/mayer2018theeffect/mayer2018theeffect.pdf),
[Mayer et al. 2015](https://www.medien.informatik.uni-muenchen.de/pubdb/publications/pub/mayer2015modelingdistant/mayer2015modelingdistant.pdf).

## 2. Pointing aim ("finger ray")

### 2.1 Pipeline, once per hand result

```
camera frame (ARFrame, 1280x720 @ 60 Hz, pose C_k, intrinsics K_k, time t_k)
  -> hand tracker: 21 image points p_i (pixels) + 21 hand-shape points h_i (metres, MediaPipe)
  -> FingerRay.solve      origin o_cam (fingertip, metres, camera space), direction d_cam
  -> calibration offset   (yaw, pitch) per player, §2.7
  -> to the room          o = C_k * o_cam ,  d = rot(C_k) * d_cam        (AR local frame)
  -> filters              RoomAimFilter (yaw/pitch, as built) + KalmanCv3 on o
  -> AimSample history    (for the §7.3 lookback shot)

every rendered frame (60 Hz):
  predicted ray (<= 80 ms ahead) -> landing point L (§2.4) -> crosshair = project(L, current pose)
on a shot:
  the lookback sample's filtered ray (never a prediction) -> resolveShot -> ShotMsg
```

Nothing about the network changes: `ShotMsg` already carries `origin` and `direction` in the
shared frame (`Core/Sources/Core/Net/Messages.swift`), and the host's check
(`MatchHost.rayReaches`) already works from `shot.origin`. The origin moves from the camera
to the fingertip, ~0.3 m.

### 2.2 Why 3D hand points are needed, and how depth works without LiDAR

The test phone is a 12 Pro with LiDAR (known since 2027-01-02, `docs/DEPTH.md` L3); this
section is what every supported phone can do.

The useful part of the finger's direction is how much it points **into** the room. Apple
Vision gives 2D points only (the current `HandPoseSample.worldM` is the 2D picture with
`z = 0`), so from Vision alone a finger pointing at the far wall and one pointing at the
floor can look the same. Three depth sources exist on this phone:

| Source | What it gives | Used for |
|---|---|---|
| MediaPipe Hand Landmarker `worldLandmarks` | 21 points of the hand's **shape** in metres, around the hand's centre (direction and finger bend, not the hand's distance) | Finger direction; 3D trigger measures (§3) |
| The hand's known size and the camera intrinsics | The hand's **distance**: the hand shape is placed so its 21 points land on the 21 image points (closed form, §2.3) | Fingertip position |
| ARKit `personSegmentationWithDepth` (A12+, estimated, no LiDAR) | A rough depth for pixels ARKit calls "person", the hand included | Cross-check of the distance only, when the wall check has it on anyway |

The room itself needs no depth sensor: targets, the dummy and other players' hit spheres
have exact positions in the shared frame (from ARKit tracking and the other phones' poses),
so the ray is tested against them by math. Real walls come from ARKit's
`ARRaycastQuery(origin:direction:allowing: .estimatedPlane, alignment: .any)`, which takes an
arbitrary origin and direction ([docs](https://developer.apple.com/documentation/arkit/arraycastquery))
and works without LiDAR on textured surfaces.

Scale error: MediaPipe's metres assume an average hand. A hand 15 % bigger reads 15 % too
close: the fingertip origin is off by ~4 cm at 0.3 m, which moves the landing point by the
same ~4 cm at any range. The direction does not depend on scale.

### 2.3 `FingerRay.solve` (Core, pure math, tests first)

Inputs: image points `p_i` (pixels in the sensor image), shape points `h_i` (metres),
intrinsics `fx, fy, cx, cy`. Points used: the palm and the index finger,
`S = {0 wrist, 5 indexMcp, 6 indexPip, 7 indexDip, 8 indexTip, 9 middleMcp, 13 ringMcp, 17 pinkyMcp}`.
**The thumb (1–4) is never used**, so dropping the thumb cannot move the aim.

Direction (camera space):

```
line  = principal axis of h_5, h_6, h_7, h_8 (least squares), oriented 5 -> 8
palm  = normalize(h_5 - h_0)
d_cam = normalize( M * (0.75 * line + 0.25 * palm) )       (T) weights
```

`M` maps MediaPipe's world axes to ARKit camera axes. As built, the landscape sensor buffer
goes to MediaPipe unrotated, so its axes follow the sensor picture (x right, y down) and
`M = diag(1, -1, -zSign)` (`FingerRay.cameraAxes`); MediaPipe does not document the sign of
its world z, so `zSign` is `Tuning.aimFingerZSign` (+1, (U)), fixed by device check D3 (§9).

Position: with the rotation taken from `M * h_i`, only the translation `t` is unknown, and
each point gives two equations that are **linear** in `t`:

```
fx*(X_i + tx) - (u_i - cx)*(Z_i + tz) = 0
fy*(Y_i + ty) - (v_i - cy)*(Z_i + tz) = 0          (X_i, Y_i, Z_i) = M * h_i
```

16 equations, 3 unknowns, solved by 3x3 normal equations (no iteration, ~2 µs). Fingertip
`o_cam = M*h_8 + t`. Reject when `t.z` is outside 0.12–0.90 m (T) or the reprojection RMS
over `S` exceeds 12 px (T).

Quality `q` in 0...1, used by §2.6:

```
q = presence * clamp((straight - 0.80) / 0.15, 0, 1) * min(1, 12 px / rms)
```

Data shapes (`Core/Sources/Core/Gun/FingerRay.swift`):

```swift
public struct HandShape3D: Sendable, Equatable {      // from the tracker, per result
    public var timeSec: Double                        // ARFrame.timestamp
    public var imagePx: [Vec2]                        // 21, sensor pixels
    public var shapeM: [Vec3]                         // 21, metres, MediaPipe world axes
    public var presence: Float                        // 0...1
}
public struct PointingRay: Sendable, Equatable {
    public var timeSec: Double
    public var origin: Vec3        // fingertip, AR local frame, metres
    public var direction: Vec3     // unit, AR local frame
    public var depthM: Float       // fingertip distance from the lens
    public var quality: Float      // 0...1
    public var source: AimSource   // .finger or .sight
}
public enum AimSource: UInt8, Sendable { case sight = 0, finger = 1 }
```

### 2.4 Where the crosshair goes (the landing point)

Each rendered frame, along the predicted ray from `o`:

| Order | Test | Range kept |
|---|---|---|
| 1 | Game objects, by math in `Core`: range discs, dummy colliders (§7), other players' hit spheres (`resolveShot`) | 0.7–30 m (T); the old 1.0 m minimum was measured from the camera |
| 2 | Real surface: ARKit raycast from `o` along `d`, `.estimatedPlane`, at 30 Hz (T), last result kept for 0.5 s | 0.7–30 m |
| 3 | No hit: the last surface range if under 1.0 s old (T), else 6.0 m (T) | — |

Crosshair = landing point projected with the **current** camera pose and intrinsics (and
the zoom of §6). What you see is where the shot lands, for near and far targets alike;
there is no parallax left between crosshair and impact.

If the landing point projects off screen (finger pointing away from the view), the
crosshair becomes a small arrow at the screen edge (50 % opacity) and a shot fires but
cannot hit a player (§10: a player you cannot see cannot be hit).

Aim line (the "line in front of the finger"): a 2 pt dashed line from the fingertip's
screen point to the crosshair, 35 % opacity, while the gun is cocked. Setting
`aimLine` on/off, default on (T).

### 2.5 Filtering

- Direction: the existing `RoomAimFilter` (KalmanCv2D over yaw/pitch, `PLAN.md` §1B.2), now
  fed with `d` instead of the camera-through-fingertip ray. Starting values change because
  the old ones barely smooth (gain ~0.9): `aimSigmaZRad` 0.010 (T, ~0.6° of finger-axis
  noise), `aimSigmaARadS2` 4 (T). Final values from recording 7 of §19.5.
- Origin: a new `KalmanCv3` (three `KalmanCv1D`), `sigmaZ` 0.008 m, `sigmaA` 3 m/s² (T).
- Shot: the lookback rule unchanged (§7.3 of `PLAN.md`): the newest fully cocked sample in
  the last 250 ms, its filtered origin and direction.

### 2.6 Fallback, so aiming never stops

Two sources: `finger` (§2.3) and `sight` (today's camera-through-fingertip ray, always
available, also from Vision). Switching blends the two directions over 120 ms (T, slerp) so
the crosshair never jumps.

| From | To | Condition |
|---|---|---|
| `finger` | `sight` | `q < 0.40` for >= 150 ms, or no 3D points for 3 results (T) |
| `sight` | `finger` | `q >= 0.60` for >= 200 ms (T) |
| any | none | hand lost (`handLostSec`, 300 ms): crosshair hidden, as today |

`Tuning.aimStyle` = `finger` (default once D1–D4 pass) / `sight` (forced, for comparison).

### 2.7 Per-player offset correction ("AIM CHECK")

Optional 40 s routine in the Practice Range, from the Settings screen: five targets 3 m
away (centre, yaw ±20°, pitch ±10°), the crosshair **hidden**, the player points and fires
twice at each. Fit three values by least squares on the ten shots:
`yawOffset`, `pitchOffset` (radians) and `yawGain` (0.8–1.2). Stored in `UserDefaults` key
`aimCalibration`, applied before the filter, reset from Settings. Without it the values are
0, 0, 1.

### 2.8 Acceptance (device, Practice Range, iPhone 12)

| Check | Pass |
|---|---|
| D1 Turning, not sliding | Hand fixed, finger turned 10° right: crosshair moves 9–11° of view. Hand slid 10 cm sideways, finger parallel: crosshair moves <= 3° at a target 3 m away |
| D2 Shot lands on the crosshair | 20 shots at a disc 3 m away: every impact within 3 cm of the crosshair 50 ms before the thumb drop |
| D3 Axes right (`M`) | Finger pointed at the far wall, the floor and the left wall in turn: the crosshair goes to each, never mirrored |
| D4 Steady | Holding still 5 s at 3 m: crosshair SD <= 0.5° (2.6 cm); hit rate on 0.25 m discs >= 80 % over a 60 s round |
| D5 Thumb does not pull the aim | Mean aim shift between the last cocked and the firing sample <= 0.5° over 30 shots |
| D6 Fallback | Covering two fingers with the other hand: `sight` within 150 ms, no crosshair jump over 2° |
| D7 Cost | Render >= 55 fps, hand results >= 30 Hz while cocked, no `thermalState` of serious in 10 min |

## 3. Thumb drop: delays and misses

### 3.1 Why it lags and misses now

| Cause | Evidence in the code |
|---|---|
| The trigger measures are computed on 2D points | `HandPoseSample.worldM` from Vision is the flat picture; `GunGesture.measure` divides 2D distances. When the finger points away from the camera the index segment is foreshortened, so the thumb's distance to it changes little: the drop may not cross `gunTriggerPull` 0.30, and lifting may not cross `gunTriggerReset` 0.42, so the gun never re-cocks ("doesn't react") |
| The thresholds were tuned for 3D | 0.30 / 0.42 / 0.85 / 1.40 came from FletchFlow on MediaPipe's 3D points (`PLAN.md` §7.3), and were marked provisional for Vision (§7.6) |
| Two confirming frames | `gunPullFrames` 2: +17 ms at 60 Hz, +33 ms at 30 Hz |
| Fast pull off | `gunFastPullDrop` 9 = off until recordings show no false shots |
| Low-confidence frames dropped | Joints under `handJointMinConf` 0.3 reject the whole frame, so no counter moves |

### 3.2 Changes

1. **MediaPipe as the hand tracker** (step 0f moves ahead of 0g): the trigger measures get
   real 3D points, in the domain the FletchFlow thresholds came from. Apple Vision stays as
   `Tuning.handTracker = vision` for comparison and as the fallback if MediaPipe fails §4.
2. **Per-player trigger calibration** (10 s, first launch and from Settings): 3 s holding
   cocked, three drops. From the median cocked value `c` and pulled value `p`:
   `pull = p + 0.35 (c - p)`, `reset = p + 0.60 (c - p)`, clamped to `pull <= reset - 0.06`.
   Defaults `c` 0.68, `p` 0.18 give pull 0.355, reset 0.48. Stored in `UserDefaults` key
   `triggerCalibration`.
3. **Deep pull fires on one frame**: a single result fires when the trigger is at or below
   `gunDeepPull` 0.22 (T, 0 = off), well under the pull threshold 0.30, so a hard drop does
   not wait for a second frame. (A travel rule was dropped: with pull 0.30 and reset 0.42,
   90 % travel is 0.312, which is no deeper than a normal pull.)
4. **Fast pull on** at `gunFastPullDrop` 0.20 (T) once recording 4 of §19.5 (aiming and
   moving without firing, 5 min) shows <= 1 false shot.
5. **Miss logging**, so every complaint can be found in the log:
   `near_pull` when, while cocked, the trigger stays within `gunNearPullBand` 0.08 above
   `pull` for `gunNearPullMs` 100 ms with no shot (once per cock, with the lowest value
   reached); `lost_cocked` when the gun drops to `none` while cocked (`reason` 0 = shape,
   1 = hand); `rejected_run` when `gunRejectRunFrames` 5 frames in a row are rejected while
   cocked. The `shot` line gains `deep` (1 = fired by the deep-pull rule).
6. **Pull grace, flick and slow frames** (added 2027-01-01 after the first MediaPipe run,
   where some thumb drops still did not fire): once a pull has begun, `gunPullGraceFrames`
   1 (T) result that bounces back above `pull` but stays under `reset` keeps the count
   instead of starting over; a pull that reached `pull` and came back to `reset` before it
   was confirmed fires on the frame it came back (`gunFlickFire` true, T), aimed from before
   the pull; and when the gap to the previous result is at least `gunSlowFrameMs` 45 ms (T,
   20 Hz and below, or the first result after a dropout), one pulled result fires. The
   `shot` line gains `rule` (0 confirmed, 1 deep, 2 fast, 3 slow, 4 flick), so the log shows
   which rule caught each drop and whether any of them fire when they should not (T2).
7. **Thresholds per tracker** (added 2027-01-01 from the user's recording `drops_right`,
   21 s at 60 Hz, 18 thumb drops, right hand, all Apple Vision): Vision's 2D measure puts a
   cocked thumb at about 1.1 (median), not MediaPipe's 0.68, and its drops bottom out between
   0.00 and 0.30. Replayed through `GunTrigger`: the old rules fired 14 of 18, the rules of #6
   17 of 18. Any pull from 0.33 to 0.70 catches all 18; the weakest drops reached only 0.29 and
   0.30 and a cocked thumb stayed above 0.8, so results with 2D points use
   `gunVisionTriggerPull` 0.45 and `gunVisionTriggerReset` 0.65 (T, was 0.36 / 0.55 until
   2027-01-02, too close to the weakest drop); MediaPipe keeps 0.30 / 0.42. A trigger calibration now
   records which kind of points it was made on (`flat`) and applies only to that kind.
   The recording has no aiming without drops, so false shots (T2) are still unmeasured.

### 3.3 Transition table changes (`GunTrigger`, cocked state)

| From | To | Condition (new parts in bold) |
|---|---|---|
| cocked | fired | `trigger <= pull` for `pullFrames` (2) results, **at most `gunPullGraceFrames` (1) result in a row in (pull, reset) between them**, **or 1 result with `trigger <= gunDeepPull` (0.22)**, **or 1 result `<= pull` at least `gunSlowFrameMs` (45 ms) after the previous result**, or fast pull (drop >= `fastPullDrop` in <= 100 ms) |
| cocked | fired | **flick: a pull has begun (>= 1 result `<= pull`) and this result is `>= reset`; aim from the last fully cocked result before the pull** |
| cocked | cocked | **trigger within 0.08 above pull for >= 100 ms: log `near_pull` once** |
| fired | cocked | `trigger >= reset` for `recockFrames` (2) and >= 150 ms since the shot |

### 3.4 Acceptance

| Check | Pass |
|---|---|
| T1 No misses | 50 deliberate drops, finger pointing into the room: >= 49 shots |
| T2 No false shots | 5 min of aiming and moving without dropping: <= 1 shot |
| T3 Latency | `latMs` (first pulled frame to shot) p50 <= 40 ms, p95 <= 70 ms over 50 shots |
| T4 Re-cock | 20 fast double taps (< 400 ms apart): >= 19 second shots |

## 4. Hand tracking accuracy

| Change | Value |
|---|---|
| Tracker | MediaPipe Hand Landmarker, Swift package `https://github.com/google-ai-edge/mediapipe` product `MediaPipeTasksVision` (from 1.5.0; needs Xcode 26+, iOS 15+), model `hand_landmarker.task` (full, float16) |
| Mode | `.liveStream`, `numHands` 1, `minHandDetectionConfidence` 0.5, `minHandPresenceConfidence` 0.5, `minTrackingConfidence` 0.5 (T). It reuses the last hand box and only re-runs palm detection on loss, so a crop of our own is not needed |
| Delegate | GPU (T); CPU if GPU costs more on the iPhone 12 (D7) |
| Input | The ARFrame pixel buffer as is, with its orientation; no copy |
| Rate | `HandRate` as built: 60 Hz while cocked, 30 Hz otherwise, 15 Hz when hot |
| Vision fallback | `regionOfInterest` = last hand box x1.6 (T), full frame every 10th result or after a loss |
| Recordings | Step 0g on the new tracker; thresholds re-derived with `odreplay` |

### 4.4 Dropouts (added 2027-01-01)

The first MediaPipe run showed the fingertip dropping out at times. Three changes, all (T):

| Change | Value |
|---|---|
| MediaPipe thresholds | `handMpMinPresence` 0.5 → 0.4, `handMpMinTracking` 0.5 → 0.3: below them MediaPipe drops the track and runs palm detection on the whole picture again, which a fast or blurred hand often fails, so the hand goes missing for several frames |
| Hold the crosshair | `AimCoast`: with no hand, the crosshair stays where the last hand frame put it for `aimCoastMs` 250 ms, drawn at 70 % opacity, instead of jumping to the middle at 35 %. It ends before `gunHandLostMs` 300 ms drops the gun. Shots still need a hand frame |
| Measure them | `HandGapMeter`: a `hand_gap` log line (`ms`, `cocked`) for every gap of 80 ms to 1 s; `gaps` per 5 s in `perf`; `drop N` in the debug readout. `mp_error` (first, then every 100th) when the MediaPipe call itself fails, which also looks like a lost hand |

### 4.5 Why MediaPipe did not run (added 2027-01-01)

The user's recording `drops_right` has `mp` null and Vision points in every frame: MediaPipe
did not start (or that build did not use it), and the game ran on Vision. **Why is not known**:
a format error would have left those frames empty, not filled by Vision, and the error text was
not kept. Checked 2027-01-02: the built app holds the model and loads all five frameworks.

A second fault was waiting behind that one. `MPImage(pixelBuffer:)` accepts only
`kCVPixelFormatType_32BGRA` (or one-channel float) buffers and throws for anything else
([MPImage.swift](https://github.com/google-ai-edge/mediapipe/blob/master/mediapipe/tasks/ios/vision/core/sources/MPImage.swift)),
while ARKit's `capturedImage` is YCbCr 4:2:0, so every frame would have failed even after a
start. Changes: each frame goes through Core Image into a pooled 32BGRA buffer, scaled to at
most 960 px on the long side (T); the landmarker starts on the GPU and, if that throws, on the
CPU.

Since 2027-01-02 there is always an engine that sees the hand (`HandEngineLadder` in `Core`):

| From | To | Condition |
|---|---|---|
| MediaPipe on the GPU | MediaPipe on the CPU | starting threw, or strain >= 20 |
| MediaPipe on the CPU | Apple Vision | starting threw, or strain >= 20 |

Strain is +2 for a call that threw and -1 (not below 0) for one that worked: 10 failures in a
row (170 ms at 60 Hz), or any lasting rate above 1 in 3. The readout names the engine (`MP`,
`MP CPU`, `VN`, `VN, MP failed`) with MediaPipe's own error text under it; the log has it in
`mp_start_failed`, `mp_error` and `mp_gave_up`. A recording's header says which build made it
(`app`, with the commit), the engine (`hand`) and the error (`handProblem`).

Also from the recording: 129 of 1230 hand results (10 %) were dropped for a required joint
under 0.3 confidence, 89 of them the wrist, 65 of those with the wrist outside the picture
(the hand held low and right). During a drop those results also carry wrong shapes (index
straightness 0.27–0.32 on a straight finger), so lowering `handJointMinConf` would let bad
frames in; it stays 0.3. Keeping the wrist in the picture avoids most of them.

Published speed: 17 ms CPU / 12 ms GPU per frame on a Pixel 6; the iPhone 12 number is (U)
and is check D7. Sources: [setup](https://developers.google.com/edge/mediapipe/solutions/setup_ios.md),
[Hand Landmarker](https://developers.google.com/edge/mediapipe/solutions/vision/hand_landmarker?tab=iOS),
[Vision hand pose, WWDC20](https://developer.apple.com/wwdc20/10653).

Risk: MediaPipe's package supports arm64 devices and arm64 simulators, not Intel. Our CI
builds on `macos-26-intel` for an arm64 device, which should work but is (U); if it fails,
the build has to move to an Apple-silicon runner (needed before 2027 anyway).

## 5. Muzzle effect

### 5.1 Why nothing seems to come out of the finger

`FingerGunModel.fire` passes `muzzle: filtered ?? aimed`, and `filtered` is the aim point,
which today **is** the fingertip, or the crosshair when `aimRoomSpace` is on. The impact
puff is drawn at `aimed`, the same place. So flash, smoke and impact pile up on one spot for
120 ms (`MuzzleFlash`: 36 pt, gone after 120 ms) and read as one small pop at the crosshair.

### 5.2 Changes

| Element | New |
|---|---|
| Anchor | The **raw** index fingertip pixel of the firing sample, plus 2 cm along the finger ray, projected; never the aim point |
| Flash | Cone-shaped starburst 54x34 pt (T), long axis along the projected ray, 0 → full in 30 ms, gone at 110 ms; sun core 14 pt |
| Tracer | A streak from the muzzle point to the crosshair, 3 pt cream to clear, 80 ms (T); same look as other players' tracers |
| Smoke | Starts 20 ms after the flash (`docs/FEEL.md` §1), drifts up from the muzzle |
| Impact | At the landing point (§2.4), after `fxImpactDelayMs` |

Check E1: in a 240 fps screen recording, flash visible at the fingertip in >= 5 frames per
shot, separate from the impact by at least the screen distance between finger and
crosshair.

## 6. Camera zoom

ARKit world tracking runs on the wide camera only; its capture device reports a zoom range
of 1.0–1.0, and the ultra-wide is not available in world tracking
([forum 715240](https://developer.apple.com/forums/thread/715240),
[forum 712533](https://developer.apple.com/forums/thread/712533)). So zoom is digital, done
on the whole AR view so the camera picture and the 3D objects stay aligned.

| Item | Value |
|---|---|
| Setting | Settings → "Camera zoom": 1.0x, 1.25x, 1.5x, 2.0x (T); `UserDefaults` key `cameraZoom`, default 1.0x |
| How | The `ARView` is scaled by `z` about the screen centre inside a clipping container; tracking and detection still use the full camera frame |
| Mapping | `ViewportZoom` in `Core`: `screen = 0.5 + (viewport - 0.5) * z` and its inverse; used by `PortraitCamera`, the crosshair, effects, markers and the debug hand layer |
| Sharpness | At >= 1.5x the session runs the 1920x1440 @ 60 format if the phone lists it (U), else stays at 1280x720; the app logs every supported format once |
| Pairs with §2 | With the finger ray the hand may sit below or outside the zoomed view: the crosshair is where the ray lands, not where the hand is |

Cost: a narrower view of the room (the safety card stays); at 2.0x from 720p the picture is
visibly soft. Acceptance Z1: at each zoom, D2 still passes and render stays >= 55 fps.

## 7. Models made in Blender

### 7.1 Pipeline

- Blender run headless from scripts: `blender -b -P tools/blender/<model>.py -- --out App/Resources/Models/<model>.usdz`.
  Blender exports `.usdz` directly, materials as UsdPreviewSurface, armatures as USD
  skeletons ([manual](https://docs.blender.org/manual/en/dev/files/import_export/usd.html)).
  Version: the current Blender LTS from blender.org at install time, written into
  `PLAN.md` §2 (GPL; what it produces is ours).
- Every model is made by a script in the repo, so it can be rebuilt and changed by editing
  numbers, and runs in a cloud session or on the laptop.
- Check in CI: `usdchecker --arkit` from the PyPI package `usd-core` on every `.usdz`; file
  size <= 2 MB (T) each; triangle budget below.
- Style: the High Noon palette of `docs/GUI.md`, flat shading, chunky shapes, never bloody.

### 7.2 Assets, sources and licences

| Asset | Made from | Licence | Budget |
|---|---|---|---|
| Finger-gun hand (3D, rigged: thumb up / thumb down) | Hand of the MakeHuman base mesh via MPFB for Blender, posed by script | MakeHuman core assets: CC0 ([licence](https://static.makehumancommunity.org/about/license.html)); MPFB itself is GPL, its output is ours | 3k triangles |
| Hand silhouette | Outlines of that hand (cocked, fired, side view) traced by the Blender script into SwiftUI shapes | Ours | — |
| Training dummy | Built by script: burlap sack body, straw tufts, wooden post and spring base, proportions from the MakeHuman base so its head is at the hit sphere's height (`headCentre`) | Ours | 4k triangles |
| Range target | Plywood outlaw cut-out on a hinge with the scoring rings painted on its chest (the ring disc of `TargetDisc` stays the hit test) | Ours | 1k triangles |
| Wood, burlap, straw textures | Poly Haven | CC0 | 512 px |
| Fallback dummy, only if ours is not ready | "Lowpoly dummy character", Umplix, OpenGameArt ([page](https://opengameart.org/content/lowpoly-dummy-character10-animations)), rigged FBX | CC0 | — |
| MediaPipe library and model | Google | Apache 2.0 for the library; the model card's licence to be confirmed before it is added | 7–8 MB |

Uses: the hand appears on the briefing (animated thumb drop loop), the trigger and aim
calibration screens (silhouette to line your hand up with) and the hint cards. The dummy is
the Practice Range target and the bot's body in the bot duel.

Real furniture does not hide the dummy yet. The test phone has LiDAR after all
(2027-01-02), so its room mesh can do that: `docs/DEPTH.md` L1.

## 8. Targets falling when shot

Two ways were compared:

| | Baked Blender animations (chosen) | RealityKit physics (hinge joint + impulse) |
|---|---|---|
| Looks | Art-directed, cartoony, squash and stretch | Realistic, can look floaty or jittery |
| Same on every phone | Yes: a variant id goes over the network | No: physics differs per phone |
| Cost | Plays a clip | Physics step every frame |
| Needs | Nothing new | `PhysicsRevoluteJoint`, iOS 18+ ([docs](https://developer.apple.com/documentation/realitykit/simulating-physics-joints-in-your-realitykit-app)); our target is iOS 17 |

Clips, made in the Blender scripts and exported in the `.usdz`:

| Clip | Model | Length | Played when |
|---|---|---|---|
| `wobble` | dummy, target | 0.6 s | Hit that does not knock it down |
| `fallBack` | target: 90° back on the hinge, two bounces; dummy: tips back on its spring | 0.7 s | Hit on the centre third |
| `fallLeft`, `fallRight` | both | 0.7 s | Hit on the left or right third (seen from the shooter) |
| `rise` | both | 0.5 s | 1.2 s (T) after a fall; the Practice Range respawn (0.8 s) moves to fit |

Choice in `Core` (testable): `FallClip.pick(hitLocal: Vec2, knocksDown: Bool) -> FallClip`,
thirds at x = ±0.33 of the target's half-width (T). In the bot duel, the dummy-bot plays
`fallBack` on a kill and `wobble` on a hit.

Acceptance F1: each clip starts <= 1 frame after the hit marker; no clip leaves the target
inside the floor; 60 fps holds with 5 targets falling at once.

## 9. Device checks this plan adds to `docs/DEVICE_TEST.md`

D1–D7 (§2.8), T1–T4 (§3.4), E1 (§5.2), Z1 (§6), F1 (§8), and two quick ones before any of
those:

- D0: the log lists every supported video format, and `video_format` shows 1280x720 @ 60.
- D3 first, because a wrong `M` makes every other aim check meaningless.

## 10. What stays as it is

- The wall check (§8.1 of `PLAN.md`) is unchanged: the shooter's camera must see the target.
  With the finger ray a landing point can fall outside the camera picture; such a shot
  cannot hit a player. The test with a second person (`docs/DEVICE_TEST.md` §11) is still
  to do.
- The host's ray check is unchanged; one check is added: the shot's origin must lie within
  1.2 m (T) of the shooter's phone pose at `serverTimeMs`, else `HostDrop.originTooFar`.
- Sounds, GUI look and the networking are unchanged.

## 11. Build order

Each step on its own branch, `Core` tests first, CI green, device checks listed for the user.

| # | Step | Device checks | Needs the user |
|---|---|---|---|
| A | Muzzle fix (§5), trigger miss logging and the one-frame deep pull (§3.2 #3, #5), format logging (D0). **Built 2026-12-31** on branch `aim-step-a`: `GunNote`, `GunSnapshot.notes`/`deepPullShot` and tests in `Core`; `MuzzleFlash` cone along the finger, `TracerStreak`, smoke 20 ms later; `video_format_offered` log lines; checks in `docs/DEVICE_TEST.md` §12 | E1, D0 | — |
| B | MediaPipe tracker behind `Tuning.handTracker`, 3D trigger measures, trigger calibration (§3, §4). **Built 2026-12-31** on branch `aim-step-b`: `Vendor/MediaPipeTasks` (MediaPipe Tasks 1.5.0's prebuilt vision frameworks only, so Xcode does not clone the whole MediaPipe repository), `tools/fetch_models.sh` (model checksum pinned, file git-ignored, run by CI), `App/Hands/MediaPipeHands.swift` (`.video` mode on the unrotated landscape buffer, points turned upright by `ViewportMapping.uprightFromSensor`), Vision as fallback, `TriggerCalibration`/`TriggerCalibrator` in `Core`, CAL TRIGGER in the debug controls (Settings entry comes with step E). Checks: `docs/DEVICE_TEST.md` §13 | T1–T4, D7 | Given 2026-12-31 |
| C | `FingerRay`, landing point, aim line, fallback, `aimStyle` switch (§2.1–2.6). **Built 2026-12-31** on branch `aim-step-c`: `Core/Sources/Core/Gun/FingerRay.swift` (`FingerRay.solve`, `AimSourceSelector`, `LandingTracker`), the fingertip origin filter in `RoomAimFilter`, `Tuning` keys `aimStyle` (1), `aimFinger...`, `aimOrigin...`, `aimLanding...`, `aimLine`. The crosshair moves per hand result (not yet per rendered frame); in duels it lands on surfaces or 6 m, not yet on the opponent's sphere; the host's origin check of §10 is not built (the host tests shoot from 3 m away). Checks: `docs/DEVICE_TEST.md` §13 | D1–D6 | — |
| D | AIM CHECK calibration (§2.7). **Built 2026-12-31** on branch `aim-step-f`: `AimCalibration` (fit by least squares, gain clamped to 0.8–1.2) and `AimCheck` (five gold balls 3 m away, level, two shots each) in `Core` with tests; AIM CHECK and RESET in the Practice Range's debug controls, the crosshair hidden while it runs; result in `UserDefaults` key `aimCalibration`, applied to the aim direction relative to the camera's yaw. Checks: `docs/DEVICE_TEST.md` §16 | D2, D4 with and without it | — |
| E | Camera zoom (§6). **Built 2026-12-31** on branch `aim-step-e`: `ViewportZoom` in `Core` (steps 1, 1.25, 1.5, 2; screen mapping, inverse and on-screen clamping, tests), Settings → CAMERA ZOOM (`UserDefaults` key `cameraZoom`), the AR view scaled about the centre and clipped, every overlay drawn through the zoom, the 1920 x 1440 @ 60 format asked for at >= 1.5x when the phone lists it. Hand points, aim and rays stay unzoomed. Checks: `docs/DEVICE_TEST.md` §14 | Z1 | — |
| F | Blender scripts, hand, dummy, target, textures, CI check (§7). **Built 2026-12-31** on branch `aim-step-f`: `tools/blender/models.py` makes every shape from scratch (no downloaded meshes or textures; flat palette colours instead of Poly Haven textures), `package_models.py` packs ARKit `.usdz` with Pixar's packager and USD's validators (usd-core 26.11), `install_blender.sh` takes the newest Blender 4.5 LTS (4.5.18 on 2026-12-31) checked against blender.org's checksum. Blender and its downloads are blocked in the cloud session, so a CI job `models` runs all of it on Ubuntu, prints the shapes as text in its log and hands the files to the `.ipa` job; nothing is committed. The dummy comes in two parts (upper body at the ring centre, base with spring on the floor) so it can stand at any height | look on the phone | Given 2026-12-31 |
| G | Fall clips and `FallClip.pick` (§8). **Built 2026-12-31** on branch `aim-step-f`: `Core/Sources/Core/Range/FallAnimation.swift` (clips as code keyframes, not baked USD: RealityKit plays one USD timeline per file), `RangeScene` tips the model about its hinge each frame; the nearest Practice Range slot is the dummy, the others the outlaw cut-out; new targets rise from the ground. The bot in the duel keeps its own figure (its raised arm is the cue to dodge). Checks: `docs/DEVICE_TEST.md` §15 | F1 | — |

`PLAN.md` §17 "Progress and order" changes accordingly: 0f (MediaPipe) is no longer
conditional, because the finger ray needs 3D points that Vision does not give.

## 12. Benefits of this design

- **What you see is what you hit.** The crosshair is drawn at the ray's real landing point,
  so it matches the bullet at every range, and the research shows a visible cursor removes
  ~80 % of pointing error.
- **Aiming feels like a gun.** Turning the finger turns the shot; sliding the hand barely
  moves it.
- **The trigger cannot spoil the aim.** The thumb is left out of the ray, and the shot uses
  the last steady sample before the drop.
- **The thumb drop gets real 3D**, the data its thresholds were tuned on, plus a per-player
  calibration and logs that show every miss.
- **Never stuck.** If 3D tracking drops, the old aim takes over with a 120 ms blend.
- **Zoom works with it**, because the hand no longer has to be on screen to aim.
- **No new depth hardware needed**, and nothing changes in the network or the host's checks.
- **Every value is tunable live** and every new piece has an on/off switch for side-by-side
  comparison on the phone.
