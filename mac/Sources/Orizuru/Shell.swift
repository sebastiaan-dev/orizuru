import OrizuruCore
import SwiftUI

struct Shell: View {
    @Bindable var model: AppModel
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        HStack(spacing: 0) {
            if model.sidebar { Sidebar().frame(width: 228).transition(.move(edge: .leading).combined(with: .opacity)) }
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.panel)
                .clipShape(.rect(cornerRadius: 12))
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.line).allowsHitTesting(false) }
                .shadow(color: .black.opacity(0.05), radius: 3, y: 1)
                .padding(8).padding(.leading, model.sidebar ? -8 : 0)
        }
        // Overlays, not siblings: however tall their contents get, the page behind keeps its place.
        .overlay { if let overlay = model.overlay { OverlayView(overlay: overlay) } }
        .overlay(alignment: .bottomTrailing) { if let toast = model.toast { ToastView(toast: toast).id(toast.id) } }
        .overlay { if let words = model.importing { ProgressView(words).padding(26).modifier(FloatingPanel()) } }
        .ignoresSafeArea()
        // Mostly our own grey, so a colourful wallpaper only hints at itself.
        .background { ZStack { Vibrancy(); Color.canvas.opacity(0.74) }.ignoresSafeArea() }
        .background { Shortcuts(model: model) }
        .foregroundStyle(Color.ink)
        .animation(.snappy(duration: 0.18), value: model.overlay)
        .animation(.snappy(duration: 0.22), value: model.toast)
        // For the whole app, so Settings follows along.
        .onChange(of: appearance, initial: true) { NSApp.appearance = appearance == "light" ? NSAppearance(named: .aqua) : appearance == "dark" ? NSAppearance(named: .darkAqua) : nil }
        .alert("That didn't work", isPresented: Binding { model.problem != nil } set: { if !$0 { model.problem = nil } }) {} message: { Text(model.problem ?? "") }
        .fileImporter(isPresented: $model.choosingImport, allowedContentTypes: AppModel.importable, allowsMultipleSelection: true) { if case .success(let urls) = $0 { model.bringIn(urls) } }
        .dropDestination(for: URL.self) { urls, _ in
            // A link dragged out of a browser is as good as a file.
            let (files, links) = (urls.filter(\.isFileURL), urls.filter { !$0.isFileURL })
            if !files.isEmpty { model.bringIn(files) }
            if !links.isEmpty { model.addAll(links.compactMap { Reference($0.absoluteString) }) }
            return !urls.isEmpty
        }
        .onOpenURL { model.bringIn([$0]) }
        .onChange(of: model.library.revision, initial: true) { model.writeBib(after: .seconds(1)) }
        .onChange(of: model.library.failure) { _, failure in if let failure { model.problem = failure } }
    }

    @ViewBuilder private var page: some View {
        switch model.place {
        case .home: HomePage()
        case .highlights: HighlightsPage()
        case .duplicates: DuplicatesPage()
        case .paper(let id): if let paper = model.library.papers[id] { PaperPage(paper: paper).id(id) } else { HomePage() }
        case .reader(let id): if let paper = model.library.papers[id], let file = paper.files.first(where: { $0.name == model.otherFile }) ?? paper.pdf { ReaderPage(paper: paper, file: file, model: model).id(id + file.name) } else { HomePage() }
        case .all, .collection, .tag, .author: ListPage(place: model.place).id(model.place)
        }
    }
}

/// The strip at the top of every page: where you are on the left, what you can do on the right.
struct Header<Actions: View>: View {
    /// Pages leading here, outermost first.
    var trail: [Place] = []
    let title: String
    @ViewBuilder var actions: Actions
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 2) {
            if !model.sidebar {
                Button("Show Sidebar", systemImage: "sidebar.left") { withAnimation(.snappy(duration: 0.22)) { model.sidebar = true } }.buttonStyle(IconPress()).padding(.leading, 66).padding(.trailing, 4)
            }
            ForEach(trail, id: \.self) { place in
                Button { model.place = place } label: {
                    Hover { Text(model.name(of: place)).foregroundStyle($0 ? Color.ink : .ink2).lineLimit(1).padding(.horizontal, 6).frame(height: 24).background($0 ? Color.hover : .clear, in: .rect(cornerRadius: 6)) }
                }
                .buttonStyle(.plain)
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Color.ink3)
            }
            Text(title).fontWeight(.medium).lineLimit(1).truncationMode(.tail).padding(.horizontal, 6)
            Spacer(minLength: 12)
            HStack(spacing: 6) { actions }.fixedSize()
        }
        .font(.system(size: 13))
        .padding(.leading, 12).padding(.trailing, 10)
        .frame(height: 46)
        .background { Color.panel.gesture(WindowDragGesture()) }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.line).frame(height: 1) }
    }
}

