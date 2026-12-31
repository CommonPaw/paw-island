import SwiftUI
import Observation

enum LiveElement: Equatable {
    case icon(String, Color)
    case level(Double)
    case text(String, Color)
    case artwork
    case equalizer
    case ring(Double, Color)
    case countdown(TimerItem)
    case dots([Color])
}

struct Sign: Equatable {
    var left: [LiveElement]
    var right: [LiveElement]
    /// Set for the brief notice of a live activity, which gives way to activities ranked above it.
    var activity: SignID?

    static func level(_ symbol: String, _ value: Double) -> Sign {
        Sign(left: [.icon(symbol, .white)], right: [.level(value)])
    }

    static func toggle(_ symbol: String, _ on: Bool, tint: Color = .white) -> Sign {
        Sign(left: [.icon(symbol, on ? tint : .dim)], right: [.text(on ? "On" : "Off", on ? .white : .dim)])
    }

    static func offline() -> Sign { Sign(left: [.icon("wifi.slash", .islandRed)], right: [.text("Offline", .islandRed)]) }
    static func online(wifi: Bool) -> Sign {
        Sign(left: [.icon(wifi ? "wifi" : "network", .white)], right: [.text(wifi ? "Wi-Fi" : "Online", .white)])
    }
}

/// Owns the sign monitors; each exists only while its switch is on.
@Observable
final class SignCenter {
    var momentary: Sign?
    var micOn = false
    var cameraOn = false
    var recording = false
    var focusAvailable = false

    @ObservationIgnored private var dismiss: Delayed?
    @ObservationIgnored private var waiting: [(sign: Sign, seconds: Double)] = []
    @ObservationIgnored private var volume: VolumeMonitor?
    @ObservationIgnored private var brightness: BrightnessMonitor?
    @ObservationIgnored private var caps: CapsLockMonitor?
    @ObservationIgnored private var mic: MicrophoneMonitor?
    @ObservationIgnored private var camera: CameraMonitor?
    @ObservationIgnored private var network: ConnectivityMonitor?
    @ObservationIgnored private var recorder: RecorderMonitor?
    @ObservationIgnored private var focus: FocusMonitor?
    /// True while our own Mirror tab holds the camera, so it is not reported as a sign.
    @ObservationIgnored var ignoreCamera = false {
        didSet { camera?.check() }
    }

    func flash(_ sign: Sign, seconds: Double = 2) {
        momentary = sign
        dismiss = Delayed(seconds) { [weak self] in
            guard let self else { return }
            self.momentary = nil
            if !self.waiting.isEmpty {
                let next = self.waiting.removeFirst()
                self.flash(next.sign, seconds: next.seconds)
            }
        }
    }

    /// Shows after whatever is on screen instead of replacing it.
    func enqueue(_ sign: Sign, seconds: Double = 2) {
        if momentary == nil { flash(sign, seconds: seconds) }
        else if waiting.count < 5 { waiting.append((sign, seconds)) }
    }

    func apply(_ on: Set<SignID>) {
        if on.contains(.volume) {
            if volume == nil {
                volume = VolumeMonitor { [weak self] level, muted in
                    let symbol = muted || level <= 0 ? "speaker.slash.fill" : level < 0.34 ? "speaker.wave.1.fill" : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
                    self?.flash(.level(symbol, muted ? 0 : level))
                }
                brightness = BrightnessMonitor { [weak self] level in self?.flash(.level("sun.max.fill", level)) }
            }
        } else { volume = nil; brightness = nil }

        if on.contains(.capsLock) {
            if caps == nil { caps = CapsLockMonitor { [weak self] isOn in self?.flash(.toggle("capslock.fill", isOn)) } }
        } else { caps = nil }

        if on.contains(.micCamera) {
            if mic == nil {
                mic = MicrophoneMonitor { [weak self] value in if self?.micOn != value { self?.micOn = value } }
                camera = CameraMonitor { [weak self] value in
                    guard let self else { return }
                    let shown = value && !self.ignoreCamera
                    if self.cameraOn != shown { self.cameraOn = shown }
                }
            }
        } else { mic = nil; camera = nil; micOn = false; cameraOn = false }

        if on.contains(.connectivity) {
            if network == nil {
                network = ConnectivityMonitor { [weak self] online, wifi in self?.flash(online ? .online(wifi: wifi) : .offline(), seconds: 2.5) }
            }
        } else { network = nil }

        if on.contains(.screenRecording) {
            if recorder == nil { recorder = RecorderMonitor { [weak self] value in if self?.recording != value { self?.recording = value } } }
        } else { recorder = nil; recording = false }

        if on.contains(.focus) {
            focusAvailable = FocusMonitor.readable
            if focus == nil && focusAvailable {
                focus = FocusMonitor { [weak self] symbol, isOn in self?.flash(.toggle(symbol, isOn, tint: Color(hex: 0x8B7CF6))) }
            }
        } else { focus = nil }
    }

    func setDisplayAsleep(_ asleep: Bool) { caps?.setPaused(asleep) }
}
