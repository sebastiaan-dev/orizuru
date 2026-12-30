import OrizuruCore
import SwiftUI

struct OverlayView: View {
    let overlay: Overlay
    @Environment(AppModel.self) private var model

    var body: some View {
        GeometryReader { window in
            ZStack(alignment: .top) {
                Color.black.opacity(0.1).contentShape(.rect).onTapGesture { model.overlay = nil }.accessibilityHidden(true)
                Group {
                    switch overlay {
                    case .palette: Palette()
                    case .add: AddPanel()
                    case .details(let id): if let paper = model.library.papers[id] { DetailsPanel(paper: paper, room: window.size.height * 0.84 - 120) }
                    case .cite(let ids): CitePanel(ids: ids, room: window.size.height * 0.84 - 190)
                    case .tags(let ids): TagPanel(ids: ids)
                    case .merge(let ids): MergeCard(ids: ids).padding(20).frame(width: 620)
                    case .newCollection(let parent, let papers): NamePanel(title: parent == nil ? "New collection" : "New collection in \(model.library.collections[parent ?? ""]?.name ?? "")", action: "Create") { model.addCollection($0, in: parent, with: papers) }
                    case .renameCollection(let id): NamePanel(title: "Rename collection", action: "Rename", name: model.library.collections[id]?.name ?? "") { model.rename(id, $0) }
                    }
                }
                .modifier(FloatingPanel())
                .padding(.top, window.size.height * (isTall ? 0.08 : 0.14))
            }
            .frame(maxWidth: .infinity)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.985, anchor: .top)))
    }

    private var isTall: Bool { switch overlay { case .details, .cite: true; default: false } }
}

private struct NamePanel: View {
    let title: String, action: String
    @State var name = ""
    let done: (String) -> Void
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.ink2)
            TextField("Name", text: $name).textFieldStyle(.plain).font(.brand(20, .medium)).focused($focused).onSubmit(finish)
            HStack { Spacer(); Button(action, action: finish).buttonStyle(Pill(kind: .primary, height: 30)).disabled(name.trimmed.isEmpty) }
        }
        .padding(18).frame(width: 420).takesKeyboard($focused)
    }

    private func finish() {
        guard !name.trimmed.isEmpty else { return }
        model.overlay = nil
        done(name.trimmed)
    }
}

