import Foundation

// Every message of PLAN.md §12 and §1B.9. Byte counts are payload sizes, without the framing
// of `MessageCodec`. Raise `PROTOCOL_VERSION` on any change here.

public let PROTOCOL_VERSION: UInt16 = 2

public enum WeaponKind: UInt8, Sendable, CaseIterable { case fingerGun = 0, bow = 1 }
public enum Team: UInt8, Sendable, CaseIterable { case none = 0, red = 1, blue = 2 }
public enum LifeState: UInt8, Sendable, CaseIterable {
    case alive = 0, deadKillcam, respawning, protected, untracked, disconnected
}
/// `standoff` is appended so the other raw values keep their numbers (§10.2).
public enum MatchPhase: UInt8, Sendable, CaseIterable {
    case menu = 0, lobby, sync, countdown, live, end, standoff
}
public enum TrackingQuality: UInt8, Sendable, CaseIterable { case none = 0, limited = 1, normal = 2 }
public enum CameraFacing: UInt8, Sendable, CaseIterable { case rear = 0, front }

/// First byte of every message. `hello` and `joinReject` must keep their numbers in every
/// protocol version, or a version mismatch could not be reported.
/// Kept free: 15 (once planned as `SyncPoseMsg`), 16 `KillcamChunkMsg`.
public enum MsgType: UInt8, Sendable, CaseIterable {
    case hello = 1, welcome, joinReject, roster, devicePose, poseBatch, shot, hit
    case lifeState, matchState, clockPing, clockPong, killcamClipHeader, shotFx
    case lobbyVote = 17
}

public protocol WireMessage: Sendable, Equatable {
    static var msgType: MsgType { get }
    func write(to w: inout ByteWriter)
    init(from r: inout ByteReader) throws(CodecError)
}

// MARK: - Joining

/// client -> host, first message. 27 + n bytes: 2+4+16+4+1+n, n = UTF-8 bytes of `name`, <= 16.
public struct HelloMsg: WireMessage {
    public static let msgType = MsgType.hello
    public static let maxNameBytes = 16

    /// Must stay the first field in every version; see `peekVersion`.
    public var protocolVersion: UInt16
    /// From the join QR.
    public var matchId: UInt32
    public var playerGuid: UUID
    public var appBuild: UInt32
    public var name: String

    /// `name` is cut to 16 UTF-8 bytes at a character boundary.
    public init(protocolVersion: UInt16 = PROTOCOL_VERSION, matchId: UInt32, playerGuid: UUID, appBuild: UInt32, name: String) {
        self.protocolVersion = protocolVersion
        self.matchId = matchId
        self.playerGuid = playerGuid
        self.appBuild = appBuild
        self.name = name.limited(toUTF8Bytes: Self.maxNameBytes)
    }

    public func write(to w: inout ByteWriter) {
        w.write(protocolVersion)
        w.write(matchId)
        w.write(playerGuid)
        w.write(appBuild)
        w.write(name, maxBytes: Self.maxNameBytes)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        protocolVersion = try r.readUInt16()
        matchId = try r.readUInt32()
        playerGuid = try r.readUUID()
        appBuild = try r.readUInt32()
        name = try r.readString(maxBytes: Self.maxNameBytes)
    }

    /// The version of a hello whose other fields may have another version's layout.
    public static func peekVersion(payload: ArraySlice<UInt8>) -> UInt16? {
        var r = ByteReader(payload)
        return try? r.readUInt16()
    }
}

/// host -> client. 12 bytes: 1+1+1+1+4+4.
public struct WelcomeMsg: WireMessage {
    public static let msgType = MsgType.welcome

    public var playerId: UInt8
    public var team: Team
    public var colorIndex: UInt8
    public var phase: MatchPhase
    public var serverTimeMs: UInt32
    public var tuningRevision: UInt32

    public init(playerId: UInt8, team: Team, colorIndex: UInt8, phase: MatchPhase, serverTimeMs: UInt32, tuningRevision: UInt32) {
        self.playerId = playerId
        self.team = team
        self.colorIndex = colorIndex
        self.phase = phase
        self.serverTimeMs = serverTimeMs
        self.tuningRevision = tuningRevision
    }

    public func write(to w: inout ByteWriter) {
        w.write(playerId)
        w.write(team)
        w.write(colorIndex)
        w.write(phase)
        w.write(serverTimeMs)
        w.write(tuningRevision)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        playerId = try r.readPlayerId()
        team = try r.readEnum(Team.self)
        colorIndex = try r.readPlayerId()
        phase = try r.readEnum(MatchPhase.self)
        serverTimeMs = try r.readUInt32()
        tuningRevision = try r.readUInt32()
    }
}

