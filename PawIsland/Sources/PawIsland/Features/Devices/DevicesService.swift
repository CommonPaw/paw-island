import CoreBluetooth
import Foundation
import IOBluetooth
import IOKit
import Observation

struct DeviceBattery: Equatable {
    var label: String
    var percent: Int
}

struct DeviceInfo: Identifiable, Equatable {
    var id: String
    var name: String
    var kind: String
    var symbol: String
    var batteries: [DeviceBattery] = []

    static func describe(name: String, major: Int, minor: Int) -> (kind: String, symbol: String) {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return ("Headphones", "airpodsmax") }
        if lower.contains("airpods") || lower.contains("buds") { return ("Earbuds", "airpodspro") }
        if lower.contains("keyboard") { return ("Keyboard", "keyboard") }
        if lower.contains("trackpad") { return ("Trackpad", "rectangle.and.hand.point.up.left") }
        if lower.contains("mouse") || lower.contains("mx master") { return ("Mouse", "computermouse") }
        if lower.contains("controller") || lower.contains("gamepad") { return ("Game controller", "gamecontroller") }
        switch major {
        case 4:
            if minor == 5 { return ("Speaker", "hifispeaker") }
            return ("Headphones", "headphones")
        case 5:
            if minor & 0x10 != 0 { return ("Keyboard", "keyboard") }
            if minor & 0x20 != 0 { return ("Mouse", "computermouse") }
            return ("Accessory", "gamecontroller")
        case 2: return ("Phone", "iphone")
        case 1: return ("Computer", "laptopcomputer")
        case 7: return ("Wearable", "applewatch")
        default: return lower.contains("speaker") ? ("Speaker", "hifispeaker") : ("Device", "dot.radiowaves.left.and.right")
        }
    }
}

/// Connect/disconnect notifications; battery levels are read when a device connects or the tab opens.
@Observable
final class DevicesService: NSObject {
    var devices: [DeviceInfo] = []

    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var connectToken: IOBluetoothUserNotification?
    @ObservationIgnored private var disconnectTokens: [String: IOBluetoothUserNotification] = [:]
    @ObservationIgnored private var startedAt = Date.distantPast
    @ObservationIgnored private var pending: Delayed?
    @ObservationIgnored private var arrivals: [String] = []
    @ObservationIgnored var onConnect: ((DeviceInfo) -> Void)?

    static var alreadyAuthorized: Bool { CBManager.authorization == .allowedAlways }
    static var authorizationDenied: Bool { CBManager.authorization == .denied || CBManager.authorization == .restricted }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            startedAt = Date()
            connectToken = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(connected(_:device:)))
            refresh()
        } else {
            connectToken?.unregister()
            connectToken = nil
            disconnectTokens.values.forEach { $0.unregister() }
            disconnectTokens = [:]
            pending = nil
            arrivals = []
            devices = []
        }
    }

    @objc private func connected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        watch(device)
        // Registration replays devices that are already connected.
        guard Date().timeIntervalSince(startedAt) > 3 else { return }
        let address = device.addressString ?? ""
        arrivals.append(address)
        // Battery levels arrive a moment after the link. Devices connecting together are all announced.
        pending = Delayed(1.5) { [weak self] in
            guard let self else { return }
            self.refresh()
            let addresses = self.arrivals
            self.arrivals = []
            for info in addresses.compactMap({ a in self.devices.first { $0.id == a } }) { self.onConnect?(info) }
        }
    }

    @objc private func disconnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        let address = device.addressString ?? ""
        disconnectTokens.removeValue(forKey: address)?.unregister()
        devices.removeAll { $0.id == address }
    }

    private func watch(_ device: IOBluetoothDevice) {
        guard let address = device.addressString, disconnectTokens[address] == nil else { return }
        disconnectTokens[address] = device.register(forDisconnectNotification: self, selector: #selector(disconnected(_:device:)))
    }

    func refresh() {
        guard enabled else { return }
        let hid = Self.hidBatteries()
        let paired = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        devices = paired.filter { $0.isConnected() }.map { device in
            watch(device)
            let name = device.nameOrAddress ?? "Device"
            let described = DeviceInfo.describe(name: name, major: Int(device.deviceClassMajor), minor: Int(device.deviceClassMinor))
            var info = DeviceInfo(id: device.addressString ?? name, name: name, kind: described.kind, symbol: described.symbol)
            info.batteries = Self.batteries(of: device)
            if info.batteries.isEmpty, let level = hid[Self.normalize(info.id)] ?? hid[name] { info.batteries = [DeviceBattery(label: "", percent: level)] }
            return info
        }
    }

    private static func normalize(_ address: String) -> String {
        address.lowercased().replacingOccurrences(of: ":", with: "-")
    }

    /// Battery values IOBluetooth keeps for Apple and many other headsets (not public API, so guarded).
    private static func batteries(of device: IOBluetoothDevice) -> [DeviceBattery] {
        func level(_ key: String) -> Int? {
            guard device.responds(to: NSSelectorFromString(key)), let n = device.value(forKey: key) as? NSNumber,
                  n.intValue > 0, n.intValue <= 100 else { return nil }
            return n.intValue
        }
        let parts = [("L", level("batteryPercentLeft")), ("R", level("batteryPercentRight")), ("Case", level("batteryPercentCase"))]
            .compactMap { name, value in value.map { DeviceBattery(label: name, percent: $0) } }
        if !parts.isEmpty { return parts }
        if let single = level("batteryPercentSingle") ?? level("batteryPercentCombined") { return [DeviceBattery(label: "", percent: single)] }
        return []
    }

    /// Apple keyboards, mice and trackpads report their level through IOKit.
    private static func hidBatteries() -> [String: Int] {
        var result: [String: Int] = [:]
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleDeviceManagementHIDEventService"), &iterator) == KERN_SUCCESS else { return result }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let level = (property("BatteryPercent") as? NSNumber)?.intValue else { continue }
            if let address = property("DeviceAddress") as? String { result[normalize(address)] = level }
            if let product = property("Product") as? String { result[product] = level }
        }
        return result
    }

    func demo() {
        devices = [DeviceInfo(id: "1", name: "AirPods Pro", kind: "Earbuds", symbol: "airpodspro",
                              batteries: [DeviceBattery(label: "L", percent: 82), DeviceBattery(label: "R", percent: 79), DeviceBattery(label: "Case", percent: 56)]),
                   DeviceInfo(id: "2", name: "Magic Keyboard", kind: "Keyboard", symbol: "keyboard", batteries: [DeviceBattery(label: "", percent: 64)]),
                   DeviceInfo(id: "3", name: "Kitchen Speaker", kind: "Speaker", symbol: "hifispeaker")]
    }
}
