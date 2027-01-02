import Core
import SwiftUI
import UIKit

/// The seven recordings of PLAN.md §19.5.
struct RecordingPreset: Equatable {
    let slug: String
    let title: String

    static let all: [RecordingPreset] = [
        RecordingPreset(slug: "drops_right", title: "50 THUMB DROPS · RIGHT"),
        RecordingPreset(slug: "drops_left", title: "50 THUMB DROPS · LEFT"),
        RecordingPreset(slug: "hold_cocked", title: "HOLD COCKED · NO DROPS"),
        RecordingPreset(slug: "other_gestures", title: "OTHER GESTURES"),
        RecordingPreset(slug: "drops_walking", title: "50 DROPS · WALKING"),
        RecordingPreset(slug: "drops_dim", title: "50 DROPS · DIM ROOM"),
        RecordingPreset(slug: "square_trace", title: "TRACE THE 1 M SQUARE"),
    ]
}

/// Writes one recording file off the main thread: the header on the first frame, then one
/// line per frame, flushed every 32 kB.
final class RecordingWriter: @unchecked Sendable {
    let url: URL
    private let queue = DispatchQueue(label: "outlawduels.recorder", qos: .utility)
    private let device: String
    private let viewAspect: Double
    private let label: String
    private let tracker: HandTrackerStatus
    private var handle: FileHandle?
    private var buffer = Data()
    private var wroteHeader = false
    private var lines = 0
    private var bytes = 0
    private var finished = false

    init?(url: URL, device: String, viewAspect: Double, label: String, tracker: HandTrackerStatus) {
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url)
        else { return nil }
        self.url = url
        self.handle = handle
        self.device = device
        self.viewAspect = viewAspect
        self.label = label
        self.tracker = tracker
    }

    func append(_ frame: RecordingFrame, camera: CameraInfo) {
        queue.async { [self] in
            guard !finished else { return }
            if !wroteHeader {
                let header = RecordingHeader(
                    camera: camera, device: device, viewAspect: viewAspect, label: label, app: BuildInfo.text,
                    os: ProcessInfo.processInfo.operatingSystemVersionString, tracker: tracker)
                write(header.jsonLine())
                wroteHeader = true
            }
            write(frame.jsonLine())
            lines += 1
        }
    }

    /// Flushes and closes the file. Returns the number of frame lines and the file size.
    func finish() async -> (lines: Int, bytes: Int) {
        await withCheckedContinuation { continuation in
            queue.async { [self] in
                if !finished {
                    finished = true
                    flush()
                    try? handle?.close()
                    handle = nil
                }
                continuation.resume(returning: (lines, bytes))
            }
        }
    }

    private func write(_ line: String) {
        buffer.append(contentsOf: Array(line.utf8))
        buffer.append(0x0A)
        if buffer.count >= 32_768 { flush() }
    }

    private func flush() {
        guard !buffer.isEmpty else { return }
        handle?.write(buffer)
        bytes += buffer.count
        buffer.removeAll(keepingCapacity: true)
    }
}

/// Which build this is, e.g. "0.0.1 (1) 4868b2b": version, build number and commit.
enum BuildInfo {
    static let commit = Bundle.main.infoDictionary?["ODCommit"] as? String ?? "?"
    static let text: String = {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        return "\(version) (\(info?["CFBundleVersion"] as? String ?? "?")) \(commit)"
    }()
}

