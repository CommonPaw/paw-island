import Foundation
import IOKit.ps
import Observation

struct BatteryState: Equatable {
    var present = false
    var percent = 0
    var charging = false
    var pluggedIn = false
    var charged = false
    var minutesToFull: Int?
    var minutesToEmpty: Int?
    var adapterWatts: Int?
    var lowPower = false

    var status: String {
        if charging { return "Charging" }
        if pluggedIn { return charged || percent >= 100 ? "Fully charged" : "Plugged in, not charging" }
        return "On battery"
    }

    /// 20 or 10 when the level has just dropped through that mark on battery.
    static func crossedLowMark(from old: BatteryState, to new: BatteryState) -> Int? {
        guard old.present, new.present, !new.pluggedIn else { return nil }
        for mark in [10, 20] where old.percent > mark && new.percent <= mark { return mark }
        return nil
    }
}

/// Power source notifications only; no polling.
@Observable
final class BatteryService {
    var state = BatteryState()

    enum Event { case pluggedIn, unplugged, low(Int) }
    @ObservationIgnored var onEvent: ((Event) -> Void)?
    @ObservationIgnored private var source: CFRunLoopSource?
    @ObservationIgnored private var observer: NSObjectProtocol?

    func setEnabled(_ on: Bool) {
        if on, source == nil {
            let context = Unmanaged.passUnretained(self).toOpaque()
            source = IOPSNotificationCreateRunLoopSource({ ctx in
                guard let ctx else { return }
                Unmanaged<BatteryService>.fromOpaque(ctx).takeUnretainedValue().refresh()
            }, context)?.takeRetainedValue()
            if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
            observer = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
            state = Self.read()
        } else if !on, let s = source {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes)
            source = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }
    }

    func refresh() {
        let next = Self.read()
        guard next != state else { return }
        let old = state
        state = next
        if old.present && next.pluggedIn != old.pluggedIn { onEvent?(next.pluggedIn ? .pluggedIn : .unplugged) }
        if let mark = BatteryState.crossedLowMark(from: old, to: next) { onEvent?(.low(mark)) }
    }

    static func read() -> BatteryState {
        var state = BatteryState()
        state.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let list = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(info, ps)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            state.present = true
            let current = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = d[kIOPSMaxCapacityKey] as? Int ?? 100
            state.percent = max > 0 ? Int((Double(current) * 100 / Double(max)).rounded()) : 0
            state.charging = d[kIOPSIsChargingKey] as? Bool ?? false
            state.charged = d[kIOPSIsChargedKey] as? Bool ?? false
            state.pluggedIn = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            if let t = d[kIOPSTimeToFullChargeKey] as? Int, t > 0, state.charging { state.minutesToFull = t }
            if let t = d[kIOPSTimeToEmptyKey] as? Int, t > 0, !state.pluggedIn { state.minutesToEmpty = t }
        }
        if state.pluggedIn, let adapter = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any] {
            state.adapterWatts = adapter[kIOPSPowerAdapterWattsKey] as? Int
        }
        return state
    }
}
