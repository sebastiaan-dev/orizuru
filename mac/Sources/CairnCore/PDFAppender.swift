import Foundation

/// Adds to the end of a PDF, the way the format means it to be changed. What was there stays as it is, byte for byte,
/// while letting PDFKit write it again changes fonts and words, and makes most papers a lot larger.
struct PDFAppender {
    struct Unreadable: Error {}

    /// A value, and where it is in the bytes it came from.
    private struct Item {
        indirect enum Kind { case number(Double), name(String), array([Item]), dictionary([String: Item]), reference(Int, Int), other }
        var kind: Kind
        var range: Range<Int>

        var whole: Int? { if case .number(let n) = kind { Int(exactly: n) } else { nil } }
        var name: String? { if case .name(let n) = kind { n } else { nil } }
        var items: [Item]? { if case .array(let list) = kind { list } else { nil } }
        var reference: (number: Int, generation: Int)? { if case .reference(let n, let g) = kind { (n, g) } else { nil } }
        subscript(key: String) -> Item? { if case .dictionary(let entries) = kind { entries[key] } else { nil } }
    }

    private struct Source { var bytes: [UInt8]; var item: Item }
    private enum Place { case at(Int, generation: Int), packed(stream: Int, index: Int), free }

    private let bytes: [UInt8]
    private var places: [Int: Place] = [:]
    private var trailer: Item
    private let newest: Int
    private let usesStreams: Bool
    private var next: Int
    /// What gets added, by object number.
    private var added: [(number: Int, generation: Int, body: [UInt8])] = []
    private(set) var pages: [(number: Int, generation: Int)] = []

    init(_ data: Data) throws {
        bytes = [UInt8](data)
        guard let mark = Self.last("startxref", in: bytes) else { throw Unreadable() }
        var reader = Reader(bytes: bytes, at: mark + 9)
        guard let start = try reader.value().whole else { throw Unreadable() }
        newest = start
        (trailer, usesStreams, next) = (Item(kind: .other, range: 0..<0), try Reader(bytes: bytes, at: start).peek("xref") == false, 0)

        // The newest list of objects comes first, and leads to the older ones.
        var queue = [start], seen: Set<Int> = [], isFirst = true
        while !queue.isEmpty {
            let at = queue.removeFirst()
            guard seen.insert(at).inserted, bytes.indices.contains(at) else { continue }
            let section = try list(at)
            if isFirst { (trailer, isFirst) = (section, false) }
            queue += [section["XRefStm"]?.whole, section["Prev"]?.whole].compactMap(\.self)
        }
        // The words in a locked PDF would have to be locked too.
        guard trailer["Encrypt"] == nil, let root = trailer["Root"]?.reference else { throw Unreadable() }
        next = max(trailer["Size"]?.whole ?? 0, (places.keys.max() ?? 0) + 1)
        guard let top = try object(root.number).item["Pages"]?.reference else { throw Unreadable() }
        try walk(top, depth: 0)
    }

    /// Everything as it was, with what was added.
    var data: Data {
        guard !added.isEmpty else { return Data(bytes) }
        var out = bytes
        if out.last != 10 { out.append(10) }
        var offsets: [Int: (at: Int, generation: Int)] = [:]
        for object in added {
            offsets[object.number] = (out.count, object.generation)
            out += Array("\(object.number) \(object.generation) obj\n".utf8) + object.body + Array("\nendobj\n".utf8)
        }
        let start = out.count
        if usesStreams { offsets[next] = (start, 0) }
        var runs: [[Int]] = []
        for number in offsets.keys.sorted() { if let last = runs.last?.last, last + 1 == number { runs[runs.count - 1].append(number) } else { runs.append([number]) } }
        var shared = "/Size \(usesStreams ? next + 1 : next) /Prev \(newest)"
        for key in ["Root", "Info", "ID"] { if let item = trailer[key] { shared += " /\(key) \(String(String.UnicodeScalarView(bytes[item.range].map { Unicode.Scalar($0) })))" } }
        if usesStreams {
            let table = runs.joined().flatMap { number -> [UInt8] in
                let (at, generation) = offsets[number]!
                return [1] + withUnsafeBytes(of: UInt32(at).bigEndian, Array.init) + withUnsafeBytes(of: UInt16(generation).bigEndian, Array.init)
            }
            out += Self.latin("\(next) 0 obj\n<< /Type /XRef \(shared) /W [1 4 2] /Index [\(runs.map { "\($0[0]) \($0.count)" }.joined(separator: " "))] /Length \(table.count) >>\nstream\n") + table + Self.latin("\nendstream\nendobj\n")
        } else {
            out += Self.latin("xref\n")
            for run in runs { out += Self.latin("\(run[0]) \(run.count)\n" + run.map { String(format: "%010d %05d n \n", offsets[$0]!.at, offsets[$0]!.generation) }.joined()) }
            out += Self.latin("trailer\n<< \(shared) >>\n")
        }
        return Data(out + Self.latin("startxref\n\(start)\n%%EOF\n"))
    }

