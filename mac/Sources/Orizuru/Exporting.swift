import OrizuruCore
import SwiftUI
import UniformTypeIdentifiers

/// Copies of PDFs with your highlights in them.
extension AppModel {
    struct Export: Sendable { var file: URL; var name: String; var marks: [Highlight] }

    /// One for each PDF you marked something in. A paper without any just gives its PDF.
    func exports(_ ids: [String]) -> [Export] {
        var taken: Set<String> = []
        return ids.compactMap { library.papers[$0] }.flatMap { paper -> [Export] in
            let marks = Dictionary(grouping: library.highlights(of: paper.id), by: \.file)
            let marked = paper.files.filter { $0.isPDF && marks[$0.name] != nil }
            return (marked.isEmpty ? [paper.pdf].compactMap(\.self) : marked).compactMap { file in
                guard let url = files.url(file.name) else { return nil }
                let base = Annotated.name(for: paper.details)
                // Two by the same authors in the same year can start alike.
                let name = (1...).lazy.map { $0 == 1 ? base : "\(base.dropLast(4)) \($0).pdf" }.first { taken.insert($0.lowercased()).inserted } ?? base
                return Export(file: url, name: name, marks: marks[file.name] ?? [])
            }
        }
    }

    func exportPDFs(_ ids: [String]) {
        let items = exports(ids)
        guard let first = items.first else { return toast = Toast(message: ids.count == 1 ? "This paper has no PDF" : "These papers have no PDFs") }
        if items.count == 1 {
            let panel = NSSavePanel()
            (panel.nameFieldStringValue, panel.allowedContentTypes) = (first.name, [.pdf])
            if panel.runModal() == .OK, let place = panel.url { export([(first, place)]) }
        } else {
            let panel = NSOpenPanel()
            (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories, panel.prompt) = (true, false, true, "Export")
            panel.message = "Choose a folder for \(items.count) PDFs"
            if panel.runModal() == .OK, let folder = panel.url { export(items.map { ($0, Self.free(folder.appending(path: $0.name))) }) }
        }
    }

    /// Nobody was asked about replacing these.
    private static func free(_ place: URL) -> URL {
        (1...).lazy.map { $0 == 1 ? place : place.deletingPathExtension().appendingPathExtension("\($0).pdf") }.first { !FileManager.default.fileExists(atPath: $0.path) } ?? place
    }

    func export(_ items: [(item: Export, place: URL)]) {
        Task {
            let failed = await Task.detached {
                items.compactMap { item, place -> (String, String)? in do { try Annotated.write(item.file, with: item.marks, to: place); return nil } catch { return (item.name, error.localizedDescription) } }
            }.value
            if let (name, reason) = failed.first { problem = failed.count == 1 ? "\(name) couldn't be exported. \(reason)" : "\(failed.count) of \(items.count) PDFs couldn't be exported. \(reason)" }
            let made = items.filter { item in !failed.contains { $0.0 == item.item.name } }.map(\.place)
            guard !made.isEmpty else { return }
            toast = Toast(message: made.count == 1 ? "Exported with \(Wording.count(items[0].item.marks.count, "highlight"))" : "\(made.count) PDFs exported", action: "Show") { NSWorkspace.shared.activateFileViewerSelecting(made) }
        }
    }
}
