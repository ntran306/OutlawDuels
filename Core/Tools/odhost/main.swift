// Hosts a duel against a bot on the laptop, for a phone on the same Wi-Fi (PLAN.md §10.7).
// It is also the way to test the network with one iPhone.
//
//   swift run --package-path Core odhost 192.168.1.20      this laptop's Wi-Fi address
//   python tools/bot_host.py                               finds the address and shows the QR
//
//   --port 7777      UDP port; TCP is the next one
//   --match 42       match number; random without it
//   --skill 0.5      0 easy ... 1 hard, where the bot starts
//   --play <code>    instead: join that code as a player without a phone, for a test
//   --seconds 60     stop after that long
import Core
import CoreSockets
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func say(_ text: String) {
    print(String(format: "%8.2f  ", ProcessInfo.processInfo.systemUptime) + text)
    fflush(nil)
}

var options: [String: String] = [:]
var address: String?
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    if argument.hasPrefix("--") {
        guard !arguments.isEmpty else { fail("\(argument) needs a value.") }
        options[String(argument.dropFirst(2))] = arguments.removeFirst()
    } else {
        address = argument
    }
}

let time = SystemTime()
let tuning = Tuning()
let endSec = options["seconds"].flatMap(Double.init).map { time.nowSec + $0 } ?? .infinity

/// 125 times a second.
@MainActor func run(_ tick: () -> Bool) {
    while time.nowSec < endSec {
        if !tick() { return }
        Thread.sleep(forTimeInterval: 0.008)
    }
}

if let text = options["play"] {
    let parts = text.split(separator: "|").map(String.init)
    guard parts.count == 4, parts[0] == JoinCode.formatVersion, let ip = IPv4(parts[1]),
          let port = UInt16(parts[2]), let match = UInt32(parts[3])
    else { fail("Not a join code: \(text)") }
    let session = MatchSession(
        joiningOver: SocketTransport(joining: ip, port: port), matchId: match, playerGuid: UUID(), name: "HEADLESS",
        time: time, tuning: tuning)
    session.onEvent = { event in
        switch event {
        case .joined, .rejected, .closed, .unreachable, .reconnecting, .phase: say("\(event)")
        default: break
        }
    }
    let eye = Pose(position: Vec3(0, 1.4, 0), rotation: .identity)
    var nextShot = 0.0
    run {
        session.tick(pose: eye, tracking: .normal, isAiming: false)
        let now = time.nowSec
        // Aims at where the bot is on its own screen, five times a second.
        if now >= nextShot, let there = session.opponentPose, session.me.mayShoot {
            nextShot = now + 0.2
            _ = session.shoot(Ray(origin: eye.position, direction: session.me.config.headCentre(there) - eye.position), atUptimeSec: now)
        }
        if let result = session.result {
            say("RESULT \(session.myKills) : \(session.opponentKills)  won \(result.won)  shots \(session.shots) hits \(session.hits)")
            session.leave()
            return false
        }
        return !session.me.isClosed
    }
    exit(session.result == nil ? 1 : 0)
}

guard let address, let ip = IPv4(address) else {
    fail("Give this laptop's Wi-Fi address, e.g. odhost 192.168.1.20, or run: python tools/bot_host.py")
}
let port = options["port"].flatMap(UInt16.init) ?? JoinCode.defaultPort
let matchId = options["match"].flatMap(UInt32.init) ?? JoinCode.randomMatchId()
do {
    let network = try SocketTransport(hostingOn: port)
    let server = BotServer(
        network: network, matchId: matchId, skill: options["skill"].flatMap(Double.init), time: time, tuning: tuning,
        seed: UInt64.random(in: 1...UInt64.max))
    server.onLog = say
    print("OD1|\(ip)|\(port)|\(matchId)")
    say("waiting for a phone; Ctrl+C stops")
    run {
        server.tick()
        return true
    }
} catch {
    fail("Cannot listen on UDP \(port) and TCP \(port + 1): \(error). Is another odhost running?")
}
