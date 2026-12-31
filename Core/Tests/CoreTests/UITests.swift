import Testing
@testable import Core

@Suite struct AppFlowTests {
    /// Drives a fresh flow through `events` and returns it.
    private func flow(_ events: FlowEvent...) -> AppFlow {
        var f = AppFlow()
        for e in events { _ = f.handle(e) }
        return f
    }

    private func step(_ f: AppFlow, _ e: FlowEvent) -> FlowStep? {
        var copy = f
        return copy.handle(e)
    }

    private var menu: AppFlow { flow(.launchFinished) }
    private var briefing: AppFlow { flow(.launchFinished, .tapPractice) }
    private var lobby: AppFlow { flow(.launchFinished, .tapHost) }
    private var join: AppFlow { flow(.launchFinished, .tapJoin, .cameraReady) }
    private var safety: AppFlow { flow(.launchFinished, .tapPractice, .tapStart, .cameraReady) }
    private var match: AppFlow { flow(.launchFinished, .tapPractice, .tapStart, .cameraReady, .tapReady) }
    private var pause: AppFlow { flow(.launchFinished, .tapPractice, .tapStart, .cameraReady, .tapReady, .tapPause) }
    private var results: AppFlow { flow(.launchFinished, .tapPractice, .tapStart, .cameraReady, .tapReady, .roundEnded) }

    @Test func startsAtLaunch() {
        let f = AppFlow()
        #expect(f.screen == .launch)
        #expect(f.settingsReturn == .menu)
        #expect(!f.useCount)
    }

    // One test per row of the GUI.md §7 table.

    @Test func launchToMenu() {
        #expect(step(AppFlow(), .launchFinished) == FlowStep(to: .menu, kind: .sunSlide))
    }

    @Test func menuToPractice() {
        #expect(step(menu, .tapPractice) == FlowStep(to: .practiceBriefing, kind: .sunSlide))
    }

    @Test func theMenuChoosesTheGame() {
        #expect(briefing.game == .practiceRange)
        var f = flow(.launchFinished, .tapBotDuel)
        #expect(f.screen == .practiceBriefing && f.game == .botDuel)
        for e in [FlowEvent.tapStart, .cameraReady, .tapReady, .tapPause, .tapResume, .roundEnded, .tapAgain] { _ = f.handle(e) }
        #expect(f.screen == .match && f.game == .botDuel)
    }

    @Test func aDuelCanEndWhileDead() {
        var f = match
        _ = f.handle(.died)
        #expect(f.handle(.roundEnded) == FlowStep(to: .results, kind: .scrimIn))
    }

    @Test func menuToSettings() {
        #expect(step(menu, .tapSettings) == FlowStep(to: .settings, kind: .sunSlide))
    }

    @Test func menuHostToLobby() {
        #expect(step(menu, .tapHost) == FlowStep(to: .lobby, kind: .sunSlide))
    }

    @Test func menuRejoinSkipsTheScanner() {
        var f = flow(.launchFinished, .tapJoin, .cameraReady, .codeScanned, .hostLost)
        #expect(f.screen == .menu)
        #expect(f.handle(.tapRejoin) == FlowStep(to: .lobby, kind: .sunSlide))
        #expect(f.game == .friendDuel)
    }

    @Test func menuJoinStartsTheCameraThenDusksIntoTheScanner() {
        var f = menu
        #expect(f.handle(.tapJoin) == FlowStep(to: .menu, kind: .none))
        #expect(f.awaitingCamera)
        #expect(f.handle(.tapJoin) == nil)
        #expect(f.handle(.cameraReady) == FlowStep(to: .join, kind: .dusk))
        #expect(!f.awaitingCamera)
    }

    @Test func cameraReadyOnTheMenuWithoutJoinIsIgnored() {
        #expect(step(menu, .cameraReady) == nil)
    }

    @Test func joinScannedCodeGoesToTheLobby() {
        #expect(step(join, .codeScanned) == FlowStep(to: .lobby, kind: .dawn))
    }

