import OrizuruCore
import PDFKit
import SwiftUI

struct PaperPage: View {
    let paper: Paper
    @Environment(AppModel.self) private var model
    @State private var whole = false

    var body: some View {
        let siblings = (model.origin.flatMap { $0.isList ? model.listed(in: $0) : nil } ?? []).flatMap(\.papers).map(\.id)
        let at = siblings.firstIndex(of: paper.id) ?? -1
        VStack(spacing: 0) {
            Header(trail: [model.origin ?? .all] + (model.followed.last.map { [$0.place] } ?? []), title: paper.title.isEmpty ? "Untitled" : paper.title) {
                Menu { PaperMenu(papers: [paper]) } label: { Image(systemName: "ellipsis") }.menuStyle(.button).menuIndicator(.hidden).buttonStyle(IconPress())
                if at >= 0 {
                    Text("\(at + 1) of \(siblings.count)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.ink3).padding(.leading, 6)
                    Button("Previous Paper", systemImage: "chevron.up") { model.place = .paper(siblings[at - 1]) }.buttonStyle(IconPress()).disabled(at <= 0).keyboardShortcut(.upArrow)
                    Button("Next Paper", systemImage: "chevron.down") { model.place = .paper(siblings[at + 1]) }.buttonStyle(IconPress()).disabled(at + 1 >= siblings.count).keyboardShortcut(.downArrow)
                }
                Button("Cite") { model.overlay = .cite([paper.id]) }.buttonStyle(Pill()).help("Cite this paper  ⌥⌘C")
                if paper.pdf != nil { Button { model.read(paper) } label: { HStack(spacing: 7) { Text(paper.stage == .reading ? "Keep reading" : "Read"); Keys("R") } }.buttonStyle(Pill(kind: .primary)) }
            }
            GeometryReader { page in
                // Beside the text when there's room, under it when there isn't.
                let beside = page.size.width > 760
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            heading
                            if let group = model.duplicates.first(where: { $0.contains { $0.id == paper.id } }) {
                                HStack(spacing: 9) {
                                    Image(systemName: "doc.on.doc").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink3)
                                    Text("You seem to have this paper \(group.count == 2 ? "twice" : "\(group.count) times").").foregroundStyle(Color.ink2)
                                    Button("Compare") { model.overlay = .merge(group.map(\.id)) }.buttonStyle(TextPress())
                                }
                                .font(.system(size: 13))
                            }
                            if !beside { properties }
                            abstract
                            section("Notes") { NoteEditor(paper: paper, size: 15.5, minHeight: 90).id(paper.id) }
                            highlights
                            ReferencesSection(paper: paper)
                        }
                        .frame(maxWidth: 660, alignment: .leading).padding(.horizontal, 44).padding(.vertical, 40).frame(maxWidth: .infinity)
                    }
                    .clickAwayToFinish()
                    if beside {
                        ScrollView { VStack(alignment: .leading, spacing: 20) { Cover(paper: paper); properties }.padding(.top, 42).padding(.bottom, 30).padding(.trailing, 24) }
                            .scrollIndicators(.never).frame(width: 260)
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            if !files.isEmpty { attach(files) } else if let link = urls.first { model.fetchPDF(paper.id, at: link) }
            return !urls.isEmpty
        }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.looking.contains(paper.id) { HStack(spacing: 7) { ProgressView().controlSize(.mini); Text("Finding out what this is").font(.system(size: 12.5)).foregroundStyle(Color.ink2) } }
            Text(paper.title.isEmpty ? "Untitled" : paper.title).font(.brand(27, .semibold)).tracking(-0.4).lineSpacing(2).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if !paper.authors.isEmpty {
                let shown = paper.authors.count > 14 ? Array(paper.authors.prefix(12)) : paper.authors
                Flow(spacing: 0, lines: 2) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { i, author in
                        Button { model.place = .author(author.name) } label: {
                            Hover { hovering in Text("\(Text(author.name).foregroundStyle(hovering ? Color.accent : .ink2))\(i < shown.count - 1 || shown.count < paper.authors.count ? ",  " : "")").foregroundStyle(Color.ink2).lineLimit(1) }
                        }
                        .buttonStyle(.plain).help("Show papers by \(author.name)")
                    }
                    if shown.count < paper.authors.count { Text("and \(paper.authors.count - shown.count) more").foregroundStyle(Color.ink3).help(paper.authors.map(\.name).joined(separator: ", ")) }
                }
                .font(.system(size: 14))
            }
            let source = [paper.venue, paper.volume.isEmpty ? "" : paper.volume + (paper.issue.isEmpty ? "" : "(\(paper.issue))"), paper.year].filter { !$0.isEmpty }.joined(separator: ", ")
            if !source.isEmpty { Text(source).font(.system(size: 13)).foregroundStyle(Color.ink3).textSelection(.enabled) }
        }
    }

    @ViewBuilder private var abstract: some View {
        if !paper.abstract.isEmpty {
            section("Abstract") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(paper.abstract).font(.brand(15)).lineSpacing(4.5).foregroundStyle(Color.ink2).textSelection(.enabled).lineLimit(whole ? nil : 7).fixedSize(horizontal: false, vertical: true)
                    if paper.abstract.count > 620 { Button(whole ? "Show less" : "Show all") { whole.toggle() }.buttonStyle(TextPress()) }
                }
            }
        }
    }

    @ViewBuilder private var highlights: some View {
        let marks = model.library.highlights(of: paper.id)
        if !marks.isEmpty {
            section("Highlights") {
                VStack(alignment: .leading, spacing: 1) { ForEach(marks) { mark in HighlightRow(mark: mark) { model.open(mark) } } }.padding(.horizontal, -12)
            }
        }
    }

    private func section(_ name: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.ink3)
            content()
        }
    }

    private var properties: some View {
        VStack(alignment: .leading, spacing: 12) {
            property("Status") {
                Menu { ForEach(Stage.allCases, id: \.self) { stage in Button(stage.name) { model.setStage(stage, [paper.id]) } } } label: { Text(paper.stage.name) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                Mark(paper)
            }
            property("Type") { Text(paper.type.name) }
            HStack(alignment: .top, spacing: 6) {
                Text("In").foregroundStyle(Color.ink3).frame(width: 72, alignment: .leading)
                Flow(spacing: 5) {
                    ForEach(model.outline().map(\.collection).filter { paper.collections.contains($0.id) }) { item in
                        Button { model.place = .collection(item.id) } label: { chip(item.name) }.buttonStyle(.plain)
                    }
                    Menu { CollectionChoices(papers: [paper]) } label: { plus }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).help("Change collections").accessibilityLabel("Change collections")
                }
            }
            HStack(alignment: .top, spacing: 6) {
                Text("Tags").foregroundStyle(Color.ink3).frame(width: 72, alignment: .leading)
                Flow(spacing: 5) {
                    ForEach(paper.tags, id: \.self) { tag in Button { model.place = .tag(tag) } label: { TagChip(tag: tag) }.buttonStyle(.plain) }
                    Button { model.overlay = .tags([paper.id]) } label: { plus }.buttonStyle(.plain).help("Change tags").accessibilityLabel("Change tags")
                }
            }
            if !paper.key.isEmpty { property("Cited as") { Button { model.copyKeys([paper.id]) } label: { Text(paper.key).font(.system(size: 12, design: .monospaced)).lineLimit(1) }.buttonStyle(.plain).help("Copy \\cite{\(paper.key)}") } }
            if !paper.doi.isEmpty { link("DOI", paper.doi, "https://doi.org/\(paper.doi)") }
            if !paper.arxiv.isEmpty { link("arXiv", paper.arxiv, "https://arxiv.org/abs/\(paper.arxiv)") }
            if paper.doi.isEmpty, paper.arxiv.isEmpty, let host = URL(string: paper.url)?.host() { link("Link", host, paper.url) }
            files
            property("Added") { Text(Date(ms: paper.added).formatted(.dateTime.day().month().year())) }
            Button("Edit details") { model.overlay = .details(paper.id) }.buttonStyle(Pill(height: 26)).help("Edit details  E").padding(.top, 2)
        }
        .font(.system(size: 13))
    }

    @ViewBuilder private var files: some View {
        HStack(alignment: .top, spacing: 6) {
            Text("Files").foregroundStyle(Color.ink3).frame(width: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(paper.files, id: \.name) { file in
                    Button { open(file) } label: { Hover { Text(file.title.isEmpty ? "File" : file.title).foregroundStyle($0 ? Color.accent : .ink).lineLimit(1).truncationMode(.middle) } }.buttonStyle(.plain).help(file.title)
                        .contextMenu {
                            Button("Open in Another App") { if let url = model.files.url(file.name) { NSWorkspace.shared.open(url) } }
                            if file != paper.files.first { Button("Make This the Main File") { model.act("Change Main File") { model.library.set(.paper, paper.id, ["files": .array(([file] + paper.files.filter { $0 != file }).map(\.json))]) } } }
                            Button("Remove", role: .destructive) { model.act("Remove File", say: "File removed") { model.library.set(.paper, paper.id, ["files": .array(paper.files.filter { $0 != file }.map(\.json))]) } }
                        }
                }
                if model.fetching.contains(paper.id) { HStack(spacing: 6) { ProgressView().controlSize(.mini); Text("Looking for a PDF").foregroundStyle(Color.ink2) } } else if paper.files.isEmpty, let missing = model.unavailable[paper.id] {
                    if case .browser(let url) = missing {
                        Text("\(url.site) should have it, but only lets browsers in. \(Browser.all.contains { $0.isConnected() } ? "Open it there and press the Orizuru button." : "Save the PDF there and drop it here.")").foregroundStyle(Color.ink2).fixedSize(horizontal: false, vertical: true)
                        Button("Open in browser") { NSWorkspace.shared.open(url) }.buttonStyle(Pill(height: 24))
                    } else { Text("No free PDF found. If you find one, drop the file or its link here.").foregroundStyle(Color.ink2).fixedSize(horizontal: false, vertical: true) }
                    Button("Search the web") { model.searchWeb(for: paper.id) }.buttonStyle(Pill(height: 24))
                    Button("Use copied link") { if let link = AppModel.copiedLink { model.fetchPDF(paper.id, at: link) } else { model.toast = Toast(message: "Copy the address of the PDF first") } }.buttonStyle(Pill(height: 24))
                } else if paper.files.isEmpty {
                    Button("Look for a PDF") { model.fetchPDF(paper.id, asked: true) }.buttonStyle(Pill(height: 24))
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func open(_ file: Paper.File) {
        if file == paper.pdf { model.read(paper) } else if file.isPDF { model.read(paper, at: Jump(page: 0, file: file.name)) } else if let url = model.files.url(file.name) { NSWorkspace.shared.open(url) }
    }

    private func attach(_ urls: [URL]) {
        do {
            let new = try urls.map { Paper.File(name: try model.files.add($0), title: $0.lastPathComponent) }
            model.act("Add File", say: "Added \(Wording.count(new.count, "file"))") { model.attach(new, to: paper) }
        } catch { model.problem = error.localizedDescription }
    }

    private func chip(_ name: String) -> some View {
        Text(name).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.ink2).lineLimit(1).padding(.horizontal, 8).frame(height: 21).background(Color.hover, in: .capsule).fixedSize()
    }

    private var plus: some View {
        Hover { Image(systemName: "plus").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.ink2).frame(width: 21, height: 21).background($0 ? Color.picked : .hover, in: .circle).contentShape(.circle) }
    }

    private func link(_ name: String, _ text: String, _ address: String) -> some View {
        property(name) { if let url = URL(string: address) { Link(destination: url) { Hover { Text(text).foregroundStyle($0 ? Color.accent : .ink).lineLimit(1).truncationMode(.middle) } }.help(address) } }
    }

    private func property(_ name: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 6) {
            Text(name).foregroundStyle(Color.ink3).frame(width: 72, alignment: .leading)
            value()
            Spacer(minLength: 0)
        }
        .frame(minHeight: 20)
    }
}

