import OrizuruCore
import SwiftUI

struct ListPage: View {
    let place: Place
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Header(trail: trail, title: model.name(of: place)) {
                Menu {
                    Picker("Sort by", selection: $model.order) { ForEach(Order.allCases, id: \.self) { Text($0.rawValue).tag($0) } }.pickerStyle(.inline)
                } label: { HStack(spacing: 5) { Image(systemName: "arrow.up.arrow.down").font(.system(size: 10, weight: .semibold)); Text(model.order.rawValue) } }
                    .menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pill()).help("Sort by")
                if place == .all, !model.duplicates.isEmpty { Button(Wording.count(model.duplicates.count, "duplicate")) { model.place = .duplicates }.buttonStyle(Pill()).help("Papers you seem to have more than once") }
                Button("Find Papers", systemImage: "line.3.horizontal.decrease") { model.filtering ? model.clearFilter() : model.find() }
                    .buttonStyle(IconPress()).background(model.filtering ? Color.picked : .clear, in: .rect(cornerRadius: 7)).help("Search and filter this list  ⌘F")
                Button("Add") { model.overlay = .add }.buttonStyle(Pill(kind: .primary)).help("Add a paper  A")
            }
            if model.sections(of: place).isEmpty {
                Empty(title: title, detail: detail) { if case .tag = place {} else { Button { model.overlay = .add } label: { HStack(spacing: 8) { Text("Add a paper"); Keys("A") } }.buttonStyle(Pill(kind: .primary, height: 34)) } }
            } else { PaperList(place: place) }
        }
    }

    private var trail: [Place] {
        guard case .collection(let id) = place else { return [] }
        var (path, next): ([Place], String?) = ([], model.library.collections[id]?.parent)
        while let parent = next.flatMap({ model.library.collections[$0] }), !path.contains(.collection(parent.id)), path.count < 20 { path.insert(.collection(parent.id), at: 0); next = parent.parent }
        return path
    }
    private var title: String { switch place { case .collection: "Nothing in here yet"; case .tag(let tag): "Nothing is tagged \(tag)"; default: "No papers yet" } }
    private var detail: String { switch place { case .collection: "Drag papers onto the collection, or add new ones here."; case .tag: "Tags you remove from every paper disappear by themselves."; default: "Paste a link or DOI, or drop PDFs anywhere in this window." } }
}

/// The grouped, keyboard-driven list on every page that shows papers.
struct PaperList: View {
    let place: Place
    @Environment(AppModel.self) private var model
    @State private var cursor: String?
    @State private var picked: Set<String> = []
    @State private var anchor: String?
    @FocusState private var focused: Bool

    var body: some View {
        let sections = model.listed(in: place)
        let ids = sections.flatMap(\.papers).map(\.id)
        VStack(spacing: 0) {
            if model.filtering { FilterBar(place: place, shown: ids.count) { focused = true } }
            if ids.isEmpty {
                Empty(title: "No papers match", detail: "Try fewer words, or take a filter away.") { Button("Clear filters") { model.clearFilter() }.buttonStyle(Pill(height: 30)) }
            } else { list(sections, ids) }
        }
    }

