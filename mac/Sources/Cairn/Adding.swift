import CairnCore
import SwiftUI
import UniformTypeIdentifiers

/// Everything that brings papers in.
extension AppModel {
    static let importable = [UTType.pdf] + ["bib", "bibtex", "ris", "csl", "cairn"].compactMap { UTType(filenameExtension: $0) }

    func bringIn(_ urls: [URL]) {
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        if !pdfs.isEmpty { addPDFs(pdfs) }
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            do {
                switch url.pathExtension.lowercased() {
                case "pdf": break
                case "bib", "bibtex": addEntries(BibTeX.read(try Self.text(url)))
                case "ris": addEntries(RIS.read(try Self.text(url)))
                case "csl":
                    let added = try citer.add(url)
                    style = added.id
                    toast = Toast(message: "Citations now follow \(added.name)")
                case "cairn": restore(url)
                default: problem = "Cairn can't read .\(url.pathExtension) files. Try a PDF, BibTeX or RIS file."
                }
            } catch { problem = error.localizedDescription }
        }
    }

    private static func text(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return String(data: data, encoding: .utf8) ?? String(decoding: data, as: Unicode.ASCII.self)
    }

    func restore(_ url: URL) {
        let files = files
        importing = "Restoring"
        Task {
            defer { importing = nil }
            do {
                let records = try await Task.detached { try BackupShelf.read(url, files: files) }.value
                act("Restore", say: "Restored \(Wording.count(records.count { $0.kind == .paper }, "paper"))") { library.change(records) }
                readFiles()
            } catch { problem = error.localizedDescription }
        }
    }

    // MARK: From other apps

    func importZotero(_ folder: URL) {
        let files = files
        importing = "Importing from Zotero"
        Task {
            defer { importing = nil }
            do {
                let found = try await Task.detached { try Zotero.read(folder, files: files) }.value
                // What's here already may have been changed since, or deleted on purpose.
                var new = found.records.filter { !library.knows($0.kind, $0.id) }
                var taken: Set<String> = Set(new.compactMap { $0.fields["key"]?.text })
                for (i, record) in new.enumerated() where record.kind == .paper && record.fields["key"] == nil {
                    let key = library.freeKey(for: Details(record), besides: taken)
                    taken.insert(key)
                    new[i].fields["key"] = .string(key)
                }
                let papers = new.count { $0.kind == .paper }
                guard !new.isEmpty else { return toast = Toast(message: "Everything in Zotero is already here") }
                var words = "Added \(Wording.count(papers, "paper"))"
                if found.missing > 0 { words += ". \(Wording.count(found.missing, "file")) weren't on this Mac" }
                if found.skipped > 0 { words += ". \(Wording.count(found.skipped, "loose note or drawing", "loose notes or drawings")) left out" }
                act("Import from Zotero", say: words) { library.change(new) }
                importing = nil
                if place == .home, papers > 0 { place = .all }
                readFiles()
                // A PDF Zotero never recognised only has its file's name.
                let loose = new.compactMap { library.papers[$0.id] }.filter { $0.authors.isEmpty && $0.type == .other && $0.pdf != nil }
                looking.formUnion(loose.map(\.id))
                for paper in loose { if let file = paper.pdf { await identify(paper.id, file.name, file.title) } }
            } catch { problem = error.localizedDescription }
        }
    }

    func chooseZotero() {
        if let folder = Zotero.folder { return importZotero(folder) }
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.message) = (true, false, "Choose your Zotero data folder. It contains a file called zotero.sqlite.")
        if panel.runModal() == .OK, let folder = panel.url { importZotero(folder) }
    }

    private func addEntries(_ entries: [Entry]) {
        guard !entries.isEmpty else { problem = "There were no papers in that file."; return }
        let new = entries.filter { library.twin(of: $0.details) == nil }
        guard !new.isEmpty else { return toast = Toast(message: "Everything in that file is already here") }
        let collection = currentCollection
        act("Import", say: "Added \(Wording.count(new.count, "paper"))\(new.count < entries.count ? ", \(entries.count - new.count) were already here" : "")") {
            for entry in new {
                let id = library.addPaper(entry.details, collection: collection)
                var fields = ["tags": Paper.tidy(tags: entry.tags)]
                // Documents already cite it by this name.
                if !entry.key.isEmpty, !library.papers.values.contains(where: { $0.key == entry.key }) { fields["key"] = .string(entry.key) }
                library.set(.paper, id, fields)
            }
        }
    }

    // MARK: From a link, a DOI or a title

    func add(_ found: Found, quietly: Bool = false) {
        if let twin = library.twin(of: found.details) {
            if let collection = currentCollection, !twin.collections.contains(collection) { setCollection(collection, [twin.id], true) } else if !quietly { toast = Toast(message: "Already in your library") }
            if !quietly { place = .paper(twin.id) }
            return
        }
        var added = ""
        let collection = currentCollection
        act("Add Paper", say: quietly ? nil : "Paper added") { added = library.addPaper(found.details, collection: collection) }
        if !quietly { place = .paper(added) }
        fetchPDF(added, from: found.pdf)
    }

    /// Adds everything in a pasted list of DOIs or links.
    func addAll(_ references: [Reference]) {
        importing = "Looking up \(references.count) papers"
        Task {
            var failed = 0
            for (i, reference) in references.enumerated() {
                importing = "Looking up \(i + 1) of \(references.count)"
                if let found = try? await lookup.find(reference).first { add(found, quietly: true) } else { failed += 1 }
            }
            importing = nil
            place = currentCollection.map(Place.collection) ?? .all
            toast = Toast(message: failed == 0 ? "Added \(Wording.count(references.count, "paper"))" : "Added \(references.count - failed). \(failed) couldn't be found")
        }
    }

    /// Looks for a PDF that's free to download, starting with `url` if there is one. Only says it failed when `asked`.
    @discardableResult func fetchPDF(_ id: String, from url: URL? = nil, asked: Bool = false) -> Task<Void, Never>? {
        fetch(id, asked: asked) { [lookup] details in
            if let url, let file = try? await lookup.download(url) { return .file(file) }
            return await lookup.openCopy(of: details)
        }
    }

    /// Gets the PDF from a link someone found themselves, whether it leads to the file or to a page about it.
    func fetchPDF(_ id: String, at link: URL) {
        fetch(id, asked: true, failure: "There's no PDF at \(link.site) that Cairn can get") { [lookup] in await lookup.copy(at: link, of: $0) }
    }

    @discardableResult private func fetch(_ id: String, asked: Bool, failure: String = "No free PDF was found", _ look: @escaping @Sendable (Details) async -> Copy) -> Task<Void, Never>? {
        guard let details = library.papers[id]?.details, fetching.insert(id).inserted else { return nil }
        return Task {
            defer { fetching.remove(id) }
            let copy = await look(details)
            defer { if case .file(let file) = copy { try? FileManager.default.removeItem(at: file) } }
            // It may have been deleted in the meantime.
            guard let paper = library.papers[id] else { return }
            guard case .file(let file) = copy else {
                // A link that led nowhere doesn't change where the PDF is known to be.
                if copy != .nowhere || unavailable[id] == nil { unavailable[id] = copy }
                guard asked else { return }
                if case .browser(let url) = copy { toast = Toast(message: "\(url.site) only opens in a browser", action: "Open") { NSWorkspace.shared.open(url) } }
                else { toast = Toast(message: failure, action: "Search the web") { [self] in searchWeb(for: id) } }
                return
            }
            unavailable[id] = nil
            do {
                let new = [Paper.File(name: try files.add(file), title: "\(paper.key).pdf")]
                // One that comes with a new paper also leaves with it.
                if asked { act("Add PDF", say: "PDF added") { attach(new, to: paper) } } else { attach(new, to: paper) }
            } catch { problem = error.localizedDescription }
        }
    }

    /// Some places only let people in. What they find there can be dropped on the paper.
    func searchWeb(for id: String) {
        guard let paper = library.papers[id] else { return }
        var address = URLComponents(string: "https://duckduckgo.com/")
        address?.queryItems = [URLQueryItem(name: "q", value: "\"\(paper.title.replacing("\"", with: ""))\" pdf")]
        if let url = address?.url { NSWorkspace.shared.open(url) }
    }

    /// The link on the clipboard, if that's what is there.
    static var copiedLink: URL? {
        guard let text = NSPasteboard.general.string(forType: .string)?.trimmed, !text.contains(where: \.isWhitespace), let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()), url.host() != nil else { return nil }
        return url
    }

    func attach(_ new: [Paper.File], to paper: Paper) {
        let files = paper.files + new.filter { file in !paper.files.contains { $0.name == file.name } }
        library.set(.paper, paper.id, ["files": .array(files.map(\.json))])
        readFiles()
    }

    // MARK: From PDFs

    func addPDFs(_ urls: [URL]) {
        let (files, collection) = (files, currentCollection)
        Task {
            var added: [(id: String, file: String, title: String)] = []
            var known: Paper?
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let title = url.deletingPathExtension().lastPathComponent
                    let (name, details) = try await Task.detached { (try files.add(url), Identify.guess(url, name: title)) }.value
                    if let paper = library.papers.values.first(where: { $0.files.contains { $0.name == name } }) { known = paper; continue }
                    act("Add Paper") { added.append((library.addPaper(details, files: [.init(name: name, title: url.lastPathComponent)], collection: collection), name, url.lastPathComponent)) }
                } catch { problem = error.localizedDescription }
            }
            if added.isEmpty, let known {
                toast = Toast(message: "Already in your library")
                return place = .paper(known.id)
            }
            if added.count == 1 { place = .paper(added[0].id) } else if !place.isList, !added.isEmpty { place = .all }
            looking.formUnion(added.map(\.id))
            for item in added { await identify(item.id, item.file, item.title) }
            readFiles()
        }
    }

    private func identify(_ id: String, _ file: String, _ title: String) async {
        defer { looking.remove(id) }
        guard let url = files.url(file) else { return }
        do {
            guard let found = try await Identify.paper(url, with: lookup) else {
                if library.papers[id] != nil { toast = Toast(message: "Couldn't tell what \(title) is", action: "Fill in") { [self] in overlay = .details(id) } }
                return
            }
            guard library.papers[id] != nil else { return }
            if let twin = library.twin(of: found.details), twin.id != id {
                // The paper was here already, so this is another copy of it.
                let here = place == .paper(id)
                act("Add PDF", say: "Added the PDF to a paper you already had") {
                    attach([.init(name: file, title: title)], to: twin)
                    library.delete(.paper, [id])
                }
                if here { place = .paper(twin.id) }
            } else { fill(id, found.details) }
        } catch { toast = Toast(message: "\(title) couldn't be looked up. Are you online?") }
    }

    private func fill(_ id: String, _ details: Details) {
        library.set(.paper, id, details.fields.merging(["key": .string(library.freeKey(for: details))]) { $1 })
    }
}

extension URL {
    /// The site it's on, as people know it.
    var site: String { host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "That address" }
}