public enum JoinRejectReason: UInt8, Sendable, CaseIterable {
    case versionMismatch = 1, wrongMatch = 2, full = 3, matchInProgress = 4
    /// To players already in: the host has ended the match (§10.7).
    case hostLeft = 5
}

/// host -> client, then the connection closes. 1 byte.
public struct JoinRejectMsg: WireMessage {
    public static let msgType = MsgType.joinReject
    public var reason: JoinRejectReason

    public init(reason: JoinRejectReason) { self.reason = reason }
    public func write(to w: inout ByteWriter) { w.write(reason) }
    public init(from r: inout ByteReader) throws(CodecError) { reason = try r.readEnum(JoinRejectReason.self) }
}

/// One player in `RosterMsg`. 9 + n bytes, n = UTF-8 bytes of `name`, <= 16.
public struct RosterEntry: Sendable, Equatable {
    public var playerId: UInt8
    public var team: Team
    public var colorIndex: UInt8
    public var lifeState: LifeState
    /// 0...100.
    public var hp: UInt8
    public var kills: UInt8
    public var deaths: UInt8
    public var weapon: WeaponKind
    public var name: String
    /// Votes for the 3-2-1 count (§10.2).
    public var wantsCount: Bool
    /// Has an accepted alignment (§10.7).
    public var isSynced: Bool
    public var isBot: Bool

    public init(playerId: UInt8, team: Team, colorIndex: UInt8, lifeState: LifeState, hp: UInt8, kills: UInt8, deaths: UInt8, weapon: WeaponKind, name: String, wantsCount: Bool = false, isSynced: Bool = false, isBot: Bool = false) {
        self.playerId = playerId
        self.team = team
        self.colorIndex = colorIndex
        self.lifeState = lifeState
        self.hp = hp
        self.kills = kills
        self.deaths = deaths
        self.weapon = weapon
        self.name = name.limited(toUTF8Bytes: HelloMsg.maxNameBytes)
        self.wantsCount = wantsCount
        self.isSynced = isSynced
        self.isBot = isBot
    }

    func write(to w: inout ByteWriter) {
        w.write(playerId)
        w.write(team)
        w.write(colorIndex)
        w.write(lifeState)
        w.write(hp)
        w.write(kills)
        w.write(deaths)
        w.write(weapon)
        w.write(UInt8((wantsCount ? 1 : 0) | (isSynced ? 2 : 0) | (isBot ? 4 : 0)))
        w.write(name, maxBytes: HelloMsg.maxNameBytes)
    }

    init(from r: inout ByteReader) throws(CodecError) {
        playerId = try r.readPlayerId()
        team = try r.readEnum(Team.self)
        colorIndex = try r.readPlayerId()
        lifeState = try r.readEnum(LifeState.self)
        hp = try r.readUInt8()
        guard hp <= 100 else { throw .invalidValue }
        kills = try r.readUInt8()
        deaths = try r.readUInt8()
        weapon = try r.readEnum(WeaponKind.self)
        let flags = try r.readUInt8()
        guard flags < 8 else { throw .invalidValue }
        wantsCount = flags & 1 != 0
        isSynced = flags & 2 != 0
        isBot = flags & 4 != 0
        name = try r.readString(maxBytes: HelloMsg.maxNameBytes)
    }
}

/// host -> all, on any change and every 1.0 s during LIVE. 1 + sum of (10 + n) bytes.
public struct RosterMsg: WireMessage {
    public static let msgType = MsgType.roster
    public static let maxPlayers = 10
    /// At most 10; more are not sent.
    public var players: [RosterEntry]

    public init(players: [RosterEntry]) { self.players = players }

    public func write(to w: inout ByteWriter) {
        let sent = players.prefix(Self.maxPlayers)
        w.write(UInt8(sent.count))
        for player in sent { player.write(to: &w) }
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        let count = Int(try r.readUInt8())
        guard count <= Self.maxPlayers else { throw .invalidValue }
        players = []
        for _ in 0..<count { players.append(try RosterEntry(from: &r)) }
    }
}

// MARK: - Poses

/// client -> host at 20 Hz. 28 bytes: 1+4+12+8+1+1+1.
public struct DevicePoseMsg: WireMessage {
    public static let msgType = MsgType.devicePose
    public static let byteCount = 28

