import XCTest
import CoreImage
@testable import MacAIMagic

/// The owner's own phone (Instellingen → Delen → Je eigen telefoon): only over Tailscale, with a key of its own.
final class OwnerPhoneTests: XCTestCase {
    func testOnlyTailscaleAndThisMacCount() {
        for a in ["100.64.0.1", "100.101.102.103", "100.127.255.254", "127.0.0.1", "::1", "fd7a:115c:a1e0::1a2b",
                  "FD7A:115C:A1E0:AB12::1", "::ffff:100.100.1.2"] {
            XCTAssertTrue(ShareServer.isTailscaleOrLocal(a), a)
        }
        for a in ["100.63.255.255", "100.128.0.1", "192.168.1.20", "10.0.0.5", "172.16.0.1", "fe80::1", "fd00::1", "8.8.8.8", "", "100.64.0"] {
            XCTAssertFalse(ShareServer.isTailscaleOrLocal(a), a)
        }
    }

    func testBothEndsMustBeTailscale() {
        XCTAssertTrue(ShareServer.viaTailscale(remote: "100.70.1.2", local: "100.80.3.4"))
        XCTAssertTrue(ShareServer.viaTailscale(remote: "127.0.0.1", local: "127.0.0.1"))
        XCTAssertFalse(ShareServer.viaTailscale(remote: "192.168.1.5", local: "100.80.3.4"), "a phone on the Wi-Fi")
        XCTAssertFalse(ShareServer.viaTailscale(remote: "100.70.1.2", local: "192.168.1.10"), "reached on the Wi-Fi address")
        XCTAssertFalse(ShareServer.viaTailscale(remote: "100.70.1.2", local: nil), "unknown: refused")
    }

    func testAPhoneIsKnownByItsKeyOnly() {
        let token = ShareServer.newToken()
        XCTAssertEqual(token.count, 64)
        XCTAssertTrue(token.allSatisfy(\.isHexDigit))
        XCTAssertNotEqual(token, ShareServer.newToken())
        let phone = OwnerDevice(name: "iPhone", hash: ShareServer.hash(token))
        XCTAssertNotEqual(phone.hash, token, "only the hash is kept")
        let list = [OwnerDevice(name: "iPad", hash: ShareServer.hash(ShareServer.newToken())), phone]
        XCTAssertEqual(ShareServer.device(for: token, in: list)?.id, phone.id)
        XCTAssertNil(ShareServer.device(for: ShareServer.newToken(), in: list))
        XCTAssertNil(ShareServer.device(for: phone.hash.uppercased(), in: list), "the hash itself is not a key")
        XCTAssertNil(ShareServer.device(for: String(token.dropLast()), in: list))
        XCTAssertNil(ShareServer.device(for: nil, in: list))
        XCTAssertNil(ShareServer.device(for: token, in: []))
    }

    func testThePairingCodeTravelsAfterTheHash() throws {
        let url = ShareServer.pairingURL(address: "100.101.1.2", port: 8090, code: "ABCD-EFGH-JKMN")
        XCTAssertEqual(url, "http://100.101.1.2:8090/#pair=ABCD-EFGH-JKMN")
        // the QR code reads back as the address, as a phone's camera reads it
        let image = try XCTUnwrap(ShareServer.qrCode(url))
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let detector = try XCTUnwrap(CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: nil))
        let read = detector.features(in: CIImage(cgImage: cg)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
        XCTAssertEqual(read, [url])
    }
}