/// Records hand-tracker frames to `Documents/telemetry/rec_<unixMs>_<slug>.jsonl`
/// (PLAN.md §1B.6): a lead-in, then `recDurationS` seconds, then the file goes to the dev
/// server if one is set. It always stays on the phone too, visible in the Files app.
@MainActor
final class RecorderModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case leadIn(secondsLeft: Int)
        case recording(seconds: Int)
        case finishing
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var presetIndex: Int
    /// One line about the last recording, e.g. "1,742 LINES · 29 HZ · SENT IN 1.4 S".
    @Published private(set) var status: String?

    var preset: RecordingPreset { RecordingPreset.all[presetIndex] }
    var isBusy: Bool { phase != .idle }

    private static let presetKey = "recorderPreset"
    private let pipeline: VisionPipeline
    private let dev: DevServerClient
    private let audio: AudioPlayer
    private let tuning: @MainActor () -> Tuning
    private var writer: RecordingWriter?
    private var task: Task<Void, Never>?
    private var startedAt = 0.0

    init(pipeline: VisionPipeline, dev: DevServerClient, audio: AudioPlayer, tuning: @escaping @MainActor () -> Tuning) {
        self.pipeline = pipeline
        self.dev = dev
        self.audio = audio
        self.tuning = tuning
        let saved = UserDefaults.standard.integer(forKey: Self.presetKey)
        presetIndex = RecordingPreset.all.indices.contains(saved) ? saved : 0
    }

    func nextPreset() {
        guard !isBusy else { return }
        presetIndex = (presetIndex + 1) % RecordingPreset.all.count
        UserDefaults.standard.set(presetIndex, forKey: Self.presetKey)
    }

    /// Starts the lead-in, then the recording.
    func start() {
        guard !isBusy else { return }
        status = nil
        let t = tuning()
        let leadIn = max(0, Int(t.recLeadInS.rounded()))
        let duration = max(1, t.recDurationS)
        let preset = preset
        let viewAspect = Double(pipeline.currentViewAspect())
        task = Task { [weak self] in
            guard let self else { return }
            for left in stride(from: leadIn, to: 0, by: -1) {
                self.phase = .leadIn(secondsLeft: left)
                self.audio.play(.countTick)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return self.reset() }
            }
            guard self.begin(preset: preset, viewAspect: viewAspect) else { return }
            self.audio.play(.cock)
            while !Task.isCancelled {
                let elapsed = ProcessInfo.processInfo.systemUptime - self.startedAt
                self.phase = .recording(seconds: Int(elapsed))
                if elapsed >= duration { break }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            await self.end(partial: Task.isCancelled)
        }
    }

    /// Stop now. A recording already running is kept, marked partial in the log.
    func stop() {
        guard isBusy else { return }
        if case .leadIn = phase {
            task?.cancel()
            reset()
            return
        }
        task?.cancel()
    }

    private func reset() {
        phase = .idle
        task = nil
    }

    private func begin(preset: RecordingPreset, viewAspect: Double) -> Bool {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("telemetry", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let unixMs = Int64(Date().timeIntervalSince1970 * 1000)
        let url = folder.appendingPathComponent("rec_\(unixMs)_\(preset.slug).jsonl")
        guard let writer = RecordingWriter(
            url: url, device: Device.model, viewAspect: viewAspect, label: preset.slug,
            tracker: pipeline.handTrackerStatus())
        else {
            status = "COULD NOT CREATE THE FILE"
            Log.message("recording_failed", url.lastPathComponent)
            reset()
            return false
        }
        self.writer = writer
        startedAt = ProcessInfo.processInfo.systemUptime
        pipeline.setRecordHandler { frame, camera in
            writer.append(frame, camera: camera)
        }
        phase = .recording(seconds: 0)
        Log.message("recording_started", url.lastPathComponent)
        return true
    }

    private func end(partial: Bool) async {
        pipeline.setRecordHandler(nil)
        phase = .finishing
        let seconds = ProcessInfo.processInfo.systemUptime - startedAt
        guard let writer else { return reset() }
        self.writer = nil
        let (lines, bytes) = await writer.finish()
        let rate = seconds > 0 ? Double(lines) / seconds : 0
        let name = writer.url.lastPathComponent
        Log.event("recording_saved", [
            "lines": Double(lines), "seconds": seconds, "hz": rate, "bytes": Double(bytes), "partial": partial ? 1 : 0,
        ])
        audio.play(.uiConfirm)

        var line = "\(lines) LINES · \(Int(rate.rounded())) HZ"
        if partial { line += " · STOPPED EARLY" }
        if dev.address.isEmpty {
            status = line + " · IN THE FILES APP"
        } else {
            status = line + " · SENDING…"
            let sendStart = ProcessInfo.processInfo.systemUptime
            let sent = await dev.uploadTelemetry(fileURL: writer.url, name: name)
            let sendSeconds = ProcessInfo.processInfo.systemUptime - sendStart
            Log.event("recording_upload", ["ok": sent ? 1 : 0, "seconds": sendSeconds])
            status = line + (sent ? String(format: " · SENT IN %.1f S", sendSeconds) : " · SEND FAILED, IN THE FILES APP")
        }
        reset()
    }
}