    public var playerId: UInt8
    public var serverTimeMs: UInt32
    /// Shared frame, metres.
    public var position: Vec3
    /// Rotation, each component x 32767.
    public var qx: Int16, qy: Int16, qz: Int16, qw: Int16
    public var tracking: TrackingQuality
    public var weapon: WeaponKind
    /// Bit 0: aiming (gun COCKED or bow DRAWN). Bits 1–3: alignment epoch (§1B.9).
    public var flags: UInt8

    public init(playerId: UInt8, serverTimeMs: UInt32, pose: Pose, tracking: TrackingQuality, weapon: WeaponKind, isAiming: Bool, alignmentEpoch: UInt8) {
        func pack(_ v: Float) -> Int16 { v.isFinite ? Int16((min(max(v, -1), 1) * 32767).rounded()) : 0 }
        self.playerId = playerId
        self.serverTimeMs = serverTimeMs
        position = pose.position
        qx = pack(pose.rotation.x)
        qy = pack(pose.rotation.y)
        qz = pack(pose.rotation.z)
        qw = pack(pose.rotation.w)
        self.tracking = tracking
        self.weapon = weapon
        flags = (isAiming ? 1 : 0) | ((alignmentEpoch & 0b111) << 1)
    }

    public var rotation: Quat {
        Quat(x: Float(qx) / 32767, y: Float(qy) / 32767, z: Float(qz) / 32767, w: Float(qw) / 32767)
    }
    public var pose: Pose { Pose(position: position, rotation: rotation) }
    public var isAiming: Bool { flags & 1 != 0 }
    /// 0–7, +1 on each accepted sync, wrapping.
    public var alignmentEpoch: UInt8 { (flags >> 1) & 0b111 }

    public func write(to w: inout ByteWriter) {
        w.write(playerId)
        w.write(serverTimeMs)
        w.write(position)
        w.write(qx)
        w.write(qy)
        w.write(qz)
        w.write(qw)
        w.write(tracking)
        w.write(weapon)
        w.write(flags)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        playerId = try r.readPlayerId()
        serverTimeMs = try r.readUInt32()
        position = try r.readVec3()
        qx = try r.readInt16()
        qy = try r.readInt16()
        qz = try r.readInt16()
        qw = try r.readInt16()
        tracking = try r.readEnum(TrackingQuality.self)
        weapon = try r.readEnum(WeaponKind.self)
        flags = try r.readUInt8()
    }
}

/// host -> each client at 20 Hz. 4 + 28 per player. PLAN.md gives the 4 header bytes no
/// meaning; here they are a count and 3 zero bytes, so a cut-off batch is always noticed.
/// No time is needed there: every pose carries its own.
public struct PoseBatchMsg: WireMessage {
    public static let msgType = MsgType.poseBatch
    public static let maxPlayers = 10
    /// At most 10; more are not sent.
    public var poses: [DevicePoseMsg]

    public init(poses: [DevicePoseMsg]) { self.poses = poses }

    public func write(to w: inout ByteWriter) {
        let sent = poses.prefix(Self.maxPlayers)
        w.write(UInt8(sent.count))
        w.write(raw: [0, 0, 0])
        for pose in sent { pose.write(to: &w) }
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        let count = Int(try r.readUInt8())
        guard count <= Self.maxPlayers else { throw .invalidValue }
        guard try r.readBytes(3).allSatisfy({ $0 == 0 }) else { throw .invalidValue }
        poses = []
        for _ in 0..<count { poses.append(try DevicePoseMsg(from: &r)) }
    }
}

// MARK: - Shots and state

/// shooter -> host. 46 bytes: 2+1+1+4+12+12+4+1+4+4+1.
public struct ShotMsg: WireMessage {
    public static let msgType = MsgType.shot

    /// Per shooter, wraps.
    public var shotId: UInt16
    public var shooterId: UInt8
    public var weapon: WeaponKind
    /// Time of the lookback aim sample (gun) or of the impact (bow).
    public var serverTimeMs: UInt32
    /// Shared frame, metres.
    public var origin: Vec3
    /// Unit length.
    public var direction: Vec3
    /// 0...1; 1 for the gun.
    public var power: Float
    /// `noPlayer` = miss.
    public var claimedTargetId: UInt8
    /// Distance along the ray to the target (`t` of §8).
    public var rangeM: Float
    /// Closest approach to the sphere centre.
    public var missDistanceM: Float
    /// 0...255 = 0...1, the fraction of §8 condition 3.
    public var maskFraction: UInt8