    // MARK: Adding

    mutating func add(_ body: String) -> Int {
        added.append((next, 0, Array(body.utf8)))
        next += 1
        return next - 1
    }

    mutating func add(annotations numbers: [Int], to page: Int) throws {
        guard pages.indices.contains(page) else { throw Unreadable() }
        let (number, generation) = pages[page], more = numbers.map { "\($0) 0 R" }.joined(separator: " ")
        let source = try object(number)
        func extended(_ list: Source) throws -> [UInt8] {
            guard list.item.items != nil else { throw Unreadable() }
            return list.bytes[list.item.range].dropLast() + Self.latin(" \(more)]")
        }
        if let old = source.item["Annots"], let (at, generation) = old.reference {
            // The list is kept apart from the page, so only that changes.
            let list = try object(at)
            added.append((at, generation, list.item.items == nil ? Self.latin("[\(more)]") : try extended(list)))
        } else if let old = source.item["Annots"], old.items != nil {
            let range = source.item.range
            added.append((number, generation, Array(source.bytes[range.lowerBound..<old.range.lowerBound]) + (try extended(Source(bytes: source.bytes, item: old))) + source.bytes[old.range.upperBound..<range.upperBound]))
        } else {
            guard source.item["Annots"] == nil else { throw Unreadable() }
            added.append((number, generation, source.bytes[source.item.range].dropLast(2) + Self.latin(" /Annots [\(more)] >>")))
        }
    }

    // MARK: Finding objects

    private mutating func walk(_ node: (number: Int, generation: Int), depth: Int) throws {
        guard depth < 60, pages.count < 100_000 else { throw Unreadable() }
        let item = try object(node.number)
        guard let kids = item.item["Kids"] else { return pages.append(node) }
        let list = try kids.items ?? kids.reference.flatMap { try object($0.number).item.items } ?? []
        for kid in list { if let next = kid.reference { try walk(next, depth: depth + 1) } }
    }

    private func object(_ number: Int) throws -> Source {
        switch places[number] {
        case .at(let at, _):
            var reader = Reader(bytes: bytes, at: at)
            guard try reader.value().whole == number, try reader.value().whole != nil, reader.take("obj") else { throw Unreadable() }
            return Source(bytes: bytes, item: try reader.value())
        case .packed(let stream, let index):
            let (head, content) = try self.stream(stream)
            guard let first = head["First"]?.whole else { throw Unreadable() }
            var reader = Reader(bytes: content, at: 0)
            for _ in 0..<index { _ = (try reader.value(), try reader.value()) }
            guard try reader.value().whole == number, let at = try reader.value().whole else { throw Unreadable() }
            reader.at = first + at
            return Source(bytes: content, item: try reader.value())
        case .free, nil: throw Unreadable()
        }
    }

    private func stream(_ number: Int) throws -> (Item, [UInt8]) {
        guard case .at(let at, _) = places[number] else { throw Unreadable() }
        var reader = Reader(bytes: bytes, at: at)
        guard try reader.value().whole == number, try reader.value().whole != nil, reader.take("obj") else { throw Unreadable() }
        return try content(&reader)
    }

