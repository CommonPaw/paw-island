import AppKit
import Observation
import QuickLookThumbnailing

struct ShelfRecord: Codable, Equatable {
    var id = UUID()
    var bookmark: Data
}

struct ShelfItem: Identifiable, Equatable {
    var id: UUID
    var url: URL
    var size: Int64 = 0
    var isDirectory = false
    /// The bookmark no longer resolves (deleted, trashed or on an unmounted disk).
    var missing = false
    var name: String { url.lastPathComponent }
}

/// Holds references (bookmarks) to files; originals are never moved or deleted.
@Observable
final class ShelfService {
    var items: [ShelfItem] = []
    var selection: Set<UUID> = []
    var thumbnails: [UUID: NSImage] = [:]
    var status = ""

    @ObservationIgnored private let store: JSONStore<[ShelfRecord]>
    @ObservationIgnored private var records: [ShelfRecord] = []
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var statusClear: Delayed?
    @ObservationIgnored private var generation = 0

    init(dir: URL = Paths.dataDir) { store = JSONStore("shelf", dir: dir) }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on { resolve(store.load() ?? []) }
        else { items = []; records = []; thumbnails = [:]; selection = [] }
    }

    func reload() {
        guard enabled, let loaded = store.load(), loaded != records else { return }
        resolve(loaded)
    }

    private func resolve(_ loaded: [ShelfRecord]) {
        var kept: [ShelfRecord] = []
        var resolved: [ShelfItem] = []
        var changed = false
        for var record in loaded {
            var stale = false
            guard let url = try? URL(resolvingBookmarkData: record.bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
                  !url.path.contains("/.Trash/") else {
                // Keep the reference (the disk may come back) and show it as missing, so it can be removed.
                kept.append(record)
                let name = URL.resourceValues(forKeys: [.nameKey], fromBookmarkData: record.bookmark)?.name ?? "Missing file"
                resolved.append(ShelfItem(id: record.id, url: URL(fileURLWithPath: "/nonexistent").appendingPathComponent(name), missing: true))
                continue
            }
            if stale, let fresh = try? url.bookmarkData() { record.bookmark = fresh; changed = true }
            kept.append(record)
            resolved.append(Self.item(record.id, url))
        }
        records = kept
        items = resolved
        thumbnails = thumbnails.filter { key, _ in resolved.contains { $0.id == key } }
        selection.formIntersection(resolved.map(\.id))
        if changed { store.save(records) }
        measureDirectories()
    }

    /// Looks again when the Shelf is shown: files may have been deleted or a disk mounted since.
    func refresh() {
        guard enabled, !records.isEmpty else { return }
        resolve(records)
    }

    private static func item(_ id: UUID, _ url: URL) -> ShelfItem {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isDirectoryKey, .isPackageKey])
        return ShelfItem(id: id, url: url, size: Int64(values?.fileSize ?? 0), isDirectory: values?.isDirectory ?? false)
    }

    private func measureDirectories() {
        let folders = items.filter { $0.isDirectory }
        guard !folders.isEmpty else { return }
        DispatchQueue.global(qos: .utility).async { [weak self] in
            for folder in folders {
                var total: Int64 = 0, seen = 0
                let walker = FileManager.default.enumerator(at: folder.url, includingPropertiesForKeys: [.fileSizeKey])
                while let next = walker?.nextObject() as? URL, seen < 20_000 {
                    autoreleasepool { total += Int64((try? next.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
                    seen += 1
                }
                let size = total
                DispatchQueue.main.async {
                    if let i = self?.items.firstIndex(where: { $0.id == folder.id }) { self?.items[i].size = size }
                }
            }
        }
    }

    @discardableResult
    func add(_ urls: [URL]) -> Int {
        guard enabled else { return 0 }
        var added = 0
        for url in urls where url.isFileURL && records.count < 200 {
            let standard = url.standardizedFileURL
            if items.contains(where: { !$0.missing && $0.url.standardizedFileURL == standard }) { continue }
            guard let bookmark = try? standard.bookmarkData() else { continue }
            let record = ShelfRecord(bookmark: bookmark)
            records.append(record)
            items.append(Self.item(record.id, standard))
            added += 1
        }
        if added > 0 { store.save(records); measureDirectories() }
        return added
    }

    func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        records.removeAll { ids.contains($0.id) }
        ids.forEach { thumbnails[$0] = nil }
        selection.subtract(ids)
        store.save(records)
    }

    /// The selection, or everything when nothing is selected.
    var targets: [ShelfItem] {
        let chosen = items.filter { selection.contains($0.id) }
        return chosen.isEmpty ? items : chosen
    }

    /// The files the actions can work on.
    var targetURLs: [URL] { targets.filter { !$0.missing }.map(\.url) }

    var summary: String {
        let shown = targets
        let size = Format.bytes(shown.reduce(0) { $0 + $1.size })
        let noun = shown.count == 1 ? "item" : "items"
        let gone = shown.filter(\.missing).count
        let note = gone > 0 ? " · \(gone) missing" : ""
        return selection.isEmpty ? "\(shown.count) \(noun) · \(size)\(note) · drag out to copy" : "\(shown.count) selected · \(size)\(note)"
    }

    func click(_ id: UUID, command: Bool, shift: Bool) {
        if command {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
        } else if shift, let last = items.lastIndex(where: { selection.contains($0.id) }), let here = items.firstIndex(where: { $0.id == id }) {
            items[min(last, here)...max(last, here)].forEach { selection.insert($0.id) }
        } else {
            selection = selection == [id] ? [] : [id]
        }
    }

    func loadThumbnail(_ item: ShelfItem) {
        guard thumbnails[item.id] == nil, !item.missing else { return }
        if item.isDirectory {
            thumbnails[item.id] = NSWorkspace.shared.icon(forFile: item.url.path).resized(to: 48)
            return
        }
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 48, height: 48), scale: 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] thumb, _ in
            let image = thumb?.nsImage
            DispatchQueue.main.async {
                guard let self, self.items.contains(where: { $0.id == item.id }) else { return }
                self.thumbnails[item.id] = image ?? NSWorkspace.shared.icon(forFile: item.url.path).resized(to: 48)
            }
        }
    }

    /// Thumbnails are dropped with the panel so a closed island holds no images.
    func dropThumbnails() { thumbnails = [:] }

    func flash(_ message: String) {
        status = message
        statusClear = Delayed(3) { [weak self] in self?.status = "" }
    }

    /// Runs a file operation off the main thread and puts the results on the shelf.
    func perform(_ label: String, _ work: @escaping () throws -> [URL]) {
        generation += 1
        let mine = generation
        statusClear = nil
        status = label + "…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try work() }
            DispatchQueue.main.async { self?.finish(result, current: mine == self?.generation) }
        }
    }

    func finish(_ result: Result<[URL], Error>, current: Bool = true) {
        switch result {
        case .success(let urls):
            add(urls)
            if current { flash(urls.count == 1 ? "Saved \(urls[0].lastPathComponent)" : "Saved \(urls.count) files") }
        case .failure(let error):
            let failure = error as? ShelfError
            add(failure?.written ?? [])
            flash(failure?.message ?? error.localizedDescription)
        }
    }

    func demo(_ list: [(ShelfItem, NSImage)]) {
        items = list.map(\.0)
        thumbnails = Dictionary(uniqueKeysWithValues: list.map { ($0.0.id, $0.1) })
    }
}
