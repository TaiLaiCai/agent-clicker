import CoreAudio
import Foundation

@available(macOS 14.2, *)
enum VirtualMicrophoneClients {
    private static func values(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [UInt32] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size >= 4 else { return [] }
        var values = [UInt32](repeating: 0, count: Int(size) / 4)
        let result = values.withUnsafeMutableBytes { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!) }
        return result == noErr ? Array(values.prefix(Int(size) / 4)) : []
    }

    static func isReading(device: AudioDeviceID) -> Bool {
        values(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).contains { process in
            guard values(process, kAudioProcessPropertyIsRunningInput).first == 1,
                  let pid = values(process, kAudioProcessPropertyPID).first, pid != UInt32(getpid()) else { return false }
            return values(process, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput).contains(device)
        }
    }
}
