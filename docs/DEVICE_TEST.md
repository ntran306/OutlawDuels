# Device test checklist — iPhone 12 Pro

Written 2026-12-23 for the first device run (`PLAN.md` §17 "Order from here", step 1).
Every build since 0c is stacked untested, so go top to bottom: a failure early on (signing,
launch, camera) blocks everything below it. Tick each box, and note the number where a row
asks for one. Send the results back in a chat, or paste them under "Results" at the end.

## Before you start (laptop)

- [ ] Get the build: `powershell -ExecutionPolicy Bypass -File tools\install.ps1` for
      `main`, or add `-Branch <branch>` for a PR's build. It prints the commit it fetched.
- [ ] Start the dev server: `python tools\devserver.py` (port 8765). Note the laptop's
      Wi-Fi address (`ipconfig`), e.g. `http://192.168.1.20:8765`. Phone and laptop on the
      same Wi-Fi.
- [ ] Sideloadly: sign with the **separate OutlawDuels Apple ID**, never the main one
      (`PLAN.md` §19.2). Keep at most 3 sideloaded apps on the phone.

## 1. Signing and launch

- [ ] Sideloadly finishes without `0xe8008024` or `0xe8008018`. If the separate Apple ID
      also gets `0xe8008024`, stop: the flag is likely on the device (§19.2).
- [ ] First launch: trust the profile (Settings > General > VPN & Device Management),
      Developer Mode on. The app opens.
- [ ] Launch animation plays and lands on the menu. Fonts are the slab and condensed
      faces, not the system font.
- [ ] Settings > DEV SERVER: enter the laptop address (`192.168.1.20` is enough; the app
      adds `http://` and port 8765). Within ~5 s the laptop's
      `build/device/` starts getting log uploads. Allow Local Network when asked.
- [ ] Three-finger tap shows the log overlay. Find and note:
  - `fonts_loaded`: all 3 names present? ______
  - `video_format`: width, height, fps ______ (the app asks for 1280x720 at 60 fps, §1B.5)
  - `launch_start` to `menu_shown`, untapped: ______ s (target 2.45 ± 0.1)

## 2. Camera and rates (F2-style, §17 step 1)

- [ ] First Start on a fresh install: iOS asks for the camera. Tap **Don't Allow**: the
      CAMERA NEEDED screen shows, not a black camera picture. OPEN SETTINGS opens the app's
      page in Settings; turn Camera on, come back, BACK, START again.
- [ ] After the dusk, the CLEAR THE SPACE card shows over the camera; READY starts the
      count or the standoff. AGAIN on the results screen skips the card.

- [ ] Start Practice: allow Camera. The rear camera shows; no black picture.
- [ ] Debug readout: render fps ______ (target >= 55), min fps ______.
- [ ] Hold the finger gun in view: `hand __ Hz __ ms`: ______ Hz (target >= 25, about 60 with
      the thumb up), ______ ms for each (target <= 12).
- [ ] Press Home mid-practice, wait 5 s, come back: no crash, haptics still buzz on a
      shot (a crash here was fixed before this build).
- [ ] Leave it running 10 min with the hand in view. Phone gets warm but the game keeps
      running; fps after 10 min ______. If iOS dims the screen or warns about heat, note
      the minute: ______ (target: no "serious" thermal state in 10 min).

## 3. GUI pass 1 (`docs/GUI.md` §10, §11)

- [ ] Menu ↔ settings transitions feel smooth; no stutter.
- [ ] Practice briefing, then the dusk into the camera view, stays smooth.
- [ ] HUD (HP and rounds, top left) readable at arm's length against a white wall and a
      dark doorway.
- [ ] Every button on menu, briefing, results and pause is reachable with the thumb of the
      hand holding the phone.
- [ ] Silent switch on: no sound; shot haptic still fires. Music from another app keeps
      playing with the switch off.
