import Foundation
import PDFKit

/// The list of references at the end of a PDF.
public struct Bibliography: Sendable {
    public struct Entry: Hashable, Sendable, Identifiable {
        /// The number papers are cited by, or nil where they go by author and year.
        public var number: Int?
        public var text: String
        /// Where it starts: the page, and the character on it.
        public var page: Int
        public var start: Int
        public var id: Int { page << 20 | start }
    }

    public let entries: [Entry]

    public init(entries: [Entry] = []) { self.entries = entries }

    public init(_ document: PDFDocument) {
        let lines = Self.lines(document)
        let starts = Self.headings(lines).reversed().lazy.map { Self.numbered(lines, from: $0) }.first { $0.count > 2 } ?? Self.numbered(lines, from: nil)
        entries = Self.entries(lines, starts.count > 2 ? starts : Self.linked(document, lines))
    }

    public func entry(_ number: Int) -> Entry? { entries.indices.contains(number - 1) && entries[number - 1].number == number ? entries[number - 1] : entries.first { $0.number == number } }

    /// The entry a link inside the PDF leads to.
    public func entry(page: Int, character: Int) -> Entry? {
        guard let first = entries.first, (first.page, first.start) <= (page, character) || first.page == page else { return nil }
        return entries.last { ($0.page, $0.start) <= (page, character) } ?? first
    }

    // MARK: Reading

    private struct Line { var text: String; var page: Int; var start: Int }

    /// From the references on, without the headers and footers that would end up in the middle of one.
    private static func lines(_ document: PDFDocument) -> [Line] {
        var seen: [String: Set<Int>] = [:], titled: [Int] = []
        for page in 0..<document.pageCount {
            autoreleasepool {
                for line in (document.page(at: page)?.string ?? "").split(whereSeparator: \.isNewline) where line.count < 160 {
                    if isTitle(line.trimmed), titled.last != page { titled.append(page) }
                    seen[key(line), default: []].insert(page)
                }
            }
        }
        // Books repeat it at the top of each page, so it's the first of the last ones that follow each other.
        let first = titled.indices.last { $0 == 0 || titled[$0] - titled[$0 - 1] > 2 }.map { titled[$0] }
        // Scans can lose the heading, but it's never in the first half.
        return ((first ?? document.pageCount / 2)..<max(document.pageCount, 1)).flatMap { page in
            autoreleasepool { document.page(at: page).map { layout($0, page) } ?? [] }
        }
        .filter { line in
            let name = key(line.text)
            // Page numbers are short. The end of a DOI isn't.
            if name.isEmpty { return line.text.count > 4 || line.text.contains { "[]().".contains($0) } }
            return name.count < 12 || (seen[name]?.count ?? 0) < 3
        }
    }

    private static func key(_ line: some StringProtocol) -> String { String(line.lowercased().filter(\.isLetter)) }