    private func content(_ reader: inout Reader) throws -> (Item, [UInt8]) {
        let head = try reader.value()
        guard reader.take("stream") else { throw Unreadable() }
        var start = reader.at
        if start < bytes.count, bytes[start] == 13 { start += 1 }
        if start < bytes.count, bytes[start] == 10 { start += 1 }
        guard let length = try head["Length"]?.whole ?? head["Length"]?.reference.flatMap({ try object($0.number).item.whole }), length >= 0, start + length <= bytes.count else { throw Unreadable() }
        var data = Array(bytes[start..<(start + length)])
        let filter = head["Filter"]?.name ?? head["Filter"]?.items?.first?.name
        if let filter {
            guard filter == "FlateDecode", head["Filter"]?.items?.count ?? 1 == 1, data.count > 2, let plain = try? (Data(data.dropFirst(2)) as NSData).decompressed(using: .zlib) else { throw Unreadable() }
            data = [UInt8](plain as Data)
        }
        let settings = head["DecodeParms"].flatMap { $0.items?.first ?? $0 }
        if let predictor = settings?["Predictor"]?.whole, predictor > 1 { data = try Self.restored(data, predictor, settings?["Columns"]?.whole ?? 1) }
        return (head, data)
    }

    /// Lists are stored as differences from the row above, which is how PNG does it.
    private static func restored(_ data: [UInt8], _ predictor: Int, _ columns: Int) throws -> [UInt8] {
        guard predictor >= 10, columns > 0 else { throw Unreadable() }
        var out: [UInt8] = [], above = [UInt8](repeating: 0, count: columns)
        for start in stride(from: 0, to: data.count - columns, by: columns + 1) {
            var row = Array(data[(start + 1)...(start + columns)])
            for i in 0..<columns {
                let (left, up, corner) = (i > 0 ? Int(row[i - 1]) : 0, Int(above[i]), i > 0 ? Int(above[i - 1]) : 0)
                let guess: Int
                switch data[start] {
                case 0: guess = 0
                case 1: guess = left
                case 2: guess = up
                case 3: guess = (left + up) / 2
                case 4:
                    let p = left + up - corner, (a, b, c) = (abs(p - left), abs(p - up), abs(p - corner))
                    guess = a <= b && a <= c ? left : b <= c ? up : corner
                default: throw Unreadable()
                }
                row[i] = row[i] &+ UInt8(truncatingIfNeeded: guess)
            }
            out += row
            above = row
        }
        return out
    }

    /// Reads one list of where objects are. Those already known are newer.
    private mutating func list(_ at: Int) throws -> Item {
        var reader = Reader(bytes: bytes, at: at)
        if reader.take("xref") {
            while !reader.take("trailer") {
                guard let first = try reader.value().whole, let count = try reader.value().whole, count >= 0 else { throw Unreadable() }
                for number in first..<(first + count) {
                    guard let place = try reader.value().whole, let generation = try reader.value().whole else { throw Unreadable() }
                    let used = reader.take("n")
                    guard used || reader.take("f") else { throw Unreadable() }
                    if places[number] == nil { places[number] = used ? .at(place, generation: generation) : .free }
                }
            }
            return try reader.value()
        }
        guard try reader.value().whole != nil, try reader.value().whole != nil, reader.take("obj") else { throw Unreadable() }
        let (head, table) = try content(&reader)
        guard let widths = head["W"]?.items?.compactMap(\.whole), widths.count == 3, widths.allSatisfy({ (0...8).contains($0) }) else { throw Unreadable() }
        let index = head["Index"]?.items?.compactMap(\.whole) ?? [0, head["Size"]?.whole ?? 0], width = widths.reduce(0, +)
        guard width > 0, index.count.isMultiple(of: 2) else { throw Unreadable() }
        var row = 0
        for part in stride(from: 0, to: index.count, by: 2) {
            for number in index[part]..<(index[part] + max(index[part + 1], 0)) {
                guard row + width <= table.count else { return head }
                var at = row
                let fields = widths.map { w -> Int in defer { at += w }; return table[at..<(at + w)].reduce(0) { $0 << 8 | Int($1) } }
                row += width
                guard places[number] == nil else { continue }
                switch widths[0] == 0 ? 1 : fields[0] {
                case 1: places[number] = .at(fields[1], generation: fields[2])
                case 2: places[number] = .packed(stream: fields[1], index: fields[2])
                default: places[number] = .free
                }
            }
        }
        return head
    }

