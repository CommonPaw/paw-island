import AppKit
import Observation

struct RGB: Codable, Equatable {
    var r: Int, g: Int, b: Int
}

extension RGB: Sanitizable {
    func sanitized() -> RGB? {
        func clamp(_ v: Int) -> Int { min(max(v, 0), 255) }
        return RGB(r: clamp(r), g: clamp(g), b: clamp(b))
    }
}

enum ColorMath {
    static func hex(_ c: RGB) -> String { String(format: "#%02X%02X%02X", c.r, c.g, c.b) }
    static func rgb(_ c: RGB) -> String { "rgb(\(c.r), \(c.g), \(c.b))" }

    static func hslValues(_ c: RGB) -> (h: Int, s: Int, l: Int) {
        let r = Double(c.r) / 255, g = Double(c.g) / 255, b = Double(c.b) / 255
        let hi = max(r, g, b), lo = min(r, g, b), delta = hi - lo
        let l = (hi + lo) / 2
        var h = 0.0, s = 0.0
        if delta > 0 {
            s = delta / (1 - abs(2 * l - 1))
            if hi == r { h = ((g - b) / delta).truncatingRemainder(dividingBy: 6) }
            else if hi == g { h = (b - r) / delta + 2 }
            else { h = (r - g) / delta + 4 }
            h *= 60
            if h < 0 { h += 360 }
        }
        return (Int(h.rounded()) % 360, Int((s * 100).rounded()), Int((l * 100).rounded()))
    }

    static func hsl(_ c: RGB) -> String {
        let v = hslValues(c)
        return "hsl(\(v.h), \(v.s)%, \(v.l)%)"
    }

    static func parseHex(_ text: String) -> RGB? {
        var s = Substring(text.trimmingCharacters(in: .whitespaces))
        guard s.first == "#", s.count == 7 || s.count == 4 else { return nil }
        s = s.dropFirst()
        var digits = String(s)
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        guard digits.allSatisfy(\.isHexDigit), let v = Int(digits, radix: 16) else { return nil }
        return RGB(r: v >> 16, g: (v >> 8) & 255, b: v & 255)
    }
}

@Observable
final class ColorService {
    var current: RGB?
    var recent: [RGB] = []

    @ObservationIgnored private let store: JSONStore<[RGB]>
    @ObservationIgnored private var enabled = false
    @ObservationIgnored private var sampler: NSColorSampler?

    init(dir: URL = Paths.dataDir) { store = JSONStore("colors", dir: dir) }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on { recent = store.load() ?? []; current = recent.first } else { recent = []; current = nil }
    }

    func reload() {
        guard enabled, let loaded = store.load(), loaded != recent else { return }
        recent = loaded
        if current == nil { current = loaded.first }
    }

    func pick() {
        let s = NSColorSampler()
        sampler = s
        IslandHolds.shared.begin(.sampler)
        s.show { [weak self] color in
            DispatchQueue.main.async {
                IslandHolds.shared.end(.sampler)
                self?.sampler = nil
                if let c = color?.usingColorSpace(.sRGB) {
                    self?.add(RGB(r: Int((c.redComponent * 255).rounded()), g: Int((c.greenComponent * 255).rounded()), b: Int((c.blueComponent * 255).rounded())))
                }
            }
        }
    }

    func add(_ color: RGB) {
        current = color
        recent.removeAll { $0 == color }
        recent.insert(color, at: 0)
        if recent.count > 10 { recent.removeLast(recent.count - 10) }
        store.save(recent)
    }

    func clearRecent() {
        recent = []
        store.save(recent)
    }

    func demo(_ list: [RGB]) { recent = list; current = list.first }
}