    private func list(_ sections: [AppModel.PaperSection], _ ids: [String]) -> some View {
        let marks = model.library.highlights.values.reduce(into: [String: Int]()) { $0[$1.paper, default: 0] += 1 }
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1, pinnedViews: .sectionHeaders) {
                    ForEach(sections, id: \.name) { section in
                        Section {
                            ForEach(section.papers, id: \.[rowIn: section.name]) { row($0, in: section.name, highlights: marks[$0.id] ?? 0) }
                        } header: {
                            HStack(spacing: 7) {
                                Text(section.name).fontWeight(.medium)
                                Text("\(section.papers.count)").foregroundStyle(Color.ink3)
                                Spacer()
                            }
                            .font(.system(size: 12.5)).monospacedDigit().padding(.horizontal, 12).frame(height: 32)
                            .background(Color.hover, in: .rect(cornerRadius: 8)).background(Color.panel)
                            .padding(.top, section.name == sections.first?.name ? 0 : 10)
                        }
                    }
                }
                .padding(8).padding(.bottom, picked.isEmpty ? 0 : 64)
            }
            .focusable().focusEffectDisabled().focused($focused)
            .onAppear { if !model.filtering { focused = true } }
            .onChange(of: model.overlay) { if model.overlay == nil { focused = true } }
            .onChange(of: ids) { picked.formIntersection(ids) }
            .onCommand(#selector(NSResponder.selectAll(_:))) { picked = Set(ids) }
            .onKeyPress(phases: [.down, .repeat]) { press in
                guard act(on: press, ids) else { return .ignored }
                if let cursor, let section = sections.first(where: { $0.papers.contains { $0.id == cursor } }) { scroll.scrollTo(section.name + cursor) }
                return .handled
            }
        }
        .overlay(alignment: .bottom) {
            if !picked.isEmpty { SelectionBar(papers: chosen) { picked = [] }.padding(.bottom, 18).transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.snappy(duration: 0.2), value: picked.isEmpty)
    }

    private func row(_ paper: Paper, in section: String, highlights: Int) -> some View {
        let isPicked = picked.contains(paper.id)
        let snippet = section == AppModel.insideTitle ? model.hit(for: paper)?.snippet : nil
        let busy = model.looking.contains(paper.id) || model.fetching.contains(paper.id)
        return PaperRow(paper: paper, snippet: snippet, highlights: highlights, busy: busy, focused: cursor == paper.id, picked: isPicked, picking: !picked.isEmpty) { toggle(paper.id) } open: { open(paper) }
            .equatable()
            .draggable((isPicked ? Array(picked) : [paper.id]).joined(separator: "\n")) { Text(isPicked && picked.count > 1 ? "\(picked.count) papers" : paper.title).lineLimit(1).padding(10) }
            .contextMenu { PaperMenu(papers: isPicked ? chosen : [paper]) }
    }

    /// False for keys that do nothing here.
    private func act(on press: KeyPress, _ ids: [String]) -> Bool {
        guard !ids.isEmpty, press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return false }
        let at = cursor.flatMap(ids.firstIndex)
        let paper = cursor.flatMap { model.library.papers[$0] }
        switch press.key {
        case .downArrow, "j": cursor = ids[min((at ?? -1) + 1, ids.count - 1)]
        case .upArrow, "k": cursor = ids[max((at ?? 1) - 1, 0)]
        case .return: if let paper { open(paper) }
        case "r": if let paper { model.read(paper) }
        case "e": if let cursor { model.overlay = .details(cursor) }
        case "c": if let cursor { model.overlay = .cite(picked.isEmpty ? [cursor] : chosen.map(\.id)) }
        case "t": if let cursor { model.overlay = .tags(picked.isEmpty ? [cursor] : Array(picked)) }
        case "x": if let cursor { toggle(cursor) }
        case .delete, .deleteForward, "\u{7F}":
            if !picked.isEmpty { model.delete(.paper, Array(picked)) } else if let at {
                cursor = ids.count > 1 ? ids[at + 1 < ids.count ? at + 1 : at - 1] : nil
                model.delete(.paper, [ids[at]])
            }
        case .escape:
            if !picked.isEmpty { picked = [] } else if cursor != nil { cursor = nil } else if model.filtering { model.clearFilter() } else { return false }
        default: return false
        }
        return true
    }

    /// In the order they're listed.
    private var chosen: [Paper] { model.listed(in: place).flatMap(\.papers).filter { picked.contains($0.id) } }

    /// The keys held during the click itself, even if they were let go right after.
    private static var heldKeys: NSEvent.ModifierFlags { NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags }

    /// Plain clicks open; ⌘ adds one paper to the selection and ⇧ everything up to it.
    private func open(_ paper: Paper) {
        let keys = Self.heldKeys
        if keys.contains(.shift), let from = anchor ?? cursor {
            pick(from: from, to: paper.id)
        } else if keys.contains(.command) {
            toggle(paper.id)
        } else if !model.filter.text.isEmpty, let hit = model.hit(for: paper), model.listed(in: place).last?.papers.contains(paper) == true, model.listed(in: place).last?.name == AppModel.insideTitle, paper.pdf?.name == hit.file {
            // Found inside, so open it there.
            model.read(paper, at: Jump(page: hit.page, words: model.filter.text))
        } else {
            model.place = .paper(paper.id)
        }
    }

    private func toggle(_ id: String) {
        if Self.heldKeys.contains(.shift), let anchor {
            pick(from: anchor, to: id)
        } else if picked.remove(id) == nil {
            picked.insert(id)
        }
        (anchor, cursor) = (id, id)
    }

    private func pick(from: String, to: String) {
        // Asked for now rather than when the row was drawn, which may be a while ago.
        let ids = model.listed(in: place).flatMap(\.papers).map(\.id)
        guard let a = ids.firstIndex(of: from), let b = ids.firstIndex(of: to) else { return }
        picked.formUnion(ids[min(a, b)...max(a, b)])
    }
}

