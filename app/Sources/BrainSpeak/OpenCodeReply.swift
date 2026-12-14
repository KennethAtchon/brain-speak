import AppKit
import Darwin
import Foundation

/// OpenCode's managed service accepts a prompt for a session even when no terminal UI is attached.
enum OpenCodeReply {
    private static let timeoutSeconds = 10.0

    private struct Prompt: Encodable { let text: String }
    private struct Receipt: Decodable {
        struct Item: Decodable { let id: String }
        let data: Item
    }

    static func submit(_ text: String, to sessionId: String, in directory: String) async -> Bool {
        let state = Files.read(Files.sessionFile(sessionId))
        guard sessionId.hasPrefix("ses_"), sessionId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
              state["agent"] as? String == "OpenCode", let pid = state["pid"] as? Int32,
              let executable = localExecutable(pid), !directory.isEmpty else { return false }
        let payload = String(decoding: (try? JSONEncoder().encode(Prompt(text: text))) ?? Data(), as: UTF8.self)
        guard !payload.isEmpty else { return false }
        return await withCheckedContinuation { completion in
            DispatchQueue.global(qos: .userInitiated).async {
                completion.resume(returning: request(executable, sessionId: sessionId, directory: directory, payload: payload))
            }
        }
    }

    private static func localExecutable(_ pid: Int32) -> URL? {
        guard pid > 1 else { return nil }
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
        let url = URL(fileURLWithPath: String(cString: path))
        return ["opencode", "opencode.exe"].contains(url.lastPathComponent) ? url : nil
    }

    private static func request(_ executable: URL, sessionId: String, directory: String, payload: String) -> Bool {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        process.arguments = ["api", "POST", "/api/session/\(sessionId)/prompt", "--data", payload]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch {
            NSLog("Brain Speak: could not launch the local OpenCode API client")
            return false
        }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSeconds, execute: deadline)
        defer { deadline.cancel() }
        let response = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let receipt = try? JSONDecoder().decode(Receipt.self, from: response) else {
            NSLog("Brain Speak: local OpenCode API did not confirm the voice reply")
            return false
        }
        return !receipt.data.id.isEmpty
    }
}

/// The OpenCode desktop app, where sessions are tabs inside one window rather than terminal tabs.
enum OpenCodeApp {
    static let bundleId = "ai.opencode.desktop"
    static var url: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) }
    static var installed: Bool { url != nil }
    static var running: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).isEmpty }
    /// The app's own icon, read from the installed app, for the agent badge.
    @MainActor static let icon: NSImage? = url.map { NSWorkspace.shared.icon(forFile: $0.path) }

    /// Bring OpenCode forward on a project. Its deep links open a project (opencode://open-project?directory=…),
    /// not one session, so this is as close to "show this tab" as OpenCode allows.
    static func open(project directory: String) {
        var link = URLComponents()
        link.scheme = "opencode"
        link.host = "open-project"
        if !directory.isEmpty { link.queryItems = [URLQueryItem(name: "directory", value: directory)] }
        if !directory.isEmpty, let target = link.url {
            NSWorkspace.shared.open(target)
        } else if let url {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
}

/// OpenCode's terminal interface. Since OpenCode 2 the `opencode` in a terminal tab is a client of its background service
/// (`opencode serve --service`), which runs every session's agent, plugins and MCP servers; so the process a session
/// records when it speaks is the service, with no terminal. The session's tab is the terminal client started on it
/// (`--session`), else the newest one in its folder, provided the session was active after that client started.
enum OpenCodeTerminal {
    struct Client: Equatable {
        let pid: Int32
        let tty: String
        let directory: String
        let session: String?
        let started: Double
    }

    /// Subcommands that are not the interactive interface: the service, one-off requests and management.
    private static let notInterface: Set<String> = ["serve", "api", "service", "session", "mcp", "plugin", "auth", "models", "stats",
                                                    "upgrade", "update", "uninstall", "debug", "reload", "machine", "pair", "acp"]
    private static let valueFlags: Set<String> = ["--server", "--prompt", "-p", "--log-level", "--completions"]

    /// Every OpenCode client running in a terminal tab now.
    static func clients() -> [Client] {
        let capacity = proc_listallpids(nil, 0)
        guard capacity > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(capacity) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        return pids.prefix(max(0, min(count, pids.count))).compactMap { pid -> Client? in
            guard pid > 1, isOpenCode(pid), Terminal.inTab(pid), let tty = Terminal.liveTTY(pid), !tty.isEmpty,
                  let cwd = workingDirectory(pid) else { return nil }
            return client(pid: pid, tty: tty, cwd: cwd, arguments: arguments(pid), started: startTime(pid))
        }
    }

    /// The client a command line describes (`arguments` starts with the program), nil when it is not the interface.
    static func client(pid: Int32, tty: String, cwd: String, arguments: [String], started: Double) -> Client? {
        var session: String?, directory: String?, positional = 0, index = 1
        while index < arguments.count {
            let word = arguments[index]
            if word == "--session" || word == "-s" {
                session = index + 1 < arguments.count ? arguments[index + 1] : nil
                index += 2
                continue
            }
            if word.hasPrefix("--session=") { session = String(word.dropFirst("--session=".count)) }
            if valueFlags.contains(word) { index += 2; continue }
            if !word.hasPrefix("-") {
                positional += 1
                if positional == 1, notInterface.contains(word) { return nil }
                // `opencode [dir]` and `opencode mini [dir]` name a folder; `opencode run <message>` does not
                if positional == 1, word == "run" { directory = cwd }
                else if !(positional == 1 && word == "mini"), directory == nil { directory = word }
            }
            index += 1
        }
        let folder = directory.map { ($0 as NSString).expandingTildeInPath } ?? cwd
        let absolute = folder.hasPrefix("/") ? folder : (cwd as NSString).appendingPathComponent(folder)
        return Client(pid: pid, tty: tty, directory: normalized(absolute), session: session?.nonEmpty, started: started)
    }

    /// The terminal client showing a session the service runs: one started on it, else the newest in its folder.
    /// A session idle since before a client started is not that client's (it is closed, and resumable).
    static func client(for session: Session, among clients: [Client]) -> Client? {
        if let named = clients.first(where: { $0.session == session.id }) { return named }
        let folder = normalized(session.cwd)
        return clients.filter { $0.directory == folder && session.activeAt >= $0.started }.max { $0.started < $1.started }
    }

    static func normalized(_ path: String) -> String {
        path.isEmpty ? "" : URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func isOpenCode(_ pid: Int32) -> Bool {
        var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return false }
        return ["opencode", "opencode.exe"].contains(URL(fileURLWithPath: String(cString: path)).lastPathComponent)
    }

    private static func workingDirectory(_ pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    private static func startTime(_ pid: Int32) -> Double {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        let start = info.kp_proc.p_un.__p_starttime
        return Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000
    }

    /// The process's command line (KERN_PROCARGS2: argc, the executable's path, padding, then the arguments).
    private static func arguments(_ pid: Int32) -> [String] {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return [] }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > 4 else { return [] }
        let argc = Int(buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var index = 4
        while index < size, buffer[index] != 0 { index += 1 }
        while index < size, buffer[index] == 0 { index += 1 }
        var words: [String] = []
        while words.count < argc, index < size {
            let start = index
            while index < size, buffer[index] != 0 { index += 1 }
            words.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        return words
    }
}
