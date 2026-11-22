import AVFoundation

/// One spoken reply from the default microphone, as 16 kHz mono samples (what OpenWhispr's server takes).
/// It waits up to `startWindow` seconds for half a second of speech, then records until 1.2 s of quiet or
/// 30 s, keeping 0.4 s of lead-in: Shorter or quieter thresholds pick up coughs, keyboards and room noise.
final class Listener: @unchecked Sendable {
    enum Outcome { case heard([Float]), silence, failed(String) }

    static let sampleRate = 16_000.0
    private static let frameLength = 480  // 30 ms
    private static let speechFrames = 17  // 0.5 s of speech starts a reply...
    private static let speechWindow = 25  // ...within 0.75 s
    private static let quietFrames = 40  // 1.2 s of quiet ends it
    private static let leadInFrames = 13  // 0.4 s kept before the speech
    private static let maxFrames = 1000  // 30 s, the longest clip OpenWhispr's Cohere model takes in one piece
    private static let calibrationFrames = 8  // the first 0.24 s measures the room
    private static let minimumLevel: Float = 0.012  // RMS below this is never speech

    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private var levels: [Float] = []
    private var started: Int?
    private var quietRun = 0
    private var deadline = 0
    private var finished = true
    private var continuation: CheckedContinuation<Outcome, Never>?
    private var onLevel: ((Float, Bool) -> Void)?
    private var lastReport = Date.distantPast

    static func permission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// Records one reply; `onLevel` gets the level and whether speech has started, about ten times a second.
    func record(startWindow: Double, onLevel: @escaping (Float, Bool) -> Void) async -> Outcome {
        await withCheckedContinuation { continuation in
            lock.lock()
            (samples, levels, started, quietRun, finished) = ([], [], nil, 0, false)
            deadline = Int(startWindow / 0.03)
            self.continuation = continuation
            self.onLevel = onLevel
            lock.unlock()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0,
                  let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 1, interleaved: false),
                  let converter = AVAudioConverter(from: format, to: target) else { return finish(.failed("No microphone is available.")) }
            self.converter = converter
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in self?.take(buffer, as: target) }
            do { try engine.start() } catch { finish(.failed("The microphone could not start: \(error.localizedDescription)")) }
        }
    }

    /// End now: what was said so far is the reply (nothing, if speech had not started).
    func finishEarly() {
        lock.lock()
        let outcome = reply()
        lock.unlock()
        finish(outcome)
    }

    private func take(_ buffer: AVAudioPCMBuffer, as target: AVAudioFormat) {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / buffer.format.sampleRate) + 64
        guard let converter, let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var given = false
        converter.convert(to: output, error: nil) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard let channel = output.floatChannelData?[0] else { return }
        lock.lock()
        let outcome = finished ? nil : advance(Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
        let (level, speaking) = (levels.last ?? 0, started != nil)
        lock.unlock()
        if Date().timeIntervalSince(lastReport) > 0.1, let onLevel {
            lastReport = Date()
            DispatchQueue.main.async { onLevel(level, speaking) }
        }
        if let outcome { finish(outcome) }
    }

    /// Adds samples, measures each new 30 ms frame, and returns an outcome once the reply is over.
    private func advance(_ fresh: [Float]) -> Outcome? {
        samples += fresh
        while (levels.count + 1) * Self.frameLength <= samples.count {
            let start = levels.count * Self.frameLength
            let frame = samples[start..<start + Self.frameLength]
            levels.append(sqrt(frame.reduce(0) { $0 + $1 * $1 } / Float(Self.frameLength)))
            if let outcome = judge() { return outcome }
        }
        return nil
    }

    private func judge() -> Outcome? {
        let index = levels.count - 1
        guard index >= Self.calibrationFrames else { return nil }
        let noise = levels[0..<Self.calibrationFrames].reduce(0, +) / Float(Self.calibrationFrames)
        let threshold = max(Self.minimumLevel, noise * 3)
        if let started {
            quietRun = levels[index] > threshold ? 0 : quietRun + 1
            return quietRun >= Self.quietFrames || index - started >= Self.maxFrames ? reply() : nil
        }
        let window = levels[max(Self.calibrationFrames, index - Self.speechWindow + 1)...index]
        if window.filter({ $0 > threshold }).count >= Self.speechFrames {
            started = max(0, (window.firstIndex { $0 > threshold } ?? index) - Self.leadInFrames)
            return nil
        }
        let stillTalking = window.suffix(10).contains { $0 > threshold }
        return index >= deadline + (stillTalking ? 33 : 0) ? .silence : nil  // a reply begun at the deadline gets a second
    }

    private func reply() -> Outcome {
        guard let started else { return .silence }
        let end = min(samples.count, max(started + 1, levels.count - quietRun + 10) * Self.frameLength)
        return .heard(Array(samples[(started * Self.frameLength)..<end]))
    }

    private func finish(_ outcome: Outcome) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        finished = true
        lock.unlock()
        guard let continuation else { return }
        DispatchQueue.main.async { [engine] in
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            continuation.resume(returning: outcome)
        }
    }
}
