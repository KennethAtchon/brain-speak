import AudioToolbox
import AVFoundation

/// One spoken reply from the microphone, as 16 kHz mono samples (what OpenWhispr's server takes).
/// It waits up to `startWindow` seconds for half a second of speech, then records until 1.2 s of quiet or
/// 30 s, keeping 0.4 s of lead-in. Shorter or quieter thresholds pick up coughs, keyboards and room noise.
/// Each reply gets its own AudioQueue, disposed when it ends: it delivers 16 kHz itself, starts no audio output,
/// and cannot be left holding the microphone. (The AVAudioEngine it replaces crashed installing its tap after a
/// device change and could stop delivering audio, leaving every update held behind a reply that never ended.)
/// A reply also ends on a clock, and a Bluetooth headset's microphone is passed over for the Mac's own: opening
/// it switches the headset to its call profile, which drops every app's sound to telephone quality.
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
    private static let bufferBytes: UInt32 = 1_600 * 4  // 0.1 s of float samples per queue buffer

    private let lock = NSLock()
    private let callbacks = DispatchQueue(label: "brain-speak.listener")
    private var queue: AudioQueueRef?
    private var watchdog: DispatchWorkItem?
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
            var format = AudioStreamBasicDescription(mSampleRate: Self.sampleRate, mFormatID: kAudioFormatLinearPCM,
                                                     mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                     mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
                                                     mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
            var made: AudioQueueRef?
            let status = AudioQueueNewInputWithDispatchQueue(&made, &format, 0, callbacks) { [weak self] queue, buffer, _, _, _ in
                self?.take(buffer, from: queue)
            }
            guard status == noErr, let made else { return finish(.failed("No microphone is available.")) }
            lock.lock()
            queue = made
            lock.unlock()
            if let uid = AudioApps.listeningMicrophone() {
                var device: CFString? = uid as CFString
                let set = withUnsafeMutablePointer(to: &device) {
                    AudioQueueSetProperty(made, kAudioQueueProperty_CurrentDevice, $0, UInt32(MemoryLayout<CFString?>.size))
                }
                if set != noErr { NSLog("Brain Speak: cannot listen with %@ (%d); using the default microphone", uid, set) }
            }
            for _ in 0..<3 {
                var buffer: AudioQueueBufferRef?
                if AudioQueueAllocateBuffer(made, Self.bufferBytes, &buffer) == noErr, let buffer { AudioQueueEnqueueBuffer(made, buffer, 0, nil) }
            }
            guard AudioQueueStart(made, nil) == noErr else { return finish(.failed("The microphone could not start.")) }
            let watchdog = DispatchWorkItem { [weak self] in self?.finishEarly() }
            self.watchdog = watchdog
            DispatchQueue.main.asyncAfter(deadline: .now() + startWindow + Double(Self.maxFrames) * 0.03 + 3, execute: watchdog)
        }
    }

    /// End now: what was said so far is the reply (nothing, if speech had not started).
    func finishEarly() {
        lock.lock()
        let outcome = reply()
        lock.unlock()
        finish(outcome)
    }

    private func take(_ buffer: AudioQueueBufferRef, from queue: AudioQueueRef) {
        lock.lock()
        guard !finished else { return lock.unlock() }
        let count = Int(buffer.pointee.mAudioDataByteSize) / MemoryLayout<Float>.size
        let fresh = Array(UnsafeBufferPointer(start: buffer.pointee.mAudioData.assumingMemoryBound(to: Float.self), count: count))
        let outcome = advance(fresh)
        let (level, speaking) = (levels.last ?? 0, started != nil)
        lock.unlock()
        AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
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
        let queue = self.queue
        self.queue = nil
        lock.unlock()
        guard let continuation else { return }
        DispatchQueue.main.async { [weak self, callbacks] in
            self?.watchdog?.cancel()
            self?.watchdog = nil
            if let queue {
                AudioQueueStop(queue, true)
                callbacks.async { AudioQueueDispose(queue, true) }  // after any callback already queued has run
            }
            continuation.resume(returning: outcome)
        }
    }
}
