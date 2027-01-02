import Core
import SwiftUI

/// Match HUD (GUI.md §5) over the camera, driven by the finger gun: the reticle follows
/// the smoothed fingertip, the pips are the magazine, every person the camera sees gets a
/// colour marker, and shots and hits draw the cartoony effects of GUI.md §5.1.
struct MatchView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var gun: FingerGunModel
    @ObservedObject var vitals: PlayerVitals
    @ObservedObject var recorder: RecorderModel
    @ObservedObject var range: PracticeRangeMode
    @ObservedObject var duel: DuelMode
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var drawOpacity = 0.0
    @State private var drawScale = 1.2
    @State private var shots: [ShotFx] = []
    @State private var recoil: CGFloat = 0
    @State private var hitPulse = 0.0
    @State private var hudShake: CGFloat = 0
    @State private var pipShake: CGFloat = 0
    @State private var hpPop: CGFloat = 1
    @State private var hits: [HitFx] = []
    /// The hit whose bullseye stamp is showing; at most one at a time.
    @State private var stampId: Int?
    @State private var stampText = "BULLSEYE"
    /// Where the last shot was that a wall stopped, while its word shows.
    @State private var coverTag: HitFx?

    private var isDuel: Bool { model.game != .practiceRange }
    private var isWaiting: Bool { isDuel ? duel.waiting : range.waiting }

    private var colorIndex: Int { isDuel ? duel.myColor : 0 }
    /// Whoever the camera sees in the Practice Range is drawn in colour 1 (orange).
    private let otherColorIndex = 1
    /// At most this many shots' worth of effects alive (GUI.md §5.1).
    private let maxShotEffects = 4

    var body: some View {
        ZStack {
            trackingLayer

            // Hit-taken edges: the held low-health red plus a pulse on each hit.
            DamageVignette(opacity: vitals.lowHealthOpacity, inner: model.dev.tuning.fxVignetteInner)
                .modifier(Breathing(active: vitals.hp > 0 && vitals.hp <= 25))
                .animation(.easeOut(duration: 0.2), value: vitals.hp)
            DamageVignette(opacity: hitPulse, inner: model.dev.tuning.fxVignetteInner)

            if !model.useCount {
                GeometryReader { geo in
                    Text("FIRE WHEN READY")
                        .font(Theme.caption)
                        .tracking(13 * 0.20)
                        .foregroundStyle(Theme.hudWhite)
                        .hudShadow()
                        .opacity(isWaiting && gun.hint == nil ? 1 : 0)
                        .animation(.easeOut(duration: 0.15), value: isWaiting && gun.hint == nil)
                        .position(x: geo.size.width / 2, y: geo.size.height * 0.16)
                }
                .allowsHitTesting(false)
            }
            if let stampId {
                GeometryReader { geo in
                    BullseyeStamp(text: stampText)
                        .id(stampId)
                        .position(x: geo.size.width / 2, y: geo.size.height * 0.27)
                }
                .allowsHitTesting(false)
            }
            Text("DRAW")
                .font(Theme.countdownDraw)
                .foregroundStyle(Theme.cream)
                .outlined()
                .scaleEffect(drawScale)
                .opacity(drawOpacity)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topLeading) {
            status
                .modifier(ShakeEffect(amplitude: reduceMotion ? 0 : 4, cycles: 3, progress: hudShake))
                .padding(.leading, 12)
                .padding(.top, 12)
        }
        .overlay(alignment: .top) {
            // Below the health block and the menu button, so nothing overlaps at any width.
            VStack(spacing: 8) {
                if isDuel {
                    DuelStatus(duel: duel)
                } else if range.active {
                    HStack(spacing: 10) {
                        Text("\(roundSeconds) S   SCORE \(range.score)")
                            .font(Theme.hudNumber)
                            .foregroundStyle(range.secondsLeft <= 10 && !range.waiting ? Theme.sun : Theme.hudWhite)
                            .hudShadow()
                            .accessibilityLabel("\(roundSeconds) seconds left, score \(range.score)")
                        if range.streak >= 2 {
                            StreakBadge(streak: range.streak).id(range.streak)
                        }
                    }
                    .frame(height: 24)
                }
                hintLine
            }
            .padding(.top, 64)
            .animation(.easeOut(duration: 0.2), value: gun.hint)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            Button {
                model.send(.tapPause)
            } label: {
                VStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule().fill(Theme.hudWhite).frame(width: 20, height: 2.5)
                    }
                }
                .hudShadow()
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Menu")
            .padding(8)
        }
        .overlay {
            if isDuel { TurnHint(duel: duel) }
        }
        .overlay {
            if !isDuel, model.debugOverlay { DepthTestMark(test: model.depthTest) }
        }
        .overlay {
            AimCheckCard(run: model.aimCheck)
        }
        .overlay {
            if let state = gun.calibrating {
                TriggerCalibrationCard(phase: state.phase, hold: state.hold, drops: state.drops) {
                    gun.cancelTriggerCalibration()
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            // Self view placeholder until F5 decides its drawing (GUI.md §12 #4).
            RoundedRectangle(cornerRadius: 8)
                .fill(Theme.night.opacity(0.45))
                .frame(width: 90, height: 120)
                .padding(12)
                .accessibilityHidden(true)
        }
        .overlay(alignment: .bottomLeading) {
            if model.debugOverlay {
                VStack(alignment: .leading, spacing: 8) {
                    // In a duel there is someone to do the shooting, and recording would get in the way.
                    if !isDuel {
                        recorderControls
                        CoverTestControls(test: model.coverTest)
                        DepthTestControls(test: model.depthTest)
                        Button("HIT ME") { vitals.takeGunHit() }
                            .buttonStyle(ThemeButtonStyle(kind: .secondary))
                            .frame(width: 120)
                        HStack(spacing: 8) {
                            Button("AIM CHECK") { model.aimCheck.start() }
                                .buttonStyle(ThemeButtonStyle(kind: .secondary))
                                .frame(width: 140)
                            if gun.aimCalibration != nil {
                                Button("RESET") { gun.setAimCalibration(nil) }
                                    .buttonStyle(ThemeButtonStyle(kind: .secondary))
                                    .frame(width: 90)
                            }
                        }
                        HStack(spacing: 8) {
                            Button("CAL TRIGGER") { gun.startTriggerCalibration() }
                                .buttonStyle(ThemeButtonStyle(kind: .secondary))
                                .frame(width: 150)
                            if gun.triggerCalibration != nil {
                                Button("RESET") { gun.clearTriggerCalibration() }
                                    .buttonStyle(ThemeButtonStyle(kind: .secondary))
                                    .frame(width: 90)
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        GunReadout(live: gun.live, state: gun.gunState, latencyMs: gun.lastLatencyMs)
                        Text(trackerLine)
                        if isDuel, !duel.opponentIsBot { Text("cover \(duel.cover?.label ?? "not checked")") }
                    }
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Theme.hudWhite)
                    .hudShadow()
                }
                .padding(.leading, 12)
                .padding(.bottom, 72)
            }
        }
        .onDisappear { recorder.stop() }
        .onAppear {
            guard model.previousScreen == .countdown else { return }
            drawOpacity = 1
            withAnimation(.easeOut(duration: 0.12)) { drawScale = 1.0 }
            withAnimation(.easeIn(duration: 0.30).delay(0.12)) { drawOpacity = 0 }
        }
        .onChange(of: gun.shotCount) { _, count in
            addShot(count)
        }
        .onChange(of: range.hitCount) { _, count in
            addHit(HitFx(id: count, point: gun.lastShotAim, points: range.lastHitPoints, bull: range.lastHitWasBull))
            if range.lastHitWasBull { stamp("BULLSEYE", id: count) }
        }
        .onChange(of: duel.hitCount) { _, count in
            addHit(HitFx(id: count, point: gun.lastShotAim, points: 0, bull: false))
        }
        .onChange(of: duel.coverCount) { _, count in
            showCover(HitFx(id: count, point: gun.lastShotAim, points: 0, bull: false))
        }
        .onChange(of: duel.killCount) { _, count in
            stamp(duel.opponentIsBot ? "BOT DOWN" : "GOT 'EM", id: count)
        }
        .onChange(of: gun.dryCount) { _, _ in
            withAnimation(.linear(duration: 0.16)) { pipShake += 1 }
        }
        .onChange(of: vitals.hitCount) { _, _ in
            showHitTaken()
        }
    }

    /// The trigger thresholds in use (docs/AIM_AND_VISUALS.md §3.2 #2).
    private var trackerLine: String {
        guard let cal = gun.triggerCalibration else { return "trigger: plan values" }
        return String(format: "trigger cal: pull %.2f reset %.2f", cal.pull, cal.reset)
    }

    // MARK: Recorder (PLAN.md §1B.6, §19.5)

    private var recorderControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                recorder.nextPreset()
            } label: {
                Text("\(recorder.presetIndex + 1) · \(recorder.preset.title)")
                    .font(Theme.caption)
                    .tracking(13 * 0.12)
                    .foregroundStyle(Theme.cream)
                    .lineLimit(1)
                    .padding(.horizontal, Theme.s3)
                    .frame(height: 44)
                    .background(Theme.night.opacity(0.5), in: Capsule())
            }
            .disabled(recorder.isBusy)
            .accessibilityHint("Chooses which recording to make")

            Button(recordLabel) {
                if recorder.isBusy { recorder.stop() } else { recorder.start() }
            }
            .buttonStyle(ThemeButtonStyle(kind: .secondary))
            .frame(width: 190)

            if let status = recorder.status {
                Text(status)
                    .font(Theme.caption)
                    .tracking(13 * 0.12)
                    .foregroundStyle(Theme.hudWhite)
                    .lineLimit(2)
                    .frame(width: 240, alignment: .leading)
                    .hudShadow()
            }
        }
    }

    private var recordLabel: String {
        switch recorder.phase {
        case .idle: return "RECORD 60 S"
        case .leadIn(let left): return "STARTS IN \(left)"
        case .recording(let seconds): return "● \(seconds) S · STOP"
        case .finishing: return "SAVING…"
        }
    }

    // MARK: Effects

    private func addHit(_ fx: HitFx) {
        hits.append(fx)
        if hits.count > maxShotEffects { hits.removeFirst(hits.count - maxShotEffects) }
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            hits.removeAll { $0.id == fx.id }
        }
    }

    /// The aim was right, but there is a wall in between.
    private func showCover(_ fx: HitFx) {
        coverTag = fx
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            if coverTag?.id == fx.id { coverTag = nil }
        }
    }

    private func stamp(_ text: String, id: Int) {
        stampText = text
        stampId = id
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if stampId == id { stampId = nil }
        }
    }

    private func addShot(_ count: Int) {
        let fx = ShotFx(
            id: count, muzzle: gun.lastShotMuzzle, impact: gun.lastShotAim,
            spinDeg: Double((count * 37) % 45) - 22, muzzleDir: gun.lastShotMuzzleDir)
        shots.append(fx)
        if shots.count > maxShotEffects { shots.removeFirst(shots.count - maxShotEffects) }
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            shots.removeAll { $0.id == fx.id }
        }
        guard !reduceMotion else { return }
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) { recoil = -8 }
        Task {
            try? await Task.sleep(nanoseconds: 16_000_000)
            withAnimation(.easeOut(duration: 0.10)) { recoil = 0 }
        }
    }

    private func showHitTaken() {
        var instant = Transaction()
        instant.disablesAnimations = true
        withTransaction(instant) {
            hitPulse = vitals.lastPulsePeak
            hpPop = reduceMotion ? 1 : 1.25
        }
        Task {
            try? await Task.sleep(nanoseconds: 16_000_000)
            withAnimation(.easeOut(duration: 0.45)) { hitPulse = 0 }
            withAnimation(.easeOut(duration: 0.18)) { hpPop = 1 }
        }
        withAnimation(.linear(duration: 0.18)) { hudShake += 1 }
    }

    // MARK: Layers

    /// Everything placed in camera-picture coordinates: full screen, origin bottom-left.
    private var trackingLayer: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let impactDelay = model.dev.tuning.fxImpactDelayMs / 1000
            ZStack {
                // People: a disc in the player colour above each neck (PLAN.md §1B.8).
                // In a duel the mark comes from the other phone's pose instead (`PersonScene`).
                ForEach(Array((isDuel ? [] : gun.sightings).enumerated()), id: \.offset) { _, sighting in
                    PlayerMarker(
                        sighting: sighting, color: Theme.playerColors[otherColorIndex], width: w, height: h,
                        zoom: model.cameraZoom)
                }

                // Hand landmarks, only with the debug readout on.
                if model.debugOverlay { HandLayer(live: gun.live, zoom: model.cameraZoom) }

                // Shot effects (docs/AIM_AND_VISUALS.md §5): a streak from the fingertip to the
                // aimed point, the impact there, flash and smoke out of the fingertip.
                ForEach(shots) { fx in
                    TracerStreak(from: point(fx.muzzle, w, h), to: point(fx.impact, w, h))
                    ImpactPuff(delay: impactDelay)
                        .position(point(fx.impact, w, h))
                    SmokePuff()
                        .position(point(fx.muzzle, w, h))
                    MuzzleFlash(spinDeg: fx.spinDeg, angleDeg: fx.angleDeg(width: w, height: h))
                        .position(point(fx.muzzle, w, h))
                }

                // Target hits: marker at the shot and the points it scored.
                ForEach(hits) { fx in
                    HitMarker(bull: fx.bull)
                        .position(point(fx.point, w, h))
                    if fx.points > 0 {
                        PointsFloat(points: fx.points, bull: fx.bull)
                            .position(point(fx.point, w, h))
                            .offset(y: -30)
                    }
                }

                if let coverTag {
                    Text("COVER")
                        .font(Theme.caption)
                        .tracking(13 * 0.20)
                        .foregroundStyle(Theme.hudWhite)
                        .hudShadow()
                        .position(point(coverTag.point, w, h))
                        .offset(y: -30)
                }

                Reticle(live: gun.live, isCocked: gun.gunState == .cocked, width: w, height: h, zoom: model.cameraZoom)
                    .offset(y: recoil)
            }
            .frame(width: w, height: h)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// A viewport point on the screen, with the camera zoom of docs/AIM_AND_VISUALS.md §6.
    private func point(_ p: Vec2, _ w: CGFloat, _ h: CGFloat) -> CGPoint {
        let s = ViewportZoom.screen(p, zoom: model.cameraZoom)
        return CGPoint(x: CGFloat(s.x) * w, y: (1 - CGFloat(s.y)) * h)
    }

    private var status: some View {
        let hp = vitals.hp
        let fraction = CGFloat(hp) / CGFloat(vitals.maxHp)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Circle()
                    .fill(DuelMode.color(colorIndex))
                    .frame(width: 12, height: 12)
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.hudWhite.opacity(0.35)).frame(width: 120, height: 6)
                    Capsule()
                        .fill(hp <= 25 ? Theme.danger : Theme.sun)
                        .frame(width: 120 * fraction, height: 6)
                        .animation(.easeOut(duration: 0.2), value: hp)
                }
                Text("\(hp)")
                    .font(Theme.hudNumber)
                    .foregroundStyle(Theme.hudWhite)
                    .scaleEffect(hpPop, anchor: .leading)
            }
            CylinderView(size: gun.magazineSize, rounds: gun.rounds)
            .modifier(ShakeEffect(amplitude: reduceMotion ? 0 : 3, cycles: 2, progress: pipShake))
            .padding(.leading, 20)
        }
        .hudShadow()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Health \(hp), rounds \(gun.rounds)")
    }

    /// docs/FEEL.md §5: one line under the round HUD.
    @ViewBuilder private var hintLine: some View {
        if let hint = gun.hint {
            Text(Self.text(for: hint))
                .font(Theme.caption)
                .tracking(13 * 0.12)
                .foregroundStyle(Theme.cream)
                .multilineTextAlignment(.center)
                .padding(.horizontal, Theme.s4)
                .frame(minHeight: 36)
                .background(Theme.night.opacity(0.5), in: Capsule())
                .transition(.opacity)
        }
    }

    private static func text(for hint: GunHint) -> String {
        switch hint {
        case .reload: return "HIDE YOUR HAND TO RELOAD"
        case .showHand: return "HOLD YOUR HAND IN FRONT OF THE CAMERA"
        case .makeGun: return "MAKE A FINGER GUN, THUMB UP"
        case .dropThumb: return "DROP YOUR THUMB TO FIRE"
        }
    }

    private var roundSeconds: Int {
        range.waiting ? Int(model.dev.tuning.rangeRoundS) : range.secondsLeft
    }
}

