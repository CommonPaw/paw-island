import Foundation

enum Paths {
    static let dataDir: URL = {
        if let dir = ProcessInfo.processInfo.environment["PAWISLAND_DATA_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("PawIsland/Shared", isDirectory: true)
    }()
}

/// Shared files can be edited from outside, so decoded values are range checked. nil drops the value.
protocol Sanitizable { func sanitized() -> Self? }

extension Array: Sanitizable where Element: Sanitizable {
    func sanitized() -> [Element]? { compactMap { $0.sanitized() } }
}

enum Bounds {
    /// Longest span a timer or keep-awake session may have ahead of it.
    static let span = 7.0 * 86400
    /// Between 1970 and 2100.
    static func date(_ date: Date) -> Bool {
        let t = date.timeIntervalSince1970
        return t.isFinite && t >= 0 && t < 4_102_444_800
    }
}

/// One JSON file per kind: mode 600, atomic writes, corrupt files are set aside.
struct JSONStore<Value: Codable> {
    let url: URL

    init(_ name: String, dir: URL = Paths.dataDir) {
        url = dir.appendingPathComponent(name + ".json")
    }

    var modificationDate: Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            let value = try JSONDecoder().decode(Value.self, from: data)
            if let checked = value as? any Sanitizable { return checked.sanitized() as? Value }
            return value
        } catch {
            let stamp = Int(Date().timeIntervalSince1970)
            let copy = url.deletingPathExtension().appendingPathExtension("corrupt-\(stamp).json")
            try? FileManager.default.moveItem(at: url, to: copy)
            return nil
        }
    }

    @discardableResult
    func save(_ value: Value) -> Bool {
        do {
            try secureWrite(try JSONEncoder().encode(value), to: url)
            return true
        } catch {
            NSLog("PawIsland: cannot save \(url.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }
}

/// Writes through a 0600 temporary file and renames it over the destination.
func secureWrite(_ data: Data, to url: URL, mode: mode_t = 0o600) throws {
    let dir = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let tmp = dir.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
    let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL, mode)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    let written = data.withUnsafeBytes { buffer -> Bool in
        var offset = 0
        while offset < buffer.count {
            let n = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
            if n <= 0 { return false }
            offset += n
        }
        return true
    }
    fchmod(fd, mode)
    close(fd)
    if !written || rename(tmp.path, url.path) != 0 {
        unlink(tmp.path)
        throw POSIXError(.EIO)
    }
}

/// Calls back (on the main queue) when something in a directory is created, renamed or removed.
final class DirectoryWatcher {
    private var source: DispatchSourceFileSystemObject?

    init?(url: URL, onChange: @escaping () -> Void) {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return nil }
        let s = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        s.setEventHandler(handler: onChange)
        s.setCancelHandler { close(fd) }
        s.resume()
        source = s
    }

    deinit { source?.cancel() }
}
