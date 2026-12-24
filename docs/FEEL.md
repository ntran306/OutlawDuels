# OutlawDuels — Feel, effects and latency plan

Written 2026-12-23. Sub-plan of `PLAN.md` §1A.10, alongside `docs/GUI.md` (look) — this file
is about how shooting and being shot *feel*: speed, sound, satisfaction, learnability.
Legend as in `PLAN.md`: **(T)** tunable starting value, **(U)** unverified on a device.

The user's goals (2026-12-23): the finger gun is cool and fun; effects and sounds do not
feel AI-generated; easy to learn and navigate; lower lag when shooting and being shot.

## 1. What makes it feel "generated", and the rules against it

| Symptom | Rule |
|---|---|
| The same sound every time | Every repeated sound has >= 3 variants, chosen without repeating the last one, plus a random pitch of +/- 3 % (T) |
| Perfect circles and linear fades | Effects use irregular shapes (jittered polygons drawn once per variant), squash and stretch, and ease curves with anticipation; never a plain `Circle` fading linearly |
| Everything on the same beat | Layered timing: flash 0 ms, smoke 20 ms, impact at the travel delay, sound tail 120 ms later |
| No reward for skill | Streaks, a bullseye stamp, rising pitch on consecutive hits (§4) |
| Generic UI clicks | Themed: wood knocks, leather, a revolver cylinder click on every shot |
| Silent states | Every state change the player causes has a sound or haptic: cock, fire, dry, reload, hit, miss |

## 2. Shot latency

### 2.1 Budget, from thumb drop to flash and sound (iPhone 12, estimates (U))

