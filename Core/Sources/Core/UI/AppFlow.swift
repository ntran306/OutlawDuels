import Foundation

/// Screen flow of docs/GUI.md §7. Pure state: the app draws what this decides.

public enum Screen: UInt8, Sendable, Equatable, CaseIterable {
    case launch, menu, settings, practiceBriefing, countdown, match, results, pause, lobby, sync, dead
    /// Appended 2026-11-26 so the other raw values keep their numbers.
    case join
    /// GUI pass 2 (docs/GUI.md §4, PLAN.md §1B.9), appended 2026-12-29: camera access refused,
    /// and the "clear the space" card before a round.
    case cameraDenied, safety

    /// True when the live camera, not the sky, is the background.
    public var isCameraScreen: Bool {
        switch self {
        case .countdown, .match, .results, .pause, .sync, .dead, .join, .safety: return true
        case .launch, .menu, .settings, .practiceBriefing, .lobby, .cameraDenied: return false
        }
    }
}

/// What the briefing, the match and the results are for.
public enum GameKind: UInt8, Sendable, Equatable, CaseIterable { case practiceRange, botDuel, friendDuel }

public enum FlowEvent: Sendable, Equatable {
    case launchFinished, setUseCount(Bool), tapPractice, tapBotDuel, tapHost, tapJoin, tapSettings, tapBack, tapStart,
         cameraReady, countdownFinished, roundEnded, tapAgain, tapMenu, tapPause, tapResume, tapLeave,
         allSynced, died, respawned, hostLost, codeScanned,
         // §10.7: a match between phones.
         matchStarted, backToLobby, realign,
         /// The last code once more, without scanning it (§10.8).
         tapRejoin,
         /// GUI pass 2: the app found camera access refused after a tap that starts the camera;
         /// Ready on the safety card.
         cameraRefused, tapReady
}

public enum TransitionKind: UInt8, Sendable, Equatable {
    case none, sunSlide, sunSlideBack, dusk, dawn, scrimIn, scrimOut, cut
}

public struct FlowStep: Sendable, Equatable {
    public var to: Screen
    public var kind: TransitionKind

    public init(to: Screen, kind: TransitionKind) {
        self.to = to
        self.kind = kind
    }
}

public struct AppFlow: Sendable, Equatable {
    public private(set) var screen: Screen = .launch
    /// Where Back on the settings screen leads: `.menu` or `.pause`.
    public private(set) var settingsReturn: Screen = .menu
    /// Result of the count vote (GUI.md §7.1); set by `.setUseCount`.
    public private(set) var useCount: Bool = false
    /// True between a tap that starts the camera (Start on the practice briefing, Join on
    /// the menu) and `cameraReady`.
    public private(set) var awaitingCamera: Bool = false
    /// Chosen on the menu; kept through pause and Again.
    public private(set) var game: GameKind = .practiceRange
    /// Where Back on the camera-refused screen leads: the briefing, or the menu (from Join,
    /// or from a match between phones, which cannot go on without the camera).
    public private(set) var cameraDeniedReturn: Screen = .practiceBriefing

    public init() {}

