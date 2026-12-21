import SwiftUI

/// Settings, Agent, Spraak: the natural voice as a download of its own, after its licence.
struct SuperVoiceRow: View {
    @ObservedObject private var voice = SuperVoice.shared
    @EnvironmentObject var settings: Settings
    @State private var reading = false
    @State private var removing = false

    var body: some View {
        if voice.state != .unavailable {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(L("Natuurlijke stem (Supertonic 3)"))
                    Spacer()
                    switch voice.state {
                    case .installed:
                        Button(L("Laat horen")) {
                            Voice.shared.speak(L("Hallo, zo klink ik. Ik lees je antwoorden voor, helemaal op deze Mac."), id: UUID())
                        }
                        .disabled(SuperVoice.style(of: settings.voiceID) == nil)
                        Button(L("Verwijder"), role: .destructive) { removing = true }
                    case .installing(let part):
                        ProgressView(value: part).frame(width: 110)
                        Text("\(Int(part * 100))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    default:
                        Button(L("Installeer…")) { reading = true }
                    }
                }
                Text(L("Een aparte download van \(((voice.download?.size ?? 0) + 500_000) / 1_000_000) MB met tien stemmen, voor Nederlands, Engels, Duits en Frans. Ze draait op de Neural Engine van deze Mac; je tekst gaat nergens heen."))
                    .font(.caption).foregroundStyle(.secondary)
                if case .failed(let why) = voice.state { Text(why).font(.caption).foregroundStyle(Theme.amber) }
            }
            .sheet(isPresented: $reading) { SuperVoiceLicence { Task { await voice.install(); if voice.state == .installed { settings.voiceID = SuperVoice.prefix + "F1" } } } }
            .confirmationDialog(L("De stem Supertonic verwijderen?"), isPresented: $removing) {
                Button(L("Verwijder"), role: .destructive) {
                    voice.remove()
                    if SuperVoice.style(of: settings.voiceID) != nil { settings.voiceID = "" }
                }
            }
        }
    }
}

/// What the licence asks of the user, in short and in full; the download starts only after agreeing.
struct SuperVoiceLicence: View {
    let agreed: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("Licentie van Supertonic 3")).font(.title3.weight(.semibold))
            Text(L("Het stemmodel is van Supertone en valt onder de BigScience Open RAIL-M-licentie. Je mag het gratis gebruiken, met beperkingen. Onder meer niet: iemand nadoen zonder toestemming, anderen schaden of misleiden, medisch advies geven, of gemaakte spraak verspreiden zonder erbij te zeggen dat die van een machine komt. De hele tekst geldt:"))
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(SuperVoice.licence ?? "").font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
            }
            .background(.black.opacity(0.2), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                Button(L("Annuleer")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Akkoord en downloaden")) { dismiss(); agreed() }.disabled(SuperVoice.licence == nil)
            }
        }
        .padding(20).frame(width: 640, height: 560)
    }
}
