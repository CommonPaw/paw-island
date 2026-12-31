import Foundation
import Observation

struct Note: Codable, Equatable, Identifiable {
    var id = UUID()
    var text = ""
    var pinned = false
    var modified = Date()

    var title: String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? "New note"
    }

    var preview: String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return lines.dropFirst().first ?? "No additional text"
    }
}

extension Note: Sanitizable {
    /// A bad date never costs the user the note.
    func sanitized() -> Note? {
        var note = self
        if !Bounds.date(modified) { note.modified = Date() }
        return note
    }
}

@Observable
final class NotesService {
    var notes: [Note] = []
    var selected: UUID?

    @ObservationIgnored private let store: JSONStore<[Note]>
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var pending: Delayed?
    @ObservationIgnored private var dirty = false

    init(dir: URL = Paths.dataDir) { store = JSONStore("notes", dir: dir) }

    var sorted: [Note] {
        notes.sorted { a, b in a.pinned != b.pinned ? a.pinned : a.modified > b.modified }
    }

    var current: Note? { notes.first { $0.id == selected } ?? sorted.first }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on { notes = store.load() ?? []; selected = sorted.first?.id }
        else { flush(); notes = []; selected = nil }
    }

    func reload() {
        guard enabled, !dirty, let loaded = store.load(), loaded != notes else { return }
        notes = loaded
        if !notes.contains(where: { $0.id == selected }) { selected = sorted.first?.id }
    }

    func create() {
        // Reuse an empty note instead of piling up blanks.
        if let empty = notes.first(where: { $0.text.isEmpty }) { selected = empty.id; return }
        let note = Note()
        notes.append(note)
        selected = note.id
        changed()
    }

    func edit(_ id: UUID, text: String) {
        guard let i = notes.firstIndex(where: { $0.id == id }), notes[i].text != text else { return }
        notes[i].text = text
        notes[i].modified = Date()
        changed()
    }

    func togglePin(_ id: UUID) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        notes[i].pinned.toggle()
        changed()
    }

    func delete(_ id: UUID) {
        notes.removeAll { $0.id == id }
        if selected == id { selected = sorted.first?.id }
        changed()
    }

    private func changed() {
        dirty = true
        pending = Delayed(0.6) { [weak self] in self?.flush() }
    }

    func flush() {
        pending = nil
        guard dirty else { return }
        dirty = false
        store.save(notes)
    }

    func demo(_ list: [Note]) { notes = list; selected = list.first?.id }
}
