import OrizuruCore
import SwiftUI

enum Place: Hashable { case home, all, highlights, duplicates, collection(String), tag(String), author(String), paper(String), reader(String) }

extension Place {
    /// Pages that list papers, and so can be searched.
    var isList: Bool {
        switch self {
        case .all, .collection, .tag, .author: true
        default: false
        }
    }

    /// The paper it's about, open or not.
    var paper: String? {
        switch self {
        case .paper(let id), .reader(let id): id
        default: nil
        }
    }
}

enum Order: String, CaseIterable {
    case added = "Date added", year = "Year", title = "Title", author = "Author", opened = "Last opened"
}

/// What a list is narrowed down to.
struct PaperFilter: Equatable {
    var text = ""
    /// A paper needs to be in one of them.
    var stages: Set<Stage> = []
    /// A paper needs all of these.
    var tags: Set<String> = []
    var isOn: Bool { !text.allSatisfy(\.isWhitespace) || !stages.isEmpty || !tags.isEmpty }
}

/// Whatever is floating over the window. Only one at a time.
enum Overlay: Equatable {
    case palette
    case add
    case details(String)
    case cite([String])
    case tags([String])
    case merge([String])
    case newCollection(parent: String?, papers: [String])
    case renameCollection(String)
}

/// Where the reader should open, when it isn't where you left off.
struct Jump: Equatable {
    var page: Int
    /// Another PDF than the paper's main one.
    var file: String?
    var highlight: String?
    var words: String?
}

struct Toast: Equatable {
    let id = UUID()
    var message: String
    var action = ""
    var run: (@MainActor () -> Void)?
    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

@MainActor @Observable
final class AppModel {
    let library: Library
    let files: FileStore
    let index: TextIndex
    let citer: Citer
    let lookup: Lookup
    let openAlexKey = Secret("openalex-key", in: .orizuru)
    let shelf: BackupShelf
    @ObservationIgnored let search = PaperSearch()
    @ObservationIgnored var foundBefore: [Cited: Found] = [:]

    var place = Place.home {
        didSet {
            guard place != oldValue else { return }
            switch (oldValue, place) {
            case (.paper, .reader), (.reader, .paper), (.paper, .paper), (.reader, .reader):
                // Search and adding can lead to a paper that isn't in the list you came from.
                if let origin, let paper = currentPaper, !contains(origin)(paper) { self.origin = .all }
            case (_, .paper), (_, .reader): origin = oldValue
            default: origin = nil
            }
            if !following {
                if let last = followed.last, last.place == place { (origin, _) = (last.origin, followed.removeLast()) } else if place.paper == nil || place.paper != oldValue.paper { followed = [] }
            }
            if place.isList, place != filtered { (filter, filtering, filtered) = (PaperFilter(), false, place) }
            // The reader gets all the room, and gives it back afterwards.
            if case .reader = place {
                if case .reader = oldValue {} else { (sidebarBefore, sidebar) = (sidebar, false) }
            } else if case .reader = oldValue, let before = sidebarBefore { (sidebar, sidebarBefore) = (before, nil) }
        }
    }
    /// The page a paper was opened from, to step through and return to.
    private(set) var origin: Place?
    /// The papers you came through by following references, to go back to.
    private(set) var followed: [(place: Place, origin: Place?)] = []
    @ObservationIgnored private var following = false
    @ObservationIgnored private var sidebarBefore: Bool?
    @ObservationIgnored var jump: Jump?
    /// The PDF being read, when it isn't the paper's main one.
    private(set) var otherFile: String?
    var sidebar = true
    /// The PDF that's open, for the menus and shortcuts.
    var reader: Reader?
    /// Stays while you open papers from the list and come back, until you go to another list.
    var filter = PaperFilter() { didSet { if filter.text != oldValue.text { searchText() } } }
    var filtering = false
    /// Goes up to ask the search field for the keyboard.
    private(set) var filterAsked = 0
    @ObservationIgnored private var filtered: Place?
    var order = Order(rawValue: UserDefaults.standard.string(forKey: "order") ?? "") ?? .added { didSet { UserDefaults.standard.set(order.rawValue, forKey: "order") } }
    var overlay: Overlay?
    var toast: Toast?
    var problem: String?
    var choosingImport = false
    var importing: String?
    var style = UserDefaults.standard.string(forKey: "style") ?? "apa" { didSet { UserDefaults.standard.set(style, forKey: "style") } }
    /// Papers being looked up, and those whose PDF is on its way.
    var looking: Set<String> = []
    var fetching: Set<String> = []
    /// What came of looking for a PDF in vain, so the paper's page can offer other ways.
    var unavailable: [String: Copy] = [:]
    /// How many PDFs still have to be read before they can be searched.
    private(set) var unread = 0