| Stage | Before | Now | How |
|---|---|---|---|
| Camera exposure and delivery | ~17 ms | ~17 ms | ARKit at 60 fps |
| Wait for the next hand frame | 0–33 ms | 0–17 ms | Hand tracking at 60 Hz while the gun is up (§2.2 #1) |
| Vision hand pose | ~10–15 ms | ~10–15 ms | |
| Confirmation: the 2nd pulled frame | 33 ms | 17 ms | Same rule, frames twice as close |
| Main-actor hop and drawing | 0–17 ms | 0–17 ms | |
| Audio output buffer | ~23 ms | ~23 ms, then ~6 ms | 5 ms IO buffer (§2.2 #3, sound pass) |
| **Total** | **~85–140 ms** | **~50–90 ms** once #3 is in | |

Every shot logs `latMs`: `systemUptime` when the shot leaves minus the `ARFrame.timestamp`
of the **first** pulled frame, so it includes Vision and the confirmation but not the wait
for that frame, drawing or audio. The debug line on the match screen shows it as `lat`.

### 2.2 Changes

| # | Change | Rule | State |
|---|---|---|---|
| 1 | 60 Hz hand tracking while the gun is up | Vision runs on every camera frame while the gun is COCKED or FIRED, every 2nd frame otherwise; back to 30 Hz at `thermalState` `.serious` or worse. `Tuning` `handFullRateWhenArmed`. The trigger still needs 2 pulled frames; losing the gun shape still takes its 30 Hz time (~167 ms) so a brief tracking wobble does not drop the gun | Built |
| 2 | Fast pull | In COCKED, one frame fires when `trigger <= GUN_TRIGGER_PULL` and it fell by >= `gunFastPullDrop` since the previous frame (<= 100 ms earlier). **Off (9) by default**: it saves about 17 ms at 60 Hz, but a single bad tracking frame becomes a false shot. Turn on (0.20 (T)) only if `odreplay --tuning` gives <= 1 shot on the "hold cocked" recording | Built, off |
| 3 | Low-latency audio | `AVAudioSession.setPreferredIOBufferDuration(0.005)`; the `audio_latency` log line shows what the phone granted | Built |
| 4 | Body detection off when nobody else plays | It shared the phone's vision hardware with hand tracking. `Tuning` `bodyPoseInPractice` false; set true to test player markers in the Practice Range | Built |
| 5 | Feedback before confirmation | Flash, sound and haptic fire on the local shot; in multiplayer the hit marker shows on the shooter's own decision (`PLAN.md` §8), not after the host's reply. Damage and score wait for the host | Phase 3 |
| 6 | Shots and hits on both paths | `ShotMsg` and `HitMsg` go over UDP **and** TCP; the receiver applies the first copy and drops the second by (`shooterId`, `shotId`), so one delayed TCP segment no longer delays a hit | Built in `Core`, not connected to the app |
| 7 | Being shot | The victim's effects start on the `HitMsg`; the host forwards a hit before updating its roster. Target p95 <= 120 ms from the shooter's thumb drop (`PLAN.md` Phase 3b asks <= 200 ms) | Phase 3 |

### 2.3 Acceptance

- `latMs` p95 <= 60 ms over 50 shots in the Practice Range, from the app's log (it covers part of the §2.1 total).
- 50 deliberate thumb drops still give >= 47 shots and the "hold cocked 60 s" recording
  still gives <= 1 shot (`odreplay`), and separately with the fast-pull rule on before it is ever enabled.
- With 60 Hz tracking while cocked, render stays >= 55 fps and no `thermalState` of
  serious in 10 min.

## 3. Sound

### 3.1 Sources: synthesise, record, or download

Nothing is copied from games or films. Every file in `App/Resources/Audio/` gets a line in
`App/Resources/Audio/LICENSES.md` (file, source URL, licence, author).

| Source | Licence | Use it for |
|---|---|---|
| `tools/make_audio.py` (ours) | None needed | UI sounds, stings, ticks, the ambience, and layers under everything |
| Kenney packs: Impact Sounds (130 files), Interface Sounds (100), Particle Pack (80 images), Smoke Particles (kenney.nl/assets) | CC0 on the pack pages (checked 2026-12-23; Smoke Particles' page not read) | Wooden knocks, impacts, clicks; smoke and spark shapes |
| Freesound, **CC0 only**. Listed as CC0 on 2026-12-23: 402790 "Cocking a revolver" (acidsnowflake), 111676 "revolvercock1" (Dredile), 540065 "Weapon_Revolver_Hammer_Mono" (Nox_Sound), 148840 "ricochet" (cedarstudios) | CC0; confirm on each page when downloading | Hammer cock, cylinder clicks, ricochet |
| Sonniss "#GameAudioGDC" bundles | **Not used.** Free in finished games, but the raw files appear not to be redistributable, and this repo is public, so committing them would publish them | — |
| Recorded by the user | Own | A real finger snap or tongue click layered into the shot for character (U: optional) |

Downloads need the user's go-ahead per file; the plan lists candidates, the user picks.

### 3.2 Sound set (changes to `docs/GUI.md` §8)

Built 2026-12-23. `docs/GUI.md` §8 has the final lengths and gains.

| Sound | Variants | Recipe change | Plays |
|---|---|---|---|
| `shot` | 4 | Three layers: transient crack (2 ms noise, 2–8 kHz), body (sine sweep 180 -> 60 Hz plus noise 200–900 Hz), tail (noise low-passed 1.2 kHz, decay 220 ms, -14 dB) as a cheap room reflection | Every shot, pitch +/- 3 % |
| `cylinder` | 3 | New: a revolver cylinder ratchet, two 1 ms clicks 18 ms apart, 3–7 kHz | 40 ms after every shot, -10 dB |
| `cock` | 3 | Heavier hammer: click plus a 60 Hz thump | Gun goes COCKED while weapons are live; not within 0.5 s of a reload, whose sound ends with the same hammer |
| `dry` | 2 | Hollow click, no body | Empty |
| `reload` | 2 | New: six quick ratchet clicks over 240 ms, then `cock` | Magazine refilled |
| `hit_wood` | 3 | New: knock 320 Hz plus noise 1–3 kHz | Practice target hit |
| `hit` | 3 | Existing recipe, varied | Player hit |
| `bull` | 2 | Bell 1318/1976 Hz plus `hit_wood` | Bullseye |
| `ricochet` | 3 | Varied sweep endpoints | Miss with nothing hit |
| `streak` | — | `hit_wood` raised +1 semitone per consecutive hit, cap +6 | Streak >= 2 |

### 3.3 Mix

`effects` bus as now; shot -1 dBFS peak, everything else at least 6 dB under it so the shot
always leads. Hit sounds play 60 ms after the shot (travel feel at 5 m).

## 4. Making the finger gun fun

| Item | Rule | Build |
|---|---|---|
| Revolver cylinder HUD | The six pips become a 34 pt cylinder: six chambers on a 22 pt circle, `sun` when loaded, rings when spent, turning 60° per shot (spring 180 ms, damping 0.7), so a loaded chamber is always next at the top. Reload spins it on to the next full turn in 240 ms. The `cylinder` click follows every shot by 40 ms | Built |
| Streak | Consecutive range hits without a miss. From 2: "x2", "x3"... in Alfa Slab 20 pt beside the score, popping 1.3 -> 1.0 in 120 ms; a miss resets it with no sound. Best streak on the results screen | Built |
| Bullseye stamp | On a bull: "BULLSEYE" stamped in Alfa Slab 30 pt, `sun` on a 2 pt `night` outline, rotated -8°, scale 1.6 -> 1.0 in 90 ms (stamp), held 350 ms, fades 200 ms. At most one on screen | Built |
| Target hit reaction | The disc flashes `cream` for 50 ms, kicks back 0.08 m along its normal and tips 25° before shrinking (replaces the plain shrink) | Next pass |
| Quick-draw score | In standoff rounds, time from "the round opened" to the first hit is shown on the results screen as "DRAW 0.62 S" — a duelling stat that rewards speed | Next pass |
| Smoke wisp | After a shot the fingertip trails 2 irregular smoke blobs for 600 ms that follow the finger (smoothed aim) and rise 30 pt | Next pass |
| Announcer (proposed 2026-12-24) | Short written calls stamped like BULLSEYE, one at a time, each at most once per duel: first hit of the duel "FIRST HIT"; a side one kill from winning "MATCH POINT"; level again from 2 or more kills behind "BACK IN IT"; 30 s left "30 SECONDS". Text and an existing sting only: no recorded voice, so nothing to license and nothing that talks over the shots. Decided in `Core` from `HitMsg` and `MatchStateMsg`, so it works the same against the bot and against people | After the first bot duel on the phone |
| Fan the hammer | Three shots within 600 ms give a "FAN!" stamp and a quicker cylinder spin; pure flavour | Later |

## 5. Easy to learn

| Item | Rule | Build |
|---|---|---|
| Live hints on the match screen | One `caption` line under the round HUD, first match wins: magazine empty for 1.5 s -> "HIDE YOUR HAND TO RELOAD"; no hand for 3.0 s -> "HOLD YOUR HAND IN FRONT OF THE CAMERA"; hand seen but not cocked for 4.0 s -> "MAKE A FINGER GUN, THUMB UP"; cocked for 6.0 s without firing -> "DROP YOUR THUMB TO FIRE". Hidden 0.5 s after it clears; stops after it has been followed twice in a session (`Core` `HintEngine`) | Built |
| First-draw tutorial | Replaces the briefing on first launch: three steps on the live camera, each ticked by the player doing it (cock, fire at one close target, reload), about 30 s; skippable; `UserDefaults` key `tutorialDone` | Next pass |
| Hand guide | A faint `cream` outline of a finger-gun hand, bottom right of the camera view, until the first cock of the session | Next pass |

## 6. Easy to navigate

Already in `docs/GUI.md`: one primary action per screen in the lower 65 %, Back top left,
pause from the HUD. Additions: the Practice Range starts in two taps from launch (menu ->
Practice -> Start); AGAIN on the results screen is the primary button; the last-used
count setting is remembered (already).

## 7. Parallel tracks (2026-12-23)

| Track | Files it owns | Where |
|---|---|---|
| This session: fast pull, latency logging, cylinder HUD, streak, bullseye stamp, hints | `Core/Sources/Core/Gun/GunTrigger.swift`, `Core/Sources/Core/Range/`, `App/Weapons/`, `App/UI/Screens/MatchView.swift`, `App/UI/Effects/` | Here |
| Sound pass: §3.2 variants and recipes, `LICENSES.md`, variant and pitch playback, 5 ms IO buffer | `tools/make_audio.py`, `App/Resources/Audio/`, `App/Audio/AudioPlayer.swift` | Own session |
| Networking core (Phase 3a foundation) incl. §2.2 #6 | `Core/Sources/Core/Net/`, `Core/Sources/Core/Match/` | Own session |
| Room-space aim filter (`PLAN.md` §1B.2) in `Core` | `Core/Sources/Core/Gun/AimFilter.swift` and its tests | Own session |

Each track keeps to its files; they meet in `main` through merges the user approves. All four
were merged into `main` on 2026-12-23.
