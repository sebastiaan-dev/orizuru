import AppKit
import PDFKit

/// Works out which paper a PDF is, from what's printed on its first pages.
public enum Identify {
    struct Clues: Sendable {
        var dois: [String] = []
        var arxiv: String?
        /// arXiv prints its id along the margin itself, so there's no doubt whose it is.
        var stamped = false
        /// The largest type on the first page.
        var title = ""
        var text = "" { didSet { letters = text.letters } }
        private(set) var letters = ""

        /// Whether this title is printed on the first pages.
        func name(_ title: String) -> Bool {
            let wanted = title.letters
            return wanted.count >= 6 && (letters.contains(wanted) || (wanted.count > 40 && letters.contains(wanted.prefix(36))) || resembles(wanted, self.title.letters))
        }
    }

    static func clues(_ url: URL) -> Clues? {
        guard let document = PDFDocument(url: url), let first = document.page(at: 0) else { return nil }
        var clues = Clues()
        // Some repositories put a cover sheet in front.
        clues.text = (0..<min(2, document.pageCount)).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
        var seen: Set<String> = []
        clues.dois = Reference.dois(in: clues.text).filter { seen.insert($0.lowercased()).inserted }
        clues.arxiv = clues.text.contains(/arXiv\s*:/.ignoresCase()) ? Reference.arxiv(in: clues.text) : nil
        if let stamp = clues.text.firstMatch(of: /arXiv:(\S+?)v\d+\s+\[/) { (clues.arxiv, clues.stamped) = (String(stamp.1), true) }
        clues.title = largest(first) ?? ""
        let named = (document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String)?.trimmed ?? ""
        if clues.title.count < 8, named.contains(" ") { clues.title = named }
        return clues
    }

    private static func largest(_ page: PDFPage) -> String? {
        guard let text = page.attributedString else { return nil }
        var runs: [(size: CGFloat, text: String)] = []
        text.enumerateAttribute(.font, in: NSRange(location: 0, length: min(text.length, 4000))) { font, range, _ in
            let size = ((font as? NSFont)?.pointSize ?? 0).rounded()
            let part = (text.string as NSString).substring(with: range)
            // Spaces between words can be set in another font without ending the line.
            if let last = runs.last, last.size == size || part.allSatisfy(\.isWhitespace) { runs[runs.count - 1].text += part } else { runs.append((size, part)) }
        }
        // A decorative initial or journal logo is large too, but short.
        let title = runs.filter { $0.text.count { $0.isLetter } >= 8 }.max { $0.size < $1.size }?.text
        return title.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    }

    /// Nil when nothing convincing turns up. A DOI on the page may belong to a cited paper, so every
    /// answer has to have its title printed on the page as well.
    public static func paper(_ url: URL, with lookup: Lookup) async throws -> Found? {
        guard let clues = await Task.detached(operation: { clues(url) }).value else { return nil }
        let fits = { (found: Found) in clues.name(found.details.title) }
        for doi in clues.dois.prefix(4) { if let found = try await maybe({ try await lookup.find(.doi(doi)).first }), fits(found) { return found } }
        if let id = clues.arxiv, let found = try await maybe({ try await lookup.arxiv(id) }), clues.stamped || fits(found) { return found }
        if clues.title.count >= 8 {
            let title = String(clues.title.prefix(220))
            if let found = try await maybe({ try await lookup.titled(title) }), fits(found) { return found }
            if let found = try await maybe({ try await lookup.search(title, limit: 5).first(where: fits) }) { return found }
            return try await maybe { try await lookup.openAlex(title).first(where: fits) }
        }
        return nil
    }

    /// Some PDFs lose their ligatures or spaces, and scans misread a letter here and there.
    static func resembles(_ title: String, _ printed: String) -> Bool {
        let (a, b) = (Array(title), Array(printed.prefix(title.count)))
        guard a.count > 15, abs(a.count - b.count) * 8 < a.count else { return false }
        return a.difference(from: b).count * 8 < a.count
    }

    /// The best that can be said about a PDF nobody knows.
    public static func guess(_ url: URL, name: String) -> Details {
        var details = Details()
        details.type = .other
        let title = clues(url)?.title ?? ""
        details.title = (12...250).contains(title.count) ? title : name
        return details
    }

    /// A wrong clue is no reason to give up; no connection is.
    private static func maybe(_ work: () async throws -> Found?) async throws -> Found? {
        do { return try await work() } catch is LookupError { return nil } catch is DecodingError { return nil }
    }
}
