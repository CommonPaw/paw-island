import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DownloadsPanel: View {
    let model: AppModel

    var body: some View {
        let service = model.downloads
        if !model.prefs.downloadsAllowed && !model.isDemo {
            EmptyState(symbol: "arrow.down.circle", title: "Show downloads here",
                       detail: "macOS will ask for access to your Downloads folder.", button: "Allow Access") {
                model.prefs.downloadsAllowed = true
            }
        } else if service.active.isEmpty && service.recent.isEmpty {
            EmptyState(symbol: "arrow.down.circle", title: "No downloads", detail: "Files coming into Downloads show up here.")
        } else {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 4) {
                    ForEach(service.active) { row($0) }
                    if !service.recent.isEmpty {
                        HStack {
                            Text("Recently finished").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.dim)
                            Spacer()
                            Button("Clear") { service.clearRecent() }.buttonStyle(PressStyle()).font(.system(size: 10)).foregroundStyle(Color.dim)
                        }
                        .padding(.top, 4)
                        ForEach(service.recent) { row($0) }
                    }
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 18).padding(.bottom, 10)
        }
    }

    private func row(_ item: DownloadItem) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "doc.text").font(.system(size: 22, weight: .light))
                .foregroundStyle(.white.opacity(0.85)).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let f = item.fraction, !item.finished {
                        Text("\(Int(f * 100))%").font(.system(size: 12).monospacedDigit()).foregroundStyle(Color.dim)
                    }
                }
                if !item.finished { LevelBar(fraction: item.fraction ?? 0, tint: .islandBlue) }
                Text(item.detail).font(.system(size: 10.5)).foregroundStyle(Color.dim)
            }
            if item.finished {
                CircleButton(symbol: "folder", help: "Show in Finder", size: 21) {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.id)])
                }
            } else if item.cancellable {
                CircleButton(symbol: "xmark", help: "Cancel download", size: 21) { model.downloads.cancel(item) }
            } else {
                Color.clear.frame(width: 21, height: 21)
            }
        }
        .frame(minHeight: item.finished ? 36 : 48)
    }
}