/// At the smoothed fingertip; the sun ring closes as the thumb drops. Redrawn with every hand
/// result, so it is a view of its own (PLAN.md §10.8), as are the two below.
private struct Reticle: View {
    @ObservedObject var live: GunLive
    let isCocked: Bool
    let width: CGFloat
    let height: CGFloat
    var zoom: Float = 1

    private func screen(_ p: Vec2) -> CGPoint {
        let s = ViewportZoom.screen(p, zoom: zoom)
        return CGPoint(x: CGFloat(s.x) * width, y: (1 - CGFloat(s.y)) * height)
    }

    var body: some View {
        let aim = live.frame.aim ?? Vec2(0.5, 0.5)
        let aimPoint = screen(aim)
        ZStack {
            // docs/AIM_AND_VISUALS.md §2.4: the line out of the finger to where it lands.
            if isCocked, !live.frame.hideCrosshair, let tip = live.frame.fingertip, live.frame.aim != nil {
                Path { path in
                    path.move(to: screen(tip))
                    path.addLine(to: aimPoint)
                }
                .stroke(Theme.hudWhite.opacity(0.35), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 6]))
            }
            reticle
                .opacity(reticleOpacity)
                .position(aimPoint)
        }
        .frame(width: width, height: height)
    }

    /// Hidden for AIM CHECK; faint without a hand; dimmer when held through a dropout (§4.4)
    /// or clamped to the edge.
    private var reticleOpacity: Double {
        if live.frame.hideCrosshair { return 0 }
        if live.frame.aim == nil { return 0.35 }
        if live.frame.coasting { return 0.7 }
        return live.frame.aimOffscreen ? 0.5 : 1
    }

    private var reticle: some View {
        let ring = 26 - 14 * CGFloat(live.frame.triggerTravel)
        return ZStack {
            Circle()
                .stroke(Theme.sun, lineWidth: 1.5)
                .frame(width: ring, height: ring)
                .opacity(isCocked ? 1 : 0)
            Circle()
                .stroke(Theme.night.opacity(0.55), lineWidth: 1.5)
                .frame(width: 9, height: 9)
            Circle()
                .fill(Theme.hudWhite)
                .frame(width: 6, height: 6)
        }
    }
}