extension Paper {
    /// A lazy stack keeps drawing the old row when one moves to another section, so a row's identity includes its section.
    fileprivate subscript(rowIn section: String) -> String { section + id }
}

/// Moving through a long list redraws only the rows that look different.
struct PaperRow: View, @MainActor Equatable {
    static func == (a: Self, b: Self) -> Bool { a.paper == b.paper && a.snippet == b.snippet && a.highlights == b.highlights && a.busy == b.busy && a.focused == b.focused && a.picked == b.picked && a.picking == b.picking }

    let paper: Paper
    /// The words around what was searched for.
    var snippet: String?
    var highlights = 0
    var busy = false
    var focused = false
    var picked = false
    /// Some paper is selected, so every row shows its checkbox.
    var picking = false
    let toggle: () -> Void
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            Hover { hovering in
                HStack(spacing: 10) {
                    Button(action: toggle) {
                        ZStack {
                            if picked || picking || hovering {
                                RoundedRectangle(cornerRadius: 4).fill(picked ? Color.accent : .clear).strokeBorder(picked ? Color.accent : .ink3.opacity(0.7), lineWidth: 1.2)
                                if picked { Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(Color.panel) }
                            } else if busy {
                                ProgressView().controlSize(.mini)
                            } else {
                                Mark(paper)
                            }
                        }
                        .frame(width: 14, height: 14).padding(8).contentShape(.rect).padding(-8)
                    }
                    .buttonStyle(.plain).accessibilityLabel(picked ? "Deselect" : "Select")
                    Text(paper.title.isEmpty ? "Untitled" : paper.title).fontWeight(.medium).frame(width: snippet == nil ? nil : 300, alignment: .leading).layoutPriority(1)
                    if let snippet { Text(Self.marked(snippet)).foregroundStyle(Color.ink3).layoutPriority(0.5) } else { Text(paper.details.byline).foregroundStyle(Color.ink3).layoutPriority(0.5) }
                    Spacer(minLength: 16)
                    HStack(spacing: 10) {
                        if snippet == nil {
                            ForEach(paper.tags.prefix(1), id: \.self) { TagChip(tag: $0) }
                            if paper.tags.count > 1 { Text("+\(paper.tags.count - 1)").foregroundStyle(Color.ink3) }
                        }
                        if highlights > 0 { HStack(spacing: 4) { Image(systemName: "highlighter").font(.system(size: 10)); Text("\(highlights)") }.foregroundStyle(Color.ink3).help(Wording.count(highlights, "highlight")) }
                        if paper.files.isEmpty { Image(systemName: "doc.badge.ellipsis").font(.system(size: 11)).foregroundStyle(Color.ink3).help("No PDF") }
                        Text(paper.year).foregroundStyle(Color.ink3).frame(width: 34, alignment: .trailing)
                    }
                    .fixedSize().layoutPriority(2)
                }
                .font(.system(size: 13)).lineLimit(1).monospacedDigit()
                .padding(.horizontal, 12).frame(height: 36)
                .background(picked ? Color.accent.opacity(0.1) : focused ? .picked : hovering ? .hover : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect)
            }
        }
        .buttonStyle(.plain)
    }

    static func marked(_ snippet: String) -> AttributedString {
        var out = AttributedString()
        for (i, part) in snippet.split(separator: "‹", omittingEmptySubsequences: false).enumerated() {
            let halves = part.split(separator: "›", maxSplits: 1, omittingEmptySubsequences: false)
            if i > 0, halves.count == 2 {
                var found = AttributedString(String(halves[0]))
                (found.foregroundColor, found.font) = (Color.ink, .system(size: 13, weight: .medium))
                out += found + AttributedString(String(halves[1]))
            } else { out += AttributedString(String(part)) }
        }
        return out
    }
}