- [ ] Change `uiTransitionMs` in `tools/tuning.json` (e.g. 450 → 1200) and bump
      `revision`. Within ~3 s the menu transition is visibly slower, no rebuild. Set it
      back.

## 4. Finger gun and effects

- [ ] Make the gun (index out, thumb up). The reticle follows the fingertip; the
      readout shows `trig/str/curl` values. Note a typical cocked `trig` ______ and pulled
      `trig` ______ (the 2D thresholds are expected to need retuning, §7.6).
- [ ] Thumb drop fires: shot sound, haptic, muzzle flash and smoke at the fingertip,
      impact puff, reticle kick. Out of 20 deliberate drops, how many fired? ______
- [ ] Holding the gun cocked for 30 s: unintended shots ______ (target 0–1).
- [ ] Six shots empty the magazine; a dry click after. Taking the hand out of view for
      ~0.3 s reloads.
- [ ] Sounds, volume up: a hammer click when the gun first forms and after each shot when
      the thumb comes back up; a cylinder tick just after each shot; ratchet clicks and a
      hammer on reload. Do shots sound different from each other? ______ Anything too loud,
      too quiet or annoying after 5 min? ______
- [ ] Log line `audio_latency`: `ioBufferMs` ______ (target <= 6), `outputLatencyMs` ______
- [ ] Fire as fast as you can for 10 s: fps stays >= 55? ______
- [ ] Feel pass 1 (`docs/FEEL.md` §2.3): the ammo shows as a turning revolver cylinder.
      Over 50 shots, the `shot` log lines' `latMs` p95 ______ ms (target <= 60). With the gun
      up, `hand __ Hz` reads near 60 and render stays >= 55 fps.
- [ ] HIT ME (debug): red edge pulse on each tap; 14 taps take HP from 100 to 0; the red
      is noticeable but not alarming. Nothing red left 0.5 s after a hit at full health.

## 5. Practice Range round

- [ ] Three targets (3, 5, 8 m) appear in the room on posts, roughly at chest height.
- [ ] Aim with the fingertip over a target and fire: hit marker and points, a wooden
      knock or the bullseye bell. A shot at empty air plays a ricochet. Consecutive hits
      knock at a rising pitch, up to the 7th; a miss starts it over.
- [ ] Does the hit land where the fingertip covered the target? Out of 10 shots at the
      5 m target, hits ______. (The shot ray still uses the current camera pose, not the
      lookback pose; section 8 tests the other way.)
- [ ] Round ends at 60 s; results show score, shots, hits, accuracy; best score is kept
      after relaunch.

## 5b. Duel the bot (added 2026-12-24)

Clear about 2 x 2 m of floor first: this one makes you step sideways.

- [ ] Menu > DUEL THE BOT > Start, phone held upright at chest height, looking at 3 m of
      free space. An outlaw stands there with its feet on the floor (not floating or sunk by
      more than ~20 cm) and faces you.
- [ ] Turn away: "◀ BOT" or "BOT ▶" points the short way back to it.
- [ ] Its arm comes up with a click before every shot. Stepping aside (~50 cm) after the
      click makes the shot miss: ______ of 10 dodged. Standing still: ______ of 10 missed.
- [ ] Shots at its head that looked like hits: ______ of 10 counted. If hits on the moving
      bot land behind it, note which way it was walking.
- [ ] Health falls once per hit, both ways, with no flicker back up.
- [ ] Being beaten shows "DOWN" and counts to the return, with full health and six rounds.
- [ ] First to 5 ends it, or 3 minutes. Again starts a new one with the bot in front of you.
- [ ] Pause, wait 20 s, resume: the clock and the bot carry on where they were. The same
      after pressing Home mid-duel.
- [ ] Play 5 duels. Bot level after each: ______. Was the last one close? ______ (the aim
      is that you win a bit more than half of the points).
- [ ] Debug readout: render ______ fps during the duel (target >= 55).

## 6. QR join (the code only; a real match is §9)

