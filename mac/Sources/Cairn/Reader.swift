import CairnCore
import PDFKit
import SwiftUI

/// Runs one open PDF: where you are in it, what's selected, and the highlights drawn over it.
@MainActor @Observable
final class Reader {
    struct Chapter: Identifiable { let id: Int; let title: String; let depth: Int; let destination: PDFDestination?; let page: Int }

    let view = ReaderView()
    @ObservationIgnored private let model: AppModel
    @ObservationIgnored private let paper: String
    @ObservationIgnored private let file: String
    private(set) var page = 0
    private(set) var pages = 0
    private(set) var canGoBack = false
    private(set) var chapters: [Chapter] = []
    /// Where to float the bar for the selected words, or for a highlight that was clicked, from the top left of the view.
    private(set) var spot: CGRect?
    private(set) var picked: String?
    /// The reference that was clicked in the text.
    private(set) var cited: Cited?
    var panel = Panel.highlights

    // Searching inside this PDF.
    var finding = false
    private(set) var findAsked = 0
    var words = "" { didSet { if words != oldValue { search() } } }
    private(set) var matches = 0
    private(set) var match = 0

    enum Panel { case highlights, notes, contents }

    @ObservationIgnored private var drawn: [String: (mark: Highlight, notes: [PDFAnnotation])] = [:]
    @ObservationIgnored private var found: [PDFSelection] = []
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var list = Bibliography()
    @ObservationIgnored private var citedPlace: (page: PDFPage, box: CGRect)?
    @ObservationIgnored private var searching: Task<Void, Never>?

    init(model: AppModel, paper: Paper, file: Paper.File) {
        (self.model, self.paper, self.file) = (model, paper.id, file.name)
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        view.pageBreakMargins = NSEdgeInsets(top: 6, left: 14, bottom: 6, right: 14)
        view.backgroundColor = NSColor(Color.canvas)
        view.reader = self
    }

    private var isOpen = false
    /// Only the main PDF keeps its place.
    private var isMain: Bool { model.library.papers[paper]?.pdf?.name == file }

