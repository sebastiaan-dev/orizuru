import Foundation

/// Recognises papers in the text of a reference, by their title.
public struct CitedPapers: Sendable {
    /// Shorter titles say too little.
    static let shortest = 12
    /// So much of a long title is enough, since the end is often left out or written differently.
    static let enough = 36
    private static let step = 12

    private var titles: [ArraySlice<UInt8>: [(title: [UInt8], id: String)]] = [:]
    /// By DOI or arXiv id.
    private var names: [String: String] = [:]

    public init(_ papers: some Sequence<(id: String, details: Details)>) {
        for (id, details) in papers {
            for name in [details.doi, details.arxiv] where !name.isEmpty { names[name.lowercased()] = id }
            let title = Array(details.title.letters.utf8)
            if title.count >= Self.shortest { titles[title.prefix(Self.step), default: []].append((title, id)) }
        }
    }

    public func paper(like details: Details) -> String? {
        for name in [details.doi, details.arxiv] where !name.isEmpty { if let id = names[name.lowercased()] { return id } }
        let title = Array(details.title.letters.utf8)
        return titles[title.prefix(Self.step)]?.first { $0.title == title }?.id
    }

    /// The paper with the longest title that's in there.
    public func paper(in reference: String) -> String? {
        if reference.contains("10."), let id = Reference.dois(in: reference).lazy.compactMap({ names[$0.lowercased()] }).first { return id }
        // Letters only, and which of them begin a word or end one.
        var letters: [UInt8] = [], begins: [Bool] = [], ends: [Bool] = [], inWord = false
        for part in reference {
            let bytes = Array(String(part).letters.utf8)
            // A word that was split over two lines is still one.
            if bytes.isEmpty { if part != "-" { if !inWord, !ends.isEmpty { ends[ends.count - 1] = true }; inWord = part.isWhitespace ? inWord : false; if !part.isWhitespace, !ends.isEmpty { ends[ends.count - 1] = true } }; continue }
            letters += bytes
            begins += [!inWord] + Array(repeating: false, count: bytes.count - 1)
            ends += Array(repeating: false, count: bytes.count)
            inWord = true
        }
        guard letters.count >= Self.shortest else { return nil }
        ends[ends.count - 1] = true
        var best: (length: Int, id: String)?
        for at in 0...(letters.count - Self.step) {
            for (title, id) in titles[letters[at..<(at + Self.step)]] ?? [] where title.count > best?.length ?? 0 {
                let whole = at + title.count <= letters.count && letters[at..<(at + title.count)].elementsEqual(title)
                // "Database Cracking" isn't "Stochastic Database Cracking", nor "Database Cracking Revisited".
                if whole, begins[at], ends[at + title.count - 1] { best = (title.count, id) }
                else if title.count > Self.enough, at + Self.enough <= letters.count, letters[at..<(at + Self.enough)].elementsEqual(title.prefix(Self.enough)) { best = (title.count, id) }
            }
        }
        return best?.id
    }
}

/// What can be told from the text of a reference without asking anyone.
public struct Citation: Hashable, Sendable {
    public var title = "", authors = "", year = ""

    public init(_ text: String) {
        year = Self.year(in: text)
        // IEEE puts titles in quotes.
        if let quoted = text.firstMatch(of: /[“"]([^”"]{8,}?)[,.]?[”"]/) {
            (title, authors) = (String(quoted.1), String(text[..<quoted.range.lowerBound]))
        } else if let dated = text.firstMatch(of: /[\s(\[]((?:19|20)\d\d|n\.d\.)[a-z]?(?:[)\]][.,:]?|[.:])\s+(\S.{6,})$/), text.distance(from: text.startIndex, to: dated.range.lowerBound) > 3 || text.first == "(", !dated.2.hasPrefix("pp. "), !dated.2.hasPrefix("p. "), dated.2.count(where: \.isLetter) > 5 {
            // ACM and APA put the year between the authors and the title.
            if dated.1.first != "n" { year = String(dated.1) }
            (title, authors) = (Self.sentences(String(dated.2)).first ?? "", String(text[..<dated.range.lowerBound]))
        } else {
            let parts = Self.sentences(text)
            if parts.count > 1 { (authors, title) = (parts[0], parts[1]) }
        }
        title = title.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:"))
        // Only an address, so there's no title to speak of.
        if title.contains("://") || title.hasPrefix("www.") || title.count < 4 { title = "" }
        authors = Self.byline(authors)
    }

    /// The last one that isn't a page, as in "33 (2020), pp. 1877–1901".
    private static func year(in text: String) -> String {
        text.matches(of: /\b(?:19|20)\d\d\b/).last { match in
            let before = text[..<match.range.lowerBound], after = text[match.range.upperBound...]
            return !"-–:".contains(after.first ?? " ") && !"-–:".contains(before.last ?? " ") && !before.hasSuffix("pp. ") && !before.hasSuffix("p. ")
        }.map { String($0.0) } ?? ""
    }

    /// Full stops after initials and abbreviations don't end a sentence.
    private static func sentences(_ text: String) -> [String] {
        var parts: [String] = [], part = ""
        for word in text.split(separator: " ") {
            part += (part.isEmpty ? "" : " ") + word
            guard let last = word.last, ".?!".contains(last) else { continue }
            let bare = word.dropLast().split { "-.".contains($0) }.last ?? ""
            if last == ".", bare.count < 2 || ["al", "vs", "Jr", "St", "Dr", "et"].contains(String(bare)) , !(bare == "al" && parts.isEmpty) { continue }
            parts.append(part)
            part = ""
        }
        return part.isEmpty ? parts : parts + [part]
    }

    /// "Leis et al.", as for papers in the library.
    private static func byline(_ text: String) -> String {
        let etAl = text.contains("et al"), text = text.hasSuffix(".") ? String(text.dropLast()) : text
        let names = text.replacing(/,?\s*\bet al\.?/, with: "").replacing(/[,;]?\s+(?:and|&)\s+/, with: ", ").split { ",;".contains($0) }.map(\.trimmed).filter { $0.count > 1 }
        // "Apache Software Foundation"
        if names.count == 1, names[0].split(separator: " ").count > 2, !names[0].contains(".") { return names[0] }
        // "Leis, V." or "V. Leis": what's left without the initials is the name.
        let families = names.compactMap { name in name.split(separator: " ").last { $0.count(where: \.isLetter) > 1 && !$0.hasSuffix(".") }.map(String.init) ?? name.split(separator: " ").last { $0.count(where: \.isLetter) > 2 }.map { $0.trimmingCharacters(in: .punctuationCharacters) } }
        guard let first = families.first, first.count < 30 else { return "" }
        return etAl || families.count > 2 ? "\(first) et al." : families.count == 2 ? "\(first) and \(families[1])" : first
    }
}
