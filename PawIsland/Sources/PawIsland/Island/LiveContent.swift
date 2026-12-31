import AppKit
import SwiftUI

/// What sits beside the closed notch: one item left, one right.
struct LiveContent: Equatable {
    var left: [LiveElement] = []
    var right: [LiveElement] = []
    var below: String?
    /// Drawn in a row under the notch because the wings would cover the front app's menus.
    var stacked = false

    /// Which live activity this is, and what goes with it; nil for signs. Its numbers may change, this does not.
    var kind: String?

    var isEmpty: Bool { left.isEmpty && right.isEmpty && below == nil }

    static func width(_ element: LiveElement) -> CGFloat {
        switch element {
        case .icon: return 18
        case .level: return 56
        case .text(let s, _):
            return ceil((steady(s) as NSString).size(withAttributes: [.font: textFont]).width) + 2
        case .artwork: return 22
        case .equalizer: return 17
        case .ring: return 17
        case .countdown(let item): return item.total >= 3600 ? 52 : 36
        case .dots(let c): return CGFloat(c.count) * 7 + CGFloat(max(0, c.count - 1)) * 6
        }
    }

    private static let textFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)

    /// A running percentage gets the room of the widest one, so that the island keeps its size while it counts.
    static func steady(_ text: String) -> String {
        text.last == "%" && text.dropLast().allSatisfy(\.isNumber) ? "100%" : text
    }

    static func width(_ elements: [LiveElement]) -> CGFloat {
        elements.reduce(0) { $0 + width($1) } + CGFloat(max(0, elements.count - 1)) * 8
    }

    /// Room on each side of the notch (symmetric so the island stays centred).
    var wing: CGFloat {
        let widest = max(Self.width(left), Self.width(right))
        return widest > 0 ? widest + 24 : 0
    }

    /// A timer's last 10 seconds and its end stay on top; a momentary sign covers everything else.
    /// Then the live activities compete in the user's order. Camera, microphone and recording dots always fit in.
    static func compose(_ model: AppModel) -> LiveContent {
        var content = LiveContent()
        let signs = model.signs
        let timerOn = model.on(.timer)
        let sign = signs.momentary
        if let sign, sign.activity == nil {
            content.left = sign.left
            content.right = sign.right
            return content
        }
        if timerOn, let done = model.timers.finished {
            content.left = [.icon("timer", .islandOrange)]
            content.right = [.text(done.total >= 60 ? "Time’s up" : "Done", .islandOrange)]
        } else if timerOn, let t = model.timers.soonest, !t.paused, t.remaining(at: model.timers.now) <= 10 {
            content.left = [.ring(t.progress(at: model.timers.now), .islandOrange)]
            content.right = [.countdown(t)]
        } else {
            for kind in model.prefs.liveOrder {
                if let sign, sign.activity == kind {
                    content.left = sign.left
                    content.right = sign.right
                    return content
                }
                if let shown = activity(kind, model) {
                    (content.left, content.right) = shown
                    content.kind = kind.rawValue
                    break
                }
            }
        }

        var dots: [Color] = []
        var icons: [LiveElement] = []
        if signs.cameraOn { dots.append(.islandGreen); icons.append(.icon("video.fill", .white.opacity(0.6))) }
        if signs.micOn { dots.append(.islandOrange); icons.append(.icon("mic.fill", .white.opacity(0.6))) }
        if signs.recording { dots.append(.red); icons.append(.icon("record.circle", .white.opacity(0.6))) }
        if !dots.isEmpty {
            if content.left.isEmpty { content.left = icons }
            content.right.append(.dots(dots))
            content.kind = (content.kind ?? "") + "+\(dots.count)"
        }
        if !hidesMusic(model) { content.below = model.lyrics.underNotchLine }
        return content
    }

    /// Moving bars and changing lyrics beside a film take the eye off it.
    private static func hidesMusic(_ model: AppModel) -> Bool { model.prefs.hideMusicDuringVideo && model.media.watching }

    private static func activity(_ kind: SignID, _ model: AppModel) -> ([LiveElement], [LiveElement])? {
        switch kind {
        case .download where model.on(.download):
            guard let d = model.downloads.active.first else { return nil }
            return (d.fraction.map { [.ring($0, .islandBlue)] } ?? [.icon("arrow.down.circle", .islandBlue)],
                    [.text(d.fraction.map { "\(Int($0 * 100))%" } ?? Format.bytes(d.completed), .white)])
        case .meeting where model.on(.meeting):
            guard let e = model.calendar.imminent else { return nil }
            let minutes = Int(ceil(e.start.timeIntervalSince(model.calendar.now) / 60))
            return ([.icon("calendar", Color(nsColor: e.color))], [.text(minutes > 0 ? "\(minutes) min" : "Now", .white)])
        case .timer where model.on(.timer):
            guard let t = model.timers.soonest else { return nil }
            return ([.ring(t.progress(at: model.timers.now), t.paused ? .dim : .islandOrange)], [.countdown(t)])
        case .music where model.on(.music) && !hidesMusic(model) && model.media.isLive && model.media.track != nil:
            return ([.artwork], [.equalizer])
        default:
            return nil
        }
    }
}
