# OutlawDuels

AR combat game for iPhone: players in the same real room shoot each other with a finger
gun (rear camera, thumb drop to fire) or a bow (phone as bow, fist draw). Read `PLAN.md`
first; §1A and §1B hold the newest decisions and override later sections where they
conflict. §17 is the phase order: Phase 0 toolchain and recorder, Phase 1 finger gun core
(Kalman aim, detection, trajectory, effects), Phase 2 Practice Range minigame, Phase 3
multiplayer finger gun 1 v 1 (the main goal), then team play, killcam, bow, leaderboards.
§19 lists what the user must install, pay for and test.

## State as of 2026-12-24

- Phase 0 (`PLAN.md` §17) is under way, in the step order 0a–0g. Steps 0a and 0b are done
  and verified: `Core/` has `Vec3` with 5 tests, passing on the laptop, on Linux and under
  Xcode's Swift in CI. Step 0c is built but not device-tested: CI produces an unsigned
  `OutlawDuels.ipa` (camera view plus fps readout) and `tools/install.ps1` downloads it;
  the Sideloadly install and the fps check on the iPhone 12 are still to do (U). Step 0d
  is written: `Tuning`, `TuningStore` and `Log` in `Core` (tested), `tools/devserver.py`
  (tested on the laptop), and the app's Dev server field, tuning poll, log upload and log
  overlay (compiled in CI only, not run on a device (U)).
- GUI first (decided 2026-11-16): `docs/GUI.md` is the "High Noon" spec the user chose.
  Pass 1 of its §10 is built and compiles in CI (commit `31a8986`): launch animation, menu,
  settings, practice briefing, countdown, match HUD with fixed values, pause, `AppFlow` in
  `Core`, sounds from `tools/make_audio.py`. None of it has been seen on a device (U); the
  user judges looks and sounds there before pass 2. Steps 0e–0g (recorder, MediaPipe,
  recordings) are parked until the GUI passes are done.
