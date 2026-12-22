import XCTest
import AVFoundation
@testable import MacAIMagic

final class SuperVoiceTests: XCTestCase {
    func testPieces() {
        let text = "Kop zonder punt\n- Dat kost bijv. 12,50 euro. Dr. Jansen komt om 12:30, zei hij.\n\n" + String(repeating: "en nog een stuk van een heel lange zin, ", count: 8) + "klaar!\n---\n" + String(repeating: "x", count: 300)
        let p = SuperText.pieces(text, language: "nl")
        XCTAssertTrue(p[0].hasPrefix("Kop zonder punt. "), p[0])
        XCTAssertTrue(p.contains { $0.contains("bijv. 12,50 euro.") })
        XCTAssertEqual(p.joined().filter { $0 == "x" }.count, 300, "nothing is lost")
        XCTAssertEqual(p.joined(separator: " ").components(separatedBy: "heel lange zin,").count, 9)
        for x in p { XCTAssertLessThanOrEqual(SuperText.prepared(x, language: "nl").unicodeScalars.count, SuperText.window, x) }
        XCTAssertEqual(SuperText.pieces("--- \n * ", language: "nl"), [])
        // accents count twice after decomposition
        for x in SuperText.pieces(String(repeating: "éééééééé ", count: 60), language: "fr") {
            XCTAssertLessThanOrEqual(SuperText.prepared(x, language: "fr").unicodeScalars.count, SuperText.window)
        }
    }

    func testPrepared() {
        XCTAssertEqual(SuperText.prepared("Eén “test” – ja 🎉 ❤️", language: "nl"), "<nl>E\u{301}\u{65}n \"test\" - ja.</nl>".replacingOccurrences(of: "E\u{301}\u{65}n", with: "Ee\u{301}n"))
        let table: [Int32] = (0..<128).map { $0 == 98 ? -1 : Int32($0) }
        let t = SuperText.ids("abc€", table: table)
        XCTAssertEqual(Array(t.ids.prefix(3)), [97, 99, 0])
        XCTAssertEqual(t.mask.reduce(0, +), 2)
        XCTAssertEqual(t.ids.count, 128)
    }

    @MainActor func testTheDownloadIsPinnedAndTheLicenceIsThere() throws {
        let v = try XCTUnwrap(ModelCatalog.shared.voices.first)
        for name in ["DurationPredictor_v2", "TextEncoder_v2", "Vocoder", "VectorEstimator_v2_L128_int6", "VectorEstimator_v2_L256_int6"] {
            XCTAssertEqual(v.files.filter { $0.local.hasPrefix(name + ".mlmodelc/") }.count, 4, name)
        }
        for s in SuperVoice.styles { XCTAssertTrue(v.files.contains { $0.local == "voice_styles/\(s).json" }) }
        XCTAssertTrue(v.files.allSatisfy { $0.sha256.count == 64 && $0.url.contains("/resolve/2b5b939dfa1bca362c5212dcafeb8aadde90b1bc/") })
        XCTAssertLessThan(v.size, 200_000_000)
        XCTAssertTrue(try XCTUnwrap(SuperVoice.licence).contains("Attachment A"))
        XCTAssertEqual(SuperVoice.style(of: "supertonic:F3"), "F3")
        XCTAssertNil(SuperVoice.style(of: "supertonic:../x"))
        let none = SuperVoice(download: v, folder: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        XCTAssertNotEqual(none.state, .installed)
        if !SuperVoice.offered { XCTAssertEqual(SuperVoice.shared.state, .unavailable, "not offered: no row, no download") }
    }

    /// With the real model: MACAIMAGIC_VOICE=<its folder>, the sound goes to MACAIMAGIC_VOICE_OUT.
    func testSpeaks() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let dir = env["MACAIMAGIC_VOICE"], let out = env["MACAIMAGIC_VOICE_OUT"] else { throw XCTSkip("set MACAIMAGIC_VOICE and MACAIMAGIC_VOICE_OUT") }
        let synth = SuperSynth(folder: URL(fileURLWithPath: dir))
        let text = "Goedemiddag. De vergadering begint om half drie, en duurt ongeveer een uur. Neem je eigen koffie mee, want de machine is stuk."
        for style in ["F1", "M1"] {
            var all: [Float] = []
            for (n, p) in SuperText.pieces(text, language: "nl").enumerated() {
                let t = Date(), s = try await synth.speak(p, language: "nl", style: style)
                print(String(format: "VOICE %@ piece %d: %d characters, %.2f s of sound in %.2f s", style, n, p.count, Double(s.count) / SuperSynth.rate, Date().timeIntervalSince(t)))
                XCTAssertGreaterThan(s.map(abs).max() ?? 0, 0.05)
                all += s
            }
            let format = AVAudioFormat(standardFormatWithSampleRate: SuperSynth.rate, channels: 1)!
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(all.count))!
            b.frameLength = b.frameCapacity
            all.withUnsafeBufferPointer { b.floatChannelData![0].update(from: $0.baseAddress!, count: all.count) }
            try AVAudioFile(forWriting: URL(fileURLWithPath: out).appendingPathComponent("\(style).wav"), settings: format.settings).write(from: b)
        }
    }
}
