import AudioToolbox
import CoreAudio
import CoreMediaIO
import Foundation

/// A CoreAudio property listener that removes itself.
final class AudioListener {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init?(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
          _ handler: @escaping () -> Void) {
        self.object = object
        address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        block = { _, _ in handler() }
        guard AudioObjectHasProperty(object, &address),
              AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr else { return nil }
    }

    deinit { AudioObjectRemovePropertyListenerBlock(object, &address, .main, block) }

    static func read<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default value: T) -> T? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var result = value
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &result) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? result : nil
    }

    static func list(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }
}

private let systemObject = AudioObjectID(kAudioObjectSystemObject)

final class VolumeMonitor {
    private var device = AudioObjectID(0)
    private var deviceListener: AudioListener?
    private var listeners: [AudioListener?] = []
    private var last: (level: Double, muted: Bool) = (0, false)
    private let onChange: (Double, Bool) -> Void

    init(onChange: @escaping (Double, Bool) -> Void) {
        self.onChange = onChange
        deviceListener = AudioListener(systemObject, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in self?.attach() }
        attach()
    }

    private func attach() {
        device = AudioListener.read(systemObject, kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(0)) ?? 0
        let handler: () -> Void = { [weak self] in self?.changed() }
        listeners = [
            AudioListener(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput, handler),
            AudioListener(device, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, handler)]
        last = current()
    }

    private func current() -> (Double, Bool) {
        let level = AudioListener.read(device, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: kAudioObjectPropertyScopeOutput, default: Float32(0)) ?? 0
        let muted = AudioListener.read(device, kAudioDevicePropertyMute, scope: kAudioObjectPropertyScopeOutput, default: UInt32(0)) ?? 0
        return (Double(level), muted != 0)
    }

    private func changed() {
        let now = current()
        guard abs(now.0 - last.level) > 0.004 || now.1 != last.muted else { return }
        last = now
        onChange(now.0, now.1)
    }
}

/// In use = some other process is running audio input (CoreAudio process objects).
final class MicrophoneMonitor {
    private var listListener: AudioListener?
    private var processes: [AudioObjectID: AudioListener] = [:]
    private let onChange: (Bool) -> Void
    /// System speech services listen all the time without macOS showing its dot.
    private static let ignored = ["com.apple.corespeech", "com.apple.CoreSpeech", "com.apple.siri", "com.apple.Siri",
                                  "com.apple.assistant", "com.apple.accessibility.heard", "com.apple.audio"]

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        listListener = AudioListener(systemObject, kAudioHardwarePropertyProcessObjectList) { [weak self] in self?.rebuild() }
        rebuild()
    }

    private func rebuild() {
        let ids = Set(AudioListener.list(systemObject, kAudioHardwarePropertyProcessObjectList))
        processes = processes.filter { ids.contains($0.key) }
        for id in ids where processes[id] == nil {
            processes[id] = AudioListener(id, kAudioProcessPropertyIsRunningInput) { [weak self] in self?.check() }
        }
        check()
    }

    private func check() {
        let own = getpid()
        let active = processes.keys.contains { id in
            guard (AudioListener.read(id, kAudioProcessPropertyIsRunningInput, default: UInt32(0)) ?? 0) != 0,
                  AudioListener.read(id, kAudioProcessPropertyPID, default: pid_t(0)) != own else { return false }
            let bundle = (AudioListener.read(id, kAudioProcessPropertyBundleID, default: Unmanaged<CFString>?.none) ?? nil)?.takeRetainedValue() as String? ?? ""
            return !Self.ignored.contains { bundle.hasPrefix($0) }
        }
        onChange(active)
    }
}

/// CoreMediaIO "is running somewhere" for every camera; no camera permission involved.
final class CameraMonitor {
    private var devices: [CMIOObjectID: CMIOObjectPropertyListenerBlock] = [:]
    private var listBlock: CMIOObjectPropertyListenerBlock?
    private let onChange: (Bool) -> Void

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    init(onChange: @escaping (Bool) -> Void) {
        self.onChange = onChange
        let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in self?.rebuild() }
        listBlock = block
        var address = Self.address(kCMIOHardwarePropertyDevices)
        CMIOObjectAddPropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &address, .main, block)
        rebuild()
    }

    private static func deviceIDs() -> [CMIOObjectID] {
        var address = address(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0, used: UInt32 = 0
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0, size > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &ids) == 0 else { return [] }
        return ids
    }

    private func rebuild() {
        let ids = Set(Self.deviceIDs())
        var address = Self.address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for (id, block) in devices where !ids.contains(id) {
            CMIOObjectRemovePropertyListenerBlock(id, &address, .main, block)
            devices[id] = nil
        }
        for id in ids where devices[id] == nil {
            let block: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in self?.check() }
            CMIOObjectAddPropertyListenerBlock(id, &address, .main, block)
            devices[id] = block
        }
        check()
    }

    func check() {
        var address = Self.address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        let running = devices.keys.contains { id in
            var value: UInt32 = 0, used: UInt32 = 0
            let status = CMIOObjectGetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value)
            return status == 0 && value != 0
        }
        onChange(running)
    }

    deinit {
        var address = Self.address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for (id, block) in devices { CMIOObjectRemovePropertyListenerBlock(id, &address, .main, block) }
        if let listBlock {
            var list = Self.address(kCMIOHardwarePropertyDevices)
            CMIOObjectRemovePropertyListenerBlock(CMIOObjectID(kCMIOObjectSystemObject), &list, .main, listBlock)
        }
    }
}
