import Foundation
import IOKit.pwr_mgt
import Observation

struct AwakeState: Codable, Equatable {
    var active = false
    var end: Date?
    var displayToo = true
    /// Chosen duration in minutes; 0 means no limit.
    var minutes = 120
}

extension AwakeState: Sanitizable {
    func sanitized() -> AwakeState? {
        var state = self
        state.minutes = min(max(0, minutes), 7 * 1440)
        if let end, !Bounds.date(end) || end.timeIntervalSinceNow > Bounds.span {
            state.active = false
            state.end = nil
        }
        return state
    }
}

@Observable
final class KeepAwakeService {
    var state = AwakeState()

    @ObservationIgnored private let store: JSONStore<AwakeState>
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var assertion: IOPMAssertionID = 0
    @ObservationIgnored private var deadline: Foundation.Timer?

    init(dir: URL = Paths.dataDir) { store = JSONStore("keepawake", dir: dir) }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on { restore(store.load() ?? AwakeState()) }
        else { drop(); state = AwakeState() }
    }

    func reload() {
        guard enabled, let loaded = store.load(), loaded != state else { return }
        restore(loaded)
    }

    private func restore(_ saved: AwakeState) {
        var next = saved
        if let end = next.end, end <= Date() { next.active = false; next.end = nil }
        state = next
        next.active ? hold() : drop()
    }

    func start(minutes: Int) {
        state.minutes = minutes
        state.active = true
        state.end = minutes > 0 ? Date().addingTimeInterval(Double(minutes * 60)) : nil
        hold()
        store.save(state)
    }

    func setDisplayToo(_ on: Bool) {
        state.displayToo = on
        if state.active { hold() }
        store.save(state)
    }

    func turnOff() {
        state.active = false
        state.end = nil
        drop()
        store.save(state)
    }

    /// Quit: give the assertion back and record that nothing is held.
    func release() {
        if state.active { turnOff() } else { drop() }
    }

    private func hold() {
        drop()
        let type = (state.displayToo ? kIOPMAssertionTypePreventUserIdleDisplaySleep : kIOPMAssertionTypePreventUserIdleSystemSleep) as CFString
        var id: IOPMAssertionID = 0
        if IOPMAssertionCreateWithName(type, IOPMAssertionLevel(kIOPMAssertionLevelOn), "Paw Island Keep Awake" as CFString, &id) == kIOReturnSuccess {
            assertion = id
        }
        if let end = state.end {
            let timer = Foundation.Timer(fire: end, interval: 0, repeats: false) { [weak self] _ in self?.turnOff() }
            timer.tolerance = 2
            RunLoop.main.add(timer, forMode: .common)
            deadline = timer
        }
    }

    private func drop() {
        deadline?.invalidate()
        deadline = nil
        if assertion != 0 { IOPMAssertionRelease(assertion); assertion = 0 }
    }

    var timeLeft: String {
        guard let end = state.end else { return "Until you turn it off" }
        return Format.duration(max(60, (end.timeIntervalSinceNow / 60).rounded(.up) * 60)) + " left"
    }

    func demo() { state = AwakeState(active: true, end: Date().addingTimeInterval(7199), displayToo: true, minutes: 120) }
}
