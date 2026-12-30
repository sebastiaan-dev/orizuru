import OrizuruCore
import SwiftUI

extension AppModel {
    func merge(_ ids: [String], into kept: String) {
        overlay = nil
        let here = place.paper.map(ids.contains) == true
        act("Merge", say: "Merged into one paper") { library.merge(ids, into: kept) }
        if here { place = .paper(kept) }
        readFiles()
    }

    func keepApart(_ ids: [String]) {
        overlay = nil
        act("Keep Both", say: ids.count == 2 ? "Kept both" : "Kept all") { library.keepApart(ids) }
    }
}

struct DuplicatesPage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let groups = model.duplicates
        VStack(spacing: 0) {
            Header(trail: [.all], title: "Duplicates") {}
            if groups.isEmpty {
                Empty(title: "No duplicates", detail: "Every paper is in your library once. To join two that look different, select both and choose Merge.") {}
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        ForEach(groups, id: \.first?.id) { group in
                            MergeCard(ids: group.map(\.id)).padding(18).background(Color.hover, in: .rect(cornerRadius: 12))
                        }
                    }
                    .frame(maxWidth: 760).padding(.horizontal, 28).padding(.vertical, 24).frame(maxWidth: .infinity)
                }
            }
        }
    }
}

/// The same paper a few times, to choose which one it should become.
struct MergeCard: View {
    let ids: [String]
    @Environment(AppModel.self) private var model
    @State private var chosen: String?

    var body: some View {
        let papers = ids.compactMap { model.library.papers[$0] }, kept = chosen ?? ids.first ?? ""
        VStack(alignment: .leading, spacing: 14) {
            VStack(spacing: 2) { ForEach(papers) { row($0, kept: $0.id == kept) } }.padding(.horizontal, -8).padding(.top, -6)
            HStack(spacing: 8) {
                Text("Notes, highlights, PDFs and tags of \(papers.count == 2 ? "both" : "all") are kept.").font(.system(size: 12.5)).foregroundStyle(Color.ink3)
                Spacer()
                Button(papers.count == 2 ? "Keep both" : "Keep all") { model.keepApart(ids) }.buttonStyle(Pill()).help("These aren't the same paper")
                Button("Merge") { model.merge(ids, into: kept) }.buttonStyle(Pill(kind: .primary)).disabled(papers.count < 2)
            }
        }
    }

    private func row(_ paper: Paper, kept: Bool) -> some View {
        let source = [paper.details.byline, paper.venue, paper.year].filter { !$0.isEmpty }.joined(separator: ", ")
        return Button { chosen = paper.id } label: {
            Hover { hovering in
                HStack(alignment: .firstTextBaseline, spacing: 11) {
                    Image(systemName: kept ? "largecircle.fill.circle" : "circle").font(.system(size: 13)).foregroundStyle(kept ? Color.accent : .ink3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(paper.title.isEmpty ? "Untitled" : paper.title).font(.system(size: 14, weight: .medium)).multilineTextAlignment(.leading)
                        if !source.isEmpty { Text(source).foregroundStyle(Color.ink2).lineLimit(1) }
                        Text(([paper.doi.isEmpty || paper.doi.lowercased().hasPrefix("10.48550/") ? paper.preprint.map { "arXiv \($0)" } ?? "" : paper.doi] + contents(paper)).filter { !$0.isEmpty }.joined(separator: "  ·  ")).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.ink3).lineLimit(1)
                    }
                    Spacer(minLength: 12)
                    if hovering { Button("Open") { model.overlay = nil; model.follow(paper.id) }.buttonStyle(TextPress()) } else if kept { Text("Its details are used").font(.system(size: 12)).foregroundStyle(Color.ink3) }
                }
                .font(.system(size: 13)).padding(.horizontal, 10).padding(.vertical, 9)
                .background(hovering ? Color.hover : .clear, in: .rect(cornerRadius: 8)).contentShape(.rect)
            }
        }
        .buttonStyle(.plain).accessibilityAddTraits(kept ? .isSelected : [])
    }

    /// What would be lost if this one were simply deleted.
    private func contents(_ paper: Paper) -> [String] {
        let marks = model.library.highlights(of: paper.id).count
        return [paper.pdf == nil ? "no PDF" : "PDF", marks > 0 ? Wording.count(marks, "highlight") : "", paper.note.isEmpty ? "" : "notes", paper.tags.isEmpty ? "" : Wording.count(paper.tags.count, "tag")]
    }
}