/// The first page, small. Click it to read.
private struct Cover: View {
    let paper: Paper
    @Environment(AppModel.self) private var model
    @State private var picture: NSImage?
    private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        if let file = paper.pdf {
            Button { model.read(paper) } label: {
                Hover { hovering in
                    ZStack {
                        if let picture { Image(nsImage: picture).resizable().scaledToFit() } else { Color.hover.aspectRatio(0.77, contentMode: .fit) }
                    }
                    .clipShape(.rect(cornerRadius: 5)).overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Color.line) }
                    .shadow(color: .black.opacity(hovering ? 0.2 : 0.1), radius: hovering ? 12 : 6, y: hovering ? 5 : 2)
                    .animation(.easeOut(duration: 0.15), value: hovering)
                }
            }
            .buttonStyle(.plain).frame(width: 150).accessibilityLabel("Read")
            .task(id: file.name) {
                if let known = Self.cache.object(forKey: file.name as NSString) { picture = known; return }
                guard let url = model.files.url(file.name) else { return }
                let made = await Task.detached { PDFDocument(url: url)?.page(at: 0).map { Picture(image: $0.thumbnail(of: CGSize(width: 400, height: 520), for: .cropBox)) } }.value
                if let made { Self.cache.setObject(made.image, forKey: file.name as NSString); picture = made.image }
            }
        }
    }

    /// Made once and never changed, so it can cross threads.
    private struct Picture: @unchecked Sendable { let image: NSImage }
}

