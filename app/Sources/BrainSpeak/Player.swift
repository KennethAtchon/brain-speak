import AVFoundation
import Foundation

/// Plays what the engine hands over (requests/<id>.json) and what the user replays, one at a time.
/// It reports to playback.json so the engine knows when an utterance finished. A pause belongs to the one
/// utterance the user paused (control.json names it), whether the app or afplay is playing it, so it never
/// holds the next update: a new one plays, and the paused one is kept as skipped to hear later.
/// An update handed over while something is already playing, while the user is answering by voice, or
/// while an app is using the microphone (when holdForMic is on), waits its turn and plays after; only a mute
/// silences. An approval request, or the answer to the user's voice reply, ends a replay, since the agent is
/// stuck, or the user is waiting, until it is heard. Nothing starts within settleSeconds of the user talking
/// (another app stopped recording, or a voice reply ended), so an update never cuts in as they finish.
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
    @Published var micInUse = false { didSet { if oldValue && !micInUse { userSpoke() } } }
    @Published private(set) var queued: [Utterance] = []
    static let settleSeconds = 5.0
    private var quietSince = Date.distantPast
    private var stalledTicks = 0
    var holdForMic = true
    /// The user is answering an update by voice (Conversation).
    var listening = false
    /// Called when an update the engine handed over plays to its end (not a replay, not stopped).
    var liveUpdateFinished: ((Utterance) -> Void)?
    var speed = 1.0 { didSet { if speed != oldValue { audio?.rate = Float(speed) } } }
    private var audio: AVAudioPlayer?
    private var lastReport = Date.distantPast
    private var currentIsLive = false

    var isActive: Bool { status == .playing || status == .paused }
    var holding: Bool { (holdForMic && micInUse) || Date().timeIntervalSince(quietSince) < Self.settleSeconds }

    /// The user just stopped talking: updates wait settleSeconds before one starts.
    func userSpoke() { quietSince = Date() }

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

    /// Pause or resume the update playing now, in the app or in afplay; the pause names it alone.
    func togglePause() {
        guard let target = playingId else { return }
        Files.write(["paused": !Self.pausedFor(target), "id": target], Files.control)
        tick()
    }

    /// Whether the user paused this utterance. A pause without an id, or naming another update, pauses nothing.
    static func pausedFor(_ id: String?) -> Bool {
        let control = Files.read(Files.control)
        return id != nil && control["paused"] as? Bool == true && control["id"] as? String == id
    }

    /// The update being played: the app's own, else the one afplay reports.
    private var playingId: String? {
        isActive ? current?.id : Files.read(Files.root.appendingPathComponent("playback.json"))["id"] as? String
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
        let wanted = Self.pausedFor(playingId)
        if wanted != paused { paused = wanted }
        if let audio, let item = current {
            if paused && status == .playing { audio.pause(); status = .paused; report(item, .paused) }
            if !paused && status == .paused { audio.play(); status = .playing; report(item, .playing) }
            if isActive { position = audio.currentTime }
            if isActive, let session = item.sessionId, Files.read(Files.sessionFile(session))["quiet"] as? Bool == true {
                stop()  // muted mid-sentence
            }
            // An output device change (headphones switching, unplugged) can stop the audio without the finished
            // callback; left "playing", every later update would wait behind it until the app was killed.
            stalledTicks = status == .playing && !audio.isPlaying ? stalledTicks + 1 : 0
            if stalledTicks >= 15 {
                NSLog("Brain Speak: playback of %@ stopped by itself; moving on", item.id)
                ended(item, naturally: false)
            }
        }
        takeRequest()
        if let item = current, isActive, Date().timeIntervalSince(lastReport) > 0.5 { report(item, status) }
    }

    func heartbeat() {
        Files.write(["pid": Int(ProcessInfo.processInfo.processIdentifier), "at": Date().timeIntervalSince1970], Files.root.appendingPathComponent("app.json"))
    }

    private func start(_ item: Utterance, live: Bool) {
        if let previous = current, isActive {
            report(previous, .stopped)
            // A paused update cut off by a newer one is kept for later, unheard.
            if status == .paused { History.mark([previous.id], ["skipped": "paused", "heard_at": NSNull()]) }
        }
        if Files.read(Files.control)["paused"] as? Bool == true { Files.write(["paused": false], Files.control) }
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
            paused = false
            guard player.play() else { throw CocoaError(.featureUnsupported) }
            status = .playing
            History.markHeard([item])
            report(item, status)
        } catch {
            NSLog("Brain Speak: cannot play %@: %@", item.wav.path, error.localizedDescription)
            status = .finished
            report(item, .finished)
        }
    }

    private func takeRequest() {
        let folder = Files.root.appendingPathComponent("requests")
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let file = files.first else { return }
        guard let item = Utterance(Files.read(file)) else { try? FileManager.default.removeItem(at: file); return }
        // Nothing is dropped here: the update waits in requests/ (the engine waits with it) while the user answers
        // by voice, another update plays, or Hold for mic is on and an app is recording. Only a mute silences a tab.
        let urgent = (item.kind == "approval" || item.kind == "answer") && isActive && !currentIsLive
        if listening || (status == .playing && !urgent) || holding { return }
        // Deleting the request claims it; when that fails the engine took it back (the user prompted another tab).
        guard (try? FileManager.default.removeItem(at: file)) != nil else { return }
        queued = []
        start(item, live: true)
    }

    private func report(_ item: Utterance, _ status: Status) {
        lastReport = Date()
        Files.write(["id": item.id, "session_id": item.sessionId as Any, "status": status.rawValue, "player": "app",
                     "position": position, "duration": duration, "updated_at": Date().timeIntervalSince1970],
                    Files.root.appendingPathComponent("playback.json"))
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard player === self.audio, let item = self.current, self.status == .playing else { return }
            self.ended(item, naturally: flag)
        }
    }

    /// The update reached its end (or its audio stopped by itself): report it, then play the next queued one.
    private func ended(_ item: Utterance, naturally: Bool) {
        stalledTicks = 0
        status = .finished
        position = duration
        report(item, .finished)
        if !queued.isEmpty { return start(queued.removeFirst(), live: false) }
        if currentIsLive && naturally { liveUpdateFinished?(item) }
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
