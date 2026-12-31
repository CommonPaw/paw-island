import SwiftUI

struct LyricsPanel: View {
    let model: AppModel

    var body: some View {
        let media = model.media
        if let track = media.track {
            HStack(alignment: .top, spacing: 34) {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        ArtworkView(media: media, side: 59)
                        Text(track.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).padding(.top, 9)
                        Text(track.artist).font(.system(size: 11)).foregroundStyle(Color.dim).lineLimit(1)
                        Spacer(minLength: 0)
                        TransportControls(media: media, size: 13, spacing: 8).offset(x: -5)
                    }
                    .frame(width: 114, alignment: .leading)
                }
                lines.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .padding(.leading, 18).padding(.trailing, 20).padding(.top, 6).padding(.bottom, 14)
        } else {
            EmptyState(symbol: "quote.bubble", title: "Nothing playing", detail: "Synced lyrics appear for the current song.")
        }
    }

    @ViewBuilder private var lines: some View {
        switch model.lyrics.lyrics {
        case .synced(let synced):
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(Array(synced.enumerated()), id: \.offset) { index, line in
                            Button { model.media.seek(to: line.time) } label: {
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(.white.opacity(opacity(index)))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.bottom, 80)
                }
                .onAppear { scroll(proxy, animated: false) }
                .onChange(of: model.lyrics.currentIndex) { scroll(proxy, animated: true) }
            }
        case .plain(let text):
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Not synced").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.dim)
                    ForEach(Array(text.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(size: 13)).foregroundStyle(.white.opacity(0.8))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .loading:
            message("Looking for lyrics…")
        case .failed:
            message("Could not reach the lyrics service")
        default:
            message("No lyrics for this song")
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Color.dim)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func opacity(_ index: Int) -> Double {
        guard let current = model.lyrics.currentIndex else { return 0.45 }
        if index == current { return 1 }
        if index < current { return 0.28 }
        return max(0.22, 0.46 - Double(index - current - 1) * 0.08)
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let current = model.lyrics.currentIndex else { return }
        let target = max(0, current - 1)
        if animated { withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(target, anchor: .top) } }
        else { proxy.scrollTo(target, anchor: .top) }
    }
}