- Hand and player detection, first version (2026-11-16, commit `b914225`, compiles in CI,
  not run on a device (U)): `App/Hands/VisionPipeline.swift` runs Apple Vision hand pose
  (30 Hz) and body pose (10 Hz) on AR frames; `App/Weapons/FingerGunModel.swift` feeds
  `Core` `KalmanCv2D`, `GunTrigger` and `Magazine`. Apple Vision gives 2D hand points only,
  so the §7.2 shape measures are computed in 2D and the §7.3 thresholds (tuned for 3D
  MediaPipe landmarks) are expected to need retuning from the on-screen `trig/str/curl`
  readout. Player detection is §1B.7 step 1 only (a marker above each person's neck);
  steps 2–8 need multiplayer poses. No hit test yet: shots hit nothing.
- Plan review 2026-11-16: `PLAN.md` §17 "Progress and order" is the current order. Next is
  the user's device test of the stacked builds, then the recorder (step 0e) on the Vision
  tracker; MediaPipe (0f) only if Vision fails the Phase 1 detection criteria. Gun
  thresholds are live-tunable (`Tuning` keys `gun...`). `HandTracker` is a pushed-handler
  protocol in `Core`. A Terms of Use screen is planned (`PLAN.md` §1B.10, `docs/GUI.md`
  `terms` screen, GUI pass 2); its wording is a draft with no legal review (U).
- Combat effects (2026-11-26, `docs/GUI.md` §5.1, not run on a device (U)): cartoony and
  never bloody, at the user's request. Muzzle flash and smoke at the fingertip, impact puff
  at the aimed point, reticle recoil, red edge pulse on each hit plus a held low-health
  vignette, HUD shake, Core Haptics (`App/Haptics/HapticsPlayer.swift`). `Health` with the
  §1A.3 resistance is in `Core`; hits come only from a HIT ME debug button until a bot exists.
- Practice Range playable (2026-11-26, not run on a device (U)): `ShotResolver`/`HitMath`
  and the §13.1 round in `Core`; RealityKit targets, round HUD, results and best score in
  the app. Shot rays use the current camera pose (interim until the §1B.2 room-space aim).
  A networking-core session was proposed as a card (Core/Net, Core/Match only).
- Feel pass 1 (2026-12-23, `docs/FEEL.md`, not run on a device (U)): 60 Hz hand tracking
  while the gun is up, `latMs` logged per shot, revolver cylinder HUD, streaks, bullseye
  stamp, live hints (`HintEngine` in `Core`). Fast-pull firing exists but is off until
  recordings show no false shots. Body detection is off in the Practice Range
  (`bodyPoseInPractice`).
- Merged into `main` 2026-12-23: the sound pass, the networking core and the room-space aim.
  Sounds: 36 files with variants from `tools/make_audio.py`, 5 ms audio buffer, all connected
  except the ambience (GUI pass 2); not heard in play (U). Real recordings are only
  shortlisted in `App/Resources/Audio/LICENSES.md`; each download needs the user's yes.
- Bot duel (2026-12-24, not run on a device (U)): "DUEL THE BOT" on the menu, first to 5 or
  3 min. Phase 3a is complete in `Core` (`MatchHost`, `MatchClient`, `LifeStateMachine`,
  `MatchStateMachine`, `PoseHistory`, `BotPlayer`, `BotDuel`), and the duel runs the real
  host and client over `LoopbackNetwork` inside one phone. A director tunes the bot's skill to the player
  (`UserDefaults` key `botSkill`); by design it never touches matches between people.
- Phone to phone (2026-12-24, `PLAN.md` §10.7, not run on a device (U)): HOST A DUEL and JOIN
  A DUEL play a real duel over Wi-Fi. `Core` package target `CoreSockets` (plain non-blocking
  sockets on iOS, macOS, Linux and Windows), `MatchSession` (client, on the host phone also
  `MatchHost`), room sync from the star marker on the host's screen, reconnect with the score
  kept. The shared frame is the host phone's AR frame, so the host leaving the app ends the
  match. `python tools/bot_host.py` hosts a bot on the laptop: the way to test the network
  with one iPhone (`docs/DEVICE_TEST.md` §9). `App/Modes/DuelMode.swift` runs both kinds of duel
  through the `DuelRun` protocol.
- Wall check (2026-12-24, `PLAN.md` §8.1, not run on a device (U)): between phones a shot only
  hits a person the camera can see, judged from ARKit's people and depth maps by the visible
  area in m² (`Core/Combat/CoverCheck.swift`, `App/Tracking/PeopleMask.swift`), not by the
  plan's first 30 % rule, which the shooter's own hand would have broken. Switch:
  `Tuning.coverCheck`. COVER TEST in the Practice Range's debug controls tries it with one
  phone and a bystander (`docs/DEVICE_TEST.md` §11). Bots are never checked.
- Easy joining (2026-12-24, `PLAN.md` §10.8, not run on a device (U)): the player's name
  (`PlayerName`, asked once, `UserDefaults` key `playerName`, cleaned by the host), the iOS
  local-network question brought up before joining, longer joining and reconnecting, TRY AGAIN
  without a scan, and everything by TCP when datagrams do not get through
  (`MessageLink.streamOnly`). Hand detection follows `HandRate` (60/30/15 Hz, less when hot) and
  is off where nobody can shoot; its cost is in the debug readout and the `perf` log line.
- 20 m pose check and GUI pass 2 first part (2026-12-29, branch `gui-pass2-safety`, not run
  on a device (U)): the host refuses poses outside 20 m (`HostDrop.poseOutOfRoom`); the
  `cameraDenied` screen and the `safety` card (Practice Range and bot duel; not yet between
  phones). The Terms of Use screen is still waiting (draft wording, no legal review).
- First device run 2026-12-30 (the user): look and sounds liked; thumb drop late or missed at
  times; no visible flash at the finger; wants the crosshair where the finger points, camera
  zoom, Blender-made hand and dummy, falling targets. Plan written 2026-12-31 in
  `docs/AIM_AND_VISUALS.md`. It makes MediaPipe (0f) required, for 3D hand points.
- Aim and visuals built 2026-12-31 on the user's go (stacked branches `aim-step-a` ...
  `aim-step-f`; the last holds all; not run on a device (U)): MediaPipe Tasks 1.5.0 vision
  as prebuilt frameworks (`Vendor/MediaPipeTasks`, fetched by `tools/fetch_mediapipe.sh`, model
  by `tools/fetch_models.sh`; both git-ignored, CI fetches them), `Tuning.handTracker` 1 with
  Vision as fallback; `FingerRay`, `AimSourceSelector`, `LandingTracker` (`Tuning.aimStyle` 1);
  trigger calibration (CAL TRIGGER in the debug controls); `ViewportZoom` and Settings →
  CAMERA ZOOM; `FallAnimation`; Blender models made by `tools/blender/models.py` in the CI job
  `models` (Blender 4.5 LTS; blender.org and dl.google.com are blocked in cloud sessions, so
  Blender cannot run here). AIM CHECK (`AimCalibration`, `AimCheck`) in the debug controls.
