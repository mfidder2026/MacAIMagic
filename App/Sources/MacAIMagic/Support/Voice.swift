import Foundation
import AVFoundation
import Speech

/// Speech on this Mac (phase 6): speaking a question in the chat, reading answers aloud, and turning a Telegram voice
/// message into text. Recognition runs on the Mac (macOS's own speech recognition) or not at all: a language that this
/// Mac cannot understand by itself is refused, so no sound goes to Apple's servers.
@MainActor
final class Voice: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = Voice()

    @Published private(set) var listening = false
    /// Between the click and the microphone (macOS may first ask, or fetch a language): a second click then stops it,
    /// instead of starting a second recording that nothing could end.
    @Published private(set) var starting = false
    private var cancelled = false
    /// What was heard so far (while listening).
    @Published private(set) var heard = ""
    @Published private(set) var speaking: UUID?
    @Published var problem: String?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognition: SFSpeechRecognitionTask?
    private let synth = AVSpeechSynthesizer()
    /// SpeechAnalyzer on macOS 26 and later: how to stop it.
    private var modernStop: (() async -> Void)?
    /// Which recognizer listens now, for the settings ("SpeechAnalyzer" or the older one).
    @Published private(set) var engineName = ""

    override init() {
        super.init()
        synth.delegate = self
    }

    /// The app's language as a speech locale.
    static var locale: Locale {
        switch AppLanguage.current {
        case .nl: return Locale(identifier: "nl-NL")
        case .de: return Locale(identifier: "de-DE")
        case .fr: return Locale(identifier: "fr-FR")
        default: return Locale(identifier: "en-US")
        }
    }

    static func authorize() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return true
        case .denied, .restricted: return false
        default:
            return await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) } }
        }
    }

    /// Why the older recognizer (SFSpeechRecognizer) may not be used, or nil when it may. Without on-device recognition
    /// macOS sends the sound to Apple's servers, so then the answer is always no, also when the recognizer is available.
    nonisolated static func refusal(exists: Bool, onDevice: Bool, available: Bool) -> String? {
        guard exists else { return L("Spraakherkenning is er niet voor deze taal op deze Mac.") }
        guard onDevice else {
            return L("Deze Mac kan deze taal nog niet zelf verstaan, en MacAIMagic stuurt je stem niet naar servers van Apple. Zet Dicteren aan in Systeeminstellingen → Toetsenbord → Dicteren en voeg daar de taal toe; macOS downloadt die dan. Probeer het daarna opnieuw.")
        }
        return available ? nil : L("Spraakherkenning is er niet voor deze taal op deze Mac.")
    }

    /// The older recognizer for this language, only when it works on this Mac itself; else the reason.
    private static func localRecognizer(_ locale: Locale) -> (recognizer: SFSpeechRecognizer?, refusal: String?) {
        let r = SFSpeechRecognizer(locale: locale)
        let no = refusal(exists: r != nil, onDevice: r?.supportsOnDeviceRecognition ?? false, available: r?.isAvailable ?? false)
        return (no == nil ? r : nil, no)
    }

    /// What every request to the older recognizer gets: on this Mac only. macOS then fails rather than use a server.
    nonisolated static func keepLocal(_ request: SFSpeechRecognitionRequest) {
        request.requiresOnDeviceRecognition = true
        request.addsPunctuation = true
    }

    // MARK: - speaking a question

    /// Starts listening; every partial result goes to `onText`. Stop with `stopListening`.
    func startListening(onText: @escaping (String) -> Void) async {
        guard !starting, !listening else { return }
        guard MeetingRecorder.active == nil else {
            problem = L("Er loopt een opname. Inspreken kan weer als die gestopt is.")
            return
        }
        starting = true
        cancelled = false
        await begin(onText: onText)
        starting = false
        if cancelled { stopListening() }
    }

    private func begin(onText: @escaping (String) -> Void) async {
        problem = nil
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            problem = L("De microfoon is niet toegestaan. Zet MacAIMagic aan in Systeeminstellingen → Privacy en beveiliging → Microfoon.")
            return
        }
        // a Mac without a microphone gives a format without a sound, and listening to that stops the app
        let mic = engine.inputNode.outputFormat(forBus: 0)
        guard mic.sampleRate > 0, mic.channelCount > 0 else {
            problem = L("Er is geen microfoon aangesloten.")
            return
        }
        // macOS 26 and later: the newer on-device model, without Siri or Dictation switched on
        if #available(macOS 26, *) {
            let modern = ModernSpeech()
            heard = ""
            do {
                let started = try await modern.start(locale: Self.locale, onText: { [weak self] text in
                    Task { @MainActor in self?.heard = text; onText(text) }
                }, onError: { [weak self] why in
                    Task { @MainActor in
                        guard let self else { return }
                        if self.heard.isEmpty { self.problem = L("De spraakherkenning stopte: \(why)") }
                        self.stopListening()
                    }
                })
                if started {
                    modernStop = { await modern.stop() }
                    engineName = "SpeechAnalyzer"
                    listening = true
                    return
                }
            } catch {
                // the model could not be downloaded or started: the older recognizer may still work
                await modern.stop()
            }
        }
        engineName = "SFSpeechRecognizer"
        guard await Self.authorize() else {
            problem = L("Spraakherkenning is niet toegestaan. Zet MacAIMagic aan in Systeeminstellingen → Privacy en beveiliging → Spraakherkenning.")
            return
        }
        let local = Self.localRecognizer(Self.locale)
        guard let recognizer = local.recognizer else {
            problem = local.refusal
            return
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        Self.keepLocal(req)
        request = req
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 2048, format: input.outputFormat(forBus: 0)) { buffer, _ in req.append(buffer) }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            problem = L("De microfoon start niet: \(error.localizedDescription)")
            input.removeTap(onBus: 0)
            return
        }
        heard = ""
        listening = true
        recognition = recognizer.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal == true || error != nil
            let why = error.map { Self.explain($0) }
            Task { @MainActor in
                guard let self else { return }
                if let text { self.heard = text; onText(text) }
                // a stop by the user ends with an error too; only say it when nothing was heard
                if let why, self.heard.isEmpty, self.listening { self.problem = why }
                if final { self.stopListening() }
            }
        }
    }

    /// The recognizer's error in plain words, with what to do.
    nonisolated static func explain(_ error: Error) -> String {
        let e = error as NSError
        let text = e.localizedDescription
        if e.code == 1101 || e.code == 1700 || text.lowercased().contains("siri") || text.lowercased().contains("dictation") {
            return L("macOS geeft de spraakherkenning niet vrij. Zet Dicteren aan in Systeeminstellingen → Toetsenbord → Dicteren, en probeer het opnieuw.") + " (\(e.domain) \(e.code))"
        }
        if e.code == 1110 || text.lowercased().contains("no speech") {
            return L("Er werd niets verstaan. Spreek iets dichter bij de microfoon, en druk pas daarna op stoppen.")
        }
        if text.lowercased().contains("asset") || text.lowercased().contains("model") || e.code == 1107 || e.code == 1100 {
            return L("De spraakherkenning voor deze taal staat nog niet op deze Mac. Zet Dicteren aan in Systeeminstellingen → Toetsenbord → Dicteren; macOS downloadt de taal dan.") + " (\(e.domain) \(e.code))"
        }
        return L("De spraakherkenning stopte: \(text)") + " (\(e.domain) \(e.code))"
    }

    func stopListening() {
        if starting { cancelled = true }
        guard listening else { return }
        listening = false
        if let stop = modernStop {
            modernStop = nil
            Task { await stop() }
            return
        }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        request = nil
        recognition?.finish()
        recognition = nil
    }

    // MARK: - a recording (a Telegram voice message)

    /// The text of an audio file (Ogg/Opus from Telegram, m4a, wav …); nil with the reason when it fails.
    static func transcribe(_ file: URL, locale given: Locale? = nil) async -> (text: String?, error: String?) {
        let locale = given ?? Voice.locale
        if #available(macOS 26, *), let text = try? await ModernSpeech.transcribe(file, locale: locale) {
            return text.isEmpty ? (nil, L("Er werd niets verstaan.")) : (text, nil)
        }
        guard await authorize() else { return (nil, L("Spraakherkenning is niet toegestaan op de Mac.")) }
        let local = localRecognizer(locale)
        guard let recognizer = local.recognizer else { return (nil, local.refusal) }
        let req = SFSpeechURLRecognitionRequest(url: file)
        req.shouldReportPartialResults = false
        keepLocal(req)
        return await withCheckedContinuation { c in
            var done = false
            recognizer.recognitionTask(with: req) { result, error in
                guard !done else { return }
                if let result, result.isFinal { done = true; c.resume(returning: (result.bestTranscription.formattedString, nil)) }
                else if let error { done = true; c.resume(returning: (nil, error.localizedDescription)) }
            }
        }
    }

    // MARK: - reading aloud

    /// Markdown to plain sentences: no code blocks, links as their text, no symbols read out.
    nonisolated static func speakable(_ markdown: String) -> String {
        var parts: [String] = []
        for (i, part) in markdown.components(separatedBy: "```").enumerated() where i % 2 == 0 { parts.append(part) }
        var s = parts.joined(separator: " ")
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^\s*\|?[-: |]+\|?\s*$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[*_`#>|]"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func speak(_ text: String, id: UUID) {
        if speaking == id { stopSpeaking(); return }
        synth.stopSpeaking(at: .immediate)
        let u = AVSpeechUtterance(string: Self.speakable(text))
        let chosen = Settings.shared.voiceID
        SuperVoice.shared.stop()
        if let style = SuperVoice.style(of: chosen), SuperVoice.shared.state == .installed {
            speaking = id
            let language = String(Self.locale.identifier.prefix(2))
            SuperVoice.shared.speak(Self.speakable(text), language: language, style: style) { [weak self] failure in
                guard let self, self.speaking == id else { return }
                self.speaking = nil
                if let failure {
                    AppLog.info("voice", failure)
                    self.problem = L("De stem Supertonic kon dit niet voorlezen: \(failure)")
                }
            }
            return
        }
        u.voice = (chosen.isEmpty ? nil : AVSpeechSynthesisVoice(identifier: chosen)) ?? AVSpeechSynthesisVoice(language: Self.locale.identifier)
        speaking = id
        synth.speak(u)
    }

    func stopSpeaking() {
        synth.stopSpeaking(at: .immediate)
        SuperVoice.shared.stop()
        speaking = nil
    }

    /// The voices of the app's language, best first, for the settings.
    static var voices: [AVSpeechSynthesisVoice] {
        let lang = String(locale.identifier.prefix(2))
        return AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(lang) }
            .sorted { ($0.quality.rawValue, $0.name) > ($1.quality.rawValue, $1.name) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.speaking = nil }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in if !self.synth.isSpeaking { self.speaking = nil } }
    }
}
