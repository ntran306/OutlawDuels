# OutlawDuels — Using the LiDAR depth sensor

Written 2027-01-02, when the user confirmed the test phone is an iPhone 12 **Pro** (`iPhone13,3`),
not an iPhone 12. Sub-plan of `PLAN.md` §1A.10. Built so far: L0. Legend as in
`PLAN.md`: **(T)** tunable starting value, **(U)** unverified on a device.

## 1. Rule: better with it, complete without it

The oldest supported phone stays the iPhone 12, which has no LiDAR. So every use below replaces
one input of something that already works, and falls back to today's input when the sensor is
missing, switched off or unsure. Nothing in the network messages or in `MatchHost` changes.

Fairness between phones: the sensor may make a phone's own measurements more exact. It never
shows an opponent, gives a hint about one, or changes damage.

## 2. What Apple states, and what has to be measured

| Fact | Source |
|---|---|
| `ARFrame.sceneDepth` holds LiDAR distances in metres from the camera's plane (`depthMap`) with a `confidenceMap`; only on LiDAR phones, asked with `supportsFrameSemantics(.sceneDepth)`. `smoothedSceneDepth` averages several frames | [sceneDepth](https://developer.apple.com/documentation/arkit/arconfiguration/framesemantics-swift.struct/scenedepth), [ARDepthData](https://developer.apple.com/documentation/arkit/ardepthdata) |
| `sceneReconstruction = .mesh` builds a mesh of the room; asked with `supportsSceneReconstruction(.mesh)`. With people segmentation on, ARKit cuts people out of it | [sceneReconstruction](https://developer.apple.com/documentation/arkit/arworldtrackingconfiguration/scenereconstruction) |
| With the mesh, raycasts also meet uneven surfaces and plain white walls | [Visualizing a reconstructed scene](https://developer.apple.com/documentation/arkit/visualizing-and-interacting-with-a-reconstructed-scene) |
| `environment.sceneUnderstanding.options.insert(.occlusion)` hides virtual objects behind the mesh | [occlusion](https://developer.apple.com/documentation/realitykit/arview/environment-swift.struct/sceneunderstanding-swift.struct/options-swift.struct/occlusion) |

Apple does not state these, so step L0 measures them: the sensor's nearest and farthest usable
distance; the map's size and rate; whether `.sceneDepth` and `.personSegmentationWithDepth` run
together (the app asks `supportsFrameSemantics` for both at once); what each costs in frame
rate and heat next to MediaPipe.

## 3. The three uses, by value

| Step | Use | Today | With LiDAR | Player notices |
|---|---|---|---|---|
| L1 | Room mesh | The crosshair and impacts land on a guessed plane, or 6 m away when ARKit finds none; targets show through furniture | They land on the real wall, table or sofa; the dummy and cut-outs can stand half behind a couch | The most |
| L2 | Wall check | Distance to a person is ARKit's guess, so the check accepts ±max(0.75 m, 25 %) | Measured distance, accepted within ±max(0.30 m, 10 %) (T) | Fewer wrong "behind cover" calls |
| L3 | Hand distance | Worked out from an average hand size: a hand 15 % bigger reads 15 % too close, ~4 cm at 0.3 m | Measured at the palm | A little, if at all |

### L0 Measure first (no change to the game)

**Built 2027-01-02** on branch `depth-probe`, not run on a device (U). DEPTH TEST in the Practice
Range's debug controls (a button, not a `Tuning` key as first planned: no dev server needed):

| From | To | On a tap |
|---|---|---|
| off | DEPTH ON | `.sceneDepth` on; a cross marks the middle of the picture |
| DEPTH ON | DEPTH + PEOPLE | `.personSegmentationWithDepth` as well |
| DEPTH + PEOPLE | off | both off; the readings are saved |
| either | off | COVER TEST starts, or the player goes to the menu |

- Shown 10 times a second: map size, maps per second, ms per reading, heat; the middle's distance
  (median of 5 x 5 pixels), half its spread and its confidence; the palm's distance (MediaPipe
  points 0, 5, 9, 13, 17, 3 x 3 pixels each at medium confidence or better, at least 3 points),
  how many of the 5 agree within 0.15 m, and the distance worked out from the hand's size
  (`FingerRaySolution.palmDepthM`, MediaPipe only).
- Saved as `Documents/telemetry/depth_<unixMs>.jsonl`, one `DepthLine` a reading, at most
  6000 (10 min); also a `depth` log line every 5 s.
- "5 of 5" near the screen's left and right edge also shows that the depth map covers the same
  picture as the 16:9 camera image (U): the map is expected to be 4:3.
- Code: `Core/Sources/Core/Combat/DepthProbe.swift` (tests), `App/Modes/DepthTest.swift`.

### L1 Room mesh

| Condition | Mesh |
|---|---|
| `supportsSceneReconstruction(.mesh)`, `Tuning.roomMesh` true, screen is briefing, countdown or a round, heat nominal or fair | on |
| Heat serious or worse for 5 s (T) | off until the next round; the mesh built so far is dropped |
| Anything else | off |

- `AppModel`'s `surfaceCast` stays as it is: `ARSession.raycast(.estimatedPlane)` is the same
  call. (U) whether it uses the mesh by itself; if L1's first check fails, cast against the
  `ARMeshAnchor` triangles in `Core` instead (`RoomMesh.cast(_ ray: Ray) -> SurfaceHit?`).
- Occlusion is for the Practice Range and the bot only. A bot hidden by furniture must not be
  shootable through it: `SurfaceHit.rangeM` < target range - 0.15 m (T) turns the hit into a
  surface impact. A target is only placed where the camera has a free line to its centre.
- People are never decided by the mesh (§8.1 of `PLAN.md` does that), and the player's own arm
  must not become part of it (U): the 0.7 m minimum range of `LandingTracker` guards the shot.

### L2 Wall check

`CoverCheck` keeps its rule (visible area >= `coverMinAreaM2`). Only the source behind
`PeopleView.personDepthM(x, y)` changes:

| Pixel | Distance used |
|---|---|
| Not a person | nil |
| Person, LiDAR confidence medium or high, 0.3–5.0 m (T, from L0) | `sceneDepth` |
| Person, otherwise | `estimatedDepthData`, as today |

`PeopleView` gains `isMeasured: (_ x: Int, _ y: Int) -> Bool`; `CoverCheck` uses `depthTolMinM`
0.30 and `depthTolFrac` 0.10 (T, new keys `coverLidarTolMinM`, `coverLidarTolFrac`) for measured
pixels and the present 0.75 / 0.25 for the others.

### L3 Hand distance

`FingerRay.solve` gets an optional `palmDepthM: Double?`: the median of `sceneDepth` in 3 x 3
pixels around points 0, 5, 9, 13 and 17, medium confidence or better, at least 3 of the 5. It
scales the hand so its palm sits at that distance. Used when it agrees with the hand-size
estimate within 30 % (T), else ignored. Skip this step if L0 shows the sensor cannot measure
at 0.25–0.60 m.

## 4. Acceptance

| Step | Check on the iPhone 12 Pro | Pass |
|---|---|---|
| L0 | Tape measure against the reading at 0.3, 0.5, 1, 2, 3, 4 and 5 m, a wall and a person | Table filled in; usable range = error <= 5 % |
| L1 | 10 shots at a plain white wall 3 m away: the impact against the crosshair's spot | >= 9 within 0.10 m |
| L1 | A target behind a sofa | Its lower half is hidden; 10 of 10 shots into the sofa hit the sofa |
| L1 | 10 min Practice Range with the mesh on | Render >= 55 fps, hand results >= 30 Hz, heat never serious |
| L2 | COVER TEST, a bystander at 2, 3 and 4 m, half behind a door frame, then fully behind it | 20 of 20 right in each (no LiDAR: `docs/DEVICE_TEST.md` §11) |
| L3 | AIM CHECK with and without `palmDepthM` | Mean error at least 10 % smaller, else L3 is dropped |
| All | The same build on a phone without LiDAR, or with the switches off | Plays as before |

## 5. Order

After the user's test of build `8d2d9dc` (pull request 5): which hand tracker runs decides how
much time per frame is left, and the finger ray needs MediaPipe.

L0, then L1, then L2 with a second person in the room, then L3 only if L0 allows it. Each on its
own branch with `Core` tests first. All switches start off, and L1's goes on once its checks pass.