struct Sidebar: View {
    @Environment(AppModel.self) private var model
    @AppStorage("closedCollections") private var closed = ""

    var body: some View {
        let selected = model.origin ?? model.place
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                Spacer()
                Button("Hide Sidebar", systemImage: "sidebar.left") { withAnimation(.snappy(duration: 0.22)) { model.sidebar = false } }.help("Hide sidebar  ⌘\\")
                Button("Search", systemImage: "magnifyingglass") { model.overlay = .palette }.help("Search and commands  ⌘K")
                Button("Add Paper", systemImage: "plus") { model.overlay = .add }.help("Add a paper  A")
            }
            .buttonStyle(IconPress()).frame(height: 54)
            .background { Color.clear.contentShape(.rect).gesture(WindowDragGesture()) }

            row("Reading", "book", .home, selected, count: model.library.papers.values.count { $0.stage == .reading })
            row("All papers", "tray.full", .all, selected).padding(.top, 1)
            row("Highlights", "highlighter", .highlights, selected).padding(.top, 1)
            HStack {
                Text("Collections").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink3)
                Spacer()
                Button("New Collection", systemImage: "plus") { model.overlay = .newCollection(parent: nil, papers: []) }.buttonStyle(IconPress(size: 22)).help("New collection")
            }
            .padding(.leading, 9).padding(.trailing, 3).padding(.top, 18).padding(.bottom, 3)
            ScrollView {
                VStack(spacing: 1) { ForEach(model.outline(closed: closedSet), id: \.collection.id) { collectionRow($0.collection, $0.depth, selected) } }
                if model.library.collections.isEmpty {
                    Text("Group papers by project or topic. A paper can be in several.").font(.system(size: 12)).foregroundStyle(Color.ink3).padding(.horizontal, 9).padding(.top, 4).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .scrollIndicators(.never)
            SettingsLink { StatusLine() }.buttonStyle(.plain).padding(.bottom, 10)
        }
        .padding(.horizontal, 10)
    }

    private func row(_ name: String, _ icon: String, _ place: Place, _ selected: Place, count: Int = 0) -> some View {
        SidebarRow(selected: selected == place, count: count) { model.place = place } label: {
            Image(systemName: icon).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.ink2).frame(width: 16)
            Text(name)
        }
    }

    private var closedSet: Set<String> { Set(closed.split(separator: " ").map(String.init)) }

    private func collectionRow(_ item: Collection, _ depth: Int, _ selected: Place) -> some View {
        let isParent = !model.children(of: item.id).isEmpty
        let isClosed = closedSet.contains(item.id)
        return SidebarRow(selected: selected == .collection(item.id), count: model.library.papers.values.count { $0.collections.contains(item.id) }, indent: CGFloat(depth) * 14) { model.place = .collection(item.id) } label: {
            Group {
                if isParent {
                    Button { toggle(item.id) } label: {
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).rotationEffect(.degrees(isClosed ? 0 : 90)).frame(width: 16, height: 20).contentShape(.rect)
                    }
                    .buttonStyle(.plain).foregroundStyle(Color.ink3).accessibilityLabel(isClosed ? "Expand" : "Collapse")
                } else {
                    Image(systemName: "folder").font(.system(size: 10.5, weight: .medium)).foregroundStyle(Color.ink3)
                }
            }
            .frame(width: 16)
            Text(item.name)
        }
        .draggable(item.id)
        .dropDestination(for: String.self) { dropped, _ in
            let ids = dropped.flatMap { $0.split(separator: "\n").map(String.init) }
            let papers = ids.filter { model.library.papers[$0] != nil }
            if !papers.isEmpty { model.setCollection(item.id, papers, true); return true }
            guard let id = ids.first, model.library.collections[id] != nil, !model.library.family(id).contains(item.id) else { return false }
            model.nest(id, in: item.id)
            return true
        }
        .contextMenu {
            Button("New Collection Inside") { model.overlay = .newCollection(parent: item.id, papers: []) }
            Button("Rename") { model.overlay = .renameCollection(item.id) }
            if item.parent != nil { Button("Move to Top Level") { model.nest(item.id, in: nil) } }
            Divider()
            Button("Delete Collection", role: .destructive) { model.delete(.collection, [item.id]) }
        }
    }

    private func toggle(_ id: String) {
        var set = closedSet
        if set.remove(id) == nil { set.insert(id) }
        withAnimation(.snappy(duration: 0.18)) { closed = set.sorted().joined(separator: " ") }
    }
}

private struct SidebarRow<Label: View>: View {
    let selected: Bool
    let count: Int
    var indent: CGFloat = 0
    let action: () -> Void
    @ViewBuilder var label: Label

