import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Instellingen → Delen: the model for colleagues (a chat page) and for programs such as VS Code (/v1), on the local network.
struct ShareSettingsView: View {
    @EnvironmentObject var settings: Settings
    @EnvironmentObject var app: AppState
    @State private var copied: String?

    var body: some View {
        ShareSettingsBody(share: app.share, app: app, copied: $copied)
    }
}

private struct ShareSettingsBody: View {
    @EnvironmentObject var settings: Settings
    @ObservedObject var share: ShareServer
    let app: AppState
    @Binding var copied: String?
    @State private var askNewCode = false
    @State private var logo: URL? = ShareServer.logoFile
    @State private var logoProblem: String?

    private var addresses: [String] { ShareServer.addresses(port: settings.sharePort) }
    private var main: String { addresses.last ?? "http://<mac>:\(settings.sharePort)" }
    private var modelID: String { app.engine.model?.id ?? app.selectedModel?.id ?? "default" }

    var body: some View {
        Form {
            Section {
                Text(L("Collega's en andere computers in je netwerk gebruiken het model van deze Mac: in de browser met een chatpagina, of vanuit programma's zoals VS Code. Iedereen heeft de toegangscode nodig. Het model en de gesprekken blijven in je eigen netwerk; de gesprekken van collega's staan in hun eigen browser."))
                    .font(.caption).foregroundStyle(.secondary)
                Toggle(L("Delen op het netwerk"), isOn: $settings.shareEnabled)
                    .onChange(of: settings.shareEnabled) { _, _ in share.apply() }
                LabeledContent(L("Status")) {
                    if let p = share.problem { Text(p).foregroundStyle(.red) }
                    else if share.running { Text(L("Aan · \(share.requests) verzoeken")).foregroundStyle(.green) }
                    else { Text(L("Uit")).foregroundStyle(.secondary) }
                }
                HStack {
                    TextField(L("Poort"), value: $settings.sharePort, format: .number.grouping(.never)).frame(maxWidth: 200)
                    Button(L("Pas toe")) { share.apply() }.disabled(!settings.shareEnabled)
                }
            }

            Section(L("Naam en logo")) {
                TextField(L("Naam"), text: $settings.shareName, prompt: Text("MacAIMagic"))
                HStack(spacing: 12) {
                    Group {
                        if let f = logo, let img = NSImage(contentsOf: f) { Image(nsImage: img).resizable().scaledToFit() }
                        else { Image(systemName: "sparkles").font(.title2).foregroundStyle(.secondary) }
                    }
                    .frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(logo == nil ? L("Geen eigen logo") : L("Eigen logo")).font(.callout)
                        Text(L("PNG, JPEG, SVG, WebP of GIF, hooguit 2 MB. Een vierkant beeld past het best.")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(L("Kies logo…")) { chooseLogo() }
                    if logo != nil { Button(L("Verwijder")) { try? ShareServer.setLogo(from: nil); logo = nil } }
                }
                if let logoProblem { Text(logoProblem).font(.caption).foregroundStyle(.red) }
                Text(L("De chatpagina toont deze naam en dit logo, ook als tabblad in de browser. Collega's zien een wijziging als ze de pagina opnieuw laden."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            if settings.shareEnabled {
                Section(L("Chatpagina voor collega's")) {
                    ForEach(addresses, id: \.self) { a in
                        HStack {
                            Text(a).font(.body.monospaced()).textSelection(.enabled)
                            Spacer()
                            copyButton(a)
                            Button(L("Open")) { NSWorkspace.shared.open(URL(string: a)!) }
                        }
                    }
                    HStack {
                        Text(L("Toegangscode")).foregroundStyle(.secondary)
                        Text(settings.shareCode).font(.title3.monospaced().bold()).textSelection(.enabled)
                        Spacer()
                        copyButton(settings.shareCode)
                        Button(L("Nieuwe code…")) { askNewCode = true }
                    }
                    Text(L("De eerste keer vraagt macOS misschien of MacAIMagic verbindingen mag ontvangen: kies Sta toe. Werkt een adres niet, probeer dan het andere."))
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section(L("Gedeelde mappen")) {
                    Text(L("Een gesprek op de chatpagina kan in een van deze mappen werken (of in een map erin): bestanden lezen, schrijven en commando's uitvoeren. Elke wijziging en elk commando keurt de collega eerst goed in de browser. Commando's draaien als jouw gebruiker op deze Mac, dus deel alleen mappen en geef de code alleen aan mensen die je vertrouwt. De mail, apps, systeeminstellingen, taken en connectors blijven van jou."))
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(folders, id: \.self) { f in
                        HStack {
                            Image(systemName: "folder")
                            Text((f as NSString).abbreviatingWithTildeInPath).textSelection(.enabled)
                            Spacer()
                            Button(L("Verwijder")) { folders = folders.filter { $0 != f } }
                        }
                    }
                    Button(L("Voeg map toe…")) { addFolder() }
                }

                Section(L("VS Code en andere programma's")) {
                    Text(L("Het adres is OpenAI-compatibel. Gebruik in VS Code de extensie Continue of Cline, of een ander programma dat een OpenAI-compatibele server kan gebruiken:"))
                        .font(.caption).foregroundStyle(.secondary)
                    row(L("Basis-URL"), main + "/v1")
                    row(L("API-sleutel"), settings.shareCode)
                    row(L("Model"), modelID)
                    Text(L("Continue: zet dit in ~/.continue/config.yaml op de andere computer:"))
                        .font(.caption).foregroundStyle(.secondary)
                    let yaml = continueConfig
                    HStack(alignment: .top) {
                        Text(yaml).font(.caption.monospaced()).textSelection(.enabled)
                            .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
                        copyButton(yaml)
                    }
                    Text(L("Cline: kies als API-provider \"OpenAI Compatible\" en vul de basis-URL, de API-sleutel en het model hierboven in."))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(L("Een nieuwe toegangscode maken?"), isPresented: $askNewCode) {
            Button(L("Nieuwe code")) { settings.shareCode = ShareServer.newCode() }
        } message: {
            Text(L("Wie de oude code gebruikt (collega's, VS Code), moet daarna de nieuwe invullen."))
        }
    }

    private var folders: [String] {
        get { settings.shareFolders.split(separator: "\n").map(String.init) }
        nonmutating set { settings.shareFolders = newValue.joined(separator: "\n") }
    }

    private func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("Deel")
        guard panel.runModal() == .OK else { return }
        var list = folders
        for u in panel.urls where !list.contains(u.path) { list.append(u.path) }
        folders = list
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .svg, .webP, .gif]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try ShareServer.setLogo(from: url); logo = ShareServer.logoFile; logoProblem = nil }
        catch { logoProblem = error.localizedDescription }
    }

    private var continueConfig: String {
        """
        name: MacAIMagic
        version: 1.0.0
        schema: v1
        models:
          - name: MacAIMagic
            provider: openai
            model: \(modelID)
            apiBase: \(main)/v1
            apiKey: \(settings.shareCode)
            roles: [chat, edit, apply]
        """
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
            Text(value).font(.body.monospaced()).textSelection(.enabled)
            Spacer()
            copyButton(value)
        }
    }

    private func copyButton(_ text: String) -> some View {
        Button(copied == text ? L("Gekopieerd") : L("Kopieer")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            copied = text
        }
    }
}
