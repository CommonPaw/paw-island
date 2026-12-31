import Foundation

/// Finds the members of a JSON object's top level, so one of them can be changed without rewriting the rest.
struct JSONMembers {
    struct Member {
        var key: String
        /// Byte offsets: the opening quote of the key, and the value.
        var start: Int
        var value: Range<Int>
    }

    var members: [Member] = []
    /// The offsets of the braces.
    var open = 0
    var close = 0

    /// nil unless `data` is one valid JSON object in UTF-8.
    init?(_ data: Data) {
        let bytes = [UInt8](data)
        guard (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return nil }
        var i = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0

        func skipSpace() {
            while i < bytes.count && (bytes[i] == 32 || bytes[i] == 9 || bytes[i] == 10 || bytes[i] == 13) { i += 1 }
        }
        func skipString() -> Bool {
            guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { return false }
            i += 1
            while i < bytes.count {
                if bytes[i] == UInt8(ascii: "\\") { i += 2; continue }
                i += 1
                if bytes[i - 1] == UInt8(ascii: "\"") { return true }
            }
            return false
        }
        func skipValue() -> Bool {
            var depth = 0
            while i < bytes.count {
                switch bytes[i] {
                case UInt8(ascii: "\""):
                    if !skipString() { return false }
                    if depth == 0 { return true }
                    continue
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    if depth == 0 { return true }
                    depth -= 1
                    if depth == 0 { i += 1; return true }
                case UInt8(ascii: ","), 32, 9, 10, 13:
                    if depth == 0 { return true }
                default: break
                }
                i += 1
            }
            return false
        }

        skipSpace()
        guard i < bytes.count, bytes[i] == UInt8(ascii: "{") else { return nil }
        open = i
        i += 1
        while true {
            skipSpace()
            guard i < bytes.count else { return nil }
            if bytes[i] == UInt8(ascii: "}") { close = i; return }
            if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
            let start = i
            guard skipString(), let key = try? JSONSerialization.jsonObject(with: Data(bytes[start..<i]), options: .fragmentsAllowed) as? String else { return nil }
            skipSpace()
            guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { return nil }
            i += 1
            skipSpace()
            let from = i
            guard skipValue() else { return nil }
            members.append(Member(key: key, start: start, value: from..<i))
        }
    }

    /// Indices of the members called `key`.
    func indices(_ key: String) -> [Int] { members.indices.filter { members[$0].key == key } }

    /// `data` with `key` set to the raw JSON `value`; everything else stays byte for byte.
    func setting(_ key: String, to value: Data, in data: Data) -> Data {
        var result = data
        let base = data.startIndex
        if let i = indices(key).first {
            let range = members[i].value
            result.replaceSubrange(base + range.lowerBound..<base + range.upperBound, with: value)
            return result
        }
        var text = Data("\n  \"\(key)\": ".utf8)
        text.append(value)
        if let last = members.last {
            text.insert(UInt8(ascii: ","), at: text.startIndex)
            result.insert(contentsOf: text, at: base + last.value.upperBound)
        } else {
            text.append(UInt8(ascii: "\n"))
            result.replaceSubrange(base + open + 1..<base + close, with: text)
        }
        return result
    }

    /// `data` without `key`: the exact reverse of adding it with `setting`.
    func removing(_ key: String, from data: Data) -> Data {
        guard let i = indices(key).first else { return data }
        var result = data
        let base = data.startIndex
        let cut: Range<Int>
        if i > 0 { cut = members[i - 1].value.upperBound..<members[i].value.upperBound }
        else if members.count > 1 { cut = members[0].start..<members[1].start }
        else { cut = open + 1..<close }
        result.removeSubrange(base + cut.lowerBound..<base + cut.upperBound)
        return result
    }
}
