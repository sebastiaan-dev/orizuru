import Foundation

/// Orizuru's additions to Markdown: `$math$` and `$$display math$$`.
/// They are swapped for private-use characters before a Markdown parser sees the text,
/// so underscores and backslashes in formulas survive. Code is left alone.
public struct Markup: Sendable {
    public enum Piece: Hashable, Sendable {
        case math(tex: String, display: Bool)
    }

    public static let pieceStart: Character = "\u{E000}"
    public static let pieceEnd: Character = "\u{E001}"

    public private(set) var text = ""
    public private(set) var pieces: [Piece] = []

    public init(_ source: String) {
        let s = Scanner(source)
        text = walk(s, 0, s.count)
    }

    private mutating func walk(_ s: Scanner, _ from: Int, _ to: Int) -> String {
        var out = ""
        var i = from
        var plain = from
        func flush() -> String { s.slice(plain, i) }
        while i < to {
            if let span = s.span(at: i, limit: to) {
                guard let math = span.math else { i = span.end; continue }
                out += flush() + put(.math(tex: math.tex, display: math.display))
                i = span.end
                plain = i
            } else {
                i += 1
            }
        }
        return out + flush()
    }

    private mutating func put(_ piece: Piece) -> String {
        pieces.append(piece)
        return "\(Self.pieceStart)\(pieces.count - 1)\(Self.pieceEnd)"
    }
}

private struct Scanner {
    private let units: [UInt16]
    var count: Int { units.count }

    init(_ source: String) { units = Array(source.utf16) }

    struct Span { var end: Int; var math: (tex: String, display: Bool)? }

    func slice(_ from: Int, _ to: Int) -> String { String(decoding: units[from..<to], as: UTF16.self) }
    private func trimmed(_ from: Int, _ to: Int) -> String { slice(from, to).trimmingCharacters(in: .whitespacesAndNewlines) }

    private subscript(i: Int) -> Character? { i < units.count ? UnicodeScalar(units[i]).map(Character.init) : nil }
    private func starts(_ text: StaticString, at i: Int) -> Bool {
        let bytes = UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)
        return i + bytes.count <= units.count && bytes.indices.allSatisfy { units[i + $0] == UInt16(bytes[$0]) }
    }

    /// The escape, code or math starting exactly at `i`, if any.
    func span(at i: Int, limit: Int) -> Span? {
        switch self[i] {
        case "\\": return i + 1 < limit ? Span(end: i + 2) : nil
        case "`":
            func run(_ from: Int) -> Int { var j = from; while self[j] == "`" { j += 1 }; return j - from }
            let ticks = run(i)
            var j = i + ticks
            while j < limit {
                let length = run(j)
                if length == ticks, j + ticks <= limit { return Span(end: j + ticks) }
                j += max(length, 1)
            }
            return Span(end: min(i + ticks, limit))
        case "$":
            if self[i + 1] == "$" {
                guard let close = (i + 2..<max(limit - 1, i + 2)).first(where: { starts("$$", at: $0) }) else { return nil }
                let tex = trimmed(i + 2, close)
                return tex.isEmpty ? nil : Span(end: close + 2, math: (tex, true))
            }
            // As in Pandoc, "$5 and $10" is money: math hugs its dollars and no digit follows.
            guard let first = self[i + 1], !first.isWhitespace else { return nil }
            var j = i + 1
            while j < limit {
                if self[j] == "\\" { j += 2; continue }
                if starts("\n\n", at: j) { return nil }
                if self[j] == "$" {
                    let digitFollows = self[j + 1].map { ("0"..."9").contains($0) } ?? false
                    if self[j - 1]?.isWhitespace == true || digitFollows { return nil }
                    return Span(end: j + 1, math: (slice(i + 1, j), false))
                }
                j += 1
            }
            return nil
        default: return nil
        }
    }
}