/// A paper's own notes: reads as finished text, and click it to write.
struct NoteEditor: View {
    let paper: Paper
    var size: CGFloat = 15
    var minHeight: CGFloat = 60
    @Environment(AppModel.self) private var model
    @State private var text: String
    @State private var before: String?

    init(paper: Paper, size: CGFloat = 15, minHeight: CGFloat = 60) {
        (self.paper, self.size, self.minHeight) = (paper, size, minHeight)
        _text = State(initialValue: paper.note)
    }

    var body: some View {
        EditableMarkdown(placeholder: "What do you make of it?", text: $text, size: size, minHeight: minHeight) { writing in if writing { before = before ?? paper.note } else { finish() } }
            .task(id: text) {
                try? await Task.sleep(for: .milliseconds(400))
                if !Task.isCancelled { save() }
            }
            .onDisappear(perform: finish)
            .onChange(of: paper.note) { old, new in if text == old { text = new } }
    }

    private func save() { if model.library.papers[paper.id] != nil { model.library.set(.paper, paper.id, ["note": .string(text)]) } }

    /// While writing, ⌘Z works on the words. Afterwards it takes back the whole edit.
    private func finish() {
        save()
        guard let before else { return }
        self.before = nil
        if before != text, model.library.papers[paper.id] != nil { model.remember("Edit Notes", [Rec(kind: .paper, id: paper.id, fields: ["note": .string(before)])]) }
    }
}

/// Lays chips out in lines, wrapping like words.
struct Flow: Layout {
    var spacing: CGFloat = 6
    var lines: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        return CGSize(width: width, height: places(subviews, width).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, places(subviews, bounds.width).points) { view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: ProposedViewSize(width: bounds.width, height: nil)) }
    }

    private func places(_ subviews: Subviews, _ width: CGFloat) -> (points: [CGPoint], height: CGFloat) {
        var (points, x, y, line): ([CGPoint], CGFloat, CGFloat, CGFloat) = ([], 0, 0, 0)
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { (x, y, line) = (0, y + line + (lines ?? spacing), 0) }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            line = max(line, size.height)
        }
        return (points, y + line)
    }
}
