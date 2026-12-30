import Foundation

/// Papers that are in the library more than once, such as a preprint and what became of it.
extension Library {
    /// Groups that are probably the same paper, leaving out those you said aren't.
    public var duplicates: [[Paper]] {
        var groups: [String: String] = [:]
        func root(_ id: String) -> String { var id = id; while let next = groups[id] { id = next }; return id }
        func join(_ a: Paper, _ b: Paper) {
            guard !a.apart.contains(b.id), !b.apart.contains(a.id) else { return }
            let (a, b) = (root(a.id), root(b.id))
            if a != b { groups[b] = a }
        }
        let papers = papers.values.sorted { ($0.added, $0.id) < ($1.added, $1.id) }
        var names: [String: Paper] = [:], titles: [String: [Paper]] = [:]
        for paper in papers {
            // The same DOI, arXiv id or PDF leaves no doubt.
            for name in [paper.doi.isEmpty ? "" : "doi " + paper.doi.lowercased(), paper.preprint.map { "arxiv " + $0 } ?? ""] + paper.files.map(\.name) where !name.isEmpty {
                if let other = names[name] { join(other, paper) } else { names[name] = paper }
            }
            let title = paper.title.letters
            guard title.count > 12 else { continue }
            for other in titles[title] ?? [] where Self.alike(paper.details, other.details) { join(other, paper) }
            titles[title, default: []].append(paper)
        }
        return Dictionary(grouping: papers) { root($0.id) }.values.filter { $0.count > 1 }.map { $0.sorted(by: Self.better) }.sorted { ($0[0].title, $0[0].id) < ($1[0].title, $1[0].id) }
    }

    /// With the same title. "Introduction" by someone else, or a new edition ten years later, isn't the same.
    private static func alike(_ a: Details, _ b: Details) -> Bool {
        if let one = Int(a.year), let other = Int(b.year), abs(one - other) > 3 { return false }
        guard let one = a.authors.first?.family.letters, let other = b.authors.first?.family.letters else { return true }
        return one == other || a.authors.contains { $0.family.letters == other } || b.authors.contains { $0.family.letters == one }
    }

    /// Which one to cite: what was published rather than its preprint, then the one that knows most.
    private static func better(_ a: Paper, _ b: Paper) -> Bool {
        func rank(_ paper: Paper) -> [Int] {
            let published = !paper.doi.isEmpty && paper.type != .preprint && !paper.doi.lowercased().hasPrefix("10.48550/")
            return [published ? 1 : 0, paper.type == .other || paper.type == .web ? 0 : 1, Details.texts.count { !paper.details[keyPath: $0.path].isEmpty } + (paper.authors.isEmpty ? 0 : 2)]
        }
        let (one, other) = (rank(a), rank(b))
        return one == other ? (a.added, a.id) < (b.added, b.id) : other.lexicographicallyPrecedes(one)
    }

    /// Makes one paper of several, with the details of `kept` and what you did with any of them.
    public func merge(_ ids: [String], into kept: String) {
        guard let paper = papers[kept] else { return }
        let others = ids.filter { $0 != kept }.compactMap { papers[$0] }
        guard !others.isEmpty else { return }
        let all = [paper] + others
        let marks = highlights.values.filter { mark in all.contains { $0.id == mark.paper } }

        var details = others.reduce(paper.details) { $0.filled(from: $1.details) }
        // The published one can still say where the preprint is.
        if details.arxiv.isEmpty { details.arxiv = all.lazy.compactMap(\.preprint).first ?? "" }
        var fields = details.fields
        // Documents are most likely to use the name that has been around longest.
        let oldest = all.min { ($0.added, $0.id) < ($1.added, $1.id) } ?? paper
        fields["key"] = .string(oldest.key.isEmpty ? paper.key : oldest.key)
        fields["added"] = .number(Double(oldest.added))
        fields["opened"] = .number(Double(all.map(\.opened).max() ?? 0))
        var notes: [String] = []
        for note in all.map(\.note.trimmed) where !note.isEmpty && !notes.contains(note) { notes.append(note) }
        fields["note"] = .string(notes.joined(separator: "\n\n"))
        fields["tags"] = Paper.tidy(tags: all.flatMap(\.tags))
        for collection in all.flatMap(\.collections) { fields[Paper.membership(collection)] = .bool(true) }

        // The PDF you worked in comes first, so that's the one that opens.
        func work(_ file: Paper.File) -> Int { marks.count { $0.file == file.name } }
        var files: [Paper.File] = []
        for file in all.flatMap(\.files) where !files.contains(where: { $0.name == file.name }) { files.append(file) }
        if let main = files.filter(\.isPDF).enumerated().max(by: { (work($0.element), -$0.offset) < (work($1.element), -$1.offset) })?.element { files = [main] + files.filter { $0 != main } }
        fields["files"] = .array(files.map(\.json))
        let stages = Stage.allCases
        let furthest = all.max { (stages.firstIndex(of: $0.stage) ?? 0) < (stages.firstIndex(of: $1.stage) ?? 0) } ?? paper
        fields["stage"] = .string(furthest.stage.rawValue)
        // Where you were only makes sense in the PDF you were in.
        let reader = all.filter { $0.pdf != nil && $0.pdf == files.first }.max { $0.page < $1.page }
        (fields["page"], fields["pageCount"]) = (.number(Double(reader?.page ?? 0)), .number(Double(reader?.pages ?? 0)))

        change([Rec(kind: .paper, id: kept, fields: fields)] + marks.filter { $0.paper != kept }.map { Rec(kind: .highlight, id: $0.id, fields: ["paper": .string(kept)]) })
        delete(.paper, others.map(\.id))
    }

    /// Remembers that these only look the same.
    public func keepApart(_ ids: [String]) {
        change(ids.enumerated().flatMap { i, id in ids.dropFirst(i + 1).map { (id, $0) } }.reduce(into: [String: Rec]()) { edits, pair in
            edits[pair.0, default: Rec(kind: .paper, id: pair.0)].fields[Paper.apart(pair.1)] = .bool(true)
        }.map(\.value))
    }
}
