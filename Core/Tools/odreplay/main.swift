// Plays recordings from the phone (PLAN.md §1B.6) through the gun trigger on the laptop
// and prints what it detects, for the Phase 1 detection criteria and threshold tuning.
//
//   swift run --package-path Core odreplay build/device
//   swift run --package-path Core odreplay build/device/rec_1764100000000_drops_right.jsonl
//   swift run --package-path Core odreplay --tuning tools/tuning.json build/device
//   swift run --package-path Core odreplay --times build/device     (also print shot times)
//
// A directory argument means every rec_*.jsonl in it. With no file argument, build/device.

import Core
import Foundation

var paths: [String] = []
var tuningPath: String?
var showTimes = false
var arguments = Array(CommandLine.arguments.dropFirst())
while !arguments.isEmpty {
    let argument = arguments.removeFirst()
    switch argument {
    case "--tuning":
        guard !arguments.isEmpty else {
            print("--tuning needs a file")
            exit(2)
        }
        tuningPath = arguments.removeFirst()
    case "--times":
        showTimes = true
    case "-h", "--help":
        print("usage: odreplay [--tuning tuning.json] [--times] [file-or-directory ...]")
        exit(0)
    default:
        paths.append(argument)
    }
}
if paths.isEmpty { paths = ["build/device"] }

var store = TuningStore()
if let tuningPath {
    guard let data = FileManager.default.contents(atPath: tuningPath) else {
        print("cannot read \(tuningPath)")
        exit(2)
    }
    let result = store.apply(json: data)
    guard result.applied else {
        print("tuning file rejected: \(result.error ?? "?")")
        exit(2)
    }
    if !result.unknownKeys.isEmpty { print("unknown tuning keys: \(result.unknownKeys.joined(separator: ", "))") }
}
let tuning = store.current

var files: [String] = []
for path in paths {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
        print("not found: \(path)")
        continue
    }
    if isDirectory.boolValue {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
        files += names.filter { $0.hasPrefix("rec_") && $0.hasSuffix(".jsonl") }.sorted()
            .map { (path as NSString).appendingPathComponent($0) }
    } else {
        files.append(path)
    }
}
guard !files.isEmpty else {
    print("no recordings found")
    exit(1)
}

func pad(_ text: String, _ width: Int) -> String {
    text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
}

print(pad("recording", 44) + pad("label", 16) + "lines  bad    sec    Hz  hand%  shots  cocks  lost")
var failed = false
for file in files {
    guard let data = FileManager.default.contents(atPath: file), let text = String(data: data, encoding: .utf8) else {
        print(pad((file as NSString).lastPathComponent, 44) + "unreadable")
        failed = true
        continue
    }
    do {
        let recording = try HandReplayReader.parse(text)
        // Vision-only recordings get Vision's thresholds, as in the app (AIM_AND_VISUALS.md §3.2 #7).
        let flat = !recording.frames.contains { $0.mp != nil }
        let config = GunTriggerConfig(tuning: tuning, flat: flat)
        let s = HandReplay.run(recording, config: config, minConfidence: Float(tuning.handJointMinConf))
        let handPercent = s.frames > 0 ? 100 * Double(s.handFrames) / Double(s.frames) : 0
        let row = pad((file as NSString).lastPathComponent, 44) + pad(recording.header.label ?? "-", 16)
            + String(format: "%5d %4d %6.1f %5.1f %6.1f %6d %6d %5d",
                     s.lines, s.badLines, s.durationSec, s.rateHz, handPercent, s.shots, s.cocks, s.losts)
        print(row)
        let vision = recording.frames.filter { $0.vis != nil }.count
        let mediaPipe = recording.frames.filter { $0.mp != nil }.count
        print("    app \(recording.header.app ?? "?"), tracker \(recording.header.hand ?? "not recorded")"
            + ", frames: MediaPipe \(mediaPipe), Vision \(vision)"
            + (recording.header.handProblem.map { ", problem: \($0)" } ?? ""))
        if showTimes, !s.shotTimesSec.isEmpty {
            print("    shots at " + s.shotTimesSec.map { String(format: "%.2f", $0) }.joined(separator: " "))
        }
        if s.badLines > 0 { failed = true }
    } catch {
        print(pad((file as NSString).lastPathComponent, 44) + "not a recording: \(error)")
        failed = true
    }
}
exit(failed ? 1 : 0)