    public init(shotId: UInt16, shooterId: UInt8, weapon: WeaponKind, serverTimeMs: UInt32, origin: Vec3, direction: Vec3, power: Float, claimedTargetId: UInt8, rangeM: Float, missDistanceM: Float, maskFraction: UInt8) {
        self.shotId = shotId
        self.shooterId = shooterId
        self.weapon = weapon
        self.serverTimeMs = serverTimeMs
        self.origin = origin
        self.direction = direction
        self.power = power
        self.claimedTargetId = claimedTargetId
        self.rangeM = rangeM
        self.missDistanceM = missDistanceM
        self.maskFraction = maskFraction
    }

    public func write(to w: inout ByteWriter) {
        w.write(shotId)
        w.write(shooterId)
        w.write(weapon)
        w.write(serverTimeMs)
        w.write(origin)
        w.write(direction)
        w.write(power)
        w.write(claimedTargetId)
        w.write(rangeM)
        w.write(missDistanceM)
        w.write(maskFraction)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        shotId = try r.readUInt16()
        shooterId = try r.readPlayerId()
        weapon = try r.readEnum(WeaponKind.self)
        serverTimeMs = try r.readUInt32()
        origin = try r.readVec3()
        direction = try r.readVec3()
        power = try r.readFloat()
        claimedTargetId = try r.readPlayerId(allowNone: true)
        rangeM = try r.readFloat()
        missDistanceM = try r.readFloat()
        maskFraction = try r.readUInt8()
    }
}

/// host -> all. 17 bytes: 2+1+1+1+1+1+4+6.
public struct HitMsg: WireMessage {
    public static let msgType = MsgType.hit

    public var shotId: UInt16
    public var shooterId: UInt8
    public var targetId: UInt8
    public var damage: UInt8
    public var targetHpAfter: UInt8
    public var killed: Bool
    public var serverTimeMs: UInt32
    /// Shared frame, metres; sent as 3 x Int16 centimetres.
    public var hitPoint: Vec3

    public init(shotId: UInt16, shooterId: UInt8, targetId: UInt8, damage: UInt8, targetHpAfter: UInt8, killed: Bool, serverTimeMs: UInt32, hitPoint: Vec3) {
        self.shotId = shotId
        self.shooterId = shooterId
        self.targetId = targetId
        self.damage = damage
        self.targetHpAfter = targetHpAfter
        self.killed = killed
        self.serverTimeMs = serverTimeMs
        self.hitPoint = hitPoint
    }

    public func write(to w: inout ByteWriter) {
        w.write(shotId)
        w.write(shooterId)
        w.write(targetId)
        w.write(damage)
        w.write(targetHpAfter)
        w.write(killed)
        w.write(serverTimeMs)
        w.writeCentimetres(hitPoint)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        shotId = try r.readUInt16()
        shooterId = try r.readPlayerId()
        targetId = try r.readPlayerId()
        damage = try r.readUInt8()
        targetHpAfter = try r.readUInt8()
        guard targetHpAfter <= 100 else { throw .invalidValue }
        killed = try r.readBool()
        serverTimeMs = try r.readUInt32()
        hitPoint = try r.readCentimetres()
    }
}

/// host -> all but the shooter, for every accepted shot: the tracer and the bang. 32 bytes:
/// 2+1+1+4+12+12. PLAN.md §10.1.
public struct ShotFxMsg: WireMessage {
    public static let msgType = MsgType.shotFx

    public var shotId: UInt16
    public var shooterId: UInt8
    public var weapon: WeaponKind
    public var serverTimeMs: UInt32
    /// Shared frame, metres.
    public var origin: Vec3
    /// Where the shot ended.
    public var end: Vec3

    public init(shotId: UInt16, shooterId: UInt8, weapon: WeaponKind, serverTimeMs: UInt32, origin: Vec3, end: Vec3) {
        self.shotId = shotId
        self.shooterId = shooterId
        self.weapon = weapon
        self.serverTimeMs = serverTimeMs
        self.origin = origin
        self.end = end
    }

    public func write(to w: inout ByteWriter) {
        w.write(shotId)
        w.write(shooterId)
        w.write(weapon)
        w.write(serverTimeMs)
        w.write(origin)
        w.write(end)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        shotId = try r.readUInt16()
        shooterId = try r.readPlayerId()
        weapon = try r.readEnum(WeaponKind.self)
        serverTimeMs = try r.readUInt32()
        origin = try r.readVec3()
        end = try r.readVec3()
    }
}

