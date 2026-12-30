import OrizuruCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Browser", systemImage: "globe") { BrowserSettings() }
            Tab("Citations", systemImage: "quote.opening") { CitationSettings() }
            Tab("Backups", systemImage: "externaldrive") { BackupSettings() }
        }
        .frame(width: 500).fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("appearance") private var appearance = "system"

    var body: some View {
        Form {
            Section { Picker("Appearance", selection: $appearance) { Text("Match system").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark") } }
            Section {
                LabeledContent {
                    Button("Import") { model.chooseZotero() }
                } label: {
                    Text("Zotero")
                    Text("Brings in papers, PDFs, collections, tags, notes and highlights. Zotero itself isn't changed, and doing it again only adds what's new.")
                }
            }
            OpenAlexSettings()
        }
        .formStyle(.grouped)
    }
}

private struct OpenAlexSettings: View {
    @Environment(AppModel.self) private var model
    @State private var typed = ""
    @State private var saved: String?
    @State private var state: KeyState?
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        Section {
            LabeledContent {
                if let saved {
                    Text("••••\(saved.suffix(4))").monospaced().foregroundStyle(.secondary)
                    Button("Remove") { save(nil) }
                } else { Button("Get a Key") { NSWorkspace.shared.open(URL(string: "https://openalex.org/settings/api-key")!) } }
            } label: {
                Text("OpenAlex")
                Text("Finds papers that have no DOI, and free PDFs. Without a key, everyone on your network shares about 100 searches a day. A free key gives you about 1,000 of your own.")
            }
            if saved == nil {
                HStack {
                    SecureField("Key", text: $typed, prompt: Text("Paste your key")).onSubmit(use)
                    Button("Use Key", action: use).disabled(typed.trimmed.isEmpty || busy)
                }
            }
            if busy { HStack(spacing: 7) { ProgressView().controlSize(.mini); Text("Asking OpenAlex") }.font(.callout).foregroundStyle(.secondary) }
            else if let problem { Text(problem).font(.callout).foregroundStyle(Color.coral) }
            else if let words { Text(words).font(.callout).foregroundStyle(.secondary) }
        }
        .task {
            saved = model.openAlexKey.value
            if let saved { await check(saved) }
        }
    }

    private var words: String? {
        switch state {
        case .works(let left?, let daily?): "It works. \(left.formatted()) of today's \(daily.formatted()) searches are left."
        case .works: "It works."
        case .waiting: "It starts working once you click the link OpenAlex emailed you."
        case .unchecked where saved != nil: "OpenAlex can't be reached, so it hasn't been checked."
        case .unknown, .unchecked, nil: nil
        }
    }

    private func use() {
        let key = typed.trimmed
        guard !key.isEmpty, !busy else { return }
        Task {
            await check(key)
            if state != .unknown { save(key) }
        }
    }

    private func check(_ key: String) async {
        (busy, problem) = (true, nil)
        state = await model.lookup.check(openAlexKey: key)
        if state == .unknown { problem = saved == nil ? "OpenAlex doesn't know this key. Copy it again from its settings page." : "OpenAlex doesn't know this key anymore. Remove it and paste your new one." }
        busy = false
    }

    private func save(_ key: String?) {
        do {
            try model.openAlexKey.set(key)
            (saved, typed) = (key, "")
            if key == nil { (state, problem) = (nil, nil) }
            model.lookup.openAlexKeyChanged()
        } catch { problem = "The key couldn't be \(key == nil ? "removed" : "saved"). \(error.localizedDescription)" }
    }
}

private struct BrowserSettings: View {
    @State private var chosen: Browser?
    @State private var problem: String?
    /// Goes up when one is set up, since that only changes a file.
    @State private var changes = 0

    var body: some View {
        let installed = Browser.all.compactMap { browser in NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.id).map { (browser, $0) } }
        Form {
            Section {
                if installed.isEmpty { Text("Orizuru has a button for Zen, Firefox, Chrome and browsers like it. None of them is on this Mac.").foregroundStyle(.secondary) }
                ForEach(installed, id: \.0) { browser, app in
                    let connected = changes >= 0 && browser.isConnected()
                    LabeledContent {
                        Button(chosen == browser ? "Hide Steps" : connected ? "Show Steps" : "Set Up…") { withAnimation(.snappy(duration: 0.2)) { chosen == browser ? chosen = nil : setUp(browser) } }
                    } label: {
                        HStack(spacing: 10) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 26, height: 26)
                            Text(browser.name)
                        }
                    }
                    if chosen == browser { Steps(browser: browser, app: app) }
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(Color.coral) }
            } header: {
                Text("Save papers from your browser")
                Text("One press adds the paper you're looking at, with its PDF, also where you're logged in. The button only looks at a page when you press it, and only talks to Orizuru on this Mac.")
            }
        }
        .formStyle(.grouped)
    }

    private func setUp(_ browser: Browser) {
        do {
            try browser.connect(to: AppModel.bridge)
            (chosen, problem, changes) = (browser, nil, changes + 1)
        } catch { problem = "\(browser.name) couldn't be set up: \(error.localizedDescription)" }
    }
}

