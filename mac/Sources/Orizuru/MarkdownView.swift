import Markdown
import SwiftMath
import SwiftUI
import OrizuruCore

// swift-markdown exports the same names.
private typealias Text = SwiftUI.Text
private typealias Markup = OrizuruCore.Markup

/// Renders Markdown as native views.
struct MarkdownView: View {
    let source: String
    var size: CGFloat = 15
    var centered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let markup = Markup(source)
        let blocks = Array(Document(parsing: markup.text).children)
        VStack(alignment: centered ? .center : .leading, spacing: size * 0.7) {
            ForEach(blocks.indices, id: \.self) { i in
                BlockView(block: blocks[i], context: RenderContext(pieces: markup.pieces, size: size, centered: centered, dark: scheme == .dark))
            }
        }
        .multilineTextAlignment(centered ? .center : .leading)
    }
}

private struct RenderContext {
    var pieces: [Markup.Piece]
    var size: CGFloat
    var centered: Bool
    var dark: Bool
}

private struct BlockView: View {
    let block: any Markdown.Markup
    let context: RenderContext

    var body: some View {
        switch block {
        case let heading as Heading:
            let scale = [1.7, 1.4, 1.2, 1.08][min(heading.level, 4) - 1]
            flow(heading, size: context.size * scale).fontWeight(.semibold).padding(.top, context.size * 0.3)
        case let paragraph as Paragraph:
            ParagraphView(paragraph: paragraph, context: context)
        case let list as UnorderedList:
            items(Array(list.listItems)) { _ in Text(verbatim: "•") }
        case let list as OrderedList:
            items(Array(list.listItems)) { Text(verbatim: "\(Int(list.startIndex) + $0).").monospacedDigit() }
        case let quote as BlockQuote:
            nested(quote).padding(.leading, 14).overlay(alignment: .leading) { Capsule().fill(Color.line).frame(width: 3) }.foregroundStyle(.secondary)
        case let code as CodeBlock:
            ScrollView(.horizontal) {
                Text(Highlighter.color(code.code.trimmingCharacters(in: .newlines), language: code.language ?? ""))
                    .font(.system(size: context.size * 0.86, design: .monospaced))
                    .lineSpacing(3)
                    .multilineTextAlignment(.leading)
                    .padding(14)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: 10))
        case let table as Markdown.Table:
            TableView(table: table, context: context)
        case is ThematicBreak:
            Divider()
        case let html as HTMLBlock:
            Text(html.rawHTML).font(.brand(context.size))
        default:
            nested(block)
        }
    }

    private func flow(_ markup: any Markdown.Markup, size: CGFloat) -> some View {
        InlineText.render(markup, context: context, size: size).font(.brand(size)).fixedSize(horizontal: false, vertical: true)
    }

    private func nested(_ parent: any Markdown.Markup) -> some View {
        let children = Array(parent.children)
        return VStack(alignment: .leading, spacing: context.size * 0.4) {
            ForEach(children.indices, id: \.self) { BlockView(block: children[$0], context: context.leading) }
        }
        .multilineTextAlignment(.leading)
    }

    private func items(_ items: [ListItem], marker: @escaping (Int) -> Text) -> some View {
        VStack(alignment: .leading, spacing: context.size * 0.35) {
            ForEach(items.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if let box = items[i].checkbox {
                        Image(systemName: box == .checked ? "checkmark.circle.fill" : "circle").foregroundStyle(Color.accent)
                    } else {
                        marker(i).foregroundStyle(.secondary)
                    }
                    nested(items[i])
                }
            }
        }
        .font(.brand(context.size))
    }
}

extension RenderContext {
    fileprivate var leading: RenderContext { var copy = self; copy.centered = false; return copy }

    fileprivate func display(_ text: String) -> String? {
        guard let first = text.first, first == Markup.pieceStart, text.last == Markup.pieceEnd,
              let i = Int(text.dropFirst().dropLast()), case .math(let tex, true) = pieces[i] else { return nil }
        return tex
    }
}