    private static func latin(_ text: String) -> [UInt8] { text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) } }

    private static func last(_ word: String, in bytes: [UInt8]) -> Int? {
        let word = Array(word.utf8)
        guard bytes.count > word.count else { return nil }
        return (max(0, bytes.count - 4096)...(bytes.count - word.count)).last { bytes[$0..<($0 + word.count)].elementsEqual(word) }
    }

    // MARK: Reading values

    private struct Reader {
        let bytes: [UInt8]
        var at: Int

        init(bytes: [UInt8], at: Int) { (self.bytes, self.at) = (bytes, at) }

        private static func isSpace(_ b: UInt8) -> Bool { b == 32 || (9...13).contains(b) || b == 0 }
        private static func ends(_ b: UInt8) -> Bool { isSpace(b) || "()<>[]{}/%".utf8.contains(b) }

        private mutating func skip() {
            while at < bytes.count {
                if Self.isSpace(bytes[at]) { at += 1 } else if bytes[at] == 37 { while at < bytes.count, bytes[at] != 10, bytes[at] != 13 { at += 1 } } else { return }
            }
        }

        func peek(_ word: String) -> Bool { var copy = self; return copy.take(word) }

        mutating func take(_ word: String) -> Bool {
            skip()
            let end = at + word.utf8.count
            guard at >= 0, end <= bytes.count, bytes[at..<end].elementsEqual(word.utf8), end == bytes.count || Self.ends(bytes[end]) || !(bytes[end - 1] > 64) else { return false }
            at = end
            return true
        }

        mutating func value(_ depth: Int = 0) throws -> Item {
            skip()
            guard at >= 0, at < bytes.count, depth < 100 else { throw Unreadable() }
            let start = at
            switch bytes[at] {
            case UInt8(ascii: "/"):
                at += 1
                var name: [UInt8] = []
                while at < bytes.count, !Self.ends(bytes[at]) {
                    if bytes[at] == 35, at + 2 < bytes.count, let code = UInt8(String(decoding: bytes[(at + 1)...(at + 2)], as: UTF8.self), radix: 16) { name.append(code); at += 3 } else { name.append(bytes[at]); at += 1 }
                }
                return Item(kind: .name(String(decoding: name, as: UTF8.self)), range: start..<at)
            case UInt8(ascii: "["):
                at += 1
                var list: [Item] = []
                while true {
                    skip()
                    guard at < bytes.count else { throw Unreadable() }
                    if bytes[at] == UInt8(ascii: "]") { at += 1; return Item(kind: .array(list), range: start..<at) }
                    list.append(try value(depth + 1))
                }
            case UInt8(ascii: "<") where at + 1 < bytes.count && bytes[at + 1] == UInt8(ascii: "<"):
                at += 2
                var entries: [String: Item] = [:]
                while true {
                    skip()
                    guard at + 1 < bytes.count else { throw Unreadable() }
                    if bytes[at] == UInt8(ascii: ">"), bytes[at + 1] == UInt8(ascii: ">") { at += 2; return Item(kind: .dictionary(entries), range: start..<at) }
                    guard let key = try value(depth + 1).name else { throw Unreadable() }
                    entries[key] = try value(depth + 1)
                }
            case UInt8(ascii: "<"):
                while at < bytes.count, bytes[at] != UInt8(ascii: ">") { at += 1 }
                at += 1
                return Item(kind: .other, range: start..<min(at, bytes.count))
            case UInt8(ascii: "("):
                var open = 0
                while at < bytes.count {
                    switch bytes[at] {
                    case 92: at += 1
                    case 40: open += 1
                    case 41: open -= 1
                    default: break
                    }
                    at += 1
                    if open == 0 { return Item(kind: .other, range: start..<min(at, bytes.count)) }
                }
                throw Unreadable()
            default:
                while at < bytes.count, !Self.ends(bytes[at]) { at += 1 }
                guard at > start else { throw Unreadable() }
                let range = start..<at
                guard let number = Double(String(decoding: bytes[range], as: UTF8.self)) else { return Item(kind: .other, range: range) }
                // "12 0 R" is one value.
                if number >= 0, let first = Int(exactly: number) {
                    var ahead = self
                    ahead.skip()
                    let second = ahead.at
                    while ahead.at < bytes.count, (48...57).contains(bytes[ahead.at]) { ahead.at += 1 }
                    if ahead.at > second, ahead.at - second < 6, let generation = Int(String(decoding: bytes[second..<ahead.at], as: UTF8.self)), ahead.take("R") {
                        at = ahead.at
                        return Item(kind: .reference(first, generation), range: start..<at)
                    }
                }
                return Item(kind: .number(number), range: range)
            }
        }
    }
}