- [ ] HOST A DUEL: the lobby shows a QR code and "YOU" in the list.
- [ ] On the laptop: `python tools\join_qr.py`, show the code. Join on the phone scans it
      within ~2 s and logs `join_code_scanned`. Nobody answers that code, so after 20 s the
      menu says CANNOT REACH THE HOST.
- [ ] `python tools\join_qr.py --bad`: the phone rejects it (`join_code_rejected`)
      without crashing.

## 7. Recorder (step 0e) and the seven recordings (step 0g)

- [ ] Match screen with the Debug readout on: the recording chip cycles the seven
      recordings of `PLAN.md` §19.5; RECORD 60 S counts in 3 s, then records.
- [ ] After one recording, the laptop's `build/device/` has the file within ~10 s
      (`recording_upload` in the log).
- [ ] On the laptop: `swift run --package-path Core odreplay build/device`. The file
      parses with 0 bad lines and a rate >= 25 Hz: lines ______, rate ______ Hz.
- [ ] If that works, record all seven (§19.5 table): drops right, drops left, hold cocked,
      other gestures, drops walking, dim room, wall square at 3 m. These decide the 2D
      thresholds and whether MediaPipe is needed.

## 8. Room-space aim (switch, off by default)

The room-space aim (`Core/Sources/Core/Gun/RoomAim.swift`, `PLAN.md` §1B.2) is wired in
behind a switch. Turn it on live: in `tools/tuning.json` set `"aimRoomSpace": true` and
raise `revision`; turn it off the same way. Shot log lines carry `room` 1 or 0. Its one
device-only assumption is the portrait camera mapping (`PortraitCamera`, marked U). With
it on, in the Practice Range:

- [ ] Hold the phone still, finger still: the reticle sits on the fingertip, not off to
      one side or mirrored.
- [ ] Rock the phone ±5° at about 2 Hz with the hand resting on something fixed: the
      reticle stays on the same spot in the room.
- [ ] 10 shots at the 5 m target with it on, then 10 with it off: hits on ______ / off
      ______. If the reticle sits off the fingertip or moves the wrong way, turn it off
      and say which way it was off; the mapping is one line to fix.

## 9. One phone against the laptop, over Wi-Fi (added 2026-12-24)

This tests the network, the clock and reconnecting without a second phone. The laptop runs
the match and the bot. Phone and laptop on the same Wi-Fi.

On the laptop: `python tools\bot_host.py`. If Windows asks whether `odhost` may
use the network, allow it, for public networks too when Windows lists the Wi-Fi as public
(it needs UDP 7777 and TCP 7778 from the phone). A QR code opens.

- [ ] JOIN A DUEL. The first time it asks for your name: change it or tap LET'S RIDE. iOS asks
      for the camera and the local network: allow both. When did the network question come:
      before the scan, after it, or never? ______
- [ ] Scan the code. It connects by itself even if you answered iOS late.
- [ ] The lobby lists your name and BOT, and CONNECTED · ______ MS, within 1 s of the scan; the duel starts 3 s later without
      a marker, and the outlaw stands 3 m in front of you.
- [ ] Your hits count (its health bar drops) and its shots hurt you. Compared with DUEL THE
      BOT inside the phone, does it feel later? ______
- [ ] Play to 5. The next duel starts by itself 8 s after the result.
- [ ] Mid-duel, switch Wi-Fi off for 5 s and on again: CONNECTING AGAIN…, then the duel goes
      on with its score. That works for up to about 20 s.
- [ ] Mid-duel, press Home, wait 5 s, come back: same.
- [ ] Ctrl+C on the laptop: after ~25 s the phone is back on the menu with LOST THE HOST and
      TRY AGAIN.
- [ ] Debug readout: render ______ fps (target >= 55).

If the phone never gets in: is the Wi-Fi a guest network (those often keep devices apart)?
Try the phone's hotspot with the laptop on it.

## 10. Two phones (added 2026-12-24)

Needs a second iPhone (XS or newer, iOS 17 or newer) with this app. **Clear the space.** Walls
should stop shots: do §11 first, it needs only one phone.