    func open() {
        guard !isOpen, let url = model.files.url(file), let document = PDFDocument(url: url) else { return }
        isOpen = true
        view.document = document
        view.autoScales = true
        pages = document.pageCount
        if let root = document.outlineRoot { chapters = Self.flatten(root, document) }
        draw(model.library.highlights(of: paper))
        Task {
            let known = (try? await model.index.references(in: file)) ?? []
            // It may not have been read yet.
            list = known.isEmpty ? await Task.detached { PDFDocument(url: url).map { Bibliography($0) } ?? Bibliography() }.value : Bibliography(entries: known)
        }
        let center = NotificationCenter.default
        func watch(_ name: Notification.Name, _ object: Any?, _ work: @escaping @MainActor (Reader) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in MainActor.assumeIsolated { if let self { work(self) } } })
        }
        watch(.PDFViewPageChanged, view) { $0.moved() }
        watch(.PDFViewChangedHistory, view) { $0.canGoBack = $0.view.canGoBack }
        watch(.PDFViewSelectionChanged, view) { if NSEvent.pressedMouseButtons == 0 { $0.settle() } }
        watch(.PDFViewScaleChanged, view) { $0.settle() }
        if let clip = view.documentView?.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            watch(NSView.boundsDidChangeNotification, clip) { if $0.spot != nil { $0.settle() } }
        }
        // The view needs its size before it can go anywhere.
        let (jump, last) = (model.jump, isMain ? model.library.papers[paper]?.page ?? 0 : 0)
        model.jump = nil
        DispatchQueue.main.async { [self] in
            view.layoutDocumentView()
            if let id = jump?.highlight, let mark = model.library.highlights[id] { go(to: mark) } else if let page = document.page(at: min(jump?.page ?? last, max(pages - 1, 0))), page !== document.page(at: 0) { view.go(to: page) }
            moved()
            view.window?.makeFirstResponder(view)
            if let text = jump?.words { (finding, words) = (true, text) }
        }
    }

    func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        saving?.cancel()
        searching?.cancel()
        remember()
    }

    private static func flatten(_ root: PDFOutline, _ document: PDFDocument) -> [Chapter] {
        var list: [Chapter] = []
        func walk(_ item: PDFOutline, _ depth: Int) {
            for i in 0..<item.numberOfChildren {
                guard let child = item.child(at: i) else { continue }
                let destination = child.destination ?? (child.action as? PDFActionGoTo)?.destination
                list.append(Chapter(id: list.count, title: child.label ?? "", depth: depth, destination: destination, page: destination?.page.map(document.index) ?? 0))
                if depth < 3 { walk(child, depth + 1) }
            }
        }
        walk(root, 0)
        return list
    }

    // MARK: Moving around

    private func moved() {
        if let current = view.currentPage, let index = view.document?.index(for: current), index != NSNotFound { page = index }
        canGoBack = view.canGoBack
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { remember() }
        }
    }

    private func remember() {
        guard isOpen, isMain else { return }
        model.library.set(.paper, paper, ["page": .number(Double(page)), "pageCount": .number(Double(pages))])
    }

    func go(to mark: Highlight) {
        guard let page = view.document?.page(at: mark.page), let first = mark.rects.first else { return }
        // A little above, so you can see what leads up to it.
        view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: first.maxY + 140 / max(view.scaleFactor, 0.1))))
        (picked, spot) = (nil, nil)
    }

    func go(to chapter: Chapter) { if let destination = chapter.destination { view.go(to: destination) } }

    // MARK: Highlights

    /// Draws what changed. The PDF itself is never touched.
    func draw(_ marks: [Highlight]) {
        guard let document = view.document else { return }
        let wanted = Dictionary(uniqueKeysWithValues: marks.filter { $0.file == file }.map { ($0.id, $0) })
        for (id, old) in drawn where wanted[id].map({ $0.rects != old.mark.rects || $0.ink != old.mark.ink || $0.comment.isEmpty != old.mark.comment.isEmpty }) ?? true {
            for note in old.notes { note.page?.removeAnnotation(note) }
            drawn[id] = nil
        }
        for (id, mark) in wanted {
            if drawn[id] != nil { drawn[id]?.mark = mark; continue }
            guard let page = document.page(at: mark.page), let whole = mark.rects.first.map({ mark.rects.reduce($0) { $0.union($1) } }) else { continue }
            let note = PDFAnnotation(bounds: whole, forType: .highlight, withProperties: nil)
            note.color = NSColor(mark.ink.color).withAlphaComponent(0.5)
            note.quadrilateralPoints = mark.rects.flatMap { r in
                [CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY)].map { NSValue(point: CGPoint(x: $0.x - whole.minX, y: $0.y - whole.minY)) }
            }
            page.addAnnotation(note)
            drawn[id] = (mark, [note])
        }
        if let picked, wanted[picked] == nil { (self.picked, spot) = (nil, nil) }
    }

    /// Marks the selected words, or changes the colour of the picked highlight. False if there was nothing to mark.
    @discardableResult
    func mark(_ ink: Ink, commenting: Bool = false) -> Bool {
        if let picked {
            model.act("Change Colour") { model.library.set(.highlight, picked, ["ink": .string(ink.rawValue)]) }
            return true
        }
        guard let selection = view.currentSelection, let document = view.document, selection.string?.isEmpty == false else { return false }
        let lines = selection.selectionsByLine()
        var made: [String] = []
        model.act("Highlight") {
            for page in selection.pages {
                let mine = lines.filter { $0.pages.contains(page) }
                let rects = mine.map { $0.bounds(for: page) }.filter { $0.width > 1 && $0.height > 1 }
                guard !rects.isEmpty else { continue }
                let id = UUID().uuidString.lowercased()
                let text = Self.joined(mine.compactMap(\.string))
                let start = selection.numberOfTextRanges(on: page) > 0 ? selection.range(at: 0, on: page).location : 0
                model.library.set(.highlight, id, Highlight.fields(paper: paper, file: file, page: document.index(for: page), rects: rects, start: start, ink: ink, text: text))
                made.append(id)
            }
        }
        draw(model.library.highlights(of: paper))
        view.clearSelection()
        (picked, spot) = (nil, nil)
        if commenting, let id = made.first { pick(id) }
        return true
    }

    /// One flowing text, without the hyphens at the ends of lines.
    static func joined(_ lines: [String]) -> String {
        lines.map(\.trimmed).reduce(into: "") { text, line in
            if text.hasSuffix("-"), line.first?.isLowercase == true { text.removeLast(); text += line } else { text += (text.isEmpty ? "" : " ") + line }
        }
        .precomposedStringWithCompatibilityMapping
    }

    private func pick(_ id: String) {
        picked = id
        settle()
    }

    /// The mouse was let go. If that didn't select anything, it may have been on a highlight.
    fileprivate func clicked(_ point: CGPoint) {
        cited = nil
        guard view.currentSelection?.string?.isEmpty ?? true, let page = view.page(for: point, nearest: false), let index = view.document?.index(for: page) else { return settle() }
        let spot = view.convert(point, to: page)
        picked = drawn.values.map(\.mark).filter { $0.page == index && $0.rects.contains { $0.insetBy(dx: -2, dy: -2).contains(spot) } }.max { ($0.created, $0.id) < ($1.created, $1.id) }?.id
        if picked == nil, let (entry, box) = citation(at: spot, on: page) { (cited, citedPlace) = (Cited(entry), (page, box)) }
        settle()
    }

    /// The reference under the mouse: a link to the list at the end, or a number in brackets.
    fileprivate func citation(at spot: CGPoint, on page: PDFPage) -> (entry: Bibliography.Entry, box: CGRect)? {
        guard let first = list.entries.first, let document = view.document else { return nil }
        if let link = page.annotation(at: spot), link.type == "Link" {
            guard let end = document.spot(of: link), (end.page, end.character + 200) >= (first.page, first.start) else { return nil }
            let words = page.selection(for: link.bounds)?.string ?? ""
            let number = first.number == nil ? nil : words.firstMatch(of: /\d{1,3}/).flatMap { Int($0.0) }
            return (number.flatMap(list.entry) ?? list.entry(page: end.page, character: end.character)).map { ($0, link.bounds) }
        }
        guard first.number != nil, let word = page.selectionForWord(at: spot), word.bounds(for: page).insetBy(dx: -2, dy: -2).contains(spot), let at = page.character(at: spot) else { return nil }
        let text = (page.string ?? "") as NSString
        let near = NSRange(location: max(0, at - 60), length: min(text.length, at + 60) - max(0, at - 60))
        let brackets = try? NSRegularExpression(pattern: #"\[\s*\d{1,3}(?:\s*[,;–-]\s*\d{1,3})*\s*\]"#), numbers = try? NSRegularExpression(pattern: #"\d+"#)
        guard let group = brackets?.matches(in: text as String, range: near).map(\.range).first(where: { NSLocationInRange(at, $0) || NSMaxRange($0) == at }) else { return nil }
        let all = numbers?.matches(in: text as String, range: group).map(\.range) ?? []
        guard let mine = all.min(by: { abs($0.location - at) < abs($1.location - at) }), let entry = Int(text.substring(with: mine)).flatMap(list.entry) else { return nil }
        return (entry, page.selection(for: mine)?.bounds(for: page) ?? word.bounds(for: page))
    }

    fileprivate func isCitation(_ point: CGPoint) -> Bool {
        guard let page = view.page(for: point, nearest: false) else { return false }
        return citation(at: view.convert(point, to: page), on: page) != nil
    }

    /// Shows a reference where it stands in the list.
    func show(_ entry: Bibliography.Entry) {
        guard let page = view.document?.page(at: entry.page), let box = page.selection(for: NSRange(location: entry.start, length: 1))?.bounds(for: page) else { return }
        (cited, spot) = (nil, nil)
        view.go(to: PDFDestination(page: page, at: CGPoint(x: 0, y: box.maxY + 60 / max(view.scaleFactor, 0.1))))
    }

    /// Puts the floating bar where it belongs.
    fileprivate func settle() {
        var place: (rect: CGRect, page: PDFPage)?
        if let selection = view.currentSelection, selection.string?.trimmed.isEmpty == false, let page = selection.pages.first {
            (picked, cited) = (nil, nil)
            place = (selection.selectionsByLine().filter { $0.pages.contains(page) }.map { $0.bounds(for: page) }.reduce(selection.bounds(for: page)) { $0.union($1) }, page)
        } else if let picked, let mark = drawn[picked]?.mark, let page = view.document?.page(at: mark.page), let first = mark.rects.first {
            place = (mark.rects.reduce(first) { $0.union($1) }, page)
        } else if cited != nil, let citedPlace { place = (citedPlace.box, citedPlace.page) }
        guard let place else { spot = nil; return }
        let rect = view.convert(place.rect, from: place.page)
        let top = view.isFlipped ? rect.minY : view.bounds.height - rect.maxY
        let now = CGRect(x: rect.minX, y: top, width: rect.width, height: rect.height)
        spot = now.intersects(view.bounds) ? now : nil
    }

    /// Lets go of whatever is going on. False if there was nothing.
    func cancel() -> Bool {
        if finding { endFind(); return true }
        guard spot != nil || picked != nil || cited != nil || view.currentSelection != nil else { return false }
        view.clearSelection()
        (picked, cited, spot) = (nil, nil, nil)
        return true
    }

    var selectedText: String { Self.joined((view.currentSelection?.selectionsByLine() ?? []).compactMap(\.string)) }

    // MARK: Finding

    func beginFind() { finding = true; findAsked += 1 }

    func endFind() {
        (finding, words, found, matches, match) = (false, "", [], 0, 0)
        view.highlightedSelections = nil
        view.window?.makeFirstResponder(view)
    }

    private func search() {
        searching?.cancel()
        searching = Task {
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let document = view.document else { return }
            let text = words.trimmed
            found = text.count < 2 ? [] : document.findString(text, withOptions: [.caseInsensitive, .diacriticInsensitive])
            // Words found by the library's search needn't stand next to each other.
            if found.isEmpty, text.contains(" "), let longest = text.split(separator: " ").max(by: { $0.count < $1.count }) { found = document.findString(String(longest), withOptions: [.caseInsensitive, .diacriticInsensitive]) }
            for selection in found { selection.color = NSColor(Ink.yellow.color).withAlphaComponent(0.55) }
            view.highlightedSelections = found.isEmpty ? nil : found
            matches = found.count
            // Start from the page in view rather than from the beginning.
            match = found.firstIndex { ($0.pages.first.map(document.index) ?? 0) >= page } ?? 0
            show()
        }
    }

    func step(_ by: Int) {
        guard !found.isEmpty else { return }
        match = (match + by + found.count) % found.count
        show()
    }

    private func show() {
        guard found.indices.contains(match) else { return }
        for (i, selection) in found.enumerated() { selection.color = NSColor(i == match ? Color.coral : Ink.yellow.color).withAlphaComponent(0.55) }
        // It only looks at the colours again when it's given something new.
        view.highlightedSelections = nil
        view.highlightedSelections = found
        view.go(to: found[match])
    }
}

