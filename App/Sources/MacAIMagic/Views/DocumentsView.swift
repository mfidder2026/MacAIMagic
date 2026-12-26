import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The documents module: projects with attachments, a house style and documents. Say what you want made; the model
/// reads the attachments, searches the web for what they do not say, and the house style's layout comes last.
struct DocumentsView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var studio: DocumentStudio
    @EnvironmentObject var engine: EngineController
    @State private var askingProjectName = false
    @State private var askingRemove = false
    @State private var projectName = ""

    var body: some View {
        SplitPage {
            PageHeader(L("Documenten"), icon: "doc.richtext.fill",
                       subtitle: L("Alle tekst blijft op deze Mac. Naar internet gaan alleen zoekvragen en het ophalen van pagina's.")) {
                Button { studio.page = .newDocument } label: { Label(L("Document voorbereiden"), systemImage: "sparkles") }
                    .buttonStyle(MainButton()).disabled(studio.busy)
            }
        } side: {
            sidebar
        } main: {
            switch studio.page {
            case .project: ProjectPage()
            case .newDocument: NewDocumentPage()
            case .draft: DraftPage()
            }
        }
        .onAppear { studio.appeared() }
        .sheet(isPresented: $askingProjectName) { newProjectSheet }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            projectMenu
            SideRow(title: L("Bijlagen, huisstijl en gegevens"), icon: "folder.badge.gearshape", lines: 2, selected: studio.page == .project) { studio.page = .project }
            SideCaption(L("Documenten in dit project")).padding(.top, 4)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if studio.drafts.isEmpty {
                        Text(L("Nog geen documenten.")).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8)
                    }
                    ForEach(studio.drafts, id: \.self) { url in
                        SideRow(title: url.deletingPathExtension().lastPathComponent, icon: "doc.plaintext", selected: studio.page == .draft && studio.selected == url) { studio.open(url) }
                            .disabled(studio.busy)
                            .contextMenu {
                                Button(L("Toon in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                                Button(L("Naar de prullenbak"), role: .destructive) { studio.delete(url) }
                            }
                    }
                }
            }
            Divider().opacity(0.4)
            models
        }
    }

    private var projectMenu: some View {
        VStack(alignment: .leading, spacing: 3) {
            SideCaption(L("Project"))
            Menu {
                ForEach(studio.projects, id: \.self) { url in
                    Button { studio.choose(folder: url) } label: {
                        if url.standardizedFileURL == studio.folder.standardizedFileURL { Label(url.lastPathComponent, systemImage: "checkmark") } else { Text(url.lastPathComponent) }
                    }
                }
                Divider()
                Button(L("Nieuw project…")) {
                    projectName = ""
                    askingProjectName = true
                }
                Button(L("Open een bestaande map…"), action: chooseFolder)
                Button(L("Toon in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([studio.folder]) }
                Divider()
                Button(L("Verwijder project…"), role: .destructive) { askingRemove = true }
            } label: {
                Label(studio.folder.lastPathComponent, systemImage: "folder.fill").font(.headline).lineLimit(1)
            }
            .disabled(studio.busy)
            .confirmationDialog(L("Project '\(studio.folder.lastPathComponent)' verwijderen?"), isPresented: $askingRemove) {
                Button(L("Naar de prullenmand"), role: .destructive) { studio.removeProject(trash: true) }
                Button(L("Alleen uit de lijst")) { studio.removeProject(trash: false) }
                Button(L("Annuleer"), role: .cancel) {}
            } message: {
                Text(L("Naar de prullenmand verplaatst de hele map: concepten, documenten, bijlagen en huisstijl. Je kunt hem daar terugzetten. Alleen uit de lijst laat de map staan."))
            }
        }
    }

    private var newProjectSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeader(title: L("Nieuw project"), symbol: "folder.fill", color: Theme.amber)
            TextField(L("Naam van het project"), text: $projectName).textFieldStyle(.roundedBorder).frame(width: 340)
            HStack {
                Spacer()
                Button(L("Annuleer")) { askingProjectName = false }
                Button(L("Maak project")) {
                    askingProjectName = false
                    studio.createProject(name: projectName)
                }
                .buttonStyle(MainButton())
                .keyboardShortcut(.defaultAction)
                .disabled(projectName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(22)
    }

    private var models: some View {
        VStack(alignment: .leading, spacing: 8) {
            SideCaption(L("Modellen"))
            ModelRoleRow(icon: "brain", role: L("Zwaar"), name: app.selectedModel?.shortName ?? L("Geen model"), active: engine.state.isRunning) {
                Text(engine.state.statusText(idle: L("Start vanzelf als er geschreven wordt."))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack {
                    if engine.state != .stopped && !isFailed(engine.state) {
                        Button(L("Stop")) { engine.stop() }.disabled(studio.busy)
                    } else {
                        Button(isFailed(engine.state) ? L("Probeer opnieuw") : L("Start nu")) { app.startEngine() }.disabled(!app.canStart)
                    }
                }
                .buttonStyle(PlainButton()).controlSize(.small)
            }
            if let fast = app.documentEngines.fastChoice {
                FastModelRow(engines: app.documentEngines, engine: app.documentEngines.fast, name: fast.shortName)
            } else {
                ModelRoleRow(icon: "bolt.fill", role: L("Snel"), name: app.selectedModel?.shortName ?? L("Geen model"), active: engine.state.isRunning) {
                    Text(L("Eén model voor alles: er past geen tweede model naast op deze Mac, of er is er geen gedownload."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            ImageModelRow(images: app.images, model: app.imageModel, ready: app.imageModel.map { app.models.status($0.id).isComplete } ?? false)
        }
    }

    private func isFailed(_ state: EngineController.State) -> Bool {
        if case .failed = state { return true }
        return false
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = studio.folder
        panel.message = L("Kies de map van het project: daar komen de concepten en documenten")
        if panel.runModal() == .OK, let url = panel.url { studio.choose(folder: url) }
    }
}

// MARK: - project

/// What holds for all documents of the project: entered once.
private struct ProjectPage: View {
    @EnvironmentObject var studio: DocumentStudio
    @State private var newField = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(studio.folder.lastPathComponent).font(.system(.title2, design: .rounded).weight(.bold)).lineLimit(1).truncationMode(.middle)
                    Text(L("Wat je hier zet, geldt voor elk document in dit project.")).foregroundStyle(.secondary)
                }
                section(L("Bijlagen"), icon: "paperclip", glow: Theme.violet, detail: L("De context en informatie: wat een document moet bevatten, verslagen, afspraken. Het model kijkt hier als eerste.")) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(studio.attachments, id: \.self) { url in
                            HStack(spacing: 8) {
                                Image(systemName: "doc.text").foregroundStyle(.secondary)
                                Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Button { studio.removeAttachment(url) } label: { Image(systemName: "xmark.circle.fill") }
                                    .help(L("Verwijderen")).buttonStyle(.plain).foregroundStyle(.secondary)
                            }
                        }
                        Button(action: chooseAttachment) { Label(L("Voeg bijlagen toe…"), systemImage: "plus") }
                            .buttonStyle(PlainButton())
                    }
                }
                section(L("Huisstijl"), icon: "paintbrush.fill", glow: Theme.amber, detail: L("Alleen de opmaak: voorblad, kop- en voettekst, koppen en tabellen. Die wordt als laatste op het document toegepast.")) {
                    HStack(spacing: 10) {
                        if let style = studio.houseStyle {
                            Image(systemName: "doc.richtext.fill").foregroundStyle(Theme.amber)
                            Text(style.lastPathComponent).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        } else {
                            Text(L("Eenvoudig (ingebouwd)")).foregroundStyle(.secondary)
                        }
                        Button(action: chooseHouseStyle) { Text(studio.houseStyle == nil ? L("Kies een Word-bestand…") : L("Vervang…")) }
                            .buttonStyle(PlainButton())
                    }
                }
                section(L("Gegevens voor het voorblad"), icon: "list.bullet.rectangle", glow: Theme.cyan, detail: L("Een veld dat hier is ingevuld, hoef je nooit meer in te vullen.")) {
                    fields
                }
                if studio.hasStatus { GlassCard { DocumentStatus() } }
            }
        }
    }

    private func section(_ title: String, icon: String, glow: Color, detail: String, @ViewBuilder content: () -> some View) -> some View {
        GlassCard(title: title, icon: icon, glow: glow) {
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            content()
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 7) {
            if studio.project.fields.isEmpty {
                Text(L("Nog geen velden. Ze komen vanzelf uit de huisstijl.")).font(.callout).foregroundStyle(.secondary)
            }
            ForEach($studio.project.fields) { $field in
                HStack(spacing: 10) {
                    Text(field.key).frame(width: 170, alignment: .trailing).lineLimit(1).truncationMode(.middle)
                    TextField("", text: $field.value).textFieldStyle(.roundedBorder)
                    Button { studio.project.fields.removeAll { $0.id == field.id } } label: { Image(systemName: "xmark.circle") }
                        .help(L("Verwijderen")).buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                TextField(L("Nieuw veld"), text: $newField).textFieldStyle(.roundedBorder).frame(width: 170)
                Button(L("Voeg toe")) {
                    studio.project.fields.append(.init(key: newField.trimmingCharacters(in: .whitespaces), value: ""))
                    newField = ""
                }
                .disabled(newField.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    private func chooseHouseStyle() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["docx", "dotx"].compactMap { UTType(filenameExtension: $0) }
        panel.message = L("Kies een Word-bestand in de huisstijl van het project; de app bewaart er een kopie van in de projectmap")
        if panel.runModal() == .OK, let url = panel.url { studio.useHouseStyle(url) }
    }

    private func chooseAttachment() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["docx", "dotx", "pdf", "txt", "md"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { panel.urls.forEach(studio.addAttachment) }
    }
}

// MARK: - new document

private struct NewDocumentPage: View {
    @EnvironmentObject var studio: DocumentStudio
    @State private var request = Unsent.document
    @State private var useWeb = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                GlassCard(title: L("Wat wil je maken?"), icon: "sparkles", glow: Theme.violet) {
                    PromptBox(text: $request, placeholder: L("Bijvoorbeeld: maak een AQS voor deze applicatie, of: welke eisen stelt de BIO aan multi-factor authenticatie?"), height: 200)
                    route
                    DetailToggle(L("Op internet zoeken als de bijlagen niet genoeg zeggen"),
                                 detail: L("Bijvoorbeeld over het onderwerp en regelgeving. Namen en gegevens van het project gaan niet mee."), isOn: $useWeb)
                        .toggleStyle(.switch)
                    HStack(spacing: 10) {
                        Button {
                            studio.make(request: request, useWeb: useWeb)
                            request = ""
                        } label: { Label(L("Maak het document"), systemImage: "sparkles") }
                            .buttonStyle(MainButton())
                            .disabled(isEmpty || studio.busy)
                        Button {
                            studio.newDocument(name: isEmpty ? L("Nieuw document") : DocumentStudio.fileName(request))
                            request = ""
                        } label: { Text(L("Leeg document: zelf schrijven")) }
                            .buttonStyle(PlainButton())
                            .disabled(studio.busy)
                        Spacer(minLength: 0)
                        if studio.busy {
                            Button(role: .destructive) { studio.stop() } label: { Label(L("Stop"), systemImage: "stop.fill") }
                        }
                    }
                }
                if studio.hasStatus { GlassCard { DocumentStatus() } }
            }
        }
        .onChange(of: request) { _, new in Unsent.document = new }
    }

    private var isEmpty: Bool { request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The way the document goes, with what this project has.
    private var route: some View {
        VStack(alignment: .leading, spacing: 4) {
            routeLine("1", L("Bijlagen: \(studio.attachments.isEmpty ? L("nog geen") : String(studio.attachments.count)). Hierin zoekt het model waaruit het document moet bestaan."))
            routeLine("2", L("Internet: alleen voor wat de bijlagen niet zeggen."))
            routeLine("3", L("Concept in Markdown: daarin pas je alle tekst aan."))
            routeLine("4", L("Huisstijl als laatste: \(studio.houseStyle?.lastPathComponent ?? L("Eenvoudig (ingebouwd)"))."))
        }
    }

    private func routeLine(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number).font(.callout.weight(.bold)).foregroundStyle(Theme.cyan).frame(width: 14)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - a draft

private struct DraftPage: View {
    @EnvironmentObject var studio: DocumentStudio
    @State private var request = ""
    @State private var preview = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().opacity(0.3)
            editor
            if studio.hasStatus {
                Divider().opacity(0.3)
                DocumentStatus().padding(.horizontal, 16).padding(.vertical, 8)
            }
            Divider().opacity(0.3)
            composer
        }
        .glassSurface(shadow: false)
    }

    private var toolbar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { name; undo; pick; approve }
            // beside the list in a small window
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) { name; pick }
                HStack(spacing: 10) { undo; Spacer(minLength: 0); approve }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(studio.selected?.deletingPathExtension().lastPathComponent ?? "").font(.system(.headline, design: .rounded)).lineLimit(1).truncationMode(.middle)
            Text(L("Huisstijl: \(studio.houseStyle?.lastPathComponent ?? L("Eenvoudig (ingebouwd)"))")).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(minWidth: 80, idealWidth: 140, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var undo: some View {
        if studio.previous != nil, !studio.busy { Button(L("Ongedaan maken")) { studio.undo() }.fixedSize() }
    }

    private var pick: some View {
        Picker("", selection: $preview) {
            Text(L("Markdown")).tag(false)
            Text(L("Voorbeeld")).tag(true)
        }
        .pickerStyle(.segmented).labelsHidden().frame(width: 190)
    }

    private var approve: some View {
        Button { studio.deliver() } label: { Label(L("Goedkeuren en maak .docx"), systemImage: "doc.richtext.fill") }
            .buttonStyle(MainButton())
            .fixedSize()
            .disabled(studio.selected == nil || studio.busy)
            .help(L("Zet dit concept in de huisstijl van het project. Een eerder .docx-bestand blijft staan."))
    }

    @ViewBuilder private var editor: some View {
        if preview {
            ScrollView {
                MarkdownText(text: DocumentDraft(markdown: studio.text).body)
                    .frame(maxWidth: 760, alignment: .leading).padding(24)
                    .frame(maxWidth: .infinity)
            }
        } else {
            MarkdownEditor(text: $studio.text, selection: $studio.selection, editable: !studio.busy)
        }
    }

    /// What must change, and where; in a small window the parts stand under each other.
    private var composer: some View {
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { scope; quickActions; Spacer(minLength: 0); stop }
                HStack(alignment: .bottom, spacing: 10) {
                    input(height: 96).frame(minWidth: 260)
                    VStack(spacing: 8) { change(wide: true); writeAll(wide: true) }.fixedSize(horizontal: true, vertical: false)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { scope; Spacer(minLength: 0); stop }
                HStack(spacing: 8) { quickActions }
                input(height: 60)
                HStack(spacing: 8) { change(wide: false); writeAll(wide: false) }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private var scope: some View {
        Text(L("Op \(studio.scopeTitle):")).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
            .frame(minWidth: 60, idealWidth: 150, alignment: .leading)
    }

    private var quickActions: some View {
        ForEach(DocumentStudio.QuickAction.allCases, id: \.self) { a in
            Button { studio.apply(a) } label: { Label(a.title, systemImage: "bolt.fill") }
                .buttonStyle(PlainButton()).controlSize(.small)
                .fixedSize()
                .disabled(studio.busy)
                .help(L("Met het snelle model, op de selectie of anders op de sectie waar de cursor staat."))
        }
    }

    @ViewBuilder private var stop: some View {
        if studio.busy {
            Button(role: .destructive) { studio.stop() } label: { Label(L("Stop"), systemImage: "stop.fill") }.fixedSize()
        }
    }

    private func input(height: CGFloat) -> some View {
        PromptBox(text: $request, placeholder: L("Schrijf wat er in dit stuk moet veranderen…"), height: height)
    }

    private func change(wide: Bool) -> some View {
        Button {
            studio.apply(instruction: request)
            request = ""
        } label: { Label(L("Pas aan"), systemImage: "wand.and.stars").frame(maxWidth: wide ? .infinity : nil) }
            .buttonStyle(MainButton())
            .disabled(isEmptyRequest || studio.busy)
            .help(L("Met het zware model, op de selectie of anders op de sectie waar de cursor staat."))
    }

    private func writeAll(wide: Bool) -> some View {
        Button {
            studio.writeAllSections(request: request)
            request = ""
        } label: { Label(L("Schrijf alle secties"), systemImage: "text.badge.plus").frame(maxWidth: wide ? .infinity : nil) }
            .buttonStyle(PlainButton())
            .disabled(studio.busy)
            .help(L("Schrijft elke sectie onder de koppen van dit concept opnieuw, uit de bijlagen en deze opdracht."))
    }

    private var isEmptyRequest: Bool { request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

private extension DocumentStudio {
    /// There is something to show in DocumentStatus.
    var hasStatus: Bool { !steps.isEmpty || problem != nil || !notes.isEmpty || report != nil }
}

/// The steps of the running work, what went wrong, and the finished document.
private struct DocumentStatus: View {
    @EnvironmentObject var studio: DocumentStudio

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !studio.steps.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(studio.steps) { s in
                                HStack(spacing: 6) {
                                    switch s.state {
                                    case .running: ProgressView().controlSize(.mini).frame(width: 14)
                                    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.mint).frame(width: 14)
                                    case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.amber).frame(width: 14)
                                    }
                                    Text(s.text).font(.callout).lineLimit(1).truncationMode(.middle)
                                }
                                .id(s.id)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 92)
                    .onChange(of: studio.steps.count) { _, _ in if let last = studio.steps.last { proxy.scrollTo(last.id) } }
                }
            }
            // what there is to report scrolls: it must never push the window off the screen and the buttons with it
            ViewThatFits(in: .vertical) {
                messages
                ScrollView { messages }
            }
            .frame(maxHeight: 110)
        }
    }

    private var messages: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let p = studio.problem {
                Label(p, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(studio.notes, id: \.self) { n in
                Label(n, systemImage: "eye.fill").font(.callout).foregroundStyle(Theme.amber).fixedSize(horizontal: false, vertical: true)
            }
            if let r = studio.report { result(r) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func result(_ r: DocxCompose.Report) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let url = r.url {
                HStack(spacing: 8) {
                    Image(systemName: r.problems.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(r.problems.isEmpty ? Theme.mint : Theme.amber)
                    Text(url.lastPathComponent).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L("Open")) { NSWorkspace.shared.open(url) }
                    Button(L("Toon in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                }
            }
            ForEach(r.problems, id: \.self) { Text($0).font(.caption).foregroundStyle(Theme.amber) }
            ForEach(r.warnings, id: \.self) { Text($0).font(.callout).foregroundStyle(.secondary) }
        }
    }
}

/// Follows the second engine, which the view above does not observe: what it is doing, why it does not run, and
/// the button to start or stop it. It also starts by itself when there is small work.
private struct FastModelRow: View {
    @EnvironmentObject var studio: DocumentStudio
    @ObservedObject var engines: DocumentEngines
    @ObservedObject var engine: EngineController
    let name: String

    private var loading: Bool {
        if case .starting = engine.state { return true }
        return false
    }

    var body: some View {
        ModelRoleRow(icon: "bolt.fill", role: L("Snel"), name: name, active: engine.state.isRunning) {
            if let problem = engines.fastProblem {
                Text(L("Start niet; het zware model doet dit werk nu. \(problem)")).font(.caption).foregroundStyle(Theme.amber).lineLimit(4)
            } else {
                Text(engine.state.statusText(idle: L("Start vanzelf bij de eerste snelle actie."))).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            HStack {
                if engine.state.isRunning || loading {
                    Button(L("Stop")) { engines.stopFast() }.disabled(studio.busy)
                } else {
                    Button(engines.fastProblem == nil ? L("Start nu") : L("Probeer opnieuw")) { engines.startFastNow() }
                }
            }
            .buttonStyle(PlainButton()).controlSize(.small)
        }
    }
}

/// The image model in the same row as the others: it runs only while an image is made, so its dot is green only then.
private struct ImageModelRow: View {
    @ObservedObject var images: ImageMaker
    let model: ModelInfo?
    let ready: Bool

    var body: some View {
        ModelRoleRow(icon: "photo", role: L("Afbeeldingen"), name: model?.shortName ?? L("Geen model"), active: images.busy) {
            Text(images.busy ? images.status
                 : ready ? L("Start vanzelf als er een afbeelding wordt gemaakt.") : L("Nog niet gedownload: zie Modellen."))
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            if images.busy {
                Button(L("Stop")) { images.stop() }.buttonStyle(PlainButton()).controlSize(.small)
            }
        }
    }
}

/// One model with its role: the same row for heavy, fast and images. Green dot: it runs now.
private struct ModelRoleRow<Detail: View>: View {
    let icon: String
    let role: String
    let name: String
    let active: Bool
    @ViewBuilder var detail: Detail

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(Theme.cyan)
                Text(role).font(.callout)
                Text(name).font(.callout.weight(.medium)).lineLimit(1)
                Spacer()
                Circle().fill(active ? Theme.mint : .secondary.opacity(0.4)).frame(width: 7, height: 7)
            }
            VStack(alignment: .leading, spacing: 3) { detail }.padding(.leading, 24)
        }
    }
}

extension EngineController.State {
    /// What the state means, in the words of the documents module.
    func statusText(idle: String) -> String {
        switch self {
        case .running: return L("Draait")
        case .starting(let what): return what
        case .failed(let why): return why
        case .stopping: return L("Model ontladen…")
        case .stopped: return idle
        }
    }
}

/// A text view that shows the selection, so an action can work on it. SwiftUI's own gets that only from macOS 15.
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    var editable: Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textColor = .labelColor
        view.insertionPointColor = .labelColor
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.textContainerInset = NSSize(width: 20, height: 16)
        view.string = text
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        context.coordinator.parent = self
        view.isEditable = editable
        guard view.string != text else { return }
        // while a model writes the view follows its text; the place of the cursor only matters while typing
        let atEnd = scroll.verticalScroller.map { $0.floatValue > 0.98 } ?? true
        view.string = text
        if !editable && atEnd { view.scrollToEndOfDocument(nil) }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor
        init(_ parent: MarkdownEditor) { self.parent = parent }

        func textDidChange(_ note: Notification) {
            guard let view = note.object as? NSTextView else { return }
            parent.text = view.string
        }

        func textViewDidChangeSelection(_ note: Notification) {
            guard let view = note.object as? NSTextView else { return }
            let range = view.selectedRange()
            DispatchQueue.main.async { [weak self] in self?.parent.selection = range }
        }
    }
}
