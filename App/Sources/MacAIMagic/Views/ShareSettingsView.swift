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
                ConnectedRows(activity: share.activity)
                HStack {
                    TextField(L("Poort"), value: $settings.sharePort, format: .number.grouping(.never)).frame(maxWidth: 200)
                    Button(L("Pas toe")) { share.apply() }.disabled(!settings.shareEnabled && !settings.sharePhone)
                }
            }

            PhoneSection(share: share, activity: share.activity)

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
                    Text(L("Een gesprek op de chatpagina kan in een van deze mappen werken (of in een map erin): bestanden lezen en schrijven. Elke wijziging keurt de collega eerst goed in de browser. Commando's uitvoeren kan daar niet. Wie de code heeft, kan alles in deze mappen lezen en wijzigen: geef hem alleen aan mensen die je vertrouwt, en kijk een script uit zo'n map na voordat je het start. De mail, apps, systeeminstellingen, taken en connectors blijven van jou."))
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

/// Your own phone, over Tailscale or (when turned on) the Mac's own Wi-Fi: all your conversations, with the same tools
/// and approvals as on the Mac.
private struct PhoneSection: View {
    @EnvironmentObject var settings: Settings
    @ObservedObject var share: ShareServer
    @ObservedObject var activity: ShareActivity
    @State private var tailscale = ShareServer.tailscaleAddress()
    @State private var addresses: [String] = []
    /// The address the QR code opens, when there is more than one.
    @State private var qrFor = ""
    @State private var copied: String?