/// Takes a link, a DOI, an arXiv id or just the title, and finds the paper.
private struct AddPanel: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    @State private var found: [Found] = []
    @State private var cursor = 0
    @State private var busy = false
    @State private var problem: String?
    /// What the results are for.
    @State private var asked = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Paste a link or DOI, or type a title", text: $text).textFieldStyle(.plain).font(.system(size: 16)).focused($focused)
                    .onSubmit(submit)
                    .onKeyPress(.downArrow) { cursor = min(cursor + 1, max(found.count - 1, 0)); return .handled }
                    .onKeyPress(.upArrow) { cursor = max(cursor - 1, 0); return .handled }
                if busy { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 18).frame(height: 52)
            Rectangle().fill(Color.line).frame(height: 1)
            if let problem { Text(problem).font(.system(size: 13)).foregroundStyle(Color.ink2).multilineTextAlignment(.center).padding(24) } else if !found.isEmpty {
                ScrollView {
                    VStack(spacing: 1) { ForEach(Array(found.enumerated()), id: \.offset) { i, item in Button { add(item) } label: { result(item, focused: i == cursor) }.buttonStyle(.plain) } }.padding(8)
                }
                .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 400).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack(spacing: 8) {
                    Text(busy ? "Looking it up" : "You can also drop PDFs anywhere in the window.").foregroundStyle(Color.ink3)
                    Spacer()
                    Button("Choose files") { model.overlay = nil; model.choosingImport = true }.buttonStyle(Pill(height: 26))
                }
                .font(.system(size: 13)).padding(.horizontal, 18).padding(.vertical, 12)
            }
        }
        .frame(width: 640)
        .takesKeyboard($focused)
        .task {
            // A link you just copied is most likely what you came to add.
            if let copied = NSPasteboard.general.string(forType: .string)?.trimmed, copied.count < 300, !copied.contains("\n"), let reference = Reference(copied), reference.isPaper { text = copied }
        }
        .task(id: text) {
            (problem, busy) = (nil, false)
            guard text.trimmed.count > 3, references.count < 2, text != asked else { return }
            try? await Task.sleep(for: .milliseconds(Reference(text)?.isExact == true ? 250 : 600))
            if !Task.isCancelled { await look() }
        }
    }

    private var references: [Reference] {
        let parts = text.split { $0.isWhitespace || $0 == "," }.map(String.init)
        let all = parts.compactMap { Reference($0) }.filter(\.isExact)
        return all.count == parts.count ? all : []
    }

    private func look() async {
        guard let reference = Reference(text) else { return }
        busy = true
        defer { busy = false }
        do {
            let results = try await model.lookup.find(reference)
            guard !Task.isCancelled else { return }
            (found, cursor, asked) = (results, 0, text)
            if results.isEmpty { problem = "Nothing was found for that." }
        } catch is CancellationError {} catch let error as URLError where error.code == .cancelled {} catch {
            (found, asked) = ([], text)
            problem = error is URLError ? "You seem to be offline." : error.localizedDescription
        }
    }

    private func submit() {
        if references.count > 1 {
            model.overlay = nil
            model.addAll(references)
        } else if asked == text, found.indices.contains(cursor) { add(found[cursor]) } else { Task { await look() } }
    }

    private func add(_ item: Found) {
        model.overlay = nil
        model.add(item)
    }

    private func result(_ item: Found, focused: Bool) -> some View {
        Hover { hovering in
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.details.title).font(.system(size: 13.5, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                    Text([item.details.byline, item.details.venue, item.details.year].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 12.5)).foregroundStyle(Color.ink3).lineLimit(1)
                }
                Spacer(minLength: 8)
                if model.library.twin(of: item.details) != nil { Text("In your library").font(.system(size: 12)).foregroundStyle(Color.accent) } else if focused { Keys("↩") }
            }
            .padding(.horizontal, 12).padding(.vertical, 9)
            .background(focused ? Color.picked : hovering ? .hover : .clear, in: .rect(cornerRadius: 8)).contentShape(.rect)
        }
    }
}

extension Reference {
    /// Points at a paper, rather than at any web page.
    var isPaper: Bool { switch self { case .doi, .arxiv: true; case .web, .words: false } }
}

/// Everything that goes into a citation.
private struct DetailsPanel: View {
    let paper: Paper
    let room: CGFloat
    @Environment(AppModel.self) private var model
    @State private var draft: Details
    @State private var authors: String
    @State private var editors: String
    @State private var key: String
    @State private var busy = false
    @State private var problem: String?