    @Test func joinBackGoesToTheMenu() {
        #expect(step(join, .tapBack) == FlowStep(to: .menu, kind: .dawn))
    }

    @Test func tappingPracticeWhileTheJoinCameraStartsCancelsTheJoin() {
        var f = menu
        _ = f.handle(.tapJoin)
        #expect(f.handle(.tapPractice) == FlowStep(to: .practiceBriefing, kind: .sunSlide))
        #expect(!f.awaitingCamera)
    }

    @Test func settingsBackToMenu() {
        let f = flow(.launchFinished, .tapSettings)
        #expect(step(f, .tapBack) == FlowStep(to: .menu, kind: .sunSlideBack))
    }

    @Test func settingsBackToPause() {
        var f = pause
        #expect(f.handle(.tapSettings) == FlowStep(to: .settings, kind: .sunSlide))
        #expect(f.settingsReturn == .pause)
        #expect(f.handle(.tapBack) == FlowStep(to: .pause, kind: .scrimIn))
    }

    @Test func briefingBackToMenu() {
        #expect(step(briefing, .tapBack) == FlowStep(to: .menu, kind: .sunSlideBack))
    }

    @Test func briefingStartWithCountGoesToCountdown() {
        var f = briefing
        _ = f.handle(.setUseCount(true))
        #expect(f.handle(.tapStart) == FlowStep(to: .practiceBriefing, kind: .none))
        #expect(f.awaitingCamera)
        #expect(f.handle(.cameraReady) == FlowStep(to: .safety, kind: .dusk))
        #expect(!f.awaitingCamera)
        #expect(f.handle(.tapReady) == FlowStep(to: .countdown, kind: .scrimOut))
    }

    @Test func briefingStartWithoutCountGoesToMatch() {
        var f = briefing
        _ = f.handle(.setUseCount(false))
        _ = f.handle(.tapStart)
        #expect(f.handle(.cameraReady) == FlowStep(to: .safety, kind: .dusk))
        #expect(f.handle(.tapReady) == FlowStep(to: .match, kind: .scrimOut))
    }

    // GUI pass 2: the safety card and the camera-refused screen.

    @Test func theSafetyCardComesOncePerMatchNotOnAgain() {
        #expect(safety.screen == .safety && safety.screen.isCameraScreen)
        #expect(step(safety, .tapLeave) == FlowStep(to: .menu, kind: .dawn))
        #expect(step(safety, .hostLost) == FlowStep(to: .menu, kind: .dawn))
        #expect(step(results, .tapAgain) == FlowStep(to: .match, kind: .scrimOut))
    }

    @Test func aRefusedCameraOnTheBriefingShowsTheScreenAndBackReturns() {
        var f = briefing
        #expect(f.handle(.cameraRefused) == nil)                // not waiting for the camera
        _ = f.handle(.tapStart)
        #expect(f.handle(.cameraRefused) == FlowStep(to: .cameraDenied, kind: .sunSlide))
        #expect(!f.awaitingCamera && !f.screen.isCameraScreen && hasSkyline(f.screen))
        #expect(f.handle(.cameraReady) == nil)                  // a late first frame changes nothing
        #expect(f.handle(.tapBack) == FlowStep(to: .practiceBriefing, kind: .sunSlideBack))
        #expect(f.handle(.tapStart) == FlowStep(to: .practiceBriefing, kind: .none))
    }

    @Test func aRefusedCameraOnJoinOrInALobbyLeadsBackToTheMenu() {
        for var f in [menu, lobby] {
            _ = f.handle(f.screen == .menu ? .tapJoin : .matchStarted)
            #expect(f.handle(.cameraRefused) == FlowStep(to: .cameraDenied, kind: .sunSlide))
            #expect(f.handle(.tapBack) == FlowStep(to: .menu, kind: .sunSlideBack))
        }
    }

    @Test func lobbyBackToMenu() {
        #expect(step(lobby, .tapBack) == FlowStep(to: .menu, kind: .sunSlideBack))
    }

