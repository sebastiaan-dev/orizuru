import OrizuruCore
import SwiftUI

/// A paper that another one refers to, or that refers to it.
struct Cited: Identifiable, Hashable {
    var id: String
    /// As the PDF has it.
    var entry: Bibliography.Entry?
    /// As far as it's known.
    var details: Details?

    init(_ entry: Bibliography.Entry) { (id, self.entry) = ("\(entry.id)", entry) }
    init(_ details: Details, _ place: Int) { (id, self.details) = ("\(place) \(details.title)", details) }

    /// What to show in a list.
    var summary: (title: String, byline: String, year: String) {
        if let details { return (details.title, details.byline, details.year) }
        let text = entry?.text ?? "", read = Citation(text)
        return read.title.isEmpty ? (text, "", "") : (read.title, read.authors, read.year)
    }
}

extension AppModel {
    /// What cites a paper, kept for a while since it hardly changes. Nil when it couldn't be asked.
    func related(to paper: Paper) async -> Related? {
        let file = URL.orizuru.appending(path: "related/\(paper.id).json")
        let kept = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Related.self, from: $0) }
        if let kept, kept.asked > .now - 14 * 24 * 3600 { return kept }
        guard let new = await lookup.related(to: paper.details) else { return kept }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(new).write(to: file, options: .atomic)
        return new
    }

    /// Your papers, to be recognised in lists of references.
    var titles: CitedPapers { CitedPapers(library.papers.values.map { ($0.id, $0.details) }) }

    /// Everything that can be found out about a reference. Asked once.
    func found(_ cited: Cited) async -> Found? {
        if let known = foundBefore[cited] { return known }
        let found = if let details = cited.details { await lookup.complete(details) } else { await lookup.paper(cited: cited.entry?.text ?? "") }
        if let found { foundBefore[cited] = found }
        return found
    }

    func searchWeb(_ words: String) {
        var address = URLComponents(string: "https://duckduckgo.com/")
        address?.queryItems = [URLQueryItem(name: "q", value: words)]
        if let url = address?.url { NSWorkspace.shared.open(url) }
    }
}

/// What a reference is about, with a way to get it.
struct CitedCard: View {
    let cited: Cited
    /// Shows it in the list at the end of the PDF.
    var show: ((Bibliography.Entry) -> Void)?
    @Environment(AppModel.self) private var model
    @State private var found: Found?
    @State private var looking = true

    var body: some View {
        let paper = (found?.details ?? cited.details).flatMap(model.library.twin) ?? cited.entry.flatMap { model.titles.paper(in: $0.text) }.flatMap { model.library.papers[$0] }
        let details = paper?.details ?? found?.details ?? cited.details
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                if show != nil, let number = cited.entry?.number { Text("\(number)").font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Color.ink3) }
                VStack(alignment: .leading, spacing: 4) {
                    if let details {
                        Text(details.title).font(.brand(15.5, .semibold)).lineSpacing(2)
                        Text([details.byline, details.venue, details.year].filter { !$0.isEmpty }.joined(separator: ", ")).foregroundStyle(Color.ink2).lineLimit(2)
                    } else { Text(cited.entry?.text ?? "").font(.brand(14)).lineSpacing(3).textSelection(.enabled) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let details, !details.abstract.isEmpty { Text(details.abstract).lineSpacing(3).foregroundStyle(Color.ink2).lineLimit(5).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) {
                if let paper {
                    Button("Open") { model.follow(paper.id) }.buttonStyle(Pill(kind: .primary))
                    HStack(spacing: 6) { Mark(paper); Text("In your library").foregroundStyle(Color.ink2) }.padding(.leading, 4)
                } else if let found {
                    Button("Add") { model.add(found, staying: true) }.buttonStyle(Pill(kind: .primary)).help("Add to your library, with its PDF if that's free")
                } else if looking {
                    ProgressView().controlSize(.small)
                    Text("Finding it").foregroundStyle(Color.ink2)
                } else {
                    Button("Search the web") { model.searchWeb(cited.summary.title) }.buttonStyle(Pill())
                }
                Spacer(minLength: 0)
                if let show, let entry = cited.entry { Button("Show in references") { show(entry) }.buttonStyle(TextPress(color: .ink3)) }
            }
        }
        .font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading)
        .task {
            if paper == nil { found = await model.found(cited) }
            looking = false
        }
    }
}

/// The papers around this one. What it cites comes from its PDF, and what cites it from Semantic Scholar.
struct ReferencesSection: View {
    let paper: Paper
    @Environment(AppModel.self) private var model
    @State private var side = Side.cites
    @State private var cites: [Item] = []
    @State private var citedBy: [Item] = []
    @State private var related: Related?
    @State private var asking = false
    @State private var failed = false
    @State private var tries = 0
    @State private var whole = false
    @State private var opened: String?

    enum Side { case cites, citedBy }
    private struct Item: Identifiable, Sendable { var cited: Cited; var paper: String?; var id: String { cited.id } }
    private struct Inputs: Hashable { var file: String?; var read: Bool; var papers: Int; var asked: Date? }