/// None of these browsers lets an app add the button by itself.
private struct Steps: View {
    let browser: Browser
    let app: URL

    private var folder: URL { Bundle.main.bundleURL.appending(path: "Contents/Resources/Browser") }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch (browser.family, browser.id) {
            case (.chromium, _):
                step(1, "Open the extensions page and turn on Developer mode, at the top right.") { copy("chrome://extensions") }
                step(2, "Drag the folder “Orizuru Button” onto that page.") { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.appending(path: "Orizuru Button")]) } }
                step(3, "Pin Orizuru from the puzzle piece menu.")
            case (_, "org.mozilla.firefox"):
                step(1, "Open Firefox's page for trying out add-ons.") { copy("about:debugging#/runtime/this-firefox") }
                step(2, "Choose Load Temporary Add-on, and pick this file.") { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.appending(path: "Orizuru.xpi")]) } }
                Text("Firefox forgets it when you quit. It only keeps add-ons that Mozilla has signed, which this one isn't yet.").foregroundStyle(.secondary)
            default:
                step(1, "Go to about:config and switch xpinstall.signatures.required to false.") { copy("about:config", also: "xpinstall.signatures.required") }
                step(2, "Add the button.") { Button("Open in \(browser.name)") { NSWorkspace.shared.open([folder.appending(path: "Orizuru.xpi")], withApplicationAt: app, configuration: .init()) } }
                Text("The first step lets \(browser.name) add extensions Mozilla hasn't signed, from anyone. You can switch it back once the button is signed.").foregroundStyle(.secondary)
            }
        }
        .font(.callout).fixedSize(horizontal: false, vertical: true)
    }

    private func step(_ number: Int, _ text: String, @ViewBuilder _ action: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number).").monospacedDigit().foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            action().controlSize(.small)
        }
    }

    /// Browsers don't open their own pages for other apps.
    @ViewBuilder private func copy(_ address: String, also name: String? = nil) -> some View {
        ForEach([address, name].compactMap(\.self), id: \.self) { text in
            Button("Copy \(text.count <= 20 ? text : text == name ? "Name" : "Address")") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }.help(text)
        }
    }
}

private struct CitationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                LabeledContent("Style") { StyleMenu() }
            } footer: {
                Text("Any CSL style works, and journals usually have one. Download it and open it with Orizuru.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Toggle(isOn: Binding { model.bibFile != nil } set: { $0 ? choose() : (model.bibFile = nil) }) {
                    Text("Keep a BibTeX file up to date")
                    Text("Point your LaTeX project at it, and every paper in your library can be cited.")
                }
                if let file = model.bibFile {
                    LabeledContent("File") {
                        Text((file as NSString).abbreviatingWithTildeInPath).lineLimit(1).truncationMode(.middle)
                        Button("Change…", action: choose)
                    }
                }
                if let problem = model.bibProblem { Text("The file couldn't be written: \(problem)").font(.callout).foregroundStyle(Color.coral) }
            }
        }
        .formStyle(.grouped)
    }

    private func choose() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "library.bib"
        panel.allowedContentTypes = [UTType(filenameExtension: "bib")].compactMap(\.self)
        if panel.runModal() == .OK, let url = panel.url { model.bibFile = url.path }
    }
}

private struct BackupSettings: View {
    @Environment(AppModel.self) private var model
    @AppStorage("dailyBackups") private var daily = true
    @State private var chosen: BackupShelf.Copy?

    var body: some View {
        let copies = model.backupsMade >= 0 ? model.shelf.copies : []
        Form {
            Section {
                Toggle(isOn: $daily) {
                    Text("Back up every day")
                    Text("Keeps the last 14 copies and one from each month for a year, with every PDF.")
                }
                if let problem = model.backupProblem { Text("The last backup failed: \(problem)").font(.callout).foregroundStyle(Color.coral) }
            }
            Section {
                if copies.isEmpty { Text("No backups yet. The first one is made shortly after you add something.").foregroundStyle(.secondary) }
                ForEach(copies.prefix(5)) { copy in
                    LabeledContent(copy.day.formatted(date: .complete, time: .omitted)) { Button("Restore…") { chosen = copy } }
                }
            } footer: {
                HStack {
                    if copies.count > 5 { Text("\(copies.count - 5) older ones are in the folder. Open one to restore it.").font(.callout).foregroundStyle(.secondary) }
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copies.first?.url ?? model.shelf.folder]) }.disabled(copies.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Restore the backup from \(chosen?.day.formatted(date: .long, time: .omitted) ?? "")?", isPresented: Binding { chosen != nil } set: { if !$0 { chosen = nil } }, presenting: chosen) { copy in
            Button("Restore") { model.restore(copy.url) }
        } message: { _ in
            Text("Everything in it goes back to how it was that day. Papers you added since then stay. You can undo this with ⌘Z.")
        }
    }
}
