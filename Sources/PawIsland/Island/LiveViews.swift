import AppKit
import SwiftUI

/// Bars animated by Core Animation, so the app does no per-frame work.
struct Equalizer: NSViewRepresentable {
    let playing: Bool
    let tint: NSColor

    func makeNSView(context: Context) -> BarsView { BarsView() }
    func updateNSView(_ view: BarsView, context: Context) { view.update(playing: playing, tint: tint) }

    final class BarsView: NSView {
        private let bars = (0..<4).map { _ in CALayer() }
        private var playing = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            for (i, bar) in bars.enumerated() {
                bar.cornerRadius = 1.25
                bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                bar.bounds = CGRect(x: 0, y: 0, width: 2.5, height: 14)
                bar.position = CGPoint(x: 1.5 + CGFloat(i) * 4.5, y: 7)
                bar.transform = CATransform3DMakeScale(1, 0.25, 1)
                layer?.addSublayer(bar)
            }
        }

        required init?(coder: NSCoder) { nil }

        func update(playing: Bool, tint: NSColor) {
            let color = (tint.blended(withFraction: 0.35, of: .white) ?? tint).cgColor
            bars.forEach { $0.backgroundColor = color }
            if playing == self.playing && (!playing || bars[0].animation(forKey: "eq") != nil) { return }
            self.playing = playing
            apply()
        }

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); apply() }

        private func apply() {
            for (i, bar) in bars.enumerated() {
                bar.removeAnimation(forKey: "eq")
                guard playing, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
                    bar.transform = CATransform3DMakeScale(1, playing ? 0.6 : 0.25, 1)
                    continue
                }
                let animation = CAKeyframeAnimation(keyPath: "transform.scale.y")
                let patterns: [[Double]] = [[0.35, 0.9, 0.5, 1, 0.35], [0.8, 0.4, 1, 0.55, 0.8], [0.5, 1, 0.3, 0.75, 0.5], [0.9, 0.5, 0.7, 0.3, 0.9]]
                animation.values = patterns[i]
                animation.duration = 1.1 + Double(i) * 0.13
                animation.repeatCount = .infinity
                // Ambient motion does not need the display's full refresh rate.
                animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 24, preferred: 20)
                bar.add(animation, forKey: "eq")
            }
        }
    }
}

struct LiveElementView: View {
    let element: LiveElement
    let model: AppModel

    var body: some View {
        switch element {
        case .icon(let name, let tint):
            Image(systemName: name).font(.system(size: 13, weight: .semibold)).foregroundStyle(tint)
        case .level(let value):
            LevelBar(fraction: value, height: 5).frame(width: LiveContent.width(element))
        case .text(let text, let tint):
            Text(text).font(.system(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(tint).lineLimit(1)
        case .artwork:
            ArtworkView(media: model.media, side: 21, beside: true)
        case .equalizer:
            if model.isDemo {
                HStack(spacing: 2) {
                    ForEach(Array([7.0, 13, 9, 11].enumerated()), id: \.offset) { _, h in
                        Capsule().fill(Color(nsColor: model.media.notchTint)).frame(width: 2.5, height: h)
                    }
                }
            } else {
                Equalizer(playing: model.media.notchPlaying, tint: model.media.notchTint).frame(width: 17, height: 14)
            }
        case .ring(let progress, let tint):
            Ring(progress: progress, tint: tint, line: 2.5).frame(width: 15, height: 15)
        case .countdown(let item):
            Text(Format.clock(item.remaining(at: model.timers.now).rounded(.up)))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
        case .dots(let colors):
            HStack(spacing: 6) {
                ForEach(Array(colors.enumerated()), id: \.offset) { _, c in Circle().fill(c).frame(width: 7, height: 7) }
            }
        }
    }
}

struct ClosedContent: View {
    let model: AppModel
    let content: LiveContent
    let notch: CGSize
    let hasNotch: Bool

    static let stackedRow: CGFloat = 26

    var body: some View {
        if content.stacked {
            // Nothing beside the notch: one row of its width underneath.
            VStack(spacing: 0) {
                Color.clear.frame(height: notch.height)
                HStack(spacing: 8) {
                    side(content.left)
                    Spacer(minLength: 4)
                    side(content.right)
                }
                .padding(.horizontal, 12).frame(width: notch.width, height: Self.stackedRow).offset(y: -2)
            }
        } else {
            wings
        }
    }

    private var wings: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                side(content.left).padding(.leading, 12).frame(width: content.wing, alignment: .leading)
                Color.clear.frame(width: notch.width)
                side(content.right).padding(.trailing, 12).frame(width: content.wing, alignment: .trailing)
            }
            .frame(height: notch.height)
            if let line = content.below {
                Text(line).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 14).frame(height: 22).offset(y: -2)
            }
        }
    }

    private func side(_ elements: [LiveElement]) -> some View {
        HStack(spacing: 8) {
            ForEach(Array(elements.enumerated()), id: \.offset) { _, e in LiveElementView(element: e, model: model) }
        }
        .fixedSize()
    }
}
