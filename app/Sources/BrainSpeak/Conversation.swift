import AppKit
import Foundation

/// Voice replies. When an update from a Claude Code tab finishes playing (and conversation is on), Brain Speak
/// listens for up to five seconds; if the user answers, OpenWhispr transcribes it and, after a short grace
/// to cancel, the words are typed into that tab as its next prompt. ⌃⌥V does the same at any time for the
/// newest update's tab. While it listens, new updates are saved as skipped rather than spoken over the user.
@MainActor
final class Conversation: ObservableObject {
    enum Phase: Equatable {
        case idle
        case listening
        case hearing
        case transcribing
        case sending(String)
        case sent(String)
        case failed(String, openWhispr: Bool)
    }

    static let startWindow = 5.0
    static let manualStartWindow = 8.0
    static let sendGraceNanoseconds: UInt64 = 1_500_000_000

    @Published private(set) var phase = Phase.idle
    @Published private(set) var level: Float = 0
    @Published private(set) var target: Utterance?
    var enabled = true
    var busyChanged: ((Bool) -> Void)?
    private let listener = Listener()
    private var job: Task<Void, Never>?

    var busy: Bool {
        switch phase {
        case .listening, .hearing, .transcribing, .sending: true
        default: false
        }
    }

    static let agents: Set = ["Claude", "Codex", "OpenCode", "Gemini"]

    /// Updates from agent tabs take voice replies; approval announcements and the user's own replies do not.
    static func canReply(_ item: Utterance) -> Bool {
        agents.contains(item.agent) && item.kind != "approval" && !item.fromUser && item.sessionId != nil
    }

    /// A live update finished playing to the end. Nothing is heard while another app records (dictation into
    /// OpenWhispr, a call) or plays sound (a video): the microphone would take those words for a reply.
    func updateFinished(_ item: Utterance) {
        guard enabled, !busy, Self.canReply(item), !AudioApps.recording(), AudioApps.playing() == nil else { return }
        start(item, window: Self.startWindow)
    }

    /// Another app started recording or playing while Brain Speak listens: stop before its sound becomes a reply.
    func audioTaken() {
        if phase == .listening || phase == .hearing { cancel() }
    }

    /// Reply now (⌃⌥V or the mic button); pressing it while listening ends the reply.
    func reply(to item: Utterance?) {
        if busy { return finishNow() }
        guard let item, Self.canReply(item) else { return show(.failed("There is no agent update to reply to.", openWhispr: false)) }
        guard !AudioApps.recording() else { return show(.failed("Another app is using the microphone.", openWhispr: false)) }
        if let app = AudioApps.playing() { return show(.failed("Pause the sound playing in \(app) to reply; the mic would hear it.", openWhispr: false)) }
        start(item, window: Self.manualStartWindow)
    }

    /// Stop listening and send what was said so far (while sending: send now).
    func finishNow() {
        if case .listening = phase { return cancel() }
        listener.finishEarly()
    }

    func cancel() {
        job?.cancel()
        job = nil
        listener.finishEarly()
        set(.idle)
    }

    private func start(_ item: Utterance, window: Double) {
        job?.cancel()
        target = item
        set(.listening)
        job = Task { [weak self] in await self?.run(item, window: window) }
    }

    private func run(_ item: Utterance, window: Double) async {
        guard await Listener.permission() else {
            return show(.failed("Allow the microphone for Brain Speak in System Settings › Privacy & Security › Microphone.", openWhispr: false))
        }
        NSSound(named: "Tink")?.play()
        try? await Task.sleep(nanoseconds: 250_000_000)  // let the chime end before the room is measured
        guard !Task.isCancelled else { return }
        let outcome = await listener.record(startWindow: window) { [weak self] level, speaking in
            self?.level = level
            if speaking, self?.phase == .listening { self?.set(.hearing) }
        }
        guard !Task.isCancelled else { return }
        switch outcome {
        case .silence: set(.idle)
        case .failed(let message): show(.failed(message, openWhispr: false))
        case .heard(let samples): await send(samples, to: item)
        }
    }

    private func send(_ samples: [Float], to item: Utterance) async {
        set(.transcribing)
        let text: String
        do {
            text = try await Transcriber.transcribe(samples)
        } catch Transcriber.Failure.notRunning {
            return show(.failed("OpenWhispr is not running, so your reply could not be transcribed.", openWhispr: true))
        } catch {
            return show(.failed("Transcription failed: \(error)", openWhispr: false))
        }
        guard let reply = Transcriber.meaningful(text) else { return show(.failed("Didn't catch that.", openWhispr: false)) }
        set(.sending(reply))
        try? await Task.sleep(nanoseconds: Self.sendGraceNanoseconds)
        guard !Task.isCancelled else { return }
        let folder = item.folder.nonEmpty ?? "the tab"
        switch Terminal.deliver(reply, to: item) {
        case .typed(let typed):
            guard await Terminal.received(reply, typed) else {
                copy(reply)
                return show(.failed("Typed into \(folder), but it did not take it. Your reply is copied.", openWhispr: false))
            }
            History.saveReply(reply, samples: samples, to: item)
            if let id = typed.sessionId ?? item.sessionId { Files.awaitAnswer(from: id) }
            show(.sent("Sent to \(folder): “\(reply)”"))
        case .waitingForApproval:
            copy(reply)
            show(.failed("Not sent: \(folder) is showing an approval prompt. Your reply is copied.", openWhispr: false))
        case .tabClosed:
            copy(reply)
            show(.failed("Not sent: that tab is closed. Your reply is copied.", openWhispr: false))
        case .failed:
            copy(reply)
            show(.failed("Could not type into \(folder)'s terminal. Your reply is copied.", openWhispr: false))
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func set(_ next: Phase) {
        let wasBusy = busy
        phase = next
        level = 0
        if busy != wasBusy { busyChanged?(busy) }
    }

    /// A result stays on screen for a few seconds, then the strip goes away.
    private func show(_ result: Phase) {
        set(result)
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if self?.phase == result { self?.set(.idle) }
        }
    }
}