    init(paper: Paper, room: CGFloat) {
        (self.paper, self.room) = (paper, room)
        _draft = State(initialValue: paper.details)
        _authors = State(initialValue: paper.authors.map(\.text).joined(separator: "\n"))
        _editors = State(initialValue: paper.editors.map(\.text).joined(separator: "\n"))
        _key = State(initialValue: paper.key)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Menu(draft.type.name) { ForEach(PaperType.allCases, id: \.self) { type in Button(type.name) { draft.type = type } } }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pill(height: 24))
                Spacer()
                Button("Close", systemImage: "xmark") { model.overlay = nil }.buttonStyle(IconPress(size: 24))
            }
            .padding(16)
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    TextField("Title", text: $draft.title, axis: .vertical).textFieldStyle(.plain).font(.brand(20, .medium)).padding(.bottom, 4)
                    field("Authors", $authors, "Family, Given. One on each line", tall: true)
                    field("Date", $draft.date, "2026-05-01, or as much as you know")
                    field(venue, $draft.venue)
                    if ![.web, .preprint].contains(draft.type) {
                        HStack(spacing: 12) { field("Volume", $draft.volume); field("Issue", $draft.issue, width: 40); field("Pages", $draft.pages, width: 42) }
                        field(draft.type == .thesis ? "University" : "Publisher", $draft.publisher)
                    }
                    if [.chapter, .conference, .book].contains(draft.type) || !draft.editors.isEmpty { field("Editors", $editors, "Family, Given. One on each line", tall: true) }
                    if [.book, .chapter].contains(draft.type) { field("ISBN", $draft.isbn) }
                    field("DOI", $draft.doi)
                    field("arXiv", $draft.arxiv)
                    field("Link", $draft.url)
                    field("Cited as", $key)
                    field("Abstract", $draft.abstract, tall: true)
                }
                .padding(.horizontal, 18).padding(.bottom, 16)
            }
            .scrollBounceBehavior(.basedOnSize).frame(maxHeight: max(200, room)).fixedSize(horizontal: false, vertical: true)
            Rectangle().fill(Color.line).frame(height: 1)
            HStack(spacing: 10) {
                Button("Look up again") { Task { await look() } }.buttonStyle(Pill(height: 30)).disabled(busy || (draft.doi + draft.arxiv + draft.title).trimmed.isEmpty).help("Finds the details by DOI, arXiv or title")
                if busy { ProgressView().controlSize(.small) }
                if let problem { Text(problem).font(.system(size: 12.5)).foregroundStyle(Color.ink2).lineLimit(2) }
                Spacer()
                Button(action: save) { HStack(spacing: 7) { Text("Save"); Keys("⌘↩") } }.buttonStyle(Pill(kind: .primary, height: 30)).keyboardShortcut(.return)
            }
            .padding(14)
        }
        .frame(width: 600)
    }

    private var venue: String {
        switch draft.type {
        case .article: "Journal"
        case .conference: "Conference"
        case .chapter: "Book"
        case .preprint: "Archive"
        case .web: "Website"
        default: "Series"
        }
    }

    private func field(_ name: String, _ text: Binding<String>, _ hint: String = "", tall: Bool = false, width: CGFloat = 76) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).foregroundStyle(Color.ink3).frame(width: width, alignment: .leading)
            TextField(name, text: text, prompt: Text(hint), axis: tall ? .vertical : .horizontal).textFieldStyle(.plain).lineLimit(tall ? 1...8 : 1...1)
                .padding(.horizontal, 9).padding(.vertical, 5).background(Color.hover, in: .rect(cornerRadius: 7))
        }
        .font(.system(size: 13))
    }

    private func look() async {
        busy = true
        defer { busy = false }
        let reference: Reference? = draft.doi.trimmed.isEmpty ? draft.arxiv.trimmed.isEmpty ? .words(draft.title) : .arxiv(draft.arxiv.trimmed) : .doi(draft.doi.trimmed)
        do {
            guard let reference, let found = try await model.lookup.find(reference).first else { problem = "Nothing was found."; return }
            draft = found.details.filled(from: draft)
            authors = draft.authors.map(\.text).joined(separator: "\n")
            editors = draft.editors.map(\.text).joined(separator: "\n")
            problem = "Filled in. Check it before you save."
        } catch { problem = error.localizedDescription }
    }

    private func save() {
        func people(_ text: String) -> [Author] { text.split(whereSeparator: \.isNewline).map(\.trimmed).filter { !$0.isEmpty }.map(Author.init) }
        (draft.authors, draft.editors) = (people(authors), people(editors))
        draft.doi = Reference(draft.doi).flatMap { if case .doi(let doi) = $0 { doi } else { nil } } ?? draft.doi
        model.overlay = nil
        model.act("Edit Details", say: "Details saved") { model.library.set(.paper, paper.id, draft.fields.merging(["key": .string(key.trimmed.isEmpty ? model.library.freeKey(for: draft) : key.trimmed)]) { $1 }) }
    }
}