/// A paragraph, except that display math and pictures break out of the running text.
private struct ParagraphView: View {
    let paragraph: Paragraph
    let context: RenderContext

    var body: some View {
        let children = Array(paragraph.inlineChildren)
        if children.contains(where: { $0 is Markdown.Image }) {
            VStack(alignment: context.centered ? .center : .leading, spacing: context.size * 0.6) {
                ForEach(children.indices, id: \.self) { i in
                    if let image = children[i] as? Markdown.Image {
                        AsyncImage(url: image.source.flatMap(URL.init(string:))) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }.frame(maxHeight: 380).clipShape(.rect(cornerRadius: 8)).accessibilityLabel(image.plainText)
                    } else if !(children[i] is SoftBreak) {
                        text(InlineText.render(children[i], context: context, size: context.size))
                    }
                }
            }
        } else if children.count == 1, let tex = context.display(paragraph.plainText) {
            let formula = MathView.text(tex, size: context.size * 1.15, display: true, dark: context.dark).fixedSize()
            ViewThatFits(in: .horizontal) { formula; ScrollView(.horizontal) { formula } }.frame(maxWidth: .infinity)
        } else {
            text(InlineText.render(paragraph, context: context, size: context.size))
        }
    }

    private func text(_ text: Text) -> some View {
        text.font(.brand(context.size)).lineSpacing(context.size * 0.28).fixedSize(horizontal: false, vertical: true)
    }
}

private struct TableView: View {
    let table: Markdown.Table
    let context: RenderContext

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
            row(Array(table.head.cells)).fontWeight(.semibold)
            Divider()
            let rows = Array(table.body.rows)
            ForEach(rows.indices, id: \.self) { row(Array(rows[$0].cells)) }
        }
        .font(.brand(context.size * 0.95))
        .fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ cells: [Markdown.Table.Cell]) -> some View {
        GridRow { ForEach(cells.indices, id: \.self) { InlineText.render(cells[$0], context: context, size: context.size * 0.95) } }
    }
}

/// Builds one `Text` from a run of inline Markdown, with formulas as baseline-aligned images.
@MainActor
private struct InlineText {
    let context: RenderContext
    let size: CGFloat
    var done = Text(verbatim: "")
    var run = AttributedString()

    static func render(_ markup: any Markdown.Markup, context: RenderContext, size: CGFloat) -> Text {
        var builder = InlineText(context: context, size: size)
        builder.visit(markup, AttributeContainer())
        builder.flush()
        return builder.done
    }

    private mutating func flush() {
        guard !run.characters.isEmpty else { return }
        done = Text("\(done)\(Text(run))")
        run = AttributedString()
    }

    private mutating func visit(_ markup: any Markdown.Markup, _ style: AttributeContainer) {
        var inner = style
        switch markup {
        case let text as Markdown.Text: return append(text.string, style)
        case let code as InlineCode:
            inner.font = .system(size: size * 0.9, design: .monospaced)
            inner.backgroundColor = .primary.opacity(0.07)
            return append(code.code, inner)
        case is SoftBreak: return append(" ", style)
        case is LineBreak: return append("\n", style)
        case let html as InlineHTML: return append(html.rawHTML, style)
        case is Strong: inner.inlinePresentationIntent = (style.inlinePresentationIntent ?? []).union(.stronglyEmphasized)
        case is Emphasis: inner.inlinePresentationIntent = (style.inlinePresentationIntent ?? []).union(.emphasized)
        case is Strikethrough: inner.strikethroughStyle = .single
        case let link as Markdown.Link:
            if let url = link.destination.flatMap(URL.init(string:)), ["http", "https", "mailto"].contains(url.scheme?.lowercased()) {
                inner.link = url
                inner.foregroundColor = .accent
                inner.underlineStyle = .single
            }
        default: break
        }
        for child in markup.children { visit(child, inner) }
    }