    var body: some View {
        Section(L("Je eigen telefoon")) {
            Text(L("Bedien al je gesprekken vanaf je telefoon, met hetzelfde gereedschap en dezelfde goedkeuringen als op de Mac. Het veiligst gaat dat via Tailscale, een versleutelde verbinding tussen je eigen apparaten, thuis en onderweg: installeer Tailscale op deze Mac en op je telefoon en meld je op beide aan met hetzelfde account."))
                .font(.caption).foregroundStyle(.secondary)
            Toggle(L("Bedienen vanaf je telefoon"), isOn: $settings.sharePhone)
                .onChange(of: settings.sharePhone) { _, _ in share.apply(); refresh() }
            if settings.sharePhone {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L("Ook via Wi-Fi, zonder Tailscale"), isOn: $settings.sharePhoneLAN)
                        .onChange(of: settings.sharePhoneLAN) { _, _ in refresh() }
                    Text(L("Alleen op het netwerk waar deze Mac op zit, nooit vanaf internet. Over Wi-Fi is de verbinding niet versleuteld: wie op hetzelfde netwerk meekijkt, kan de sleutel van je telefoon zien en daarmee alles wat deze app kan. Zet dit alleen aan op je eigen netwerk thuis, niet in een hotel, café of op kantoor."))
                        .font(.caption).foregroundStyle(settings.sharePhoneLAN ? Theme.amber : .secondary)
                }
                ForEach(addresses, id: \.self) { a in
                    HStack {
                        Text(isTailscale(a) ? "Tailscale" : "Wi-Fi").foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        Text(a).font(.body.monospaced()).textSelection(.enabled)
                        Spacer()
                        Button(copied == a ? L("Gekopieerd") : L("Kopieer")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(a, forType: .string)
                            copied = a
                        }
                        Button(L("Open")) { if let u = URL(string: a) { NSWorkspace.shared.open(u) } }
                    }
                }
                if tailscale == nil {
                    HStack {
                        Label(settings.sharePhoneLAN ? L("Tailscale staat niet aan: je telefoon werkt alleen thuis, via Wi-Fi.")
                                                     : L("Tailscale staat niet aan op deze Mac."),
                              systemImage: "exclamationmark.triangle")
                            .foregroundStyle(settings.sharePhoneLAN ? Color.secondary : Color.orange)
                        Spacer()
                        Button(L("Opnieuw kijken")) { refresh() }
                        Button(L("Tailscale downloaden…")) { NSWorkspace.shared.open(URL(string: "https://tailscale.com/download")!) }
                    }
                }
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    if let offer = share.pairing, offer.until > context.date, let base = qrAddress {
                        pairingCard(offer, base: base, now: context.date)
                    } else {
                        Button(L("Koppel een telefoon…")) { refresh(); share.startPairing() }
                            .disabled(addresses.isEmpty)
                    }
                }
                ForEach(share.devices) { d in
                    let now = activity.connected.contains { $0.id == Connections.phoneID(d.id) }
                    HStack {
                        Image(systemName: "iphone")
                        VStack(alignment: .leading, spacing: 1) {
                            Text(d.name)
                            HStack(spacing: 4) {
                                Text(L("Gekoppeld \(d.added.formatted(date: .abbreviated, time: .shortened))")
                                     + (now ? " ·" : d.lastSeen.map { " · " + L("laatst \($0.formatted(.relative(presentation: .named)))") } ?? ""))
                                    .foregroundStyle(.secondary)
                                if now {
                                    Circle().fill(.green).frame(width: 7, height: 7)
                                    Text(L("nu verbonden")).foregroundStyle(.green)
                                }
                            }
                            .font(.caption)
                        }
                        Spacer()
                        Button(L("Ontkoppel")) { share.unpair(d.id) }
                    }
                }
            }
        }
        .onAppear { refresh() }
    }

    private func isTailscale(_ address: String) -> Bool { tailscale.map { address.contains("//\($0):") } ?? false }

    private var qrAddress: String? { addresses.contains(qrFor) ? qrFor : addresses.first }

    private func refresh() {
        tailscale = ShareServer.tailscaleAddress()
        addresses = settings.sharePhone ? ShareServer.phoneAddresses(port: settings.sharePort, lan: settings.sharePhoneLAN) : []
    }

    private func pairingCard(_ offer: PairingOffer, base: String, now: Date) -> some View {
        HStack(alignment: .top, spacing: 16) {
            if let qr = ShareServer.qrCode(ShareServer.pairingURL(base: base, code: offer.code)) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 168, height: 168)
                    .padding(6).background(.white, in: RoundedRectangle(cornerRadius: 8))
            }
            VStack(alignment: .leading, spacing: 8) {
                if addresses.count > 1 {
                    Picker(L("QR-code voor"), selection: Binding(get: { base }, set: { qrFor = $0 })) {
                        ForEach(addresses, id: \.self) { a in Text((isTailscale(a) ? "Tailscale · " : "Wi-Fi · ") + a).tag(a) }
                    }
                    .fixedSize()
                }
                Text(isTailscale(base)
                     ? L("Zet Tailscale aan op je telefoon en scan deze code met de camera. Of open het adres hierboven op je telefoon, tik op “Koppel je telefoon” en vul deze code in:")
                     : L("Zet je telefoon op hetzelfde Wi-Fi-netwerk als deze Mac en scan deze code met de camera. Of open het Wi-Fi-adres hierboven op je telefoon, tik op “Koppel je telefoon” en vul deze code in:"))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Text(offer.code).font(.title2.monospaced().bold()).textSelection(.enabled)
                Text(L("Nog \(Int(offer.until.timeIntervalSince(now) / 60) + 1) min geldig, één keer.")).font(.caption).foregroundStyle(.secondary)
                if addresses.count > 1 {
                    Text(L("Je telefoon onthoudt de koppeling per adres. Kies Tailscale als je je telefoon ook onderweg wilt gebruiken: dat werkt thuis ook."))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Button(L("Annuleer")) { share.pairing = nil }
            }
        }
        .padding(.vertical, 4)
    }
}

/// Colleagues and programs connected right now, under the sharing switch.
private struct ConnectedRows: View {
    @ObservedObject var activity: ShareActivity

    var body: some View {
        let others = activity.connected.filter { $0.kind != .phone }
        if !others.isEmpty {
            LabeledContent(L("Nu verbonden")) {
                VStack(alignment: .trailing, spacing: 2) {
                    ForEach(others) { p in
                        HStack(spacing: 4) {
                            Circle().fill(.green).frame(width: 7, height: 7)
                            Text(ShareIndicator.name(p))
                        }
                    }
                }
            }
        }
    }
}