    /// The lines of a page in the order you'd read them. A PDF may hold its text in any order: all numbers first,
    /// or both columns at once. Where each letter is on the page can be trusted.
    private static func layout(_ page: PDFPage, _ number: Int) -> [Line] {
        struct Piece { var text: String; var start: Int; var box: CGRect }
        let text = (page.string ?? "") as NSString
        var pieces: [Piece] = [], fresh = true
        for i in 0..<text.length {
            let unit = text.character(at: i)
            let letter = Unicode.Scalar(unit).map { CharacterSet.whitespacesAndNewlines.contains($0) } != true
            guard letter else { if unit == 10 || unit == 13 { fresh = true } else if !fresh { pieces[pieces.count - 1].text += " " }; continue }
            // PDFKit's own index of characters leaves out line breaks, so it can't be used with the text.
            let box = page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page) ?? .zero
            let sign = text.substring(with: NSRange(location: i, length: 1))
            if let last = pieces.last, box.width > 0 {
                let tall = max(last.box.height, box.height, 1)
                // Another line, another column, or back to where the line began.
                if !level(box, last.box) || box.minX - last.box.maxX > tall * 1.6 || box.minX < last.box.maxX - tall * 2 { fresh = true }
            }
            if fresh || pieces.isEmpty { pieces.append(Piece(text: sign, start: i, box: box)); fresh = false } else {
                pieces[pieces.count - 1].text += sign
                if box.width > 0 { pieces[pieces.count - 1].box = pieces[pieces.count - 1].box.union(box) }
            }
        }
        pieces.removeAll { $0.box.width <= 0 }
        guard !pieces.isEmpty else { return [] }
        let middle = page.bounds(for: .cropBox).midX
        let wide = pieces.count { $0.box.minX < middle - 12 && $0.box.maxX > middle + 12 }
        let columns = wide * 5 < pieces.count
        let column = { (piece: Piece) in columns && piece.box.midX > middle ? 1 : 0 }
        let sorted = pieces.sorted { (column($0), -$0.box.midY) < (column($1), -$1.box.midY) }
        var rows: [[Piece]] = []
        for piece in sorted {
            if let row = rows.last?.first, column(row) == column(piece), level(piece.box, row.box) || level(row.box, piece.box) { rows[rows.count - 1].append(piece) } else { rows.append([piece]) }
        }
        return rows.map { row in
            let row = row.sorted { $0.box.minX < $1.box.minX }
            return Line(text: row.map(\.text.trimmed).joined(separator: " "), page: number, start: row[0].start)
        }
    }

    /// Whether something is on a line, be it a full stop at the bottom or a quote at the top.
    private static func level(_ box: CGRect, _ line: CGRect) -> Bool { box.midY > line.minY - 1 && box.midY < line.maxY + 1 }

    private static func headings(_ lines: [Line]) -> [Int] { lines.indices.filter { isTitle(lines[$0].text) } }

    private static func isTitle(_ line: String) -> Bool {
        line.count < 40 && ["references", "bibliography", "literaturecited", "referencesandnotes", "referencesandbibliography"].contains(key(line))
    }

    /// Lines that start with 1, 2, 3 and so on. Counting along is what tells them from a year or a page number.
    private static func numbered(_ lines: [Line], from heading: Int?) -> [(line: Int, number: Int, skip: Int)] {
        func run(_ first: Int, _ bracket: Bool) -> [(line: Int, number: Int, skip: Int)] {
            var found: [(line: Int, number: Int, skip: Int)] = []
            for i in first..<lines.count {
                // One can get lost in a strange font. Without brackets that's too easily something else.
                guard let (number, skip) = label(lines[i].text, bracket), case let last = found.last?.number ?? 0, number > last, number <= last + (bracket && last > 0 ? 3 : 1) else { continue }
                found.append((i, number, skip))
            }
            return found
        }
        if let heading {
            // The first few lines show how this paper does it.
            for i in (heading + 1)..<min(heading + 8, lines.count) { for bracket in [true, false] where label(lines[i].text, bracket)?.number == 1 { return run(i, bracket) } }
            return []
        }
        // Scans can lose the heading. Then it's the last list of its kind.
        return lines.indices.reversed().lazy.filter { label(lines[$0].text, true)?.number == 1 }.map { run($0, true) }.first { $0.count > 4 } ?? []
    }

    private static func label(_ line: String, _ bracket: Bool) -> (number: Int, skip: Int)? {
        var rest = Substring(line)
        if bracket { guard rest.first == "[" else { return nil }; rest = rest.dropFirst().drop { $0 == " " } }
        let digits = rest.prefix { $0.isASCII && $0.isNumber }
        guard (1...3).contains(digits.count), let number = Int(digits), number > 0 else { return nil }
        rest = rest.dropFirst(digits.count).drop { $0 == " " }
        if bracket { guard rest.first == "]" else { return nil }; rest = rest.dropFirst() } else {
            if rest.first == "." || rest.first == ")" { rest = rest.dropFirst() } else if !rest.isEmpty, line.count == digits.count { return nil }
            guard rest.isEmpty || rest.drop(while: { $0 == " " }).first.map({ $0.isLetter || $0 == "\"" || $0 == "“" }) == true else { return nil }
        }
        return (number, line.count - rest.count)
    }

    /// Without numbers, the links from the text show where each one starts.
    private static func linked(_ document: PDFDocument, _ lines: [Line]) -> [(line: Int, number: Int, skip: Int)] {
        guard let heading = headings(lines).last, heading + 1 < lines.count else { return [] }
        let first = lines[heading]
        var spots: Set<[Int]> = []
        for i in 0..<document.pageCount {
            guard let page = document.page(at: i) else { continue }
            for link in page.annotations where link.type == "Link" {
                guard let spot = document.spot(of: link), (spot.page, spot.character) > (first.page, first.start) else { continue }
                spots.insert([spot.page, spot.character])
            }
        }
        var starts: [Int] = []
        for spot in spots.sorted(by: { ($0[0], $0[1]) < ($1[0], $1[1]) }) {
            if let line = lines.lastIndex(where: { ($0.page, $0.start) <= (spot[0], spot[1]) }), line > heading, line != starts.last { starts.append(line) }
        }
        return starts.count > 2 ? starts.map { ($0, 0, 0) } : []
    }

    private static func entries(_ lines: [Line], _ starts: [(line: Int, number: Int, skip: Int)]) -> [Entry] {
        starts.enumerated().map { i, start in
            let next = i + 1 < starts.count ? starts[i + 1].line : lines.count
            // The last one is followed by whatever else is in there.
            let end = min(next, start.line + (i + 1 < starts.count ? 14 : 6))
            var parts = [String(lines[start.line].text.dropFirst(start.skip))]
            for line in lines[(start.line + 1)..<max(end, start.line + 1)] {
                if i + 1 == starts.count, isHeading(line.text) || (parts.last?.hasSuffix(".") == true && line.page != lines[start.line].page) { break }
                parts.append(line.text)
            }
            return Entry(number: start.number > 0 ? start.number : nil, text: joined(parts), page: lines[start.line].page, start: lines[start.line].start)
        }
        .filter { $0.text.contains(where: \.isLetter) }
    }

    private static func isHeading(_ line: String) -> Bool {
        line.count < 60 && (line.hasPrefix("Appendix") || line.hasPrefix("APPENDIX") || line.hasPrefix("Received") || line.firstMatch(of: /^[A-Z](?:\.\d+)*\.?\s+[A-Z][A-Za-z ]+$/) != nil || (line == line.uppercased() && line.contains { $0.isLetter } && line.count > 6))
    }

    /// One flowing text, with words and addresses that were split over two lines in one piece again.
    private static func joined(_ parts: [String]) -> String {
        parts.map(\.trimmed).filter { !$0.isEmpty }.reduce(into: "") { text, line in
            let last = text.split(separator: " ").last ?? ""
            if (last.hasSuffix("https:") || last.hasSuffix("http:")) && line.hasPrefix("//") || last.hasSuffix("10.") && line.firstMatch(of: /^\d{4,9}\//) != nil { text += line }
            else if last.contains("://") || last.contains("doi.org/") || last.hasPrefix("10."), !last.hasSuffix("."), !last.hasSuffix(","), line.prefix(while: { $0 != " " }).contains(where: { $0.isNumber || "/._-".contains($0) }) { text += line }
            else if text.hasSuffix("-"), line.first?.isLowercase == true { text.removeLast(); text += line }
            else if text.hasSuffix("-"), text.dropLast().last?.isLetter == true { text += line }
            else { text += (text.isEmpty ? "" : " ") + line }
        }
        .replacing(/(\p{Ll})- (?!and\b|or\b|to\b)(\p{Ll})/) { "\($0.1)\($0.2)" }
        .precomposedStringWithCompatibilityMapping.trimmed
    }
}

extension PDFDocument {
    /// Where a link inside this PDF leads.
    public func spot(of link: PDFAnnotation) -> (page: Int, character: Int)? {
        guard let destination = link.destination ?? (link.action as? PDFActionGoTo)?.destination, let page = destination.page else { return nil }
        let index = index(for: page)
        guard index != NSNotFound else { return nil }
        let box = page.bounds(for: .cropBox)
        // They point just above the line, sometimes a little to its left.
        let y = destination.point.y > box.maxY || destination.point.y == kPDFDestinationUnspecifiedValue ? box.maxY - 1 : destination.point.y
        let x = destination.point.x == kPDFDestinationUnspecifiedValue || destination.point.x < 0 ? box.minX : destination.point.x
        for down in stride(from: 5.0, through: 25, by: 5) {
            for across in [4.0, 14, 30] {
                if let character = page.character(at: CGPoint(x: x + across, y: y - down)) { return (index, character) }
            }
        }
        return nil
    }
}

extension PDFPage {
    /// Where in the page's text the word at this point is.
    public func character(at point: CGPoint) -> Int? {
        guard let word = selectionForWord(at: point), word.numberOfTextRanges(on: self) > 0 else { return nil }
        return word.range(at: 0, on: self).location
    }
}