/// Shows what a citation will look like, and copies it.
private struct CitePanel: View {
    let ids: [String]
    let room: CGFloat
    @Environment(AppModel.self) private var model
    @State private var references: [Citer.Text] = []
    @State private var citation: Citer.Text?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(ids.count == 1 ? "Cite" : "Cite \(ids.count) papers").font(.system(size: 13, weight: .medium))
                Spacer()
                StyleMenu()
                Button("Close", systemImage: "xmark") { model.overlay = nil }.buttonStyle(IconPress(size: 24))
            }
            .padding(16)
            if let problem { Text(problem).font(.system(size: 13)).foregroundStyle(Color.ink2).padding(.horizontal, 18).padding(.bottom, 20) } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let citation { block("In the text", copy: { model.copyCitation(ids) }) { Text(AttributedString(citation: citation.html, size: 14)) } }
                        block(references.count == 1 ? "Reference" : "References", copy: { model.copyReferences(ids) }) {
                            VStack(alignment: .leading, spacing: 9) { ForEach(Array(references.enumerated()), id: \.offset) { Text(AttributedString(citation: $1.html, size: 14)).fixedSize(horizontal: false, vertical: true) } }
                        }
                    }
                    .lineSpacing(3).textSelection(.enabled).padding(.horizontal, 18).padding(.bottom, 18)
                }
                .scrollBounceBehavior(.basedOnSize).frame(maxHeight: max(160, room)).fixedSize(horizontal: false, vertical: true)
            }
            Rectangle().fill(Color.line).frame(height: 1)
            HStack(spacing: 8) {
                Button("Copy BibTeX") { model.copyBibTeX(ids); model.overlay = nil }.buttonStyle(Pill(height: 30))
                Button("Copy \\cite") { model.copyKeys(ids); model.overlay = nil }.buttonStyle(Pill(height: 30))
                Spacer()
                Button { model.copyReferences(ids); model.overlay = nil } label: { HStack(spacing: 7) { Text(ids.count == 1 ? "Copy reference" : "Copy references"); Keys("↩") } }.buttonStyle(Pill(kind: .primary, height: 30)).keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 620)
        .task(id: model.style) {
            let papers = ids.compactMap { model.library.papers[$0] }
            do { (references, citation, problem) = (try model.citer.bibliography(papers, style: model.style), try model.citer.citation(papers, style: model.style), nil) } catch { problem = error.localizedDescription }
        }
    }

    private func block(_ name: String, copy: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.ink3)
                Spacer()
                Button("Copy", systemImage: "doc.on.doc", action: copy).buttonStyle(IconPress(size: 24))
            }
            content()
        }
    }
}

struct StyleMenu: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        @Bindable var model = model
        Menu(model.citer.styles.first { $0.id == model.style }?.name ?? "Choose a style") {
            Picker("Style", selection: $model.style) { ForEach(model.citer.styles) { Text($0.name).tag($0.id) } }.pickerStyle(.inline).labelsHidden()
            Divider()
            Button("Add a Style…") { model.overlay = nil; model.choosingImport = true }
            Button("Find More Styles Online") { if let url = URL(string: "https://www.zotero.org/styles") { NSWorkspace.shared.open(url) } }
        }
        .menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pill(height: 26))
    }
}

/// Puts tags on papers, or takes them off.
private struct TagPanel: View {
    let ids: [String]
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let papers = ids.compactMap { model.library.papers[$0] }
        let query = name.trimmed
        let known = model.library.tags.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.filter { query.isEmpty || $0.localizedStandardContains(query) }
        VStack(alignment: .leading, spacing: 14) {
            Text(papers.count == 1 ? "Tags" : "Tags for \(papers.count) papers").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.ink2)
            TextField("Find or add a tag", text: $name).textFieldStyle(.plain).font(.brand(18, .medium)).focused($focused).onSubmit { add(query) }
            if !known.isEmpty {
                ScrollView {
                    Flow(spacing: 6) {
                        ForEach(known, id: \.self) { tag in
                            let on = !papers.isEmpty && papers.allSatisfy { $0.tags.contains(tag) }
                            FilterChip(name: tag, dot: TagChip.color(tag), on: on) { model.setTag(tag, on: ids, !on) }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize).frame(maxHeight: 210).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                if !query.isEmpty, !known.contains(query) { Button("Add “\(query)”") { add(query) }.buttonStyle(Pill(height: 30)) }
                Button("Done") { model.overlay = nil }.buttonStyle(Pill(kind: .primary, height: 30))
            }
        }
        .padding(18).frame(width: 460).takesKeyboard($focused)
    }