struct TagChip: View {
    let tag: String
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(Self.color(tag)).frame(width: 6, height: 6)
            Text(Self.short(tag)).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.ink2)
        }
        .lineLimit(1).padding(.horizontal, 8).frame(height: 21).overlay { Capsule().strokeBorder(Color.line) }.fixedSize().help(tag)
    }

    /// Subject headings go from broad to narrow, and it's the narrow end that says something.
    static func short(_ tag: String) -> String {
        let last = tag.components(separatedBy: " - ").last ?? tag
        return last.count > 22 ? last.prefix(20) + "…" : last
    }

    /// The same tag always gets the same colour.
    static func color(_ tag: String) -> Color {
        let colors: [Color] = [.accent, .coral, .ochre, .leaf, Color(light: 0x8A4FC7, dark: 0xC79BF2), Color(light: 0x2A63E0, dark: 0x7CA5FF)]
        return colors[Int(tag.utf8.reduce(UInt32(7)) { ($0 &* 31) &+ UInt32($1) } % UInt32(colors.count))]
    }
}

/// What you can do with several papers at once.
private struct SelectionBar: View {
    let papers: [Paper]
    let clear: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let ids = papers.map(\.id)
        HStack(spacing: 2) {
            Button(action: clear) { HStack(spacing: 7) { Text("\(papers.count) selected"); Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.ink3) } }.help("Clear selection  esc")
            Rectangle().fill(Color.line).frame(width: 1, height: 18).padding(.horizontal, 4)
            Button("Cite") { model.overlay = .cite(ids) }
            Menu("Collect") { CollectionChoices(papers: papers) }.menuStyle(.button).menuIndicator(.hidden)
            Button("Tag") { model.overlay = .tags(ids) }
            Menu("Mark") { ForEach(Stage.allCases, id: \.self) { stage in Button(stage.name) { model.setStage(stage, ids); clear() } } }.menuStyle(.button).menuIndicator(.hidden)
            Button { model.delete(.paper, ids) } label: { Text("Delete").foregroundStyle(Color.coral) }
        }
        .buttonStyle(BarPress())
        .padding(5).modifier(FloatingPanel(radius: 21)).fixedSize()
    }
}

struct BarPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Hover { hovering in
            configuration.label.font(.system(size: 13, weight: .medium)).padding(.horizontal, 12).frame(height: 32)
                .background(configuration.isPressed ? Color.picked : hovering ? .hover : .clear, in: .capsule).contentShape(.capsule)
        }
    }
}

/// Puts papers in collections, or takes them out.
struct CollectionChoices: View {
    let papers: [Paper]
    @Environment(AppModel.self) private var model

    var body: some View {
        ForEach(model.outline(), id: \.collection.id) { item in
            let inside = papers.allSatisfy { $0.collections.contains(item.collection.id) }
            Toggle(String(repeating: "    ", count: item.depth) + item.collection.name, isOn: Binding { inside } set: { model.setCollection(item.collection.id, papers.map(\.id), $0) })
        }
        if !model.library.collections.isEmpty { Divider() }
        Button("New Collection…") { model.overlay = .newCollection(parent: nil, papers: papers.map(\.id)) }
    }
}

struct PaperMenu: View {
    let papers: [Paper]
    @Environment(AppModel.self) private var model