- [ ] Phone A: HOST A DUEL. Phone B: JOIN A DUEL, scan. Both lobbies list both names within
      2 s: ______ s. Phone A had to allow the local network too.
- [ ] From START to the first shot: ______ s (target <= 10).
- [ ] Both switch on the 3-2-1 count; A taps START. A shows the star marker.
- [ ] B points at it from about half a metre: the ring fills. Time to sync: ______ s
      (target <= 5). If the advice line sticks on one text, which? ______
- [ ] The count ends on both phones at the same moment (within a blink).
- [ ] The other player's disc floats 0.3 m above their phone. Stand 5 m apart: it is off by
      about ______ m sideways (target <= 0.25). If it is off by the same amount
      in the same direction every time, note which way: that is `markerRightM`/`markerUpM`.
- [ ] Fire at the head: hits count on both phones, and both show the same score to 5.
- [ ] B goes behind a wall or door, A fires at B's disc: COVER at the finger, no hit, 10 of
      10 times? ______ B steps out: the next shot counts? ______ B shows only the head:
      ______ of 10 count.
- [ ] If good shots at an open player say COVER: set `coverCheck` to false in
      `tools/tuning.json` and start a new match, then send the log.
- [ ] A taps AGAIN: the next duel starts without a scan.
- [ ] B locks the phone for 5 s and returns: B is asked to scan, A is offered SHOW THEM THE
      MARKER, and the score is kept.
- [ ] A leaves: B is told THE HOST LEFT.
- [ ] After 10 min: A's phone (the host) is ______ warm, ______ fps.

## 11. The wall check with one phone (added 2026-12-24, test F3)

Needs one bystander, without a phone, and a doorway. Debug readout on, dev server running.

- [ ] Practice Range, bottom left: tap COVER TEST until it says 2 M. The line under it reads
      SEEN, HIDDEN or HAND IN THE WAY, and how far away it thinks the person is. If it says
      NO PEOPLE DATA for more than 3 s, stop and tell me.
- [ ] The bystander stands 2 m away in the open. Finger gun up, fingertip on their head, 20
      shots: "seen on ______ of 20" (target >= 18).
- [ ] Same at 5 m: ______ of 20 (target >= 18), and at 8 m: ______ of 20 (target >= 15).
- [ ] What distance does it show at 2 m ______, 5 m ______, 8 m ______?
- [ ] They step fully behind the door frame; aim where their head was: 2 m ______, 5 m ______
      of 20 (target <= 1).
- [ ] Only the head shows round the frame, 3 m: ______ of 20.
- [ ] Render fps with COVER TEST on ______, off ______ (target >= 55 for both).

Each shot also goes to the log as `cover_pull`, so the numbers can be tuned afterwards.

## 12. Flash, tracer and missed thumb drops (added 2026-12-31, `docs/AIM_AND_VISUALS.md` step A)

- [ ] D0: the log has one `video_format_offered` line per format the phone offers. List the
      sizes and rates (for the zoom setting): ______. `video_format` still reads 1280 x 720 @ 60.
- [ ] E1: each shot shows a cone of fire coming out of the fingertip, pointing the way the
      finger points, then smoke rising from the fingertip, a short streak out to the
      crosshair and the impact there. Is the flash clearly at the finger, apart from the
      impact? ______ Too big, too small, too long? ______
- [ ] A hard thumb drop (thumb right down on the finger) fires on its first frame: the
      `shot` log line has `deep` 1. Out of 20 hard drops, how many have `deep` 1? ______
- [ ] Miss lines: do 20 drops the way that sometimes fails. For each one that does not fire,
      the log should show why:
      - `near_pull` (the thumb came down but stopped just short; `lowest` is how low it got,
        `pull` is the threshold),
      - `lost_cocked` (`reason` 0 = the gun shape was lost, 1 = the hand left the view),
      - `rejected_run` (several frames in a row the tracker was unsure of the hand).
      Misses ______ of 20; lines seen: ______. Send the log; these numbers set step B.