final class ReaderView: PDFView {
    fileprivate weak var reader: Reader?

    private var monitor: Any?
    /// A reference is being clicked. Its link would leave the page you're on.
    private var heldUntil = Date.distantPast

    /// The pages inside handle the mouse themselves, and keep the end of a click to themselves too.
    /// So presses are noticed on their way in, and watched until the button is let go.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            MainActor.assumeIsolated { self?.pressed(event) }
            return event
        }
    }

    private func pressed(_ event: NSEvent) {
        guard let window, event.window === window, let hit = window.contentView?.hitTest(event.locationInWindow), hit.isDescendant(of: self) else { return }
        let (start, before) = (event.locationInWindow, currentPage)
        let onCitation = reader?.isCitation(convert(start, from: nil)) == true
        heldUntil = onCitation ? .distantFuture : .distantPast
        Task {
            repeat { try? await Task.sleep(for: .milliseconds(30)) } while NSEvent.pressedMouseButtons & 1 != 0
            // The link is only followed after this.
            if onCitation { heldUntil = .now + 0.3 }
            // Following a link isn't clicking on a highlight.
            guard currentPage === before else { return }
            reader?.clicked(convert(start, from: nil))
        }
    }

    override func go(to destination: PDFDestination) { if .now > heldUntil { super.go(to: destination) } }

    /// The usual menu offers to change the PDF, which would be lost.
    override func menu(for event: NSEvent) -> NSMenu? {
        guard currentSelection?.string?.isEmpty == false else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: "Copy", action: #selector(PDFView.copy(_:)), keyEquivalent: "")
        return menu
    }

    /// Without the hyphens and line breaks of the page.
    override func copy(_ sender: Any?) { if let text = reader?.selectedText, !text.isEmpty { AppModel.copy(plain: text) } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        backgroundColor = NSColor(Color.canvas)
    }
}

