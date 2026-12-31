import SwiftUI

struct ArtworkView: View {
    let media: MediaService
    var side: CGFloat
    var glow = false
    /// The small one beside the notch, which may belong to another player.
    var beside = false

    var body: some View {
        let image = beside ? media.notchArtwork : media.artwork
        ZStack {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                Color.white.opacity(0.1)
                Image(systemName: "music.note").font(.system(size: side * 0.35)).foregroundStyle(.white.opacity(0.45))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side * 0.14, style: .continuous))
        .background {
            if glow && image != nil {
                // A radial gradient is far cheaper than a blur.
                RadialGradient(colors: [Color(nsColor: media.tint).opacity(0.45), .clear],
                               center: .center, startRadius: side * 0.35, endRadius: side * 0.9)
                    .frame(width: side * 1.8, height: side * 1.8)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel("Artwork")
    }
}

struct ControlButton: View {
    let symbol: String
    let label: String
    var size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: size, weight: .semibold))
                .frame(width: size * 2, height: size * 1.8).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .accessibilityLabel(label)
        .help(label)
    }
}

struct TransportControls: View {
    let media: MediaService
    var size: CGFloat
    var spacing: CGFloat

    var body: some View {
        HStack(spacing: spacing) {
            ControlButton(symbol: "backward.fill", label: "Previous", size: size * 0.82) { media.previous() }
            ControlButton(symbol: media.track?.playing == true ? "pause.fill" : "play.fill",
                          label: media.track?.playing == true ? "Pause" : "Play", size: size) { media.togglePlay() }
            ControlButton(symbol: "forward.fill", label: "Next", size: size * 0.82) { media.next() }
        }
        .foregroundStyle(.white)
        .disabled(media.track == nil)
        .opacity(media.track == nil ? 0.35 : 1)
    }
}

/// Redraws once a second, only while playing and only inside an open panel.
struct PlaybackClock<Content: View>: View {
    let playing: Bool
    @ViewBuilder var content: (Date) -> Content

    var body: some View {
        if playing {
            TimelineView(.periodic(from: .now, by: 1)) { context in content(max(context.date, Date())) }
        } else {
            content(Date())
        }
    }
}

struct Scrubber: View {
    let media: MediaService
    var showTimes = true
    var interactive = true
    @State private var dragging: Double?

    var body: some View {
        PlaybackClock(playing: media.track?.playing == true && dragging == nil) { now in
            let duration = media.track?.duration ?? 0
            let position = dragging ?? media.track?.position(at: now) ?? 0
            let fraction = duration > 0 ? min(1, position / duration) : 0
            HStack(spacing: 9) {
                if showTimes { time(Format.clock(position)) }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.15))
                        Capsule().fill(.white).frame(width: geo.size.width * fraction)
                    }
                    .frame(height: showTimes ? 4 : 3)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { g in
                            guard interactive, duration > 0 else { return }
                            dragging = duration * min(1, max(0, g.location.x / geo.size.width))
                        }
                        .onEnded { _ in
                            if let target = dragging { media.seek(to: target) }
                            dragging = nil
                        })
                }
                .frame(height: 14)
                if showTimes { time(duration > 0 ? "-" + Format.clock(duration - position) : "--:--") }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(Format.clock(media.track?.position() ?? 0))
    }

    private func time(_ text: String) -> some View {
        Text(text).font(.system(size: 11).monospacedDigit()).foregroundStyle(Color.dim)
    }
}

struct NowPlayingPanel: View {
    let media: AppModel

    var body: some View {
        let m = media.media
        if let track = m.track {
            // With a single player there is nothing to choose from, so no list.
            let listed = m.players.count > 1
            HStack(spacing: listed ? 14 : 22) {
                ArtworkView(media: m, side: listed ? 96 : 111, glow: true)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(track.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                            Text(track.artist).font(.system(size: 12.5)).foregroundStyle(Color.dim).lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        if !listed, let icon = m.appIcon {
                            Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                                .help(m.appName).accessibilityLabel("Source: \(m.appName)")
                        }
                    }
                    Spacer(minLength: 0)
                    Scrubber(media: m)
                    Spacer(minLength: 0)
                    TransportControls(media: m, size: 17, spacing: listed ? 22 : 32).frame(maxWidth: .infinity)
                }
                .padding(.top, 8).padding(.bottom, 2)
                if listed { PlayerList(media: m).frame(width: 262) }
            }
            .padding(.horizontal, listed ? 12 : 18)
            .padding(.bottom, 14)
            .padding(.top, 6)
        } else {
            EmptyState(symbol: "music.note", title: "Nothing playing", detail: "Start something in any player and it shows up here.")
        }
    }
}

struct PlayerList: View {
    let media: MediaService

    var body: some View {
        ScrollView(.vertical) {
            VStack(spacing: 3) {
                ForEach(media.players) { player in row(player) }
            }
        }
        .accessibilityLabel("Players")
    }

    private func row(_ player: PlayerItem) -> some View {
        let selected = player.id == media.mainID
        let state = player.track.playing ? "Playing" : "Paused"
        return HStack(spacing: 4) {
            Button { media.pick(player.id) } label: {
                HStack(spacing: 8) {
                    ZStack(alignment: .bottomTrailing) {
                        Group {
                            if let art = player.artwork {
                                Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                            } else {
                                ZStack { Color.white.opacity(0.1); Image(systemName: "music.note").font(.system(size: 11)).foregroundStyle(.white.opacity(0.5)) }
                            }
                        }
                        .frame(width: 30, height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        if let icon = player.appIcon {
                            Image(nsImage: icon).resizable().frame(width: 14, height: 14).offset(x: 4, y: 3)
                        }
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(player.track.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
                        Text(player.track.artist.isEmpty ? player.appName : player.track.artist)
                            .font(.system(size: 10)).foregroundStyle(Color.dim).lineLimit(1)
                    }
                    Spacer(minLength: 2)
                    if player.track.playing {
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(player.track.title), \(player.track.artist), \(player.appName), \(state)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            ControlButton(symbol: player.track.playing ? "pause.fill" : "play.fill",
                          label: "\(player.track.playing ? "Pause" : "Play") \(player.appName)", size: 11) { media.togglePlay(player.id) }
        }
        .padding(.leading, 6).padding(.vertical, 4).padding(.trailing, 2)
        .background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(selected ? 0.14 : 0.05)))
    }
}