    var body: some View {
        let ids = papers.map(\.id)
        if papers.count == 1, let paper = papers.first {
            if paper.pdf != nil { Button("Read") { model.read(paper) } } else { Button("Look for a PDF") { model.fetchPDF(paper.id, asked: true) } }
            Button("Edit Details…") { model.overlay = .details(paper.id) }
            Divider()
        }
        Button("Cite…") { model.overlay = .cite(ids) }
        Button("Copy Reference") { model.copyReferences(ids) }
        Button("Copy BibTeX") { model.copyBibTeX(ids) }
        if papers.count == 1, let paper = papers.first, !model.library.highlights(of: paper.id).isEmpty { Button("Copy Highlights") { model.copyHighlights(paper) } }
        if papers.contains(where: { $0.pdf != nil }) { Button(papers.count == 1 ? "Export PDF with Highlights…" : "Export PDFs with Highlights…") { model.exportPDFs(ids) } }
        Divider()
        Menu("Collections") { CollectionChoices(papers: papers) }
        Button("Tags…") { model.overlay = .tags(ids) }
        if (2...6).contains(papers.count) { Button("Merge…") { model.overlay = .merge(ids) } }
        Menu("Mark as") { ForEach(Stage.allCases, id: \.self) { stage in Button(stage.name) { model.setStage(stage, ids) } } }
        if papers.count == 1, let file = papers.first?.files.first, let url = model.files.url(file.name) {
            Divider()
            Button("Open in Another App") { NSWorkspace.shared.open(url) }
        }
        Divider()
        Button(papers.count == 1 ? "Delete Paper" : "Delete \(papers.count) Papers", role: .destructive) { model.delete(.paper, ids) }
    }
}

/// Narrows a list down by words, stage and tags.
private struct FilterBar: View {
    let place: Place
    let shown: Int
    /// Hands the keyboard to the list.
    let done: () -> Void
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var model = model
        let papers = model.sections(of: place).flatMap(\.papers)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink3)
                TextField("Search titles, authors, notes and inside PDFs", text: $model.filter.text).textFieldStyle(.plain).font(.system(size: 14)).focused($focused)
                    .onSubmit(done).onKeyPress(.downArrow) { done(); return .handled }.onExitCommand { model.clearFilter(); done() }
                Text(model.filter.isOn ? "\(shown.formatted()) of \(papers.count.formatted())" : Wording.count(papers.count, "paper")).font(.system(size: 12.5)).monospacedDigit().foregroundStyle(Color.ink3)
                Button("Close Search", systemImage: "xmark") { model.clearFilter(); done() }.buttonStyle(IconPress(size: 22)).help("Close and show everything  esc")
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(Stage.allCases, id: \.self) { stage in FilterChip(name: stage.name, on: model.filter.stages.contains(stage)) { model.filter.stages.formSymmetricDifference([stage]) } }
                    let tags = tags(papers)
                    if !tags.isEmpty { Rectangle().fill(Color.line).frame(width: 1, height: 16).padding(.horizontal, 4) }
                    ForEach(tags, id: \.self) { tag in FilterChip(name: TagChip.short(tag), dot: TagChip.color(tag), on: model.filter.tags.contains(tag)) { model.filter.tags.formSymmetricDifference([tag]) } }
                }
            }
            .scrollIndicators(.never).scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 11)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.line).frame(height: 1) }
        .takesKeyboard($focused, each: model.filterAsked)
    }

    /// The most used ones on this page. A tag that's switched on always stays in reach.
    private func tags(_ papers: [Paper]) -> [String] {
        let counts = papers.reduce(into: [String: Int]()) { counts, paper in for tag in paper.tags { counts[tag, default: 0] += 1 } }
        let ranked = counts.keys.sorted { (counts[$0] ?? 0, $1) > (counts[$1] ?? 0, $0) }
        return ranked.enumerated().filter { ($0.offset < 24 || model.filter.tags.contains($0.element)) && place != .tag($0.element) }.map(\.element)
    }
}

struct FilterChip: View {
    let name: String
    var dot: Color?
    let on: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Hover { hovering in
                HStack(spacing: 6) {
                    if let dot { Circle().fill(on ? Color.panel : dot).frame(width: 6, height: 6) }
                    Text(name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(on ? Color.panel : .ink2).padding(.horizontal, 10).frame(height: 24)
                .background(on ? Color.ink : hovering ? .picked : .hover, in: .capsule).contentShape(.capsule)
            }
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}
