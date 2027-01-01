import PawKit
import SwiftUI

struct ClipboardPanel: View {
    let model: AppModel
    @State private var query = ""
    @State private var hovered: UUID?

    var body: some View {
        let service = model.clipboard
        let items = service.filtered(query)
        VStack(spacing: 7) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Color.dim)
                    KeyTextField(text: $query, placeholder: "Search")
                }
                .padding(.horizontal, 8).frame(width: 172, height: 24)
                .background(RoundedRectangle(cornerRadius: PawRadius.control, style: .continuous).fill(Color.card))
                Spacer()
                Text(service.paused ? "Paused · \(items.count) items" : "\(items.count) \(items.count == 1 ? "item" : "items")")
                    .font(.pawDetail).foregroundStyle(Color.dim)
                CircleButton(symbol: service.paused ? "play.fill" : "pause.fill", help: service.paused ? "Resume" : "Pause", size: .small) { service.togglePause() }
                CircleButton(symbol: "trash", help: "Clear history (pins stay)", size: .small) { service.clear() }
            }
            if items.isEmpty {
                EmptyState(symbol: "doc.on.clipboard", title: query.isEmpty ? "Nothing copied yet" : "No matches",
                           detail: query.isEmpty ? "What you copy shows up here. It stays in memory." : "")
            } else {
                ScrollView(showsIndicators: false) {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 5) {
                        ForEach(items) { item in card(item) }
                    }
                }
            }
        }
        .padding(.horizontal, 18).padding(.top, 4).padding(.bottom, 10)
    }

    private func card(_ item: ClipItem) -> some View {
        Button { model.clipboard.copy(item) } label: {
            HStack(spacing: 9) {
                Group {
                    if item.kind == .image, let data = item.image { ClipThumbnail(id: item.id, data: data) }
                    else { Image(systemName: item.symbol).font(.system(size: 11.5)) }
                }
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: PawRadius.small, style: .continuous).fill(Color.fill))
                .clipShape(RoundedRectangle(cornerRadius: PawRadius.small, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title(item)).font(.pawControl).lineLimit(1)
                    Text("\(item.app) · \(item.kindName)").font(.pawCaption).foregroundStyle(Color.dim).lineLimit(1)
                }
                Spacer(minLength: 4)
                Group {
                    if hovered == item.id { Color.clear }
                    else if item.pinned { Image(systemName: "pin.fill").font(.system(size: 9)) }
                    else { Text(age(item.date)).font(.pawCaption) }
                }
                .foregroundStyle(Color.dim)
                .frame(minWidth: 20, alignment: .trailing)
            }
            .padding(.horizontal, 8).frame(height: 33)
            .background(RoundedRectangle(cornerRadius: PawRadius.control, style: .continuous).fill(Color.card))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .help("Click to copy")
        .overlay(alignment: .trailing) {
            if hovered == item.id {
                CircleButton(symbol: item.pinned ? "pin.slash.fill" : "pin.fill", help: item.pinned ? "Unpin" : "Pin", size: .small) {
                    model.clipboard.togglePin(item)
                }
                .padding(.trailing, 6)
            }
        }
        .onHover { inside in
            if inside { hovered = item.id } else if hovered == item.id { hovered = nil }
        }
        .contextMenu {
            Button("Copy") { model.clipboard.copy(item) }
            Button(item.pinned ? "Unpin" : "Pin") { model.clipboard.togglePin(item) }
            Button("Delete") { model.clipboard.remove(item) }
        }
    }

    private func title(_ item: ClipItem) -> String {
        let first = item.text.prefix(300).split(whereSeparator: \.isNewline).first.map(String.init) ?? item.text
        let shown = item.kind == .files ? (first as NSString).lastPathComponent : first.trimmingCharacters(in: .whitespaces)
        if item.kind == .link { return shown.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "") }
        return shown
    }

    private func age(_ date: Date) -> String {
        let s = Date().timeIntervalSince(date)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Format.int(s / 60))m" }
        if s < 86400 { return "\(Format.int(s / 3600))h" }
        return "\(Format.int(s / 86400))d"
    }
}

/// Decodes a small thumbnail once; released with the panel.
struct ClipThumbnail: View {
    let id: UUID
    let data: Data
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image { Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill) }
            else { Image(systemName: "photo").font(.system(size: 11)) }
        }
        .onAppear {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 48]
            if let source = CGImageSourceCreateWithData(data as CFData, nil) {
                image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            }
        }
    }
}