    private mutating func append(_ string: String, _ style: AttributeContainer) {
        var plain = ""
        func styled(_ text: String) -> AttributedString {
            AttributedString(text, attributes: style)
        }
        var i = string.startIndex
        while i < string.endIndex {
            let c = string[i]
            switch c {
            case Markup.pieceStart:
                run += styled(plain)
                plain = ""
                guard let end = string[i...].firstIndex(of: Markup.pieceEnd), let n = Int(string[string.index(after: i)..<end]) else { break }
                switch context.pieces[n] {
                case .math(let tex, let display):
                    flush()
                    done = Text("\(done)\(MathView.text(tex, size: size, display: display, dark: context.dark))")
                }
                i = end
            default: plain.append(c)
            }
            i = string.index(after: i)
        }
        run += styled(plain)
    }
}

@MainActor
private enum MathView {
    private static let cache = NSCache<NSString, Rendered>()
    private final class Rendered { let image: NSImage; let descent: CGFloat; init(_ image: NSImage, _ descent: CGFloat) { (self.image, self.descent) = (image, descent) } }

    static func text(_ tex: String, size: CGFloat, display: Bool, dark: Bool) -> Text {
        let key = "\(size)|\(display)|\(dark)|\(tex)" as NSString
        if cache.object(forKey: key) == nil {
            let ink = dark ? NSColor(white: 0.93, alpha: 1) : NSColor(white: 0.1, alpha: 1)
            var math = MathImage(latex: tex, fontSize: size * 1.12, textColor: ink, labelMode: display ? .display : .text)
            let (_, image, layout) = math.asImage()
            if let image { cache.setObject(Rendered(image, layout?.descent ?? 0), forKey: key) }
        }
        guard let rendered = cache.object(forKey: key) else {
            return Text(verbatim: tex).font(.system(size: size * 0.9, design: .monospaced)).foregroundStyle(Color.coral)
        }
        rendered.image.accessibilityDescription = tex
        return Text(SwiftUI.Image(nsImage: rendered.image)).baselineOffset(-rendered.descent)
    }
}

/// Enough colour to read code by: comments, strings, numbers and the common keywords.
enum Highlighter {
    private static let keywords = Set("""
        abstract as async await auto bool break case catch char class const constexpr continue def default defer delete do double elif else enum except export extends extern false final finally float fn for from func function go if impl implements import in inline int interface is lambda let long loop match mod move mut namespace new nil none not null nullptr operator or override package private protected pub public raise return select self short signed sizeof static struct super switch template this throw trait true try type typedef typename union unsigned use using var virtual void volatile where while with yield
        and None True False SELECT FROM WHERE JOIN ON GROUP BY ORDER INSERT INTO VALUES UPDATE SET CREATE TABLE AS LIMIT HAVING DISTINCT
        """.split(whereSeparator: \.isWhitespace).map(String.init))
    private static let hashComments: Set = ["py", "python", "sh", "bash", "zsh", "ruby", "rb", "yaml", "yml", "toml", "r"]

    static func color(_ code: String, language: String) -> AttributedString {
        let lang = language.lowercased()
        let line = hashComments.contains(lang) ? "#[^\\n]*" : lang == "sql" ? "--[^\\n]*" : "//[^\\n]*"
        let pattern = "(?<comment>/\\*[\\s\\S]*?\\*/|\(line))|(?<string>\"(?:\\\\.|[^\"\\\\\\n])*\"|'(?:\\\\.|[^'\\\\\\n])*'|`[^`]*`)|(?<number>\\b\\d[\\w.]*)|(?<word>[A-Za-z_]\\w*)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return AttributedString(code) }
        var out = AttributedString(code)
        for match in regex.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
            func has(_ name: String) -> Bool { match.range(withName: name).location != NSNotFound }
            let color: Color? = has("comment") ? .secondary : has("string") ? .leaf : has("number") ? .ochre
                : Range(match.range, in: code).map { keywords.contains(String(code[$0])) } == true ? .accent : nil
            guard let color, let range = Range(match.range, in: code), let target = Range(range, in: out) else { continue }
            out[target].foregroundColor = color
        }
        return out
    }
}