private struct ReaderCanvas: NSViewRepresentable {
    let reader: Reader
    func makeNSView(context: Context) -> ReaderView { reader.view }
    func updateNSView(_ view: ReaderView, context: Context) {}
}

struct ReaderPage: View {
    let paper: Paper
    @Environment(AppModel.self) private var model
    @AppStorage("readerPanel") private var showPanel = true
    @State private var reader: Reader

    init(paper: Paper, file: Paper.File, model: AppModel) {
        self.paper = paper
        _reader = State(initialValue: Reader(model: model, paper: paper, file: file))
    }

    var body: some View {
        let marks = model.library.highlights(of: paper.id)
        VStack(spacing: 0) {
            Header(title: paper.title) {
                if reader.canGoBack { Button("Back", systemImage: "arrow.uturn.backward") { reader.view.goBack(nil) }.buttonStyle(IconPress()).help("Back to where you were  ⌘[") }
                Text("\(reader.page + 1) of \(reader.pages)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.ink3).padding(.horizontal, 4)
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { reader.view.zoomOut(nil) }.buttonStyle(IconPress()).help("Zoom out  ⌘-")
                Button("Zoom In", systemImage: "plus.magnifyingglass") { reader.view.zoomIn(nil) }.buttonStyle(IconPress()).help("Zoom in  ⌘+")
                Button("Find", systemImage: "magnifyingglass") { reader.finding ? reader.endFind() : reader.beginFind() }.buttonStyle(IconPress()).background(reader.finding ? Color.picked : .clear, in: .rect(cornerRadius: 7)).help("Find in this paper  ⌘F")
                Button("Side Panel", systemImage: "sidebar.right") { withAnimation(.snappy(duration: 0.22)) { showPanel.toggle() } }.buttonStyle(IconPress()).help("Highlights, notes and contents")
                Button("Cite") { model.overlay = .cite([paper.id]) }.buttonStyle(Pill()).help("Cite this paper  ⌥⌘C")
                if paper.stage == .read { Button("Close") { model.place = .paper(paper.id) }.buttonStyle(Pill()).help("Close  esc") } else {
                    Button("Done reading") { model.setStage(.read, [paper.id]); model.place = .paper(paper.id) }.buttonStyle(Pill(kind: .primary)).help("Mark as read and close")
                }
            }
            HStack(spacing: 0) {
                ReaderCanvas(reader: reader)
                    .overlay(alignment: .topLeading) { bar }
                    .overlay(alignment: .topTrailing) { if reader.finding { FindBar(reader: reader).padding(12) } }
                    .clipped()
                if showPanel {
                    Rectangle().fill(Color.line).frame(width: 1)
                    SidePanel(paper: paper, marks: marks, reader: reader).frame(width: 310).transition(.move(edge: .trailing))
                }
            }
            .clipped()
        }
        .onAppear { model.reader = reader; reader.open() }
        .onDisappear { reader.close(); if model.reader === reader { model.reader = nil } }
        .onChange(of: marks) { reader.draw(marks) }
    }

    @ViewBuilder private var bar: some View {
        if let spot = reader.spot {
            GeometryReader { area in
                let editing = reader.picked.flatMap { model.library.highlights[$0] }, cited = editing == nil ? reader.cited : nil
                let width: CGFloat = cited != nil ? 400 : editing == nil ? 268 : 320
                let x = min(max(spot.midX - width / 2, 10), max(area.size.width - width - 10, 10))
                // Above the words, unless that would be off the page.
                let above = cited != nil ? spot.midY > area.size.height / 2 : spot.minY > (editing == nil ? 56 : 120)
                Group {
                    if let editing { HighlightBar(mark: editing, reader: reader).id(editing.id) }
                    else if let cited { CitedCard(cited: cited) { reader.show($0) }.padding(16).id(cited.id) }
                    else { SelectionTools(reader: reader) }
                }
                    .frame(width: width)
                    .modifier(FloatingPanel(radius: editing == nil && cited == nil ? 20 : 14))
                    .fixedSize()
                    .frame(width: width, height: area.size.height, alignment: above ? .bottomLeading : .topLeading)
                    .offset(x: x, y: above ? spot.minY - 8 - area.size.height : min(spot.maxY + 8, area.size.height - (cited == nil ? 60 : 200)))
            }
        }
    }
}

private struct Inks: View {
    var current: Ink?
    let choose: (Ink) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(Ink.allCases.enumerated()), id: \.element) { i, ink in
                Button { choose(ink) } label: {
                    Hover { hovering in
                        Circle().fill(ink.color).frame(width: 17, height: 17)
                            .overlay { if current == ink { Circle().strokeBorder(Color.ink.opacity(0.7), lineWidth: 2) } }
                            .scaleEffect(hovering ? 1.15 : 1).animation(.snappy(duration: 0.12), value: hovering)
                            .frame(width: 27, height: 30).contentShape(.rect)
                    }
                }
                .buttonStyle(.plain).help("Highlight in \(ink.rawValue)  \(i + 1)").accessibilityLabel("Highlight in \(ink.rawValue)")
            }
        }
    }
}

