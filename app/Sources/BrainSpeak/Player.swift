import AVFoundation
import Foundation

/// Plays what the engine hands over (requests/<id>.json) and what the user replays, one at a time.
/// It reports to playback.json so the engine knows when an utterance finished, and honours the shared
/// pause flag in control.json so pause means the same thing whether the app or afplay is playing.
@MainActor
final class Player: NSObject, ObservableObject, AVAudioPlayerDelegate {
    enum Status: String { case idle, playing, paused, finished, stopped }

    @Published var current: Utterance?
    @Published var status: Status = .idle
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published var bars: [Float] = []
    @Published var startedAt = Date()
    var speed = 1.0 { didSet { audio?.rate = Float(speed) } }
    private var audio: AVAudioPlayer?
    private var lastReport = Date.distantPast
    private var wantedPaused = false

    var isActive: Bool { status == .playing || status == .paused }

    func play(_ item: Utterance) {
        if let previous = current, isActive { report(previous, .stopped) }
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
            if wantedPaused { status = .paused } else { player.play(); status = .playing }
            report(item, status)
        } catch {
            NSLog("Brain Speak: cannot play %@: %@", item.wav.path, error.localizedDescription)
            report(item, .finished)
        }
    }

    func togglePause() {
        let control = Files.root.appendingPathComponent("control.json")
        Files.write(["paused": !(Files.read(control)["paused"] as? Bool ?? false)], control)
        tick()
    }

    func stop() {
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
        wantedPaused = Files.read(Files.root.appendingPathComponent("control.json"))["paused"] as? Bool ?? false
        if let audio, let item = current {
            if wantedPaused && status == .playing { audio.pause(); status = .paused; report(item, .paused) }
            if !wantedPaused && status == .paused { audio.play(); status = .playing; report(item, .playing) }
            if isActive { position = audio.currentTime }
            if isActive, let session = item.sessionId, Files.read(Files.sessionFile(session))["quiet"] as? Bool == true {
                stop()  // muted mid-sentence
            }
        }
        takeRequest()
        if let item = current, isActive, Date().timeIntervalSince(lastReport) > 0.5 { report(item, status) }
    }

    private func takeRequest() {
        let folder = Files.root.appendingPathComponent("requests")
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard let file = files.first else { return }
        let json = Files.read(file)
        try? FileManager.default.removeItem(at: file)
        if let item = Utterance(json) { play(item) }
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
        }
    }

    func heartbeat() {
        Files.write(["pid": Int(ProcessInfo.processInfo.processIdentifier), "at": Date().timeIntervalSince1970], Files.root.appendingPathComponent("app.json"))
    }
}

enum Waveform {
    @MainActor private static var cache: [URL: [Float]] = [:]

    /// Peak level per bar, 0...1, read from the WAV the engine wrote (cached per file).
    @MainActor static func bars(_ url: URL, count: Int) -> [Float] {
        if let cached = cache[url] { return cached }
        let result = read(url, count: count)
        if cache.count > 16 { cache.removeAll() }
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