    var body: some View {
        Button(action: action) {
            Hover { hovering in
                HStack(spacing: 7) {
                    label
                    Spacer(minLength: 4)
                    if count > 0 { Text("\(count)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.ink3) }
                }
                .font(.system(size: 13, weight: .medium)).lineLimit(1)
                .padding(.leading, 7 + indent).padding(.trailing, 8).frame(height: 28)
                .background(selected ? Color.picked : hovering ? .hover : .clear, in: .rect(cornerRadius: 7))
                .contentShape(.rect)
            }
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct StatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let busy = model.unread > 0
        Hover { hovering in
            HStack(spacing: 8) {
                Circle().fill(busy ? Color.accent : .ink3).frame(width: 6, height: 6).frame(width: 16)
                Text(busy ? "Reading \(Wording.count(model.unread, "PDF"))" : "Only on this Mac").monospacedDigit()
                Spacer()
                Image(systemName: "gearshape").font(.system(size: 12, weight: .medium))
            }
            .font(.system(size: 12.5)).foregroundStyle(Color.ink2)
            .padding(.horizontal, 7).frame(height: 28).background(hovering ? Color.hover : .clear, in: .rect(cornerRadius: 7)).contentShape(.rect)
        }
        .help(busy ? "New PDFs are being read so you can search inside them" : "Settings")
    }
}

private struct ToastView: View {
    let toast: Toast
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 14) {
            Text(toast.message).font(.system(size: 13, weight: .medium)).lineLimit(1)
            if let run = toast.run {
                Button(toast.action) { model.toast = nil; run() }.buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.accent)
            }
        }
        .padding(.horizontal, 18).frame(height: 40).modifier(FloatingPanel(radius: 20))
        .padding(26)
        .transition(.opacity.combined(with: .scale(scale: 0.96)))
        .task {
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled, model.toast == toast { model.toast = nil }
        }
    }
}

/// Single-letter shortcuts that stay out of the way while typing.
private struct Shortcuts: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) {
        view.model = model
        if let undos = view.window?.undoManager { model.windowUndo = undos }
    }

    final class Watcher: NSView {
        var model: AppModel?
        private var monitor: Any?
        private var observers: [any NSObjectProtocol] = []

        /// Lines the window buttons up with the first row of controls. A toolbar would do this too,
        /// but it also swallows every click meant for the header beneath it.
        private func placeWindowButtons() {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap(window.standardWindowButton)
            guard buttons.count == 3, let bar = buttons[0].superview?.superview else { return }
            let height = Self.rowCenter * 2
            let gap = buttons[1].frame.minX - buttons[0].frame.minX
            bar.frame = NSRect(x: bar.frame.minX, y: window.frame.height - height, width: bar.frame.width, height: height)
            for (i, button) in buttons.enumerated() { button.setFrameOrigin(NSPoint(x: 20 + CGFloat(i) * gap, y: (height - button.frame.height) / 2)) }
        }
        private static let rowCenter: CGFloat = 27

        override func viewDidMoveToWindow() {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            if let window {
                model?.windowUndo = window.undoManager
                let moments: [Notification.Name] = [NSWindow.didResizeNotification, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification, NSWindow.didExitFullScreenNotification, NSWindow.didChangeBackingPropertiesNotification]
                observers = moments.map { name in
                    NotificationCenter.default.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in MainActor.assumeIsolated { self?.placeWindowButtons() } }
                }
                placeWindowButtons()
                DispatchQueue.main.async { [weak self] in self?.placeWindowButtons() }
            }
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
            }
        }

        private func handle(_ event: NSEvent) -> Bool {
            // Japanese and Chinese input use Escape themselves while a word is being composed.
            guard let model, event.window === window, (window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
            if model.overlay != nil, event.keyCode == 53 {
                model.overlay = nil
                return true
            }
            guard model.overlay == nil, !(window?.firstResponder is NSText), event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
            if event.keyCode == 53 {
                switch model.place {
                case .reader(let id): if model.reader?.cancel() != true { model.place = .paper(id) }
                case .paper: model.goBack()
                default: return false
                }
                return true
            }
            let key = event.charactersIgnoringModifiers ?? ""
            if let reader = model.reader, let n = Int(key), Ink.allCases.indices.contains(n - 1), reader.mark(Ink.allCases[n - 1]) { return true }
            switch key {
            case "a": model.overlay = .add
            case "/": model.overlay = .palette
            case "e": if let paper = model.currentPaper { model.overlay = .details(paper.id) } else { return false }
            case "r":
                if case .reader = model.place { return false }
                guard let paper = model.currentPaper ?? (model.place == .home ? model.latest : nil) else { return false }
                model.read(paper)
            default: return false
            }
            return true
        }
    }
}
