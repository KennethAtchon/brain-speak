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
/// A live update from the Qwen engine arrives as soon as its first audio is made: it is played as it streams in
/// (LiveStream), and a replay afterwards uses the finished WAV like any other.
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
    var speed = 1.0 { didSet { if speed != oldValue { audio?.rate = Float(speed); live?.rate = Float(speed) } } }
    private var audio: AVAudioPlayer?
    private var live: LiveStream?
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
        live?.stop()
        live = nil
        status = .stopped
        report(item, .stopped)
    }

    func skipBack(_ seconds: Double = 10) { seek(to: max(0, position - seconds)) }

    func seek(to time: Double) {
        guard let audio, live == nil else { return }  // a stream plays straight through; its replay can seek
        audio.currentTime = min(max(0, time), audio.duration)
        position = audio.currentTime
    }

    /// Called ten times a second: take requests, follow the shared pause flag, report progress.
    func tick() {
        let wanted = Self.pausedFor(playingId)
        if wanted != paused { paused = wanted }
        if let stream = live, let item = current {
            stream.feed()
            if paused && status == .playing { stream.pause(); status = .paused; report(item, .paused) }
            if !paused && status == .paused { stream.resume(); status = .playing; report(item, .playing) }
            duration = stream.seconds
            position = stream.position
            bars = stream.bars(count: 64)
            if isActive, let session = item.sessionId, Files.read(Files.sessionFile(session))["quiet"] as? Bool == true { stop() }
            // the whole update has played; an output change that stopped the engine ends it rather than leave it "playing"
            stalledTicks = status == .playing && (stream.broken || (stream.ended && !stream.advancing)) ? stalledTicks + 1 : 0
            if status == .playing && (stream.finished || stalledTicks >= 15) {
                let whole = FileManager.default.fileExists(atPath: item.wav.path)
                if whole { bars = Waveform.bars(item.wav, count: 64) }
                live = nil
                stream.stop()
                ended(item, naturally: stream.finished)
            }
        } else if let audio, let item = current {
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
        self.live?.stop()
        self.live = nil
        if let pcm = item.stream, !FileManager.default.fileExists(atPath: item.wav.path), FileManager.default.fileExists(atPath: pcm.path),
           let stream = LiveStream(pcm: pcm, sampleRate: item.sampleRate, rate: Float(speed)) {
            audio = nil
            self.live = stream
            current = item
            startedAt = Date()
            duration = stream.seconds
            position = 0
            bars = []
            paused = false
            status = .playing
            History.markHeard([item])
            report(item, status)
            return
        }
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

/// A live update from the Qwen engine: the engine appends float32 mono samples to <id>.pcm as they are made and creates
/// <id>.pcm.end when nothing more will come. It plays through AVAudioEngine as the file grows, at the user's speed.
@MainActor
final class LiveStream {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let pitch = AVAudioUnitTimePitch()
    private let format: AVAudioFormat
    private let pcm: URL
    private var handle: FileHandle?
    private var offset: UInt64 = 0
    private var leftover = Data()
    private var scheduled: AVAudioFramePosition = 0
    private var played: AVAudioFramePosition = 0
    private var lastPlayed: AVAudioFramePosition = -1
    private var peaks: [Float] = []
    private var observer: NSObjectProtocol?
    /// The engine said nothing more is coming, and all of it is scheduled.
    private(set) var ended = false
    /// The output device changed under it (headphones unplugged): the engine stopped and the rest will not play.
    private(set) var broken = false

    var rate: Float { get { pitch.rate } set { pitch.rate = newValue } }
    var seconds: Double { Double(scheduled) / format.sampleRate }
    var finished: Bool { ended && played >= scheduled }
    /// Whether playback moved since the last call (a stall check, asked once a tick).
    var advancing: Bool { defer { lastPlayed = played }; return played != lastPlayed }
    var position: Double {
        guard let time = node.lastRenderTime, let at = node.playerTime(forNodeTime: time) else { return Double(played) / format.sampleRate }
        return Double(min(max(at.sampleTime, played), scheduled)) / format.sampleRate
    }

    init?(pcm: URL, sampleRate: Double, rate: Float) {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false),
              let handle = try? FileHandle(forReadingFrom: pcm) else { return nil }
        self.format = format
        self.pcm = pcm
        self.handle = handle
        engine.attach(node)
        engine.attach(pitch)
        engine.connect(node, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        pitch.rate = rate
        do { try engine.start() } catch {
            NSLog("Brain Speak: cannot start audio for a live update: %@", error.localizedDescription)
            return nil
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.broken = true }
        }
        feed()
        node.play()
    }

    /// Schedule what the engine appended since the last call. The end marker is checked before reading, so nothing
    /// written before it is missed.
    func feed() {
        guard !ended, let handle else { return }
        let done = FileManager.default.fileExists(atPath: pcm.path + ".end")
        try? handle.seek(toOffset: offset)
        let data = (try? handle.readToEnd()) ?? Data()
        offset += UInt64(data.count)
        let bytes = leftover + data
        let usable = bytes.count / 4 * 4
        leftover = Data(bytes.suffix(bytes.count - usable))
        if usable > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(usable / 4)), let channel = buffer.floatChannelData?[0] {
            buffer.frameLength = buffer.frameCapacity
            bytes.prefix(usable).withUnsafeBytes { raw in
                if let base = raw.baseAddress { memcpy(channel, base, usable) }
            }
            remember(channel, Int(buffer.frameLength))
            let frames = AVAudioFramePosition(buffer.frameLength)
            scheduled += frames
            node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                Task { @MainActor in self?.played += frames }
            }
        }
        if done {
            ended = true
            try? handle.close()
            self.handle = nil
        }
    }

    /// The waveform so far: the loudest sample of each tenth of a second, spread over `count` bars.
    func bars(count: Int) -> [Float] {
        guard peaks.count >= 2 else { return [] }
        let loudest = max(peaks.max() ?? 1, 0.0001)
        let filled = min(count, peaks.count)
        return (0..<filled).map { bar in
            let from = bar * peaks.count / filled, to = max(from + 1, (bar + 1) * peaks.count / filled)
            return max(0.08, sqrt((peaks[from..<min(to, peaks.count)].max() ?? 0) / loudest))
        }
    }

    private func remember(_ samples: UnsafeMutablePointer<Float>, _ frames: Int) {
        let window = max(1, Int(format.sampleRate / 10))
        var index = 0
        while index < frames {
            let end = min(frames, index + window)
            var peak: Float = 0
            for sample in index..<end { peak = max(peak, abs(samples[sample])) }
            peaks.append(peak)
            index = end
        }
    }

    func pause() { node.pause() }
    func resume() { node.play() }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        node.stop()
        engine.stop()
        try? handle?.close()
        handle = nil
    }
}