- Second device run 2027-01-01 (the user, MediaPipe build): fingertip drops out at times and
  some thumb drops still do not fire. Fixes on `aim-step-f` (`docs/AIM_AND_VISUALS.md` §3.2 #6,
  §4.4; not run on a device (U)): MediaPipe presence 0.4 and tracking 0.3, `AimCoast` holds
  the crosshair 250 ms, `HandGapMeter` logs dropouts (`drop N` in the readout), trigger pull
  grace, flick fire and one-frame fire at 20 Hz and below (`ShotRule` in the `shot` log).
- The user's recording `drops_right` (2027-01-01) was all Vision: MediaPipe never ran, and why
  is still unknown (the error text was not kept). `MPImage` needs 32BGRA and ARKit gives YCbCr,
  so `MediaPipeHands` now converts with Core Image (960 px); `HandEngineLadder` in `Core` steps
  from GPU to CPU to Vision when MediaPipe cannot start or keeps failing. The readout, the log
  and each recording's header carry the error text, the engine and the build's commit.
  The test phone is an iPhone 12 Pro with LiDAR (`iPhone13,3`, confirmed 2027-01-02; older
  notes say iPhone 12). `docs/DEPTH.md` plans its use (L0–L3; only L0, the DEPTH TEST
  button that measures the sensor, is built, on branch `depth-probe`); the game must
  stay complete on phones without it.
  Vision results use
  `gunVisionTriggerPull` 0.45 / `gunVisionTriggerReset` 0.65 (replay 18 of 18 drops).
  Not run on a device (U).
- CI builds the `.ipa` on `macos-26-intel`, because GitHub's Apple-silicon Mac runners are
  scarce (jobs were cancelled after 15 min of waiting).
  GitHub drops its Intel Mac runners in 2027 (notice in the 2026-12-24 run), so this must
  move back to an Apple-silicon runner before then.
- Recorder, step 0e (2026-11-26, not run on a device (U)): debug controls on the match
  screen record the seven `PLAN.md` §19.5 recordings to `Documents/telemetry/` and send them
  to the dev server; `swift run --package-path Core odreplay build/device` replays them
  through `GunTrigger` on the laptop. Format in `Core/Sources/Core/Hands/HandRecording.swift`.
- QR join without networking (2026-11-26, not run on a device (U)): `JoinCode` in `Core`;
  Host shows its QR in the lobby, Join scans with Vision on the `join` screen; test codes
  from `tools/join_qr.py`. The user asked for a laptop server on the same Wi-Fi for
  reliability: planned as an optional dedicated host (`PLAN.md` §10.5, §15 row 10), which
  means host logic must live in `Core` (`MatchHost`) behind `Transport`, never in `App/`.
- Room-space aim filter (2026-12-23, `PLAN.md` §1B.2 "As built"): `RoomAimFilter`,
  `AimSample`, `PortraitCamera` with tests; in the app behind `Tuning.aimRoomSpace`, default
  off. `docs/DEVICE_TEST.md` is the checklist for the first device run of everything
  stacked so far.
- Laptop tools installed and checked 2026-11-14: Swift 6.4.2 (a throwaway package built and
  passed a Swift Testing test; edit-build-test took 7 s), GitHub CLI 2.104.0 signed in with
  `repo` and `workflow` scopes, Sideloadly with desktop iTunes and iCloud. `swift` and `gh`
  are on the path only in terminals opened after the install.
- The laptop's Swift is newer than the one inside Xcode 26.6 on the build runner (6.3.3,
  verified in CI 2026-11-14),
  so `Core` must avoid language features the older one rejects.
