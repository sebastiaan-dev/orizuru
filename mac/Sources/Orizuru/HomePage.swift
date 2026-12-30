import OrizuruCore
import SwiftUI

struct HomePage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Header(title: "Reading") {}
            if model.library.papers.isEmpty { welcome } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        poster.frame(height: 248)
                        papers("Reading now", reading.dropFirst(model.latest == nil ? 0 : 1).prefix(6), all: nil)
                        papers("Added lately", unread.prefix(6), all: unread.count > 6 ? { model.order = .added; model.place = .all; model.filter.stages = [.unread]; model.filtering = true } : nil)
                        highlights
                    }
                    .padding(12)
                }
            }
        }
    }

    private var welcome: some View {
        Poster(title: "Bring your papers.", detail: "Drop PDFs anywhere in this window, and Orizuru finds out what they are.", scene: .welcome) {
            if Zotero.folder != nil { Button("Import from Zotero") { model.chooseZotero() }.buttonStyle(Pill(kind: .onSky, height: 38)) }
            Button("Add a paper") { model.overlay = .add }.buttonStyle(OnSkyGlass())
            Button("Choose files") { model.choosingImport = true }.buttonStyle(OnSkyGlass())
        }
        .padding(12)
    }

    @ViewBuilder private var poster: some View {
        if let paper = model.latest {
            Poster(title: "Where you left off.", detail: paper.title, note: paper.pages > 0 ? "Page \(paper.page + 1) of \(paper.pages)" : nil, scene: .reading) {
                Button { model.read(paper) } label: { HStack(spacing: 8) { Text("Keep reading"); Keys("R") } }.buttonStyle(Pill(kind: .onSky, height: 38))
            }
        } else if let next = unread.first {
            Poster(title: "\(Wording.count(unread.count, "paper")) to read.", detail: "Start with the newest, or pick one yourself.", scene: .waiting) {
                Button("Open the newest") { model.place = .paper(next.id) }.buttonStyle(Pill(kind: .onSky, height: 38))
                Button("Add a paper") { model.overlay = .add }.buttonStyle(OnSkyGlass())
            }
        } else {
            Poster(title: "All read.", detail: "Nothing is waiting for you.", scene: .done) { Button("Add a paper") { model.overlay = .add }.buttonStyle(Pill(kind: .onSky, height: 38)) }
        }
    }

    private var reading: [Paper] { model.library.papers.values.filter { $0.stage == .reading }.sorted { ($0.opened, $0.id) > ($1.opened, $1.id) } }
    private var unread: [Paper] { model.library.papers.values.filter { $0.stage == .unread }.sorted { ($0.added, $0.id) > ($1.added, $1.id) } }

    @ViewBuilder private func papers(_ title: String, _ papers: some RandomAccessCollection<Paper>, all: (() -> Void)?) -> some View {
        if !papers.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                heading(title, all: all)
                ForEach(papers) { paper in
                    Button { model.place = .paper(paper.id) } label: {
                        Row {
                            Mark(paper)
                            Text(paper.title).fontWeight(.medium).layoutPriority(1)
                            Text(paper.details.byline).foregroundStyle(Color.ink3)
                            Spacer(minLength: 16)
                            Text(paper.year).foregroundStyle(Color.ink3).fixedSize()
                        }
                    }
                    .buttonStyle(.plain).contextMenu { PaperMenu(papers: [paper]) }
                }
            }
        }
    }

    @ViewBuilder private var highlights: some View {
        let latest = model.library.highlights.values.filter { !$0.text.isEmpty }.sorted { ($0.created, $0.id) > ($1.created, $1.id) }.prefix(4)
        if !latest.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                heading("Highlighted lately", all: { model.place = .highlights })
                ForEach(latest) { mark in HighlightRow(mark: mark, naming: true) { model.open(mark) } }
            }
        }
    }

    private func heading(_ title: String, all: (() -> Void)?) -> some View {
        HStack {
            Text(title).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.ink2)
            Spacer()
            if let all { Button("Show all", action: all).buttonStyle(TextPress(color: .ink3)) }
        }
        .padding(.horizontal, 12).padding(.bottom, 4)
    }
}

/// A few words on the painted sky.
struct Poster<Actions: View>: View {
    let title: String
    let detail: String
    var note: String?
    let scene: Sky.Scene
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.brand(40, .medium)).tracking(-0.8).lineLimit(1).minimumScaleFactor(0.6)
            Text(detail).font(.system(size: 15, weight: .medium)).opacity(0.92).lineLimit(2).frame(maxWidth: 460, alignment: .leading)
            if let note { Text(note).font(.system(size: 13)).monospacedDigit().opacity(0.75) }
            HStack(spacing: 8) { actions }.padding(.top, 14)
        }
        .foregroundStyle(Color.paper)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { Sky(scene: scene) }
        .clipShape(.rect(cornerRadius: 10))
    }
}

struct OnSkyGlass: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 14, weight: .medium)).foregroundStyle(Color.paper)
            .padding(.horizontal, 17).frame(height: 38).contentShape(.capsule)
            .glassEffect(.clear.interactive(), in: .capsule)
    }
}

/// One line in any list.
struct Row<Content: View>: View {
    var focused = false
    @ViewBuilder var content: Content

    var body: some View {
        Hover { hovering in
            HStack(spacing: 10) { content }
                .font(.system(size: 13)).lineLimit(1).monospacedDigit()
                .padding(.horizontal, 12).frame(height: 36)
                .background(focused ? Color.picked : hovering ? .hover : .clear, in: .rect(cornerRadius: 8))
                .contentShape(.rect)
        }
    }
}

struct Empty<Action: View>: View {
    let title: String, detail: String
    @ViewBuilder var action: Action
    var body: some View {
        VStack(spacing: 5) {
            Text(title).font(.brand(20, .medium))
            Text(detail).font(.system(size: 13)).foregroundStyle(Color.ink2)
            action.padding(.top, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.bottom, 60)
    }
}