private struct SelectionTools: View {
    let reader: Reader
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            Inks { reader.mark($0) }
            Rectangle().fill(Color.line).frame(width: 1, height: 18).padding(.horizontal, 4)
            Button("Comment", systemImage: "text.bubble") { reader.mark(.yellow, commenting: true) }.help("Highlight and comment")
            Button("Copy", systemImage: "doc.on.doc") { AppModel.copy(plain: reader.selectedText); model.toast = Toast(message: "Copied"); _ = reader.cancel() }.help("Copy  ⌘C")
        }
        .buttonStyle(IconPress()).padding(5)
    }
}

/// Changes a highlight right where it is.
private struct HighlightBar: View {
    let mark: Highlight
    let reader: Reader
    @Environment(AppModel.self) private var model
    @State private var comment: String
    @FocusState private var focused: Bool

    init(mark: Highlight, reader: Reader) {
        (self.mark, self.reader) = (mark, reader)
        _comment = State(initialValue: mark.comment)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 2) {
                Inks(current: mark.ink) { reader.mark($0) }
                Spacer()
                Button("Copy", systemImage: "doc.on.doc") { AppModel.copy(plain: mark.text); model.toast = Toast(message: "Copied") }
                Button("Delete", systemImage: "trash") { model.delete(.highlight, [mark.id]) }.help("Delete highlight")
            }
            .buttonStyle(IconPress())
            TextField("Add a comment", text: $comment, axis: .vertical).textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...6).focused($focused)
                .onSubmit { _ = reader.cancel() }.padding(.horizontal, 7).padding(.bottom, 7)
        }
        .padding(5)
        .task { focused = mark.comment.isEmpty }
        .onDisappear { model.setComment(mark.id, comment) }
    }
}

