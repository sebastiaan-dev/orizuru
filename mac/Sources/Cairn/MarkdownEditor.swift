import SwiftUI

/// Reads as finished text; click it to edit the Markdown behind it.
struct EditableMarkdown: View {
    let placeholder: String
    @Binding var text: String
    var size: CGFloat = 16
    var minHeight: CGFloat = 0
    /// Told when writing starts and stops.
    var writing: (Bool) -> Void = { _ in }
    @State private var editing = false
    @State private var focused = false

    var body: some View {
        if editing || text.isEmpty {
            ZStack(alignment: .topLeading) {
                if text.isEmpty { Text(placeholder).font(.brand(size)).foregroundStyle(Color.ink3).allowsHitTesting(false).accessibilityHidden(true) }
                EditorView(label: placeholder, text: $text, focused: $focused, size: size, minHeight: minHeight)
            }
            .onChange(of: focused) { editing = focused; writing(focused) }
        } else {
            MarkdownView(source: text, size: size)
                .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading).contentShape(.rect)
                .onPress(edit).pointerStyle(.horizontalText)
                .accessibilityElement(children: .contain).accessibilityAction(named: "Edit", edit)
        }
    }

    private func edit() {
        (editing, focused) = (true, true)
        writing(true)
    }
}

/// A plain text area that grows with its contents.
private struct EditorView: NSViewRepresentable {
    let label: String
    @Binding var text: String
    @Binding var focused: Bool
    let size: CGFloat, minHeight: CGFloat

    func makeNSView(context: Context) -> MarkdownTextView {
        let view = MarkdownTextView(size: size)
        view.setAccessibilityLabel(label)
        update(view)
        return view
    }

    func updateNSView(_ view: MarkdownTextView, context: Context) { update(view) }

    private func update(_ view: MarkdownTextView) {
        view.changed = { text = $0 }
        view.focusChanged = { focused = $0 }
        if !view.hasMarkedText(), view.string != text { view.show(text) }
        view.wantFocus(focused)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MarkdownTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width < 10_000 else { return nil }
        return CGSize(width: width, height: max(minHeight, view.height(for: width)))
    }
}

final class MarkdownTextView: NSTextView {
    fileprivate var changed: (String) -> Void = { _ in }
    fileprivate var focusChanged: (Bool) -> Void = { _ in }
    private let words = NSTextStorage()
    private let style: [NSAttributedString.Key: Any]
    private var wanted = false
    /// Typing is undone within this text and forgotten with it. The page takes care of the edit as a whole.
    private let typing = UndoManager()
    override var undoManager: UndoManager? { typing }
    // The window would answer these with its own history.
    @objc func undo(_ sender: Any?) { typing.undo() }
    @objc func redo(_ sender: Any?) { typing.redo() }
    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)):
            item.title = typing.undoMenuItemTitle
            return typing.canUndo
        case #selector(redo(_:)):
            item.title = typing.redoMenuItemTitle
            return typing.canRedo
        default: return super.validateMenuItem(item)
        }
    }

    fileprivate init(size: CGFloat) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = size * 0.28
        style = [.font: NSFont.brand(size), .foregroundColor: NSColor(Color.ink), .paragraphStyle: paragraph]
        let (layout, container) = (NSLayoutManager(), NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)))
        words.addLayoutManager(layout)
        layout.addTextContainer(container)
        container.lineFragmentPadding = 0
        super.init(frame: .zero, textContainer: container)
        (drawsBackground, textContainerInset, allowsUndo, isRichText, usesFontPanel) = (false, .zero, true, false, false)
        // Curly quotes and long dashes break code and formulas.
        (isAutomaticQuoteSubstitutionEnabled, isAutomaticDashSubstitutionEnabled, isAutomaticLinkDetectionEnabled) = (false, false, false)
        (isVerticallyResizable, isHorizontallyResizable) = (false, false)
        typingAttributes = style
    }
    required init?(coder: NSCoder) { nil }

    fileprivate func show(_ text: String) {
        let at = selectedRange().location
        typing.removeAllActions()
        words.setAttributedString(NSAttributedString(string: text, attributes: style))
        setSelectedRange(NSRange(location: min(at, words.length), length: 0))
        typingAttributes = style
    }

    override func didChangeText() {
        super.didChangeText()
        typingAttributes = style
        changed(string)
    }

    fileprivate func height(for width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        if textContainer.size.width != width { textContainer.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        layoutManager.ensureLayout(for: textContainer)
        return ceil(layoutManager.usedRect(for: textContainer).height)
    }

    // MARK: Focus

    /// The click that brings the window forward can start writing right away.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    fileprivate func wantFocus(_ wants: Bool) {
        guard wants != wanted else { return }
        wanted = wants
        // Not while SwiftUI is still updating.
        DispatchQueue.main.async { [self] in
            guard let window, wanted == wants, (window.firstResponder === self) != wants else { return }
            window.makeFirstResponder(wants ? self : nil)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if wanted, let window { DispatchQueue.main.async { [self] in if wanted, window.firstResponder !== self { window.makeFirstResponder(self) } } }
    }

    override func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        report(true)
        return true
    }
    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        report(false)
        return true
    }
    private func report(_ has: Bool) {
        wanted = has
        DispatchQueue.main.async { [self] in if wanted == has { focusChanged(has) } }
    }
    override func cancelOperation(_ sender: Any?) { window?.makeFirstResponder(nil) }
}