    private func add(_ tag: String) {
        if tag.isEmpty { model.overlay = nil } else { model.setTag(tag, on: ids, true) }
        name = ""
    }
}

/// Find anything, or do anything, from the keyboard.
private struct Palette: View {
    struct Item: Identifiable {
        let id: String
        var icon: String
        var title: String
        var detail = AttributedString()
        var keys = ""
        let run: () -> Void

        init(_ id: String, _ icon: String, _ title: String, _ detail: String = "", keys: String = "", run: @escaping () -> Void) { (self.id, self.icon, self.title, self.detail, self.keys, self.run) = (id, icon, title, AttributedString(detail), keys, run) }
    }
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @State private var query = ""
    @State private var cursor = 0
    @State private var hits: [TextIndex.Hit] = []
    @FocusState private var focused: Bool

    var body: some View {
        let items = items
        VStack(spacing: 0) {
            TextField("Search or run a command", text: $query).textFieldStyle(.plain).font(.system(size: 16)).focused($focused)
                .padding(.horizontal, 18).frame(height: 52)
                .onKeyPress(.downArrow) { cursor = min(cursor + 1, items.count - 1); return .handled }
                .onKeyPress(.upArrow) { cursor = max(cursor - 1, 0); return .handled }
                .onSubmit { if items.indices.contains(cursor) { run(items[cursor]) } }
                .onChange(of: query) { cursor = 0 }
            Rectangle().fill(Color.line).frame(height: 1)
            if items.isEmpty {
                Text("Nothing matches “\(query)”").font(.system(size: 13)).foregroundStyle(Color.ink2).frame(height: 90)
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 1) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                                Button { run(item) } label: {
                                    Row(focused: i == cursor) {
                                        Image(systemName: item.icon).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink2).frame(width: 16)
                                        Text(item.title).fontWeight(.medium).layoutPriority(item.icon == "text.magnifyingglass" ? 0 : 1)
                                        Text(item.detail).foregroundStyle(Color.ink3)
                                        Spacer()
                                        if !item.keys.isEmpty { Keys(item.keys) }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(8)
                    }
                    .scrollIndicators(.never)
                    .frame(maxHeight: 380).fixedSize(horizontal: false, vertical: true)
                    .onChange(of: cursor) { if items.indices.contains(cursor) { scroll.scrollTo(items[cursor].id) } }
                }
            }
        }
        .frame(width: 640).takesKeyboard($focused)
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(120))
            if !Task.isCancelled { hits = (try? await model.index.search(query, limit: 12)) ?? [] }
        }
    }

    private func run(_ item: Item) {
        model.overlay = nil
        item.run()
    }

    private var items: [Item] {
        let words = query.trimmed
        let found = commands.filter { words.isEmpty || $0.title.localizedStandardContains(words) }
        guard !words.isEmpty else {
            let recent = model.library.papers.values.filter { $0.opened > 0 }.sorted { ($0.opened, $0.id) > ($1.opened, $1.id) }.prefix(5).map(item)
            return Array(recent) + found
        }
        if let reference = Reference(words), reference.isPaper {
            return [Item("add", "plus", "Add \(words)") { Task { do { if let found = try await model.lookup.find(reference).first { model.add(found) } } catch { model.problem = error.localizedDescription } } }]
        }
        let matches = model.search.matches(words, in: Array(model.library.papers.values)).sorted { a, b in
            // A title that has the words beats an abstract that has them.
            let (x, y) = (a.title.localizedStandardContains(words), b.title.localizedStandardContains(words))
            return x != y ? x : (a.opened, a.added, a.id) > (b.opened, b.added, b.id)
        }
        let collections = model.outline().map(\.collection).filter { $0.name.localizedStandardContains(words) }.prefix(6).map { c in Item(c.id, "folder", c.name) { model.place = .collection(c.id) } }
        let label = words.hasPrefix("#") ? String(words.dropFirst()) : words
        let tags = model.library.tags.filter { $0.key.localizedStandardContains(label) }.sorted { $0.key < $1.key }.prefix(5).map { tag, count in Item("#" + tag, "tag", tag, Wording.count(count, "paper")) { model.place = .tag(tag) } }
        let authors = Set(model.library.papers.values.flatMap { $0.authors.map(\.name) }.filter { $0.localizedStandardContains(words) }).sorted().prefix(4).map { name in Item("@" + name, "person", name) { model.place = .author(name) } }
        let shown = Set(matches.prefix(8).map(\.id))
        let inside = hits.compactMap { hit -> Item? in
            guard let paper = model.library.papers.values.first(where: { $0.pdf?.name == hit.file }), !shown.contains(paper.id) else { return nil }
            var item = Item("in" + paper.id, "text.magnifyingglass", paper.title) { model.read(paper, at: Jump(page: hit.page, words: words)) }
            item.detail = PaperRow.marked(hit.snippet)
            return item
        }
        let marks = model.library.highlights.values.filter { $0.text.localizedStandardContains(words) || $0.comment.localizedStandardContains(words) }.sorted { ($0.created, $0.id) > ($1.created, $1.id) }.prefix(5).map { mark in Item(mark.id, "highlighter", mark.text.isEmpty ? mark.comment : mark.text) { model.open(mark) } }
        let rest = matches.count > 8 || !inside.isEmpty ? [Item("matches", "magnifyingglass", "Show everything about “\(words)”") { model.find(words) }] : []
        return Array(collections) + matches.prefix(8).map(item) + Array(authors) + Array(tags) + Array(marks) + inside + rest + found
    }

    private func item(_ paper: Paper) -> Item { Item(paper.id, "doc.text", paper.title, [paper.details.byline, paper.year].filter { !$0.isEmpty }.joined(separator: " ")) { model.place = .paper(paper.id) } }

    private var commands: [Item] {
        var all: [Item] = []
        if let paper = model.currentPaper {
            all.append(Item("cite", "quote.opening", "Cite this paper", keys: "⌥⌘C") { model.overlay = .cite([paper.id]) })
            all.append(Item("edit", "pencil", "Edit details", keys: "E") { model.overlay = .details(paper.id) })
            all.append(Item("tags", "tag", "Tag this paper") { model.overlay = .tags([paper.id]) })
            if paper.pdf != nil { all.append(Item("export", "square.and.arrow.up", "Export PDF with highlights", keys: "⇧⌘E") { model.exportPDFs([paper.id]) }) }
        }
        if let paper = model.latest { all.append(Item("resume", "book", "Keep reading", paper.title, keys: model.place == .home ? "R" : "") { model.read(paper) }) }
        all.append(Item("new", "plus", "Add a paper", keys: "A") { model.overlay = .add })
        all.append(Item("collection", "folder.badge.plus", "New collection", keys: "⌥⌘N") { model.overlay = .newCollection(parent: nil, papers: []) })
        if !model.library.papers.isEmpty { all.append(Item("find", "line.3.horizontal.decrease", "Search papers", keys: "⌘F") { model.find() }) }
        all.append(Item("home", "book", "Go to Reading", keys: "⌘0") { model.place = .home })
        all.append(Item("all", "tray.full", "Go to All papers", keys: "⌘1") { model.place = .all })
        all.append(Item("highlights", "highlighter", "Go to Highlights", keys: "⌘2") { model.place = .highlights })
        if !model.library.papers.isEmpty { all.append(Item("duplicates", "doc.on.doc", "Find duplicates") { model.place = .duplicates }) }
        all.append(Item("import", "square.and.arrow.down", "Import files", "PDF, BibTeX, RIS or a citation style", keys: "⌘I") { model.choosingImport = true })
        all.append(Item("zotero", "tray.and.arrow.down", "Import from Zotero", "Only adds what's new") { model.chooseZotero() })
        all.append(Item("settings", "gearshape", "Settings", keys: "⌘,") { openSettings() })
        return all
    }
}