private struct FindBar: View {
    @Bindable var reader: Reader
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField("Find in this paper", text: $reader.words).textFieldStyle(.plain).font(.system(size: 13.5)).focused($focused).frame(width: 190)
                .onSubmit { reader.step(NSEvent.modifierFlags.contains(.shift) ? -1 : 1) }.onExitCommand { reader.endFind() }
            Text(reader.matches > 0 ? "\(reader.match + 1) of \(reader.matches)" : reader.words.count > 1 ? "None" : "").font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.ink3)
            Button("Previous", systemImage: "chevron.up") { reader.step(-1) }.disabled(reader.matches == 0)
            Button("Next", systemImage: "chevron.down") { reader.step(1) }.disabled(reader.matches == 0)
            Button("Close", systemImage: "xmark") { reader.endFind() }
        }
        .buttonStyle(IconPress(size: 24)).padding(.leading, 15).padding(.trailing, 7).frame(height: 40).modifier(FloatingPanel(radius: 20))
        .task(id: reader.findAsked) { focused = true }
    }
}

private struct SidePanel: View {
    let paper: Paper
    let marks: [Highlight]
    @Bindable var reader: Reader

    var body: some View {
        VStack(spacing: 0) {
            Segments(selection: $reader.panel, options: [(.highlights, "Highlights"), (.notes, "Notes")] + (reader.chapters.isEmpty ? [] : [(.contents, "Contents")])).padding(.vertical, 10)
            switch reader.panel {
            case .highlights:
                if marks.isEmpty {
                    VStack(spacing: 5) {
                        Text("Nothing marked yet").font(.brand(16, .medium))
                        Text("Select some words and pick a colour, or press 1 to 5.").font(.system(size: 12.5)).foregroundStyle(Color.ink2).multilineTextAlignment(.center)
                    }
                    .padding(30).frame(maxHeight: .infinity).padding(.bottom, 60)
                } else {
                    ScrollView { LazyVStack(alignment: .leading, spacing: 1) { ForEach(marks) { mark in HighlightRow(mark: mark, commenting: true) { reader.go(to: mark) } } }.padding(.horizontal, 6).padding(.bottom, 12) }
                }
            case .notes: ScrollView { NoteEditor(paper: paper, size: 14.5, minHeight: 300).padding(.horizontal, 18).padding(.vertical, 8) }.clickAwayToFinish()
            case .contents:
                let current = reader.chapters.last { $0.page <= reader.page }?.id
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(reader.chapters) { chapter in
                            Button { reader.go(to: chapter) } label: {
                                Hover { hovering in
                                    HStack(alignment: .firstTextBaseline) {
                                        Text(chapter.title).fontWeight(chapter.depth == 0 ? .medium : .regular).foregroundStyle(chapter.depth == 0 ? Color.ink : .ink2).multilineTextAlignment(.leading)
                                        Spacer(minLength: 8)
                                        Text("\(chapter.page + 1)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.ink3)
                                    }
                                    .font(.system(size: 13)).padding(.leading, 12 + CGFloat(chapter.depth) * 14).padding(.trailing, 12).padding(.vertical, 6)
                                    .background(chapter.id == current ? Color.picked : hovering ? .hover : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 6).padding(.bottom, 12)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top).background(Color.panel)
    }
}