private struct HandLayer: View {
    @ObservedObject var live: GunLive
    var zoom: Float = 1

    var body: some View {
        HandDots(points: live.frame.hand.map { ViewportZoom.screen($0, zoom: zoom) }).fill(Theme.hudWhite.opacity(0.7))
    }
}

private struct GunReadout: View {
    @ObservedObject var live: GunLive
    let state: GunState
    let latencyMs: Double

    var body: some View {
        Text(tracking)
        Text(measures)
        if let problem = live.tracker.problem { Text("MP: \(problem)").lineLimit(2) }
    }

    private var tracking: String {
        let name = switch state {
        case .none: "none"
        case .cocked: "cocked"
        case .fired: "fired"
        }
        return String(
            format: "%@ %.0f Hz %.0f ms  drop %d  %@  %@  lat %.0f ms", trackerName, live.rateHz,
            live.costMs, live.dropouts, name, live.frame.source == .finger ? "finger" : "sight", latencyMs)
    }

    private var trackerName: String {
        let failed = live.tracker.engine == .vision && live.tracker.problem != nil
        return live.tracker.engine.label + (failed ? ", MP failed" : "")
    }

    private var measures: String {
        guard let m = live.frame.measures else { return "no hand" }
        return String(format: "trig %.2f  str %.2f  curl %.2f", m.trigger, m.straight, m.curl)
    }
}

/// A disc in the player's colour above a person's neck. Sizes follow the shoulder width
/// on screen, within 16–44 pt.
private struct PlayerMarker: View {
    let sighting: PlayerSighting
    let color: Color
    let width: CGFloat
    let height: CGFloat
    var zoom: Float = 1

    var body: some View {
        let shoulders = CGFloat(sighting.shoulderWidth) * width * CGFloat(zoom)
        let anchor = ViewportZoom.screen(sighting.anchor, zoom: zoom)
        let size = min(44, max(16, shoulders * 0.5))
        let lift = max(34, shoulders * 0.9)
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .hudShadow()
            .position(x: CGFloat(anchor.x) * width, y: (1 - CGFloat(anchor.y)) * height - lift)
    }
}

/// The 21 hand landmarks as 4 pt dots; `points` are viewport units, origin bottom-left.
private struct HandDots: Shape {
    let points: [Vec2]

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for point in points {
            path.addEllipse(in: CGRect(
                x: rect.minX + CGFloat(point.x) * rect.width - 2,
                y: rect.minY + (1 - CGFloat(point.y)) * rect.height - 2,
                width: 4, height: 4))
        }
        return path
    }
}
