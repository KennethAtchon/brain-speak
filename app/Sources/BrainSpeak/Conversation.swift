import AppKit
import Foundation

/// Voice replies. After a live update, the user has ten seconds to start talking. OpenWhispr transcribes
/// the reply, which goes back to the same agent session after a short grace period to cancel.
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

    static let startWindow = 10.0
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

    /// Updates from agent tabs take voice replies; approval announcements, the user's own replies and a subagent's
    /// updates do not (a subagent cannot be answered, and its tab is busy running it).
    static func canReply(_ item: Utterance) -> Bool {
        agents.contains(item.agent) && item.kind != "approval" && !item.fromUser && item.subagent == nil && item.sessionId != nil
    }

    /// A live update finished playing to the end. Nothing is heard while another app records (dictation into
    /// OpenWhispr, a call) or plays sound (a video): the microphone would take those words for a reply.
    /// A session open in an app (the Claude app, an IDE) cannot be typed into from outside, so its updates do not open
    /// the mic by themselves; ⌃⌥V still takes a reply, copied for pasting there.
    func updateFinished(_ item: Utterance) {
        guard enabled, !busy, Self.canReply(item), !AudioApps.recording(), AudioApps.playing() == nil,
              Hosts.app(sessionId: item.sessionId, agent: item.agent) == nil else { return }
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
        if item.agent == "OpenCode", item.tty.isEmpty {
            guard let id = item.sessionId, await OpenCodeReply.submit(reply, to: id, in: item.cwd) else {
                copy(reply)
                return show(.failed("OpenCode did not confirm receipt. Your reply is copied.", openWhispr: false))
            }
            return sent(reply, samples: samples, to: item, sessionId: id)
        }
        switch Terminal.deliver(reply, to: item) {
        case .typed(let typed):
            guard await Terminal.received(reply, typed) else {
                copy(reply)
                return show(.failed("Typed into \(folder), but it did not take it. Your reply is copied.", openWhispr: false))
            }
            sent(reply, samples: samples, to: item, sessionId: typed.sessionId ?? item.sessionId)
        case .waitingForApproval:
            copy(reply)
            show(.failed("Not sent: \(folder) is showing an approval prompt. Your reply is copied.", openWhispr: false))
        case .inApp(let host):
            copy(reply)
            host.activate()
            show(.failed("\(folder) is open in \(host.name), which takes no typed replies from outside. Your reply is copied: paste it there.", openWhispr: false))
        case .tabClosed:
            copy(reply)
            show(.failed("Not sent: that tab is closed. Your reply is copied.", openWhispr: false))
        case .failed:
            copy(reply)
            show(.failed("Could not type into \(folder)'s terminal. Your reply is copied.", openWhispr: false))
        }
    }

    private func sent(_ reply: String, samples: [Float], to item: Utterance, sessionId: String?) {
        History.saveReply(reply, samples: samples, to: item)
        if let sessionId { Files.awaitAnswer(from: sessionId) }
        show(.sent("Sent to \(item.folder.nonEmpty ?? "the tab"): “\(reply)”"))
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