    /// Applies one event. Returns the step to animate, or nil when the event is ignored in
    /// this state. Two special cases: `.setUseCount` always applies and returns nil, and
    /// `.tapStart` on the practice briefing returns a step of kind `.none` to the same
    /// screen, meaning "start the camera and send `.cameraReady`". `.tapJoin` on the menu
    /// does the same before the dusk into the `join` scanner.
    public mutating func handle(_ e: FlowEvent) -> FlowStep? {
        if case .setUseCount(let value) = e {
            useCount = value
            return nil
        }
        if e == .hostLost {
            if screen == .lobby { return go(.menu, .sunSlideBack) }
            return screen.isCameraScreen ? go(.menu, .dawn) : nil
        }
        let liveStart: Screen = useCount ? .countdown : .match

        switch (screen, e) {
        case (.launch, .launchFinished): return go(.menu, .sunSlide)

        case (.menu, .tapPractice):
            game = .practiceRange
            return go(.practiceBriefing, .sunSlide)
        case (.menu, .tapBotDuel):
            game = .botDuel
            return go(.practiceBriefing, .sunSlide)
        case (.menu, .tapSettings):
            settingsReturn = .menu
            return go(.settings, .sunSlide)
        case (.menu, .tapHost), (.menu, .tapRejoin):
            game = .friendDuel
            return go(.lobby, .sunSlide)
        case (.menu, .tapJoin):
            guard !awaitingCamera else { return nil }
            game = .friendDuel
            awaitingCamera = true
            return FlowStep(to: .menu, kind: .none)
        case (.menu, .cameraReady):
            guard awaitingCamera else { return nil }
            return go(.join, .dusk)

        case (.join, .codeScanned): return go(.lobby, .dawn)
        case (.join, .tapBack): return go(.menu, .dawn)

        case (.settings, .tapBack):
            return settingsReturn == .pause ? go(.pause, .scrimIn) : go(.menu, .sunSlideBack)

        case (.practiceBriefing, .tapBack): return go(.menu, .sunSlideBack)
        case (.practiceBriefing, .tapStart):
            guard !awaitingCamera else { return nil }
            awaitingCamera = true
            return FlowStep(to: .practiceBriefing, kind: .none)
        case (.practiceBriefing, .cameraReady):
            guard awaitingCamera else { return nil }
            // Once per match, before the count or the standoff (PLAN.md §1B.9); Again skips it.
            return go(.safety, .dusk)
        case (.safety, .tapReady): return go(liveStart, .scrimOut)
        case (.safety, .tapLeave): return go(.menu, .dawn)

        // Camera access refused (docs/GUI.md §7 rows `cameraDenied`).
        case (.practiceBriefing, .cameraRefused), (.menu, .cameraRefused), (.lobby, .cameraRefused):
            guard awaitingCamera else { return nil }
            cameraDeniedReturn = screen == .practiceBriefing ? .practiceBriefing : .menu
            return go(.cameraDenied, .sunSlide)
        case (.cameraDenied, .tapBack): return go(cameraDeniedReturn, .sunSlideBack)

        case (.lobby, .tapBack): return go(.menu, .sunSlideBack)
        case (.lobby, .matchStarted):
            guard !awaitingCamera else { return nil }
            awaitingCamera = true
            return FlowStep(to: .lobby, kind: .none)
        case (.lobby, .cameraReady):
            guard awaitingCamera else { return nil }
            return go(.sync, .dusk)

        case (.sync, .allSynced): return go(liveStart, .cut)
        case (.sync, .tapLeave): return go(.menu, .dawn)
        case (.sync, .backToLobby), (.results, .backToLobby): return go(.lobby, .dawn)
        case (.match, .realign), (.dead, .realign), (.pause, .realign): return go(.sync, .scrimIn)

        case (.countdown, .countdownFinished): return go(.match, .cut)

        case (.match, .tapPause): return go(.pause, .scrimIn)
        case (.match, .roundEnded): return go(.results, .scrimIn)
        case (.match, .died): return go(.dead, .scrimIn)

        case (.pause, .tapResume): return go(.match, .scrimOut)
        case (.pause, .tapSettings):
            settingsReturn = .pause
            return go(.settings, .sunSlide)
        case (.pause, .tapLeave): return go(.menu, .dawn)
        // A match between people goes on behind this menu.
        case (.pause, .roundEnded): return go(.results, .scrimIn)
        case (.pause, .died): return go(.dead, .scrimIn)

        case (.dead, .respawned): return go(.match, .scrimOut)
        case (.dead, .roundEnded): return go(.results, .scrimIn)

        case (.results, .tapAgain), (.results, .allSynced): return go(liveStart, .scrimOut)
        case (.results, .tapMenu): return go(.menu, .dawn)

        default: return nil
        }
    }

    private mutating func go(_ to: Screen, _ kind: TransitionKind) -> FlowStep {
        screen = to
        awaitingCamera = false
        return FlowStep(to: to, kind: kind)
    }
}

/// Sun centre as fractions of the screen (x right, y down) and diameter in points.
public struct SunPose: Sendable, Equatable {
    public var x: Float
    public var y: Float
    public var diameterPt: Float

    public init(x: Float, y: Float, diameterPt: Float) {
        self.x = x
        self.y = y
        self.diameterPt = diameterPt
    }
}

/// The sun's place on each sky screen (GUI.md §4); nil on camera screens.
public func sunPose(for s: Screen) -> SunPose? {
    switch s {
    case .launch: return SunPose(x: 0.50, y: 0.38, diameterPt: 200)
    case .menu: return SunPose(x: 0.50, y: 0.14, diameterPt: 96)
    case .settings: return SunPose(x: 0.86, y: 0.08, diameterPt: 56)
    case .practiceBriefing: return SunPose(x: 0.18, y: 0.12, diameterPt: 72)
    case .lobby: return SunPose(x: 0.82, y: 0.12, diameterPt: 72)
    case .cameraDenied: return SunPose(x: 0.50, y: 0.14, diameterPt: 96)
    case .countdown, .match, .results, .pause, .sync, .dead, .join, .safety: return nil
    }
}

/// Whether the skyline silhouette is drawn on a sky screen (GUI.md §4).
public func hasSkyline(_ s: Screen) -> Bool {
    switch s {
    case .launch, .menu, .practiceBriefing, .lobby, .cameraDenied: return true
    default: return false
    }
}