    init() throws {
        let support = URL.orizuru
        lookup = Lookup { [openAlexKey] in openAlexKey.value }
        files = try FileStore(folder: support.appending(path: "files"))
        library = try Library(database: Database(path: support.appending(path: "library.db").path))
        index = try TextIndex(path: support.appending(path: "text.db").path)
        citer = Citer(builtIn: Bundle.main.resourceURL?.appending(path: "Styles") ?? support, own: support.appending(path: "Styles"))
        shelf = BackupShelf(folder: support.appending(path: "Backups"))
        readFiles()
        listenToBrowsers()
        Task {
            // Not while the window is still opening.
            try? await Task.sleep(for: .seconds(3))
            while true {
                await backUpDaily()
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    // MARK: Lists

    @ObservationIgnored private var paired: (revision: Int, value: [[Paper]])?

    /// Papers that seem to be here more than once. Kept, because pages ask at every change.
    var duplicates: [[Paper]] {
        let revision = library.revision
        if let paired, paired.revision == revision { return paired.value }
        let value = library.duplicates
        paired = (revision, value)
        return value
    }

    var rootCollections: [Collection] { children(of: nil) }

    func children(of parent: String?) -> [Collection] {
        library.collections.values
            .filter { item in parent == nil ? item.parent.flatMap { library.collections[$0] } == nil : item.parent == parent }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Every collection in outline order, with how deep it sits.
    func outline(closed: Set<String> = []) -> [(collection: Collection, depth: Int)] {
        func walk(_ parent: String?, _ depth: Int) -> [(Collection, Int)] {
            depth > 20 ? [] : children(of: parent).flatMap { [($0, depth)] + (closed.contains($0.id) ? [] : walk($0.id, depth + 1)) }
        }
        return walk(nil, 0)
    }

    var currentPaper: Paper? {
        switch place {
        case .paper(let id), .reader(let id): library.papers[id]
        default: nil
        }
    }

    /// Where new papers go: the collection in view, if there is one.
    var currentCollection: String? {
        switch origin ?? place {
        case .collection(let id): library.collections[id]?.id
        default: nil
        }
    }

    func name(of place: Place) -> String {
        switch place {
        case .home: "Reading"
        case .all: "All papers"
        case .highlights: "Highlights"
        case .duplicates: "Duplicates"
        case .collection(let id): library.collections[id]?.name ?? "Collection"
        case .tag(let tag): tag
        case .author(let name): name
        case .paper(let id), .reader(let id): library.papers[id]?.title ?? "Paper"
        }
    }

    func contains(_ place: Place) -> (Paper) -> Bool {
        switch place {
        case .collection(let id):
            let family = library.family(id)
            return { !family.isDisjoint(with: $0.collections) }
        case .tag(let tag): return { $0.tags.contains(tag) }
        case .author(let name): return { paper in (paper.authors + paper.editors).contains { $0.name == name } }
        default: return { _ in true }
        }
    }

    typealias PaperSection = (name: String, papers: [Paper])
    @ObservationIgnored private var arranged: (revision: Int, place: Place, order: Order, value: [PaperSection])?
    @ObservationIgnored private var narrowed: (revision: Int, place: Place, order: Order, filter: PaperFilter, hits: Int, value: [PaperSection])?

    /// A list page's papers, grouped and ordered the way it shows them. Kept, because the page asks again at every keypress.
    func sections(of place: Place) -> [PaperSection] {
        let revision = library.revision
        if let arranged, arranged.revision == revision, arranged.place == place, arranged.order == order { return arranged.value }
        let value = arrange(library.papers.values.filter(contains(place)))
        arranged = (revision, place, order, value)
        return value
    }

    static let insideTitle = "Mentioned inside"

    /// The same, narrowed down by what's in the search bar. Papers that only mention the words in their PDF come last.
    func listed(in place: Place) -> [PaperSection] {
        let all = sections(of: place)
        let revision = library.revision, hits = hitCount
        guard place == filtered, filter.isOn else { return all }
        if let narrowed, narrowed.revision == revision, narrowed.place == place, narrowed.order == order, narrowed.filter == filter, narrowed.hits == hits { return narrowed.value }
        let fits = { (paper: Paper) in (self.filter.stages.isEmpty || self.filter.stages.contains(paper.stage)) && self.filter.tags.isSubset(of: paper.tags) }
        var value = all.map { (name: $0.name, papers: search.matches(filter.text, in: $0.papers.filter(fits))) }.filter { !$0.papers.isEmpty }
        let shown = Set(value.flatMap(\.papers).map(\.id))
        let inside = all.flatMap(\.papers).filter { !shown.contains($0.id) && fits($0) && hit(for: $0) != nil }.sorted { rank(of: $0) < rank(of: $1) }
        if !inside.isEmpty { value.append((Self.insideTitle, inside)) }
        narrowed = (revision, place, order, filter, hits, value)
        return value
    }

    private func arrange(_ papers: [Paper]) -> [PaperSection] {
        func grouped(_ papers: [Paper], _ name: (Paper) -> String) -> [PaperSection] {
            var sections: [PaperSection] = []
            for paper in papers {
                let name = name(paper)
                if sections.last?.name == name { sections[sections.count - 1].papers.append(paper) } else { sections.append((name, [paper])) }
            }
            return sections
        }
        let byTitle = papers.sorted { a, b in
            let order = a.title.localizedStandardCompare(b.title)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        switch order {
        case .added: return grouped(papers.sorted { ($0.added, $0.id) > ($1.added, $1.id) }) { Wording.moment($0.added) }
        case .opened: return grouped(papers.sorted { ($0.opened, $0.added, $0.id) > ($1.opened, $1.added, $1.id) }) { $0.opened == 0 ? "Not opened yet" : Wording.moment($0.opened) }
        case .year: return grouped(papers.sorted { ($0.date, $0.id) > ($1.date, $1.id) }) { $0.year.isEmpty ? "No year" : $0.year }
        case .title: return byTitle.isEmpty ? [] : [("By title", byTitle)]
        case .author:
            let sorted = byTitle.sorted { a, b in (a.authors.first?.family ?? "\u{FFFF}").localizedStandardCompare(b.authors.first?.family ?? "\u{FFFF}") == .orderedAscending }
            return grouped(sorted) { ($0.authors.first?.family.folding(options: .diacriticInsensitive, locale: nil).first).map { String($0).uppercased() } ?? "No author" }
        }
    }

    /// Opens the search bar of the list in view, or of the nearest one. Looking for a text goes through all papers.
    func find(_ text: String? = nil) {
        if text != nil { place = .all } else if !place.isList { place = origin.flatMap { $0.isList ? $0 : nil } ?? .all }
        if let text { filter.text = text }
        filtering = true
        filterAsked += 1
    }

    func clearFilter() { (filter, filtering) = (PaperFilter(), false) }

    // MARK: Searching inside

    private var hits: [String: TextIndex.Hit] = [:]
    private var hitCount = 0
    @ObservationIgnored private var searching: Task<Void, Never>?

    func hit(for paper: Paper) -> TextIndex.Hit? { hits.isEmpty ? nil : paper.files.lazy.compactMap { self.hits[$0.name] }.first }

    @ObservationIgnored private var ranks: [String: Int] = [:]
    private func rank(of paper: Paper) -> Int { paper.files.compactMap { ranks[$0.name] }.min() ?? .max }

    private func searchText() {
        searching?.cancel()
        let text = filter.text
        searching = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let found = (try? await index.search(text)) ?? []
            guard !Task.isCancelled else { return }
            ranks = Dictionary(found.enumerated().map { ($1.file, $0) }) { first, _ in first }
            hits = Dictionary(found.map { ($0.file, $0) }) { first, _ in first }
            hitCount += 1
        }
    }

    @ObservationIgnored private var reading = false

    /// Reads new PDFs in the background, so their words can be found.
    func readFiles() {
        guard !reading else { return }
        reading = true
        Task {
            defer { (reading, unread) = (false, 0) }
            while true {
                let names = library.papers.values.flatMap(\.files).filter(\.isPDF).map(\.name)
                guard let missing = try? await index.missing(from: names).filter({ files.url($0) != nil }), !missing.isEmpty else { return }
                for (i, name) in missing.enumerated() {
                    unread = missing.count - i
                    if let url = files.url(name) { do { try await index.add(name, at: url) } catch { return } }
                }
            }
        }
    }

    // MARK: Changing things

    /// The main window's, so the Edit menu finds it. A text being written has its own.
    @ObservationIgnored weak var windowUndo: UndoManager?
    @ObservationIgnored private let ownUndo = UndoManager()
    var undos: UndoManager { windowUndo ?? ownUndo }

    /// Makes a change that ⌘Z takes back. With a message, it says so and offers to undo right there.
    func act(_ name: String, say message: String? = nil, _ work: () -> Void) {
        let undo = keepingPlace { library.reversing(work) }
        guard !undo.isEmpty else { return }
        remember(name, undo)
        guard let message else { return }
        toast = Toast(message: message, action: "Undo") { [self] in
            // If something else happened since, only this change is taken back.
            if undos.undoActionName == name { undos.undo() } else { act("Undo \(name)") { library.change(undo) } }
        }
    }

    /// Offers ⌘Z for a change that was already made.
    func remember(_ name: String, _ undo: [Rec]) {
        undos.registerUndo(withTarget: self) { model in
            let word = model.undos.isRedoing ? "Redone" : "Undone"
            model.remember(name, model.keepingPlace { model.library.reversing { model.library.change(undo) } })
            model.toast = Toast(message: "\(word): \(name)")
        }
        undos.setActionName(name)
    }

    /// If the page in view disappears along the way, moves to the nearest one that's left.
    private func keepingPlace<T>(_ work: () -> T) -> T {
        let back = origin
        let result = work()
        if !exists(place) { place = back.flatMap { exists($0) ? $0 : nil } ?? .all }
        return result
    }

    private func exists(_ place: Place) -> Bool {
        switch place {
        case .collection(let id): library.collections[id] != nil
        case .paper(let id), .reader(let id): library.papers[id] != nil
        case .home, .all, .highlights, .duplicates, .tag, .author: true
        }
    }

    private func change(_ ids: [String], _ fields: [String: Json]) { library.change(ids.map { Rec(kind: .paper, id: $0, fields: fields) }) }

    func setStage(_ stage: Stage, _ ids: [String]) {
        act("Mark as \(stage.name)", say: ids.count == 1 ? "Marked as \(stage.name.lowercased())" : "\(Wording.count(ids.count, "paper")) marked as \(stage.name.lowercased())") { change(ids, ["stage": .string(stage.rawValue)]) }
    }

    func setCollection(_ collection: String, _ ids: [String], _ present: Bool) {
        let name = library.collections[collection]?.name ?? "collection"
        act(present ? "Add to Collection" : "Remove from Collection", say: present ? "Added to \(name)" : "Removed from \(name)") { change(ids, [Paper.membership(collection): .bool(present)]) }
    }

    func setTag(_ tag: String, on ids: [String], _ present: Bool) {
        act("Tag") {
            library.change(ids.compactMap { id in
                guard let paper = library.papers[id] else { return nil }
                return Rec(kind: .paper, id: id, fields: ["tags": Paper.tidy(tags: present ? paper.tags + [tag] : paper.tags.filter { $0 != tag })])
            })
        }
    }

    func rename(_ collection: String, _ name: String) { act("Rename Collection") { library.set(.collection, collection, ["name": .string(name)]) } }
    func nest(_ collection: String, in parent: String?) { act("Move Collection") { library.set(.collection, collection, ["parent": parent.map(Json.string) ?? .null]) } }
    func addCollection(_ name: String, in parent: String?, with papers: [String]) {
        act("New Collection", say: papers.isEmpty ? nil : "Added to \(name)") {
            let id = library.addCollection(name, in: parent)
            if papers.isEmpty { place = .collection(id) } else { change(papers, [Paper.membership(id): .bool(true)]) }
        }
    }

    func delete(_ kind: Kind, _ ids: [String]) {
        let noun = kind.rawValue
        act("Delete \(noun.capitalized)\(ids.count == 1 ? "" : "s")", say: ids.count == 1 ? "\(noun.capitalized) deleted" : "\(Wording.count(ids.count, noun)) deleted") { library.delete(kind, ids) }
    }

    // MARK: Reading

    /// Opens a paper from another one.
    func follow(_ id: String) {
        followed.append((place, origin))
        following = true
        place = .paper(id)
        following = false
    }

    /// To the paper that led here, or else to the list.
    func goBack() { place = followed.last?.place ?? origin ?? .all }

    func read(_ paper: Paper, at jump: Jump? = nil) {
        guard let file = paper.pdf else {
            // Nothing to show in here, but perhaps elsewhere.
            if let other = paper.files.first, let url = files.url(other.name) { NSWorkspace.shared.open(url) } else if let url = URL(string: paper.url), url.scheme?.hasPrefix("http") == true { NSWorkspace.shared.open(url) }
            return
        }
        guard files.url(file.name) != nil else { problem = "This paper's PDF is missing from Orizuru's folder."; return }
        self.jump = jump
        otherFile = jump?.file.flatMap { other in other != file.name && paper.files.contains { $0.name == other && $0.isPDF } ? other : nil }
        overlay = nil
        var fields: [String: Json] = ["opened": .number(Double(Date.now.ms))]
        if paper.stage == .unread { fields["stage"] = .string(Stage.reading.rawValue) }
        library.set(.paper, paper.id, fields)
        place = .reader(paper.id)
    }

    /// What you were reading last.
    var latest: Paper? { library.papers.values.filter { $0.stage == .reading && $0.pdf != nil }.max { ($0.opened, $0.id) < ($1.opened, $1.id) } }

    // MARK: Citing

    func copyReferences(_ ids: [String]) {
        do {
            let texts = try citer.bibliography(ids.compactMap { library.papers[$0] }, style: style)
            Self.copy(plain: texts.map(\.plain).joined(separator: "\n"), html: texts.map { "<p>\($0.html)</p>" }.joined())
            toast = Toast(message: ids.count == 1 ? "Reference copied" : "\(ids.count) references copied")
        } catch { problem = error.localizedDescription }
    }

    func copyCitation(_ ids: [String]) {
        do {
            let text = try citer.citation(ids.compactMap { library.papers[$0] }, style: style)
            Self.copy(plain: text.plain, html: text.html)
            toast = Toast(message: "Copied \(text.plain)")
        } catch { problem = error.localizedDescription }
    }

    func copyBibTeX(_ ids: [String]) {
        Self.copy(plain: BibTeX.write(ids.compactMap { library.papers[$0] }))
        toast = Toast(message: "BibTeX copied")
    }

    func copyKeys(_ ids: [String]) {
        let text = "\\cite{\(ids.compactMap { library.papers[$0]?.key }.joined(separator: ","))}"
        Self.copy(plain: text)
        toast = Toast(message: "Copied \(text.count > 60 ? text.prefix(58) + "…" : text[...])")
    }

    /// A paper's highlights with their pages and comments, ready to paste into any notes.
    func copyHighlights(_ paper: Paper) {
        let quotes = library.highlights(of: paper.id).map { mark in
            [mark.text.isEmpty ? nil : "> \(mark.text) (p. \(mark.page + 1))", mark.comment.isEmpty ? nil : mark.comment].compactMap(\.self).joined(separator: "\n\n")
        }
        Self.copy(plain: (["## \(paper.title)"] + quotes).joined(separator: "\n\n"))
        toast = Toast(message: "\(Wording.count(quotes.count, "highlight")) copied")
    }

    static func copy(plain: String, html: String? = nil) {
        let board = NSPasteboard.general
        board.clearContents()
        if let html { board.setString("<meta charset=\"utf-8\">" + html, forType: .html) }
        board.setString(plain, forType: .string)
    }

    // MARK: The .bib file

    var bibFile = UserDefaults.standard.string(forKey: "bibFile") { didSet { UserDefaults.standard.set(bibFile, forKey: "bibFile"); writeBib() } }
    private(set) var bibProblem: String?
    @ObservationIgnored private var bibTask: Task<Void, Never>?
    @ObservationIgnored private var bibWritten: String?

    /// Keeps the file LaTeX reads in step with the library.
    func writeBib(after delay: Duration = .zero) {
        bibTask?.cancel()
        guard let bibFile else { return }
        bibTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            let text = BibTeX.write(Array(library.papers.values))
            guard text != bibWritten || !FileManager.default.fileExists(atPath: bibFile) else { return }
            do { try text.write(toFile: bibFile, atomically: true, encoding: .utf8); (bibWritten, bibProblem) = (text, nil) } catch { bibProblem = error.localizedDescription }
        }
    }

    // MARK: Backups

    private(set) var backupProblem: String?
    /// Goes up when a copy is made, so Settings can show it.
    private(set) var backupsMade = 0
    @ObservationIgnored private var backupChecked = -1

    /// Once a day, if anything changed since the last copy.
    private func backUpDaily() async {
        guard UserDefaults.standard.object(forKey: "dailyBackups") as? Bool ?? true, !library.papers.isEmpty, library.revision != backupChecked, !shelf.hasCopy(of: .now) else { return }
        backupChecked = library.revision
        await backUp()
    }

    func backUp() async {
        let (records, files, shelf) = (library.everything, files, shelf)
        do {
            try await Task.detached(priority: .utility) { try shelf.save(records, files: files) }.value
            backupProblem = nil
            backupsMade += 1
        } catch { backupProblem = error.localizedDescription }
    }
}

extension Stage {
    var name: String {
        switch self {
        case .unread: "To read"
        case .reading: "Reading"
        case .read: "Read"
        }
    }
}

extension PaperType {
    var name: String {
        switch self {
        case .article: "Journal article"
        case .conference: "Conference paper"
        case .preprint: "Preprint"
        case .book: "Book"
        case .chapter: "Book chapter"
        case .thesis: "Thesis"
        case .report: "Report"
        case .web: "Web page"
        case .dataset: "Dataset"
        case .other: "Document"
        }
    }
}
