import Foundation

/// How a match runs and ends (PLAN.md §10.2, §17 Phase 3). 0 = no such limit.
public struct MatchRules: Sendable, Equatable {
    /// Kills that win. 0 with a `killTargetPerMember` = that times the team size.
    public var killTarget = 0
    public var killTargetPerMember = 0
    public var timeLimitSec = 0.0
    public var countdownSec = 2.4
    public var syncTimeoutSec = 60.0
    public var teamEmptySec = 15.0
    /// The scoreboard after END. 0 = until the host taps Continue.
    public var scoreboardSec = 8.0

    /// No kill target and no clock.
    public init() {}

    public static func duel(tuning t: Tuning = Tuning()) -> MatchRules {
        var rules = MatchRules()
        rules.killTarget = t.duelKillTarget
        rules.timeLimitSec = t.duelTimeLimitS
        return rules
    }

    public static func teamDeathmatch(tuning t: Tuning = Tuning()) -> MatchRules {
        var rules = MatchRules()
        rules.killTargetPerMember = 5
        rules.timeLimitSec = t.tdmTimeLimitS
        return rules
    }

    public func killTarget(teamSize: Int) -> Int {
        killTarget > 0 ? killTarget : killTargetPerMember * max(1, teamSize)
    }
}

/// What the match depends on, counted by the host on every tick.
public struct MatchCensus: Sendable, Equatable {
    public struct Side: Sendable, Equatable {
        public var connected = 0
        /// Connected, with an accepted alignment (§6).
        public var synced = 0
        public var score = 0
        public init(connected: Int = 0, synced: Int = 0, score: Int = 0) {
            self.connected = connected
            self.synced = synced
            self.score = score
        }
    }
    public var red: Side
    public var blue: Side
    /// Connected players who voted for the 3-2-1 count.
    public var countVotes: Int

    public init(red: Side = Side(), blue: Side = Side(), countVotes: Int = 0) {
        self.red = red
        self.blue = blue
        self.countVotes = countVotes
    }

    public var bothTeamsConnected: Bool { red.connected >= 1 && blue.connected >= 1 }
    public var bothTeamsSynced: Bool { red.synced >= 1 && blue.synced >= 1 }
    public var everyoneSynced: Bool { red.synced == red.connected && blue.synced == blue.connected }
}

/// The match flow of PLAN.md §10.2, on the host. Pure: the host feeds it the time and a
/// census and carries out what a change of phase means. Times are host milliseconds.
public struct MatchStateMachine: Sendable, Equatable {
    public let rules: MatchRules
    public private(set) var phase = MatchPhase.lobby
    public private(set) var phaseStartMs: Int64
    public private(set) var useCount = false
    /// Resolved when the round starts; 0 = none.
    public private(set) var killTarget = 0
    public private(set) var winner = Team.none
    public private(set) var endReason = MatchEndReason.none
    private var emptySinceMs: Int64?

    public init(rules: MatchRules, atMs now: Int64) {
        self.rules = rules
        phaseStartMs = now
    }

    /// How long the phase lasts by its timer; 0 = no timer.
    public var phaseDurationMs: Int64 {
        let seconds = switch phase {
        case .countdown: rules.countdownSec
        case .live: rules.timeLimitSec
        case .end: rules.scoreboardSec
        case .sync: rules.syncTimeoutSec
        case .menu, .lobby, .standoff: 0.0
        }
        return Int64((max(0, seconds) * 1000).rounded())
    }

    /// LOBBY or END -> SYNC when the host taps Start: at least one connected player per team. The
    /// vote is counted here; a tie means no count.
    public mutating func start(_ census: MatchCensus, atMs now: Int64) -> Bool {
        guard phase == .lobby || phase == .end, census.bothTeamsConnected else { return false }
        useCount = census.countVotes * 2 > census.red.connected + census.blue.connected
        enter(.sync, atMs: now)
        return true
    }