    @Test func lobbyStartToSync() {
        var f = lobby
        #expect(f.handle(.cameraReady) == nil)
        #expect(f.handle(.matchStarted) == FlowStep(to: .lobby, kind: .none))
        #expect(f.handle(.matchStarted) == nil)
        #expect(f.handle(.cameraReady) == FlowStep(to: .sync, kind: .dusk))
        #expect(f.game == .friendDuel)
    }

    @Test func aMatchBetweenPhonesTakesItsOwnWays() {
        var sync = lobby
        _ = sync.handle(.matchStarted)
        _ = sync.handle(.cameraReady)
        #expect(step(sync, .backToLobby) == FlowStep(to: .lobby, kind: .dawn))
        #expect(step(sync, .tapLeave) == FlowStep(to: .menu, kind: .dawn))
        for f in [match, pause] { #expect(step(f, .realign) == FlowStep(to: .sync, kind: .scrimIn)) }
        #expect(step(pause, .roundEnded) == FlowStep(to: .results, kind: .scrimIn))
        #expect(step(pause, .died) == FlowStep(to: .dead, kind: .scrimIn))
        #expect(step(results, .backToLobby) == FlowStep(to: .lobby, kind: .dawn))
        #expect(step(results, .allSynced) == step(results, .tapAgain))
        #expect(step(lobby, .hostLost) == FlowStep(to: .menu, kind: .sunSlideBack))
    }

    @Test func syncToCountdownWithCount() {
        var f = lobby
        _ = f.handle(.setUseCount(true))
        _ = f.handle(.matchStarted)
        _ = f.handle(.cameraReady)
        #expect(f.handle(.allSynced) == FlowStep(to: .countdown, kind: .cut))
    }

    @Test func syncToMatchWithoutCount() {
        var f = lobby
        _ = f.handle(.matchStarted)
        _ = f.handle(.cameraReady)
        #expect(f.handle(.allSynced) == FlowStep(to: .match, kind: .cut))
    }

    @Test func countdownToMatch() {
        var f = briefing
        _ = f.handle(.setUseCount(true))
        _ = f.handle(.tapStart)
        _ = f.handle(.cameraReady)
        _ = f.handle(.tapReady)
        #expect(f.handle(.countdownFinished) == FlowStep(to: .match, kind: .cut))
    }

    @Test func matchToPause() {
        #expect(step(match, .tapPause) == FlowStep(to: .pause, kind: .scrimIn))
    }

    @Test func pauseResume() {
        #expect(step(pause, .tapResume) == FlowStep(to: .match, kind: .scrimOut))
    }

    @Test func pauseToSettings() {
        #expect(step(pause, .tapSettings) == FlowStep(to: .settings, kind: .sunSlide))
    }

    @Test func pauseLeave() {
        #expect(step(pause, .tapLeave) == FlowStep(to: .menu, kind: .dawn))
    }

    @Test func matchToResults() {
        #expect(step(match, .roundEnded) == FlowStep(to: .results, kind: .scrimIn))
    }

    @Test func matchToDeadAndBack() {
        var f = match
        #expect(f.handle(.died) == FlowStep(to: .dead, kind: .scrimIn))
        #expect(f.handle(.respawned) == FlowStep(to: .match, kind: .scrimOut))
    }

    @Test func resultsAgainWithCount() {
        var f = results
        _ = f.handle(.setUseCount(true))
        #expect(f.handle(.tapAgain) == FlowStep(to: .countdown, kind: .scrimOut))
    }

    @Test func resultsAgainWithoutCount() {
        #expect(step(results, .tapAgain) == FlowStep(to: .match, kind: .scrimOut))
    }

    @Test func resultsToMenu() {
        #expect(step(results, .tapMenu) == FlowStep(to: .menu, kind: .dawn))
    }

    @Test func hostLostFromEveryCameraScreenGoesToMenu() {
        var dead = match
        _ = dead.handle(.died)
        var sync = lobby
        _ = sync.handle(.matchStarted)
        _ = sync.handle(.cameraReady)
        var countdown = lobby
        _ = countdown.handle(.setUseCount(true))
        _ = countdown.handle(.matchStarted)
        _ = countdown.handle(.cameraReady)
        _ = countdown.handle(.allSynced)
        for f in [match, pause, results, dead, sync, countdown, join] {
            #expect(f.screen.isCameraScreen)
            #expect(step(f, .hostLost) == FlowStep(to: .menu, kind: .dawn))
        }
    }

    @Test func hostLostIsIgnoredOnSkyScreens() {
        for f in [AppFlow(), menu, briefing, flow(.launchFinished, .tapSettings)] {
            #expect(step(f, .hostLost) == nil)
        }
    }

    // Events not in the table return nil and change nothing.

    @Test func eventsNotInTheTableAreIgnored() {
        let all: [FlowEvent] = [
            .launchFinished, .tapPractice, .tapBotDuel, .tapHost, .tapJoin, .tapSettings, .tapBack, .tapStart, .cameraReady,
            .countdownFinished, .roundEnded, .tapAgain, .tapMenu, .tapPause, .tapResume, .tapLeave, .allSynced,
            .died, .respawned, .hostLost, .codeScanned,
            .matchStarted, .backToLobby, .realign, .tapRejoin, .cameraRefused, .tapReady,
        ]
        let allowed: [(AppFlow, [FlowEvent])] = [
            (AppFlow(), [.launchFinished]),
            (menu, [.tapPractice, .tapBotDuel, .tapHost, .tapJoin, .tapSettings, .tapRejoin]),
            (flow(.launchFinished, .tapSettings), [.tapBack]),
            (briefing, [.tapBack, .tapStart]),
            (lobby, [.tapBack, .matchStarted, .hostLost]),
            (match, [.tapPause, .roundEnded, .died, .hostLost, .realign]),
            (pause, [.tapResume, .tapSettings, .tapLeave, .hostLost, .realign, .roundEnded, .died]),
            (results, [.tapAgain, .tapMenu, .hostLost, .allSynced, .backToLobby]),
            (join, [.codeScanned, .tapBack, .hostLost]),
            (safety, [.tapReady, .tapLeave, .hostLost]),
            (flow(.launchFinished, .tapPractice, .tapStart, .cameraRefused), [.tapBack]),
        ]
        for (f, ok) in allowed {
            for e in all where !ok.contains(e) {
                var copy = f
                #expect(copy.handle(e) == nil, "\(f.screen) should ignore \(e)")
                #expect(copy == f)
            }
        }
    }

    @Test func cameraReadyWithoutStartIsIgnoredAndStartIsNotRepeated() {
        var f = briefing
        #expect(f.handle(.cameraReady) == nil)
        _ = f.handle(.tapStart)
        #expect(f.handle(.tapStart) == nil)
    }

    @Test func backWhileWaitingForTheCameraCancelsTheStart() {
        var f = briefing
        _ = f.handle(.tapStart)
        #expect(f.handle(.tapBack) == FlowStep(to: .menu, kind: .sunSlideBack))
        #expect(!f.awaitingCamera)
    }

    @Test func setUseCountAppliesAnywhereAndReturnsNil() {
        var f = AppFlow()
        #expect(f.handle(.setUseCount(true)) == nil)
        #expect(f.useCount)
        #expect(f.screen == .launch)
    }

    @Test func sunPosesMatchTheSpec() {
        #expect(sunPose(for: .launch) == SunPose(x: 0.50, y: 0.38, diameterPt: 200))
        #expect(sunPose(for: .menu) == SunPose(x: 0.50, y: 0.14, diameterPt: 96))
        #expect(sunPose(for: .settings) == SunPose(x: 0.86, y: 0.08, diameterPt: 56))
        #expect(sunPose(for: .practiceBriefing) == SunPose(x: 0.18, y: 0.12, diameterPt: 72))
        #expect(sunPose(for: .lobby) == SunPose(x: 0.82, y: 0.12, diameterPt: 72))
        for s in Screen.allCases {
            #expect((sunPose(for: s) == nil) == s.isCameraScreen)
        }
        #expect(hasSkyline(.menu))
        #expect(!hasSkyline(.settings))
    }
}