/// host -> all, on each change of a player's life state (§10.3). 12 bytes: 1+1+1+1+4+4.
/// PLAN.md §10.1 gives only the size; the fields are chosen here.
public struct LifeStateMsg: WireMessage {
    public static let msgType = MsgType.lifeState

    public var playerId: UInt8
    public var state: LifeState
    public var hp: UInt8
    /// Who killed the player when `state` is `deadKillcam`, else `noPlayer`.
    public var killerId: UInt8
    /// When the state began.
    public var serverTimeMs: UInt32
    /// How long the state lasts by its timer (§10.3); 0 = no timer.
    public var durationMs: UInt32

    public init(playerId: UInt8, state: LifeState, hp: UInt8, killerId: UInt8 = noPlayer, serverTimeMs: UInt32, durationMs: UInt32 = 0) {
        self.playerId = playerId
        self.state = state
        self.hp = hp
        self.killerId = killerId
        self.serverTimeMs = serverTimeMs
        self.durationMs = durationMs
    }

    public func write(to w: inout ByteWriter) {
        w.write(playerId)
        w.write(state)
        w.write(hp)
        w.write(killerId)
        w.write(serverTimeMs)
        w.write(durationMs)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        playerId = try r.readPlayerId()
        state = try r.readEnum(LifeState.self)
        hp = try r.readUInt8()
        guard hp <= 100 else { throw .invalidValue }
        killerId = try r.readPlayerId(allowNone: true)
        serverTimeMs = try r.readUInt32()
        durationMs = try r.readUInt32()
    }
}

/// Why a match ended (§10.2, §10.4). `hostLost` is set by a client for itself, never sent.
public enum MatchEndReason: UInt8, Sendable, CaseIterable {
    case none = 0, killTarget, timeLimit, teamEmpty, hostLost
}

/// host -> all, on each change and every 1 s. 25 bytes: 1+4+4+4+4+2+2+1+1+1+1.
/// PLAN.md §10.1 gives only the size and the flags byte; the other fields are chosen here.
public struct MatchStateMsg: WireMessage {
    public static let msgType = MsgType.matchState

    public var phase: MatchPhase
    public var matchId: UInt32
    public var serverTimeMs: UInt32
    /// When `phase` began. In LIVE opened by a standoff: the time of the first shot (§10.2).
    public var phaseStartMs: UInt32
    /// How long the phase lasts by its timer; 0 = no timer.
    public var phaseDurationMs: UInt32
    public var scoreRed: UInt16
    public var scoreBlue: UInt16
    public var killTarget: UInt8
    /// `.none` until END, and for a draw.
    public var winner: Team
    public var endReason: MatchEndReason
    /// Bit 0: `useCount` (§10.2). Bit 1: `freeFrame` (§10.7). The other bits are 0.
    public var flags: UInt8

    public init(phase: MatchPhase, matchId: UInt32, serverTimeMs: UInt32, phaseStartMs: UInt32, phaseDurationMs: UInt32 = 0, scoreRed: UInt16 = 0, scoreBlue: UInt16 = 0, killTarget: UInt8 = 0, winner: Team = .none, endReason: MatchEndReason = .none, useCount: Bool = false, freeFrame: Bool = false) {
        self.phase = phase
        self.matchId = matchId
        self.serverTimeMs = serverTimeMs
        self.phaseStartMs = phaseStartMs
        self.phaseDurationMs = phaseDurationMs
        self.scoreRed = scoreRed
        self.scoreBlue = scoreBlue
        self.killTarget = killTarget
        self.winner = winner
        self.endReason = endReason
        flags = (useCount ? 1 : 0) | (freeFrame ? 2 : 0)
    }

    public var useCount: Bool { flags & 1 != 0 }
    /// The host has no marker: every phone's own AR frame is the shared one.
    public var freeFrame: Bool { flags & 2 != 0 }

    public func write(to w: inout ByteWriter) {
        w.write(phase)
        w.write(matchId)
        w.write(serverTimeMs)
        w.write(phaseStartMs)
        w.write(phaseDurationMs)
        w.write(scoreRed)
        w.write(scoreBlue)
        w.write(killTarget)
        w.write(winner)
        w.write(endReason)
        w.write(flags)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        phase = try r.readEnum(MatchPhase.self)
        matchId = try r.readUInt32()
        serverTimeMs = try r.readUInt32()
        phaseStartMs = try r.readUInt32()
        phaseDurationMs = try r.readUInt32()
        scoreRed = try r.readUInt16()
        scoreBlue = try r.readUInt16()
        killTarget = try r.readUInt8()
        winner = try r.readEnum(Team.self)
        endReason = try r.readEnum(MatchEndReason.self)
        flags = try r.readUInt8()
    }
}

