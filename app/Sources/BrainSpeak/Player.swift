import AVFoundation
import Foundation

/// Plays what the engine hands over (requests/<id>.json) and what the user replays, one at a time.
/// It reports to playback.json so the engine knows when an utterance finished, and honours the shared
/// pause flag in control.json so pause means the same thing whether the app or afplay is playing.
/// An update handed over while something is already playing, while the user is answering by voice, or
/// while an app is using the microphone (when holdForMic is on), is not played over it: it is marked
/// skipped for the user to hear later. An approval request, or the answer to the user's voice reply, is the
/// exception: it ends a replay, since the agent is stuck, or the user is waiting, until it is heard.
@MainActor
final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    enum Status: String { case idle, playing, paused, finished, stopped }

    @Published var current: Utterance?
    @Published var status: Status = .idle
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var bars: [Float] = []
    @Published var startedAt = Date()
    @Published private(set) var paused = false
    @Published var micInUse = false
    @Published private(set) var queued: [Utterance] = []
    var holdForMic = true
    /// The user is answering an update by voice (Conversation).
    var listening = false
    /// Called when an update the engine handed over plays to its end (not a replay, not stopped).
    var liveUpdateFinished: ((Utterance) -> Void)?
    var speed = 1.0 { didSet { audio?.rate = Float(speed) } }
    private var audio: AVAudioPlayer?
    private var lastReport = Date.distantPast
    private var currentIsLive = false

    var isActive: Bool { status == .playing || status == .paused }
    var holding: Bool { holdForMic && micInUse }

    /// Play one update now, ending whatever was playing and any catch-up queue.
    func play(_ item: Utterance) {
        queued = []
        start(item, live: false)
    }

    /// Play updates one after another (catching up on skipped ones, oldest first).
    func playAll(_ items: [Utterance]) {
        guard let first = items.first else { return }
        queued = Array(items.dropFirst())
        start(first, live: false)
    }

    func togglePause() {
        Files.write(["paused": !(Files.read(Files.control)["paused"] as? Bool ?? false)], Files.control)
        tick()
    }

    func stop() {
        queued = []
        guard let item = current, isActive else { return }
        audio?.stop()
        status = .stopped
        report(item, .stopped)
    }

    func skipBack(_ seconds: Double = 10) { seek(to: max(0, position - seconds)) }

    func seek(to time: Double) {
        guard let audio else { return }
        audio.currentTime = min(max(0, time), audio.duration)
        position = audio.currentTime
    }

    /// Called ten times a second: take requests, follow the shared pause flag, report progress.
    func tick() {
        let wanted = Files.read(Files.control)["paused"] as? Bool ?? false
        if wanted != paused { paused = wanted }
        if let audio, let item = current {
            if paused && status == .playing { audio.pause(); status = .paused; report(item, .paused) }
            if !paused && status == .paused { audio.play(); status = .playing; report(item, .playing) }
            if isActive { position = audio.currentTime }
            if isActive, let session = item.sessionId, Files.read(Files.sessionFile(session))["quiet"] as? Bool == true {
                stop()  // muted mid-sentence
            }
        }
        takeRequest()
        if let item = current, isActive, Date().timeIntervalSince(lastReport) > 0.5 { report(item, status) }
    }

    func heartbeat() {
        Files.write(["pid": Int(ProcessInfo.processInfo.processIdentifier), "at": Date().timeIntervalSince1970], Files.root.appendingPathComponent("app.json"))
    }

    private func start(_ item: Utterance, live: Bool) {
        if let previous = current, isActive { report(previous, .stopped) }
        currentIsLive = live
        audio?.stop()
        do {
            let player = try AVAudioPlayer(contentsOf: item.wav)
            player.delegate = self
            player.enableRate = true
            player.rate = Float(speed)
            player.prepareToPlay()
            audio = player
            current = item
            startedAt = Date()
            duration = player.duration
            position = 0
            bars = Waveform.bars(item.wav, count: 64)
            if paused { status = .paused } else { player.play(); status = .playing }
            History.markHeard([item])
            report(item, status)
        } catch {
            NSLog("Brain Speak: cannot play %@: %@", item.wav.path, error.localizedDescription)
            report(item, .finished)
        }
    }

    private func takeRequest() {
        let folder = Files.root.appendingPathComponent("requests")
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let file = files.first else { return }
        let json = Files.read(file)
        try? FileManager.default.removeItem(at: file)
        guard let item = Utterance(json) else { return }
        let urgent = (item.kind == "approval" || item.kind == "answer") && isActive && !currentIsLive
        let reason = listening ? "busy" : (isActive && !urgent) ? "busy" : (holding ? "microphone" : nil)
        guard let reason else {
            queued = []
            return start(item, live: true)
        }
        History.mark([item.id], ["skipped": reason])  // the engine sees this and stops waiting
        if !queued.isEmpty, let saved = History.load().first(where: { $0.id == item.id }) { queued.append(saved) }
    }

    private func report(_ item: Utterance, _ status: Status) {
        lastReport = Date()
        Files.write(["id": item.id, "session_id": item.sessionId as Any, "status": status.rawValue, "player": "app",
                     "position": position, "duration": duration, "updated_at": Date().timeIntervalSince1970],
                    Files.root.appendingPathComponent("playback.json"))
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === self.audio, let item = self.current else { return }
            self.status = .finished
            self.position = self.duration
            self.report(item, .finished)
            if !self.queued.isEmpty { return self.start(self.queued.removeFirst(), live: false) }
            if self.currentIsLive && flag { self.liveUpdateFinished?(item) }
        }
    }
}

enum Waveform {
    @MainActor private static var cache: [URL: [Float]] = [:]

    /// Peak level per bar, 0...1, read from the WAV the engine wrote (cached per file).
    @MainActor static func bars(_ url: URL, count: Int) -> [Float] {
        if let cached = cache[url] { return cached }
        let result = read(url, count: count)
        if cache.count > 32 { cache.removeAll() }
        cache[url] = result
        return result
    }

    private static func read(_ url: URL, count: Int) -> [Float] {
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil, let samples = buffer.floatChannelData?[0] else { return [] }
        let frames = Int(buffer.frameLength)
        guard frames > count else { return [] }
        let step = frames / count
        var peaks = (0..<count).map { bar -> Float in
            var peak: Float = 0
            for index in stride(from: bar * step, to: min(frames, (bar + 1) * step), by: 4) { peak = max(peak, abs(samples[index])) }
            return peak
        }
        let loudest = max(peaks.max() ?? 1, 0.0001)
        peaks = peaks.map { max(0.08, sqrt($0 / loudest)) }
        return peaks
    }
}