## 13. MediaPipe, trigger calibration and the finger ray (added 2026-12-31, steps B and C)

Turn the debug readout on (three-finger tap). Its first line now starts with `MP` (MediaPipe,
3D) or `VN` (Vision, 2D) and says `finger` or `sight` for the ray the crosshair follows.

- [ ] The readout says `MP`. `MP CPU` or `VN, MP failed` also work, but send the error text
      shown under it (or a recording: it holds the same text).
- [ ] With the readout on, the white hand dots sit on your real hand (MediaPipe's points are
      turned upright by the app; if the dots are rotated or mirrored, say which way).
- [ ] `MP` cost: `hand __ Hz __ ms` with the gun up ______ Hz, ______ ms (target >= 30 Hz,
      <= 20 ms). Same with `handMpGpu` false: ______ Hz, ______ ms.
- [ ] T1: 50 deliberate thumb drops with the finger pointing into the room: shots ______
      (target >= 49). Send the log, so the `near_pull` and `lost_cocked` lines can be read.
- [ ] T2: 5 min of aiming and moving without dropping the thumb: shots ______ (target <= 1).
- [ ] CAL TRIGGER (debug controls): hold the gun cocked about 2 s, then drop and lift the
      thumb three times. The card says TRIGGER SET and the readout shows `trigger cal: pull
      __ reset __`. Then T1 again: ______ of 50. RESET goes back to the plan values.
- [ ] D3 first (if this fails, the rest of the aim checks mean nothing): point the finger at
      the far wall, then the floor, then the left wall. The crosshair goes to each, and the
      readout says `finger`. If the crosshair goes up when you point down or the other way
      round, set `aimFingerZSign` to -1 in `tools/tuning.json` and try again: ______.
- [ ] D1: keep the hand still and turn only the finger about 10 degrees right: the crosshair
      moves right by about as much. Then slide the whole hand 10 cm sideways with the finger
      kept parallel: the crosshair on a target 3 m away barely moves. ______
- [ ] A dashed line runs from the fingertip to the crosshair while the gun is cocked. Useful
      or in the way? ______ (`aimLine` false turns it off.)
- [ ] D2: 20 shots at a Practice Range target 3 m away: every impact lands where the
      crosshair was. ______
- [ ] D4: hold still on a target 3 m away for 5 s: does the crosshair sit still enough to
      hit a 0.25 m target? Hit rate over a 60 s round: ______ %.
- [ ] D6: cover two fingers with the other hand: the readout goes to `sight` and the
      crosshair does not jump. ______
- [ ] Compare with the old aim: `aimStyle` 0 in `tools/tuning.json` (crosshair on the
      fingertip). Which feels better? ______

## 14. Camera zoom (added 2026-12-31, step E)

- [ ] Settings shows CAMERA ZOOM with 1x, 1.25x, 1.5x and 2x. Pick 1.5x and start the
      Practice Range: the picture is bigger and the targets still sit where they belong.
- [ ] Z1: at 1.5x and at 2x, 20 shots at a target 3 m away: impacts land on the crosshair
      (D2 again). ______ Render fps at 2x ______ (target >= 55).
- [ ] With the finger ray, the hand can sit below the picture's edge and the crosshair still
      follows where the finger points. ______
- [ ] At 1.5x the log's `video_format` line should read 1920 x 1440 if the phone offers it
      (§12 D0 lists what it offers). Sharp enough at 2x? ______

## 15. Models and falling targets (added 2026-12-31, steps F and G)

- [ ] Practice Range: the nearest target is a burlap dummy with a hat on a spring post, the
      others are plywood outlaw cut-outs with the rings on their chest, each on a post down
      to the floor. Do they stand on the floor, not float or sink? ______
- [ ] Each new target rises from the ground in about half a second.
- [ ] F1: a hit in the middle tips the target onto its back with a bounce; a hit on its left
      or right third tips it to that side. It lies there briefly, then goes. ______