    var body: some View {
        let items = side == .cites ? cites : citedBy
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text("References").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.ink3)
                Spacer()
                Segments(selection: $side, options: [(.cites, cites.isEmpty ? "Cites" : "Cites \(cites.count)"), (.citedBy, related.map { max($0.citedCount, citedBy.count) }.map { $0 > 0 ? "Cited by \($0.formatted())" : "Cited by" } ?? "Cited by")])
            }
            VStack(alignment: .leading, spacing: 1) {
                ForEach(whole ? items : Array(items.prefix(8))) { item in
                    row(item)
                    if opened == item.id { CitedCard(cited: item.cited).padding(.leading, 42).padding(.trailing, 12).padding(.top, 6).padding(.bottom, 14) }
                }
            }
            .padding(.horizontal, -12)
            if items.count > 8 { Button(whole ? "Show less" : "Show all \(items.count)") { whole.toggle() }.buttonStyle(TextPress()) }
            if asking { HStack(spacing: 7) { ProgressView().controlSize(.mini); Text("Asking Semantic Scholar") }.font(.system(size: 13)).foregroundStyle(Color.ink2) }
            else if failed { HStack(spacing: 10) { Text("Semantic Scholar is busy or can't be reached."); Button("Try again") { tries += 1 }.buttonStyle(Pill(height: 24)) }.font(.system(size: 13)).foregroundStyle(Color.ink2) }
            else if items.isEmpty { Text(side == .cites ? (paper.pdf == nil ? "Its references will show up here once it has a PDF." : model.unread > 0 ? "Its PDF is still being read." : "No list of references was found in the PDF.") : "Nothing is known to cite it yet.").font(.system(size: 13)).foregroundStyle(Color.ink3) }
        }
        .task(id: Inputs(file: paper.pdf?.name, read: model.unread == 0, papers: model.library.papers.count, asked: related?.asked)) { await arrange() }
        .task(id: "\(side) \(tries) \(paper.pdf == nil)") { if side == .citedBy || paper.pdf == nil { await ask() } }
        .onChange(of: side) { (whole, opened) = (false, nil) }
    }

    private func row(_ item: Item) -> some View {
        let mine = item.paper.flatMap { model.library.papers[$0] }
        // Yours has better details than the list it's in.
        let summary = mine.map { ($0.title, $0.details.byline, $0.year) } ?? item.cited.summary
        return Button { if let mine { model.follow(mine.id) } else { withAnimation(.snappy(duration: 0.2)) { opened = opened == item.id ? nil : item.id } } } label: {
            Row(focused: opened == item.id) {
                Group { if let mine { Mark(mine) } else if let number = item.cited.entry?.number { Text("\(number)").font(.system(size: 11.5)).foregroundStyle(Color.ink3) } else { Circle().fill(Color.ink3.opacity(0.5)).frame(width: 4, height: 4) } }.frame(width: 20)
                Text(summary.0).fontWeight(mine == nil ? .regular : .medium).foregroundStyle(mine == nil ? Color.ink2 : .ink).truncationMode(.tail)
                Spacer(minLength: 12)
                Text(summary.1).foregroundStyle(Color.ink3).fixedSize()
                Text(summary.2).foregroundStyle(Color.ink3).fixedSize()
            }
        }
        .buttonStyle(.plain).help(item.cited.entry?.text ?? summary.0)
    }

    /// Yours come first, and the others as they were.
    private func arrange() async {
        let entries = if let file = paper.pdf?.name { (try? await model.index.references(in: file)) ?? [] } else { [Bibliography.Entry]() }
        let citing = Set((try? await model.index.files(citing: paper.details)) ?? [])
        let (own, papers, related) = (paper.id, model.titles, related)
        let mine = model.library.papers.values.filter { $0.id != own && !$0.files.allSatisfy { !citing.contains($0.name) } }
        (cites, citedBy) = await Task.detached {
            func sorted(_ items: [Item]) -> [Item] { items.filter { $0.paper != nil } + items.filter { $0.paper == nil } }
            let listed = entries.isEmpty ? (related?.cites ?? []).enumerated().map { Cited($1, $0) } : entries.map { Cited($0) }
            let cites = listed.map { cited in Item(cited: cited, paper: cited.entry.map { papers.paper(in: $0.text) } ?? cited.details.flatMap(papers.paper(like:))) }.map { $0.paper == own ? Item(cited: $0.cited) : $0 }
            let known = (related?.citedBy ?? []).enumerated().map { Item(cited: Cited($1, $0), paper: papers.paper(like: $1)) }
            let there = Set(known.compactMap(\.paper))
            return (sorted(cites), sorted(mine.filter { !there.contains($0.id) }.map { Item(cited: Cited($0.details, -1), paper: $0.id) } + known))
        }.value
    }

    private func ask() async {
        guard related == nil else { return }
        (asking, failed) = (true, false)
        related = await model.related(to: paper)
        (asking, failed) = (false, related == nil && !Task.isCancelled)
    }
}
