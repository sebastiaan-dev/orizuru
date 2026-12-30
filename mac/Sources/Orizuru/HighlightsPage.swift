import OrizuruCore
import SwiftUI

extension AppModel {
    /// Opens the paper at a highlight.
    func open(_ mark: Highlight) {
        guard let paper = library.papers[mark.paper] else { return }
        read(paper, at: Jump(page: mark.page, file: mark.file, highlight: mark.id))
    }

    func setComment(_ id: String, _ comment: String) {
        guard let mark = library.highlights[id], mark.comment != comment.trimmed else { return }
        act("Comment") { library.set(.highlight, id, ["comment": .string(comment.trimmed)]) }
    }
}

/// A marked passage with its comment.
struct HighlightRow: View {
    let mark: Highlight
    /// Says which paper it's from.
    var naming = false
    /// Can be commented on right here.
    var commenting = false
    let open: () -> Void
    @Environment(AppModel.self) private var model
    @State private var comment: String?
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: open) {
            Hover { hovering in
                HStack(alignment: .top, spacing: 11) {
                    Capsule().fill(mark.ink.color).frame(width: 3)
                    VStack(alignment: .leading, spacing: 5) {
                        if !mark.text.isEmpty { Text(mark.text).font(.brand(14)).lineSpacing(3).lineLimit(naming ? 3 : 8).multilineTextAlignment(.leading) }
                        if comment != nil {
                            TextField("Comment", text: Binding { comment ?? "" } set: { comment = $0 }, axis: .vertical).textFieldStyle(.plain).font(.system(size: 13)).focused($focused)
                                .onSubmit { focused = false }.onChange(of: focused) { if !focused { finish() } }
                        } else if !mark.comment.isEmpty {
                            HStack(alignment: .firstTextBaseline, spacing: 6) { Image(systemName: "text.bubble").font(.system(size: 10)).foregroundStyle(Color.ink3); Text(mark.comment).multilineTextAlignment(.leading) }.font(.system(size: 13)).foregroundStyle(Color.ink2)
                        }
                        HStack(spacing: 6) {
                            Text([naming ? model.library.papers[mark.paper].map { [$0.details.byline, $0.year].filter { !$0.isEmpty }.joined(separator: " ") } : nil, "p. \(mark.page + 1)"].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")).monospacedDigit()
                            if commenting, comment == nil, hovering { Button(mark.comment.isEmpty ? "Comment" : "Edit comment") { comment = mark.comment; focused = true }.buttonStyle(.plain).fontWeight(.medium).foregroundStyle(Color.accent) }
                        }
                        .font(.system(size: 12)).foregroundStyle(Color.ink3)
                    }
                    Spacer(minLength: 0)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(hovering ? Color.hover : .clear, in: .rect(cornerRadius: 8)).contentShape(.rect)
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Copy Text") { AppModel.copy(plain: mark.text) }
            Menu("Colour") { ForEach(Ink.allCases, id: \.self) { ink in Button(ink.rawValue.capitalized) { model.act("Change Colour") { model.library.set(.highlight, mark.id, ["ink": .string(ink.rawValue)]) } } } }
            Divider()
            Button("Delete Highlight", role: .destructive) { model.delete(.highlight, [mark.id]) }
        }
    }

    private func finish() {
        if let comment { model.setComment(mark.id, comment) }
        comment = nil
    }
}

/// Everything you ever marked, paper by paper.
struct HighlightsPage: View {
    @Environment(AppModel.self) private var model
    @State private var words = ""
    @State private var inks: Set<Ink> = []

    var body: some View {
        let groups = groups
        VStack(spacing: 0) {
            Header(title: "Highlights") {
                if !model.library.highlights.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(Ink.allCases, id: \.self) { ink in
                            Button { inks.formSymmetricDifference([ink]) } label: {
                                Circle().fill(ink.color.opacity(inks.isEmpty || inks.contains(ink) ? 1 : 0.25)).frame(width: 14, height: 14).frame(width: 22, height: 26).contentShape(.rect)
                            }
                            .buttonStyle(.plain).accessibilityLabel("Only \(ink.rawValue)").accessibilityAddTraits(inks.contains(ink) ? .isSelected : []).help("Only show \(ink.rawValue)")
                        }
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.ink3)
                        TextField("Search highlights", text: $words).textFieldStyle(.plain).frame(width: 170)
                    }
                    .padding(.horizontal, 11).frame(height: 28).background(Color.hover, in: .capsule)
                }
            }
            if model.library.highlights.isEmpty {
                Empty(title: "Nothing marked yet", detail: "Select words while reading and pick a colour. They all come together here.") { EmptyView() }
            } else if groups.isEmpty {
                Empty(title: "No highlights match", detail: "Try fewer words or other colours.") { Button("Show all") { (words, inks) = ("", []) }.buttonStyle(Pill(height: 30)) }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        ForEach(groups, id: \.paper.id) { group in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Button { model.place = .paper(group.paper.id) } label: { Hover { Text(group.paper.title).font(.brand(17, .semibold)).foregroundStyle($0 ? Color.accent : .ink).multilineTextAlignment(.leading) } }.buttonStyle(.plain)
                                    Spacer()
                                    Button("Export PDF", systemImage: "square.and.arrow.up") { model.exportPDFs([group.paper.id]) }.buttonStyle(IconPress(size: 24)).help("Export the PDF with these highlights in it")
                                    Button("Copy Highlights", systemImage: "doc.on.doc") { model.copyHighlights(group.paper) }.buttonStyle(IconPress(size: 24)).help("Copy as Markdown")
                                }
                                .padding(.horizontal, 12)
                                Text([group.paper.details.byline, group.paper.year].filter { !$0.isEmpty }.joined(separator: ", ")).font(.system(size: 12.5)).foregroundStyle(Color.ink3).padding(.horizontal, 12).padding(.bottom, 5)
                                ForEach(group.marks) { mark in HighlightRow(mark: mark) { model.open(mark) } }
                            }
                        }
                    }
                    .frame(maxWidth: 720).padding(.horizontal, 32).padding(.vertical, 32).frame(maxWidth: .infinity)
                }
            }
        }
    }

    /// The papers you marked something in last come first.
    private var groups: [(paper: Paper, marks: [Highlight])] {
        let wanted = words.trimmed
        let marks = model.library.highlights.values.filter { mark in
            (inks.isEmpty || inks.contains(mark.ink)) && (wanted.isEmpty || mark.text.localizedStandardContains(wanted) || mark.comment.localizedStandardContains(wanted))
        }
        return Dictionary(grouping: marks, by: \.paper).compactMap { id, marks in model.library.papers[id].map { ($0, marks.sorted { ($0.page, $0.start, $0.created, $0.id) < ($1.page, $1.start, $1.created, $1.id) }) } }
            .sorted { ($0.marks.map(\.created).max() ?? 0, $0.paper.id) > ($1.marks.map(\.created).max() ?? 0, $1.paper.id) }
    }
}