- [ ] Five targets falling at once: render stays >= 55 fps. ______
- [ ] Colours look flat and in the High Noon palette, not dark or shiny. ______
- [ ] CAL TRIGGER shows a cream outline of the finger gun: thumb up while you hold it, thumb
      down while you drop. Is it clear what to do? ______
- [ ] If any of this is missing, the log has `model_missing` (`kind` 0 cut-out, 1 dummy).

## 16. AIM CHECK (added 2026-12-31, step D)

- [ ] Practice Range, debug controls: AIM CHECK. A gold ball appears 3 m ahead and the
      crosshair disappears. Point at the ball by feel and fire twice; it moves left, right,
      up and down (10 shots). The card then says AIM SET with how far off you were: ______.
- [ ] D2 and D4 again with the correction on: hit rate ______ % (before: ______ %).
- [ ] RESET (next to AIM CHECK) removes the correction.

## 17. Dropouts and missed thumb drops (added 2027-01-01)

After the first MediaPipe run (fingertip dropping out, some thumb drops not firing).

- [ ] The menu's bottom line ends with the commit of the build: ______ (compare with what
      `tools/install.ps1` printed).
- [ ] The readout's first word is MP, MP CPU or VN: ______. If a line starting with `MP:` is
      under it, its text: ______.
- [ ] Pause the Practice Range and go on: thumb drops fire as well as before the pause. (Until
      2027-01-02 a pause put the trigger back to the wrong thresholds.) ______
- [ ] Two recordings, sent together: 50 THUMB DROPS · RIGHT, and HOLD COCKED · NO DROPS while
      aiming around. The second one is needed to tell false shots.
- [ ] Hold the hand so the wrist stays in the picture (not low in the right corner): the
      first recording lost 10 % of frames mostly to an off-screen wrist.
- [ ] Practice Range, 60 s of aiming and moving the hand around: `drop` in the readout
      stays at ______ or less per 5 s. When the hand drops out for a moment, the crosshair
      stays where it was (a little dimmer) instead of jumping to the middle.
- [ ] 50 deliberate thumb drops: ______ shots (T1 wants >= 49). Quick flicks count too.
- [ ] 5 min of aiming and moving without dropping the thumb: ______ shots (T2 wants <= 1).
      If there are false shots, set `gunFlickFire` to false in `tools/tuning.json` and say so.
- [ ] If the crosshair now feels sticky or slow, try `aimCoastMs` 0 and compare: ______.

## 18. Depth sensor (added 2027-01-02, `docs/DEPTH.md` L0; iPhone 12 Pro only)

Practice Range, debug readout on, DEPTH TEST (bottom left). A cross marks the spot it measures.

- [ ] It says `depth ___x___  ___ Hz  ___ ms`: ______. (`THIS PHONE HAS NO LIDAR` would be wrong.)
- [ ] Stand with a tape measure in front of a plain wall, hand out of the picture, cross on the
      wall. Hold each distance 3 s, in this order, and write down what `middle` says:
      0.3 m ____  0.5 m ____  1 m ____  2 m ____  3 m ____  4 m ____  5 m ____
- [ ] The same with a person instead of the wall at 2 m ____ and 4 m ____.
- [ ] Finger gun up about 0.35 m from the phone: `palm` ______ m, ______/5, `by size` ______ m
      (only with MP). A tape measure from the phone to the palm says ______ m.
- [ ] Move the hand to the left edge of the screen, then the right edge: still 5/5? ______
- [ ] Tap once more (DEPTH + PEOPLE): still readings, or NOT TOGETHER WITH PEOPLE DETECTION? ______
      Leave it on for 2 min with the gun up: lowest fps ______, heat ______.
- [ ] Tap again: it says `saved depth_....jsonl`. Send that file (Files app, On My iPhone,
      OutlawDuels, telemetry).

## Results

Paste numbers and notes here, or in the chat.