/// client -> host in the lobby. 2 bytes: 1+1.
public struct LobbyVoteMsg: WireMessage {
    public static let msgType = MsgType.lobbyVote
    public var playerId: UInt8
    /// For the 3-2-1 count (§10.2).
    public var wantsCount: Bool

    public init(playerId: UInt8, wantsCount: Bool) {
        self.playerId = playerId
        self.wantsCount = wantsCount
    }

    public func write(to w: inout ByteWriter) {
        w.write(playerId)
        w.write(wantsCount)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        playerId = try r.readPlayerId()
        wantsCount = try r.readBool()
    }
}

// MARK: - Clock (§5)

/// client -> host. 9 bytes: 1+8.
public struct ClockPingMsg: WireMessage {
    public static let msgType = MsgType.clockPing
    public var playerId: UInt8
    /// Client uptime, seconds.
    public var t0: Double

    public init(playerId: UInt8, t0: Double) {
        self.playerId = playerId
        self.t0 = t0
    }

    public func write(to w: inout ByteWriter) {
        w.write(playerId)
        w.write(t0)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        playerId = try r.readPlayerId()
        t0 = try r.readDouble()
    }
}

/// host -> client. 16 bytes: 8+8.
public struct ClockPongMsg: WireMessage {
    public static let msgType = MsgType.clockPong
    /// Copied from the ping.
    public var t0: Double
    /// Host uptime, seconds.
    public var serverTimeSec: Double

    public init(t0: Double, serverTimeSec: Double) {
        self.t0 = t0
        self.serverTimeSec = serverTimeSec
    }

    public func write(to w: inout ByteWriter) {
        w.write(t0)
        w.write(serverTimeSec)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        t0 = try r.readDouble()
        serverTimeSec = try r.readDouble()
    }
}

// MARK: - Killcam (Phase 5; the shape only)

/// Precedes the chunks of a clip. 22 bytes: 2+1+1+2+2+2+1+1+4+4+2.
public struct KillcamClipHeader: WireMessage {
    public static let msgType = MsgType.killcamClipHeader

    public var clipId: UInt16
    /// Whose point of view.
    public var ownerId: UInt8
    public var victimId: UInt8
    public var shotId: UInt16
    public var widthPx: UInt16, heightPx: UInt16
    public var fps: UInt8
    public var frameCount: UInt8
    /// Time of the last frame.
    public var endServerTimeMs: UInt32
    public var totalBytes: UInt32
    public var chunkCount: UInt16

    public init(clipId: UInt16, ownerId: UInt8, victimId: UInt8, shotId: UInt16, widthPx: UInt16, heightPx: UInt16, fps: UInt8, frameCount: UInt8, endServerTimeMs: UInt32, totalBytes: UInt32, chunkCount: UInt16) {
        self.clipId = clipId
        self.ownerId = ownerId
        self.victimId = victimId
        self.shotId = shotId
        self.widthPx = widthPx
        self.heightPx = heightPx
        self.fps = fps
        self.frameCount = frameCount
        self.endServerTimeMs = endServerTimeMs
        self.totalBytes = totalBytes
        self.chunkCount = chunkCount
    }

    public func write(to w: inout ByteWriter) {
        w.write(clipId)
        w.write(ownerId)
        w.write(victimId)
        w.write(shotId)
        w.write(widthPx)
        w.write(heightPx)
        w.write(fps)
        w.write(frameCount)
        w.write(endServerTimeMs)
        w.write(totalBytes)
        w.write(chunkCount)
    }

    public init(from r: inout ByteReader) throws(CodecError) {
        clipId = try r.readUInt16()
        ownerId = try r.readPlayerId()
        victimId = try r.readPlayerId()
        shotId = try r.readUInt16()
        widthPx = try r.readUInt16()
        heightPx = try r.readUInt16()
        fps = try r.readUInt8()
        frameCount = try r.readUInt8()
        endServerTimeMs = try r.readUInt32()
        totalBytes = try r.readUInt32()
        chunkCount = try r.readUInt16()
    }
}
