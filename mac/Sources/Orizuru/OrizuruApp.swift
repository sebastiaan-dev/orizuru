import OrizuruCore
import SwiftUI

@main
struct OrizuruApp: App {
    @NSApplicationDelegateAdaptor private var delegate: Delegate
    @State private var opened: Result<AppModel, any Error>

    init() {
        // macOS would remember that the window was closed and open Orizuru without one next time.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        _opened = State(initialValue: Result { try Self.moveIn(); return try AppModel() })
    }

    /// Brings the library along from when the app had another name.
    private static func moveIn() throws {
        // A copy that's being tried out has a library of its own.
        guard ProcessInfo.processInfo.environment["ORIZURU_DATA"] == nil else { return }
        let old = URL.applicationSupportDirectory.appending(path: "Cairn")
        guard FileManager.default.fileExists(atPath: old.appending(path: "library.db").path), !FileManager.default.fileExists(atPath: URL.orizuru.appending(path: "library.db").path) else { return }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: Moving.oldApp).isEmpty else { throw LookupError("Cairn is called Orizuru now. Quit Cairn and open Orizuru again, and your library moves along.") }
        guard try Moving.library(from: old, to: .orizuru) else { return }
        let settings = UserDefaults.standard
        Moving.settings(settings.persistentDomain(forName: Moving.oldApp) ?? [:], to: settings, existing: settings.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "") ?? [:])
    }

    var body: some Scene {
        Window("Orizuru", id: "main") {
            switch opened {
            case .success(let model):
                Shell(model: model).environment(model).tint(.accent).frame(minWidth: 860, minHeight: 560)
                #if REMOTE
                    .onAppear { Remote.start(model) }
                #endif
            case .failure(let error):
                ContentUnavailableView("Your library couldn't be opened", systemImage: "externaldrive.badge.exclamationmark", description: Text(error.localizedDescription))
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 820)
        .commands { if let model = try? opened.get() { OrizuruCommands(model: model) } }

        Settings {
            if let model = try? opened.get() { SettingsView().environment(model).tint(.accent) }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
}

struct OrizuruCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Add Paper…") { model.overlay = .add }.keyboardShortcut("n")
            Button("New Collection…") { model.overlay = .newCollection(parent: nil, papers: []) }.keyboardShortcut("n", modifiers: [.command, .option])
        }
        CommandGroup(replacing: .importExport) {
            Button("Import Files…") { model.choosingImport = true }.keyboardShortcut("i")
            Button("Import from Zotero") { model.chooseZotero() }
            Divider()
            Button("Back Up Now") { Task { await model.backUp(); model.toast = Toast(message: model.backupProblem ?? "Backed up") } }.disabled(model.library.papers.isEmpty)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find") { if case .reader = model.place { model.reader?.beginFind() } else { model.find() } }.keyboardShortcut("f").disabled(model.overlay != nil || model.library.papers.isEmpty)
        }
        CommandGroup(after: .sidebar) {
            Button(model.sidebar ? "Hide Sidebar" : "Show Sidebar") { withAnimation(.snappy(duration: 0.22)) { model.sidebar.toggle() } }.keyboardShortcut("\\")
            Button("Search and Commands") { model.overlay = model.overlay == .palette ? nil : .palette }.keyboardShortcut("k")
            Divider()
            Button("Zoom In") { model.reader?.view.zoomIn(nil) }.keyboardShortcut("+").disabled(model.reader == nil)
            Button("Zoom Out") { model.reader?.view.zoomOut(nil) }.keyboardShortcut("-").disabled(model.reader == nil)
            Button("Fit Width") { model.reader?.view.autoScales = true }.keyboardShortcut("9").disabled(model.reader == nil)
        }
        CommandMenu("Paper") {
            let paper = model.currentPaper
            Button("Read") { if let paper { model.read(paper) } }.keyboardShortcut("r").disabled(paper == nil)
            Button("Edit Details…") { if let paper { model.overlay = .details(paper.id) } }.keyboardShortcut("e").disabled(paper == nil)
            Button("Go Back") { if let reader = model.reader { reader.view.goBack(nil) } else { model.goBack() } }.keyboardShortcut("[").disabled(model.reader.map { !$0.canGoBack } ?? (paper == nil))
            Divider()
            Button("Cite…") { if let paper { model.overlay = .cite([paper.id]) } }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(paper == nil)
            Button("Copy Reference") { if let paper { model.copyReferences([paper.id]) } }.keyboardShortcut("c", modifiers: [.command, .shift]).disabled(paper == nil)
            Button("Copy BibTeX") { if let paper { model.copyBibTeX([paper.id]) } }.disabled(paper == nil)
            Button("Export PDF with Highlights…") { if let paper { model.exportPDFs([paper.id]) } }.keyboardShortcut("e", modifiers: [.command, .shift]).disabled(paper?.pdf == nil)
            Divider()
            Button("Go to Reading") { model.place = .home }.keyboardShortcut("0")
            Button("Go to All Papers") { model.place = .all }.keyboardShortcut("1")
            Button("Go to Highlights") { model.place = .highlights }.keyboardShortcut("2")
            Button("Find Duplicates") { model.place = .duplicates }
        }
    }
}