- The spare Mac is out as a build machine: macOS 10.15 (Catalina), no newer macOS offered,
  while the iPhone runs iOS 26.6.1 and needs Xcode 26 (U). Builds go through a GitHub
  Actions macOS runner as an unsigned `.ipa`; Sideloadly on the Windows laptop signs it
  with a free Apple ID (7-day expiry) and installs it. Apple Developer Program only at
  release (`PLAN.md` §1A.1, §2.1).
- Engine decided 2026-11-13: native Swift (the user wants to learn it). `PLAN.md` §2, §3,
  §5, §6, §10–§14 and §17 were rewritten for it. Logic lives in the pure-Swift package
  `Core/` (Foundation only, tested on Windows with `swift test`); only the `App/` target
  touches Apple frameworks.
- Hardware: Windows 11 laptop (this repo at `D:\Projects\OutlawDuels`), one iPhone 12 Pro on
  iOS 26.6.1 for testing, and an old Mac that cannot build.
- Nothing in the plan has been tested on a device. Items marked (U) are unverified.

## Working in a cloud session (laptop closed)

Set up 2026-12-11 so the user can start work from the Claude mobile app while the laptop is
off. A cloud session runs on Linux: there is no Mac, no Windows and no iPhone.

- **Swift:** the SessionStart hook in `.claude/settings.json` runs `tools/cloud_setup.sh`,
  which installs Swift 6.3.3 with swiftly (several minutes on the first start). Check
  `swift --version`. If setup failed (it says why), do not install another way; rely on CI.
- **Branch:** work on your own branch, never on `main`; commit and push it. CI (`.github/
  workflows/ios.yml`) builds **every** branch: Core tests on Linux and under Xcode's Swift,
  then the unsigned `.ipa`. App code (`App/`) compiles only there, so a push is the only
  check of App changes.
- **Check CI before calling work done.** If you cannot read the Actions results (`gh` not
  signed in), say plainly that the build is unverified.
- **Cannot be done here:** installing on the phone (Sideloadly), the dev server, recordings,
  `tools/install.ps1`, anything needing the device. Leave those to the user.
- **Hand-off:** finish with the branch name, what was tested where, what is unverified, and
  the command the user runs on the laptop to get the build:
  `powershell -ExecutionPolicy Bypass -File tools\install.ps1 -Branch <branch>`.
- Same rules as everywhere: logic in `Core` with tests first, no language features newer
  than Swift 6.3, update `PLAN.md` §17 "Progress and order" and this file's state section.

## How the work is organised

- One hub session handles design features, skills and plugins, and overall high-level
  planning. `PLAN.md` is its document.
- Each feature or functionality gets its own smaller plan, written in a separate session.
  Do not start those until the user says so. Candidates are listed in `PLAN.md` §1A.10.

## Planning rules (the user's)

- Give concrete values, not vague descriptions: exact versions, thresholds, formulas,
  constants, file paths, API and function names. A tunable value still gets a starting
  number and is marked tunable.
- Express state machines and branching logic as transition tables with exact conditions
  (threshold plus duration), not prose.
- Every milestone gets measurable acceptance criteria.
- Name the exact data shapes that cross module boundaries, with fields and units.

## Source of the ported algorithms

The predecessor is FletchFlow, a desktop Python prototype at `D:\Projects\FletchFlow`
(branch `dev`) on the Windows laptop. `PLAN.md` quotes its constants with their source
files. To port code on another machine, clone FletchFlow there as well; its bow model and
`hand_landmarker.task` are git-ignored and must be copied by hand (`PLAN.md` §14.1).

## Preferences stated so far

- Kalman filtering for tracking, with One Euro kept only as a comparison baseline.
- Screen as plain as possible: camera view, HP and ammunition top left, menu top right,
  self view in a bottom corner.
- Gun first, bow second. Same Wi-Fi first, host hotspot as fallback.
- Players are told apart by colour markers, not name tags. Maximum 10 players (5 v 5).
- Camera-based correction of other players' positions is wanted (`PLAN.md` §1B.7).
- Sideloadly signing uses a separate free Apple ID kept only for OutlawDuels; the main one
  is flagged ("provisioning profile is banned", 2026-11-14). Other sideloaded apps run inside
  LiveContainer, never as their own Sideloadly installs (`PLAN.md` §19.2, §19.4).
