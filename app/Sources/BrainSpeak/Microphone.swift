import CoreAudio
import Darwin

/// Whether an app is recording from a microphone right now (a call, dictation, a voice memo). System
/// daemons that keep input open all the time, such as the "Hey Siri" listener, do not count.
enum Microphone {
    static func inUseByAnApp() -> Bool {
        processObjects().contains { object in
            guard uint32(object, kAudioProcessPropertyIsRunningInput) != 0 else { return false }
            let pid = pid_t(bitPattern: uint32(object, kAudioProcessPropertyPID))
            guard pid > 0, pid != getpid() else { return false }
            let path = executablePath(pid)
            return !path.isEmpty && !path.hasPrefix("/usr/") && !path.hasPrefix("/System/Library/") && !path.hasPrefix("/Library/Apple/")
        }
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    private static func processObjects() -> [AudioObjectID] {
        var query = address(kAudioHardwarePropertyProcessObjectList)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &query, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &query, 0, nil, &size, &objects) == noErr else { return [] }
        return objects
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var query = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &query, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func executablePath(_ pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
        return String(cString: buffer)
    }
}
