import CairnCore
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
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
        }
        .formStyle(.grouped)
    }
}

private struct CitationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                LabeledContent("Style") { StyleMenu() }
            } footer: {
                Text("Any CSL style works, and journals usually have one. Download it and open it with Cairn.").font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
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