    /// STANDOFF -> LIVE: the first accepted shot; the clock starts at the shot's own time.
    public mutating func firstShot(atMs shotMs: Int64) {
        if phase == .standoff { enter(.live, atMs: shotMs) }
    }

    /// END -> LOBBY when the host taps Continue.
    public mutating func leaveScoreboard(atMs now: Int64) {
        if phase == .end { enter(.lobby, atMs: now) }
    }

    /// | From | To | Condition |
    /// |---|---|---|
    /// | SYNC | COUNTDOWN / STANDOFF | everyone synced, or 60 s passed and each team has a synced player; by `useCount` |
    /// | SYNC | LOBBY | 60 s passed and a team has no synced player, or a team has no player at all |
    /// | COUNTDOWN | LIVE | 2.4 s passed |
    /// | COUNTDOWN, STANDOFF, LIVE | END | a team without a connected player for 15 s |
    /// | LIVE | END | a team reached the kill target, or the time limit passed |
    /// | END | LOBBY | 8 s passed |
    ///
    /// Returns true when the phase changed; at most one change a call.
    public mutating func update(_ census: MatchCensus, atMs now: Int64) -> Bool {
        let elapsed = now - phaseStartMs
        let timerDone = phaseDurationMs > 0 && elapsed >= phaseDurationMs

        switch phase {
        case .menu, .lobby:
            return false
        case .sync:
            guard census.bothTeamsConnected else {
                enter(.lobby, atMs: now)
                return true
            }
            if census.everyoneSynced || (timerDone && census.bothTeamsSynced) {
                let teamSize = max(census.red.synced, census.blue.synced)
                killTarget = rules.killTarget(teamSize: teamSize)
                enter(useCount ? .countdown : .standoff, atMs: now)
                return true
            }
            if timerDone {
                enter(.lobby, atMs: now)
                return true
            }
            return false
        case .countdown:
            if endIfTeamEmpty(census, now) { return true }
            guard timerDone || rules.countdownSec <= 0 else { return false }
            enter(.live, atMs: phaseStartMs + phaseDurationMs)
            return true
        case .standoff:
            return endIfTeamEmpty(census, now)
        case .live:
            if killTarget > 0, max(census.red.score, census.blue.score) >= killTarget {
                end(winner: leader(census), reason: .killTarget, atMs: now)
                return true
            }
            if timerDone {
                end(winner: leader(census), reason: .timeLimit, atMs: now)
                return true
            }
            return endIfTeamEmpty(census, now)
        case .end:
            guard timerDone else { return false }
            enter(.lobby, atMs: now)
            return true
        }
    }

    private func leader(_ census: MatchCensus) -> Team {
        if census.red.score == census.blue.score { return .none }
        return census.red.score > census.blue.score ? .red : .blue
    }

    private mutating func endIfTeamEmpty(_ census: MatchCensus, _ now: Int64) -> Bool {
        guard !census.bothTeamsConnected else {
            emptySinceMs = nil
            return false
        }
        let since = emptySinceMs ?? now
        emptySinceMs = since
        guard Double(now - since) >= rules.teamEmptySec * 1000 else { return false }
        let left: Team = census.red.connected > 0 ? .red : census.blue.connected > 0 ? .blue : .none
        end(winner: left, reason: .teamEmpty, atMs: now)
        return true
    }

    private mutating func end(winner: Team, reason: MatchEndReason, atMs now: Int64) {
        enter(.end, atMs: now)
        self.winner = winner
        endReason = reason
    }

    /// Any phase at once; for tests and debugging.
    mutating func force(_ phase: MatchPhase, atMs now: Int64) { enter(phase, atMs: now) }

    private mutating func enter(_ next: MatchPhase, atMs now: Int64) {
        phase = next
        phaseStartMs = now
        emptySinceMs = nil
        winner = .none
        endReason = .none
        if next == .lobby { killTarget = 0 }
    }
}