/// The real server, on a free test port, over this Mac itself (as Tailscale would reach it).
@MainActor
final class OwnerPhoneAppTests: XCTestCase {
    func testAPairedPhoneGetsInAndAnUnpairedOneDoesNot() async throws {
        let s = Settings.shared
        let before = (s.shareEnabled, s.sharePhone, s.sharePort)
        let app = AppState()
        let devices = app.share.devices
        defer { s.shareEnabled = before.0; s.sharePhone = before.1; s.sharePort = before.2; app.share.setDevices(devices) }
        s.shareEnabled = false
        s.sharePhone = true
        s.sharePort = Int.random(in: 20000..<40000)
        app.share.apply()
        defer { app.share.stop() }
        for _ in 0..<50 where !app.share.running { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(app.share.running, app.share.problem ?? "")

        func call(_ path: String, key: String? = nil, code: String? = nil, body: [String: Any]? = nil,
                  via host: String = "127.0.0.1") async throws -> (Int, [String: Any]) {
            var r = URLRequest(url: URL(string: "http://\(host):\(s.sharePort)" + path)!)
            r.setValue("test-phone-1", forHTTPHeaderField: "X-Client")
            if let key { r.setValue(key, forHTTPHeaderField: "X-Owner") }
            if let code { r.setValue("Bearer \(code)", forHTTPHeaderField: "Authorization") }
            if let body { r.httpMethod = "POST"; r.httpBody = try JSONSerialization.data(withJSONObject: body) }
            let (d, resp) = try await URLSession.shared.data(for: r)
            return ((resp as! HTTPURLResponse).statusCode, (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:])
        }

        let colleague = try await call("/api/info", code: s.shareCode.isEmpty ? "ABCD-EFGH-JKMN" : s.shareCode).0
        XCTAssertEqual(colleague, 404, "the phone alone does not open the door for colleagues")
        let none = try await call("/api/owner/pair", body: ["code": "ABCD-EFGH-JKMN"]).0
        XCTAssertEqual(none, 401, "no pairing code shown on the Mac")

        app.share.startPairing()
        let code = try XCTUnwrap(app.share.pairing?.code)
        let paired = try await call("/api/owner/pair", body: ["code": code.lowercased(), "name": "iPhone"])
        XCTAssertEqual(paired.0, 200)
        let key = try XCTUnwrap(paired.1["token"] as? String)
        XCTAssertEqual(key.count, 64)
        XCTAssertEqual(app.share.devices.last?.name, "iPhone")
        XCTAssertNotEqual(app.share.devices.last?.hash, key)
        XCTAssertNil(app.share.pairing, "the code works once")
        let again = try await call("/api/owner/pair", body: ["code": code]).0
        XCTAssertEqual(again, 401)

        let info = try await call("/api/owner/info", key: key)
        XCTAssertEqual(info.0, 200)
        XCTAssertEqual(info.1["owner"] as? Bool, true)
        let list = try await call("/api/chats", key: key)
        XCTAssertEqual(list.0, 200)
        XCTAssertNotNil(list.1["chats"] as? [[String: Any]])
        let wrong = try await call("/api/owner/info", key: ShareServer.newToken()).0
        XCTAssertEqual(wrong, 401)

        // the same key over the Mac's Wi-Fi address: refused. Only on request (MACAIMAGIC_LAN_TEST=1): a connection to a
        // local network address makes macOS ask once whether the test may use the local network, and waits for an answer
        if ProcessInfo.processInfo.environment["MACAIMAGIC_LAN_TEST"] == "1",
           let lan = ShareServer.addresses(port: s.sharePort).compactMap({ URL(string: $0)?.host }).first(where: { $0.first?.isNumber == true }) {
            let refused = try await call("/api/owner/info", key: key, via: lan).0
            XCTAssertEqual(refused, 403, "only over Tailscale, not over \(lan)")
        }

        s.sharePhone = false
        let off = try await call("/api/owner/info", key: key).0
        XCTAssertEqual(off, 404, "turned off on the Mac")
        s.sharePhone = true

        let gone = try await call("/api/owner/unpair", key: key, body: [:]).0
        XCTAssertEqual(gone, 200)
        let after = try await call("/api/owner/info", key: key).0
        XCTAssertEqual(after, 401, "an unpaired phone no longer gets in")

        // a page left open with its old key asks on: that does not close the door to pairing again
        for _ in 0..<12 { _ = try await call("/api/chats", key: key) }
        app.share.startPairing()
        let repaired = try await call("/api/owner/pair", body: ["code": try XCTUnwrap(app.share.pairing?.code)]).0
        XCTAssertEqual(repaired, 200)
    }
}
