import Foundation
import JavaScriptCore

/// Writes citations in any style of the Citation Style Language, which journals and word processors share.
@MainActor
public final class Citer {
    public struct Style: Identifiable, Hashable, Sendable {
        public let id, name: String
        let file: URL
    }

    /// A finished citation. The HTML has only simple tags like `<i>`.
    public struct Text: Hashable, Sendable {
        public var html, plain: String
    }

    private let builtIn: URL, own: URL
    private var context: JSContext?
    private var loaded: String?
    private var problem: String?
    public private(set) var styles: [Style] = []

    /// `builtIn` holds the engine, its languages and the usual styles. `own` is where styles someone adds go.
    public init(builtIn: URL, own: URL) {
        (self.builtIn, self.own) = (builtIn, own)
        refresh()
    }

    private func refresh() {
        let files = [builtIn, own].flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }.filter { $0.pathExtension == "csl" }
        var found: [String: Style] = [:]
        for file in files {
            guard let head = try? String(contentsOf: file, encoding: .utf8).prefix(4000), let title = head.firstMatch(of: /<title>([^<]+)<\/title>/) else { continue }
            let id = file.deletingPathExtension().lastPathComponent
            found[id] = Style(id: id, name: String(title.1).unmarked, file: file)
        }
        styles = found.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Keeps a `.csl` file for use from now on.
    public func add(_ file: URL) throws -> Style {
        guard let xml = try? String(contentsOf: file, encoding: .utf8), xml.contains("purl.org/net/xbiblio/csl") else { throw LookupError("This isn't a citation style.") }
        guard !xml.contains("rel=\"independent-parent\"") else { throw LookupError("This style only points to another one. Add that one instead.") }
        try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
        let kept = own.appending(path: file.lastPathComponent)
        if kept.standardizedFileURL != file.standardizedFileURL {
            try? FileManager.default.removeItem(at: kept)
            try FileManager.default.copyItem(at: file, to: kept)
        }
        loaded = nil
        refresh()
        guard let style = styles.first(where: { $0.id == file.deletingPathExtension().lastPathComponent }) else { throw LookupError("This style can't be read.") }
        return style
    }

    /// One entry for each paper, in the order the style wants.
    public func bibliography(_ papers: [Paper], style: String) throws -> [Text] {
        guard let result = try call("bibliography", papers, style)?.toArray() as? [[String]] else { throw LookupError("This style couldn't be used.") }
        return result.map { Text(html: Self.tidy($0[0]), plain: Self.tidy($0[1]).unmarked) }
    }

    /// What goes in the running text, like "(Leis et al., 2015)".
    public func citation(_ papers: [Paper], style: String) throws -> Text {
        guard let html = try call("citation", papers, style)?.toString() else { throw LookupError("This style couldn't be used.") }
        return Text(html: html, plain: html.unmarked)
    }

    /// Numbered styles put the number and the text in columns of their own.
    private static func tidy(_ entry: String) -> String {
        entry.replacing(/<div class="csl-left-margin">\s*(.*?)\s*<\/div>/) { "\($0.1) " }.replacing(/<\/?div[^>]*>/, with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func call(_ function: String, _ papers: [Paper], _ style: String) throws -> JSValue? {
        let context = try engine()
        if loaded != style {
            guard let file = styles.first(where: { $0.id == style })?.file else { throw LookupError("The style “\(style)” isn't here any more.") }
            problem = nil
            context.objectForKeyedSubscript("useStyle").call(withArguments: [try String(contentsOf: file, encoding: .utf8)])
            if let problem { throw LookupError("This style couldn't be used: \(problem)") }
            loaded = style
        }
        problem = nil
        let result = context.objectForKeyedSubscript(function).call(withArguments: [papers.map(Self.csl)])
        if let problem { throw LookupError("This style couldn't be used: \(problem)") }
        return result
    }

    private func engine() throws -> JSContext {
        if let context { return context }
        guard let context = JSContext() else { throw LookupError("Citations aren't available.") }
        context.exceptionHandler = { [weak self] _, error in
            let words = error?.toString() ?? "unknown error"
            MainActor.assumeIsolated { self?.problem = words }
        }
        var locales: [String: String] = [:]
        for name in ["en-US", "en-GB"] { locales[name] = try String(contentsOf: builtIn.appending(path: "locales-\(name).xml"), encoding: .utf8) }
        context.setObject(locales, forKeyedSubscript: "locales" as NSString)
        context.evaluateScript(try String(contentsOf: builtIn.appending(path: "citeproc.js"), encoding: .utf8))
        context.evaluateScript("""
            var items = {}, engine;
            var sys = { retrieveLocale: l => locales[l] || locales["en-US"], retrieveItem: id => items[id] };
            function useStyle(xml) { engine = new CSL.Engine(sys, xml); }
            function take(list) { items = {}; list.forEach(i => items[i.id] = i); engine.updateItems([]); engine.updateItems(list.map(i => i.id)); }
            function bibliography(list) {
                take(list);
                const made = engine.makeBibliography();
                // Styles for notes have none, so their full note stands in.
                if (!made) return list.map(i => { const t = engine.makeCitationCluster([{ id: i.id }]); return [t, t]; });
                return made[1].map(t => [t, t]);
            }
            function citation(list) { take(list); return engine.makeCitationCluster(list.map(i => ({ id: i.id }))); }
            """)
        if let problem { throw LookupError("Citations aren't available: \(problem)") }
        self.context = context
        return context
    }

    nonisolated static func csl(_ paper: Paper) -> [String: Any] {
        let d = paper.details
        var item: [String: Any] = ["id": paper.id]
        item["type"] = switch d.type {
        case .article: "article-journal"
        case .conference: "paper-conference"
        case .preprint: "article"
        case .book: "book"
        case .chapter: "chapter"
        case .thesis: "thesis"
        case .report: "report"
        case .web: "webpage"
        case .dataset: "dataset"
        case .other: "document"
        }
        func people(_ list: [Author]) -> [[String: String]] { list.map { $0.given.isEmpty ? ["literal": $0.family] : ["family": $0.family, "given": $0.given] } }
        if !d.authors.isEmpty { item["author"] = people(d.authors) }
        if !d.editors.isEmpty { item["editor"] = people(d.editors) }
        for (name, value) in [("title", d.title), ("volume", d.volume), ("issue", d.issue), ("page", d.pages), ("DOI", d.doi), ("ISBN", d.isbn), ("URL", d.doi.isEmpty ? d.url : ""), ("citation-key", paper.key)] where !value.isEmpty { item[name] = value }
        if !d.venue.isEmpty { item[d.type == .preprint ? "publisher" : "container-title"] = d.venue }
        if !d.publisher.isEmpty, d.type != .preprint { item["publisher"] = d.publisher }
        if !d.arxiv.isEmpty, d.type == .preprint { item["number"] = "arXiv:\(d.arxiv)" }
        let parts = d.date.split(separator: "-").compactMap { Int($0) }.prefix { $0 > 0 }
        if !parts.isEmpty { item["issued"] = ["date-parts": [Array(parts.prefix(3))]] }
        return item
    }
}
