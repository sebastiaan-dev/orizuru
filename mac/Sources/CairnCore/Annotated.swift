import AppKit
import PDFKit

/// A copy of a PDF with your highlights in it, for other people and other apps. The one in the library stays as it is.
public enum Annotated {
    public static func write(_ pdf: URL, with marks: [Highlight], to place: URL) throws {
        let draft = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: draft) }
        let marks = marks.filter { !$0.rects.isEmpty }
        // Damaged and protected PDFs have to be written anew.
        if (try? append(marks, to: pdf, at: draft)) != true, !rewrite(pdf, marks, draft) { throw LookupError("This PDF doesn't allow a copy with highlights.") }
        // Whole or not at all, also when it replaces an earlier one.
        if FileManager.default.fileExists(atPath: place.path) { _ = try FileManager.default.replaceItemAt(place, withItemAt: draft) } else { try FileManager.default.moveItem(at: draft, to: place) }
    }

    /// False if the result isn't what it should be.
    static func append(_ marks: [Highlight], to pdf: URL, at draft: URL) throws -> Bool {
        var file = try PDFAppender(try Data(contentsOf: pdf))
        for (page, marks) in Dictionary(grouping: marks, by: \.page).sorted(by: { $0.key < $1.key }) {
            guard file.pages.indices.contains(page) else { return false }
            let numbers = marks.map { mark in
                let look = file.add(mark.look)
                return file.add(mark.annotation(on: file.pages[page], look: look))
            }
            try file.add(annotations: numbers, to: page)
        }
        try file.data.write(to: draft)
        return holds(marks, draft, like: pdf)
    }

    private static func rewrite(_ pdf: URL, _ marks: [Highlight], _ draft: URL) -> Bool {
        guard let document = PDFDocument(url: pdf) else { return false }
        for mark in marks {
            guard let page = document.page(at: mark.page) else { continue }
            let note = PDFAnnotation(bounds: mark.whole, forType: .highlight, withProperties: nil)
            note.quadrilateralPoints = mark.corners(in: mark.whole)
            note.color = NSColor(srgbRed: mark.ink.marker.0, green: mark.ink.marker.1, blue: mark.ink.marker.2, alpha: 1)
            note.userName = NSFullUserName()
            if !mark.comment.isEmpty { note.contents = mark.comment }
            page.addAnnotation(note)
        }
        return document.write(to: draft) && holds(marks, draft, like: pdf)
    }

    private static func holds(_ marks: [Highlight], _ draft: URL, like pdf: URL) -> Bool {
        guard let new = PDFDocument(url: draft), let old = PDFDocument(url: pdf), new.pageCount == old.pageCount else { return false }
        func count(_ document: PDFDocument, _ page: Int) -> Int { document.page(at: page)?.annotations.count { $0.type == "Highlight" } ?? 0 }
        return Dictionary(grouping: marks, by: \.page).allSatisfy { count(new, $0.key) == count(old, $0.key) + $0.value.count }
    }

    /// "Leis et al. 2015 - How Good Are Query Optimizers, Really.pdf"
    public static func name(for details: Details) -> String {
        let who = [details.byline, details.year].filter { !$0.isEmpty }.joined(separator: " ")
        let name = [who, details.title].filter { !$0.isEmpty }.joined(separator: " - ").map { "/:\\?*\"<>|\n".contains($0) ? " " : String($0) }.joined()
        let tidy = name.split(separator: " ").joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return (tidy.isEmpty ? "Paper" : String(tidy.prefix(120)).trimmed) + ".pdf"
    }
}

extension Highlight {
    /// The box around all its lines.
    public var whole: CGRect { rects.dropFirst().reduce(rects.first ?? .zero) { $0.union($1) } }

    /// The corners of each line, from the corner of `whole`, in the order PDFs want them.
    public func corners(in whole: CGRect) -> [NSValue] {
        rects.flatMap(Self.corners).map { NSValue(point: CGPoint(x: $0.x - whole.minX, y: $0.y - whole.minY)) }
    }

    private static func corners(_ r: CGRect) -> [CGPoint] { [CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY)] }

    private static func numbers(_ values: [CGFloat]) -> String { values.map { String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), $0) }.joined(separator: " ") }
    private var box: String { "[" + Self.numbers([whole.minX, whole.minY, whole.maxX, whole.maxY]) + "]" }
    private var colour: String { Self.numbers([ink.marker.0, ink.marker.1, ink.marker.2]) }

    /// How to draw it, for apps that don't know how themselves. It darkens what's under it, so the words stay black.
    fileprivate var look: String {
        let drawing = "/Marker gs \(colour) rg " + rects.map { Self.numbers([$0.minX, $0.minY, $0.width, $0.height]) + " re" }.joined(separator: " ") + " f"
        return "<< /Type /XObject /Subtype /Form /BBox \(box) /Group << /S /Transparency >> /Resources << /ExtGState << /Marker << /Type /ExtGState /BM /Multiply >> >> >> /Length \(drawing.utf8.count) >>\nstream\n\(drawing)\nendstream"
    }

    fileprivate func annotation(on page: (number: Int, generation: Int), look: Int) -> String {
        // In a form that holds any alphabet.
        func text(_ words: String) -> String { "<FEFF" + words.utf16.map { String(format: "%04X", $0) }.joined() + ">" }
        let day = DateFormatter()
        (day.locale, day.timeZone, day.dateFormat) = (Locale(identifier: "en_US_POSIX"), TimeZone(identifier: "UTC"), "'D:'yyyyMMddHHmmss'Z'")
        let made = day.string(from: Date(timeIntervalSince1970: Double(created) / 1000))
        return "<< /Type /Annot /Subtype /Highlight /Rect \(box) /QuadPoints [\(Self.numbers(rects.flatMap(Self.corners).flatMap { [$0.x, $0.y] }))] /C [\(colour)] /F 4 /P \(page.number) \(page.generation) R /NM \(text(id)) /T \(text(NSFullUserName())) /M (\(made)) /CreationDate (\(made))" + (comment.isEmpty ? "" : " /Contents \(text(comment))") + " /AP << /N \(look) 0 R >> >>"
    }
}

extension Ink {
    /// Light enough to read through, as red, green and blue.
    var marker: (CGFloat, CGFloat, CGFloat) {
        switch self {
        case .yellow: (1, 0.90, 0.45)
        case .green: (0.70, 0.91, 0.70)
        case .blue: (0.67, 0.84, 0.98)
        case .pink: (1, 0.74, 0.80)
        case .purple: (0.84, 0.77, 0.98)
        }
    }
}
