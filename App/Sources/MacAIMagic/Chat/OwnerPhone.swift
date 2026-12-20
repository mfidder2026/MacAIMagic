import Foundation
import AppKit
import CryptoKit
import CoreImage.CIFilterBuiltins
import Network

/// A phone the owner paired (Instellingen → Delen → Je telefoon). Only the hash of its key is kept here; the key itself
/// stays in the phone's browser.
struct OwnerDevice: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var hash: String
    var added = Date()
    var lastSeen: Date?
}

/// The code the Mac shows to pair a phone: valid once, for ten minutes.
struct PairingOffer: Equatable {
    var code: String
    var until: Date
}

/// The owner's own phone: all the owner's conversations, with the same tools and approvals as on the Mac, over
/// Tailscale. A key that gives this much must not cross a network where others listen, and the page is plain HTTP:
/// Tailscale encrypts it end to end between the owner's own devices, a Wi-Fi network does not. Over the Mac's own Wi-Fi
/// network only when the owner turns that on (Ook via Wi-Fi), never from the internet.
extension ShareServer {
    nonisolated static let pairingTime: TimeInterval = 600

    // MARK: - devices

    nonisolated static func loadDevices() -> [OwnerDevice] {
        guard let data = UserDefaults.standard.data(forKey: "shareOwnerDevices") else { return [] }
        return (try? JSONDecoder().decode([OwnerDevice].self, from: data)) ?? []
    }

    func setDevices(_ list: [OwnerDevice]) {
        devices = list
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: "shareOwnerDevices")
    }

    /// A new pairing code; an earlier one no longer works.
    func startPairing() {
        pairing = PairingOffer(code: Self.newCode(), until: Date().addingTimeInterval(Self.pairingTime))
    }

    func unpair(_ id: OwnerDevice.ID) {
        if let d = devices.first(where: { $0.id == id }) { AppLog.info("Delen", "telefoon ontkoppeld: \(d.name)") }
        setDevices(devices.filter { $0.id != id })
        activity.forget(Connections.phoneID(id))
    }

    /// 32 random bytes, as hex: the phone's key.
    nonisolated static func newToken() -> String {
        var g = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined()
    }

    nonisolated static func hash(_ token: String) -> String {
        SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The device whose key this is (compared as hashes, in constant time).
    nonisolated static func device(for token: String?, in list: [OwnerDevice]) -> OwnerDevice? {
        guard let token, token.count == 64 else { return nil }
        let h = Array(hash(token).utf8)
        return list.first { d in
            let k = Array(d.hash.utf8)
            return k.count == h.count && zip(k, h).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
        }
    }

    // MARK: - Tailscale

    /// Tailscale's addresses: 100.64.0.0/10 and fd7a:115c:a1e0::/48. The Mac itself (loopback) counts too.
    nonisolated static func isTailscaleOrLocal(_ address: String) -> Bool {
        var a = address.lowercased()
        if a.hasPrefix("::ffff:") { a = String(a.dropFirst(7)) }
        if a == "127.0.0.1" || a == "::1" { return true }
        if a.hasPrefix("fd7a:115c:a1e0:") { return true }
        let parts = a.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        return parts.count == 4 && parts[0] == 100 && (parts[1] & 0xC0) == 64
    }

    /// The request came from one of the owner's devices over Tailscale (or from this Mac): both the sender and the Mac's
    /// address it reached are Tailscale's (or loopback). Over the local network a phone is refused, even with its key.
    nonisolated static func viaTailscale(remote: String, local: String?) -> Bool {
        isTailscaleOrLocal(remote) && (local.map(isTailscaleOrLocal) ?? false)
    }

    /// An address on a local network: 10/8, 172.16/12, 192.168/16, link-local (169.254/16, fe80::/10) and IPv6's own
    /// private range (fc00::/7). Not the internet, and not Tailscale's 100.64/10.
    nonisolated static func isLocalNetwork(_ address: String) -> Bool {
        var a = address.lowercased()
        if a.hasPrefix("::ffff:") { a = String(a.dropFirst(7)) }
        if a.contains(":") {
            guard let head = a.split(separator: ":", omittingEmptySubsequences: false).first, let w = UInt16(head, radix: 16) else { return false }
            return (w & 0xFFC0) == 0xFE80 || (w & 0xFE00) == 0xFC00
        }
        let p = a.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
        guard p.count == 4 else { return false }
        return p[0] == 10 || (p[0] == 172 && (p[1] & 0xF0) == 16) || (p[0] == 192 && p[1] == 168) || (p[0] == 169 && p[1] == 254)
    }

    /// Whether a phone's request may be answered: over Tailscale (or from this Mac) always; over the local network only
    /// when the owner turned that on, and then only from the same kind of network the Mac was reached on.
    nonisolated static func ownerAllowed(remote: String, local: String?, lan: Bool) -> Bool {
        if viaTailscale(remote: remote, local: local) { return true }
        return lan && isLocalNetwork(remote) && (local.map(isLocalNetwork) ?? false)
    }

    /// The addresses a phone can open: Tailscale's first (it works at home and away), then the Wi-Fi ones when that is
    /// on, by number before the Mac's .local name (not every phone finds that name).
    nonisolated static func phoneAddresses(port: Int, lan: Bool) -> [String] {
        var out = tailscaleAddress().map { ["http://\($0):\(port)"] } ?? []
        if lan {
            let wifi = addresses(port: port)
            out += wifi.filter { !$0.contains(".local:") } + wifi.filter { $0.contains(".local:") }
        }
        return out
    }

    /// This Mac's Tailscale address (IPv4), when Tailscale is on.
    nonisolated static func tailscaleAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), (i.ifa_flags & UInt32(IFF_UP)) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if ip != "127.0.0.1" && isTailscaleOrLocal(ip) { return ip }
        }
        return nil
    }

    /// The address the phone opens to pair, as a QR code: the code goes along after #, so it never reaches a log.
    nonisolated static func pairingURL(address: String, port: Int, code: String) -> String {
        pairingURL(base: "http://\(address):\(port)", code: code)
    }

    nonisolated static func pairingURL(base: String, code: String) -> String { base + "/#pair=" + code }

    nonisolated static func qrCode(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: image)
        let out = NSImage(size: rep.size)
        out.addRepresentation(rep)
        return out
    }

    // MARK: - requests

    func ownerRequest(_ r: HTTPRequest, path: String, on conn: NWConnection, client: String, local: String?) async {
        guard Settings.shared.sharePhone else {
            await HTTPResponse.json(conn, status: 404, ["error": ["message": "Je telefoon staat uit op de Mac (Instellingen → Delen).", "type": "phone_off"]])
            return
        }
        let lan = Settings.shared.sharePhoneLAN
        guard Self.ownerAllowed(remote: client, local: local, lan: lan) else {
            AppLog.error("Delen", "telefoon geweigerd: \(client) kwam niet via Tailscale" + (lan ? " of het eigen netwerk" : ""))
            await HTTPResponse.json(conn, status: 403, ["error": ["message": lan ? "Je eigen gesprekken zijn alleen via Tailscale of je eigen Wi-Fi-netwerk te bereiken."
                                                                                 : "Je eigen gesprekken zijn alleen via Tailscale te bereiken, of via Wi-Fi als dat op de Mac aanstaat.",
                                                                    "type": "not_tailscale"]])
            return
        }
        let body = (try? JSONSerialization.jsonObject(with: r.body)) as? [String: Any] ?? [:]
        if path == "/api/owner/pair" && r.method == "POST" {
            // a pairing code can be guessed (12 characters): ten wrong ones close the door for ten minutes
            if blocked(client) {
                await HTTPResponse.json(conn, status: 429, ["error": ["message": "Te vaak een verkeerde code. Probeer het over 10 minuten opnieuw."]])
                return
            }
            guard let offer = pairing, offer.until > Date(), Self.codeMatches(body["code"] as? String, offer.code) else {
                failed(client)
                await HTTPResponse.json(conn, status: 401, ["error": ["message": "Deze koppelcode klopt niet of is verlopen. Maak op de Mac een nieuwe.", "type": "bad_pairing"]])
                return
            }
            pairing = nil
            let token = Self.newToken()
            let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let device = OwnerDevice(name: name.isEmpty ? "Telefoon" : String(name.prefix(40)), hash: Self.hash(token), lastSeen: Date())
            setDevices(devices + [device])
            AppLog.info("Delen", "telefoon gekoppeld: \(device.name) (\(client))")
            await HTTPResponse.json(conn, status: 200, ["token": token, "device": device.name])
            return
        }
        // a key cannot be guessed (32 random bytes): a wrong one is an old one (unpaired, or from before), and does not
        // close the door to a phone that pairs again from the same address
        guard let device = Self.device(for: r.headers["x-owner"], in: devices) else {
            await HTTPResponse.json(conn, status: 401, ["error": ["message": "Deze telefoon is niet (meer) gekoppeld.", "type": "unpaired"]])
            return
        }
        // when it was last used, kept at most once a minute
        if device.lastSeen.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            setDevices(devices.map { $0.id == device.id ? { var d = $0; d.lastSeen = Date(); return d }($0) : $0 })
        }
        requests += 1
        activity.saw(Connections.phoneID(device.id), name: device.name, kind: .phone)
        switch path {
        case "/api/owner/info":
            let model = app?.engine.model ?? app?.selectedModel
            await HTTPResponse.json(conn, status: 200, ["name": Host.current().localizedName ?? "MacAIMagic", "owner": true,
                                                        "device": device.name, "model": model?.name ?? "",
                                                        "running": app?.engine.state.isRunning ?? false, "vision": model?.vision != nil,
                                                        "version": Paths.appVersion ?? ""])
        case "/api/owner/unpair" where r.method == "POST":
            unpair(device.id)
            await HTTPResponse.json(conn, status: 200, ["ok": true])
        case "/api/folders", "/api/chats":
            await webAPI(r, path: path, on: conn, owner: true)
        default:
            if path.hasPrefix("/api/chats/") { await webAPI(r, path: path, on: conn, owner: true) }
            else { await HTTPResponse.json(conn, status: 404, ["error": ["message": "Onbekend adres: \(path)"]]) }
        }
    }

    /// A message from the phone, as the input field on the Mac sends it: after the step the model is at when it works,
    /// as the Studio's director for a director, and the model loads first when it is not running.
    func ownerSend(_ prompt: String, attachments: [Attachment], in id: Conversation.ID) {
        guard let app else { return }
        let chat = app.chat, store = app.store
        if chat.isBusy(id) {
            chat.queue(text: prompt, attachments: attachments, in: id)
            return
        }
        if let c = store.conversations.first(where: { $0.id == id }), c.studioRole == StudioDefaults.lead, c.studioLead == nil {
            Task { await app.studio.resume(id, text: prompt) }
            return
        }
        Task { @MainActor in
            if !app.engine.state.isRunning {
                // started for a question, as on the Mac: not by a task, so it is not stopped when the tasks are done
                let byTasks = app.modelStartedByTasks
                let ready = await app.ensureModel()
                if !byTasks { app.modelStartedByTasks = false }
                guard ready else {
                    store.update(id) { c in
                        c.messages.append(ChatMessage(role: .user, text: prompt))
                        var m = ChatMessage(role: .assistant, text: "")
                        m.error = L("Het model kon niet starten op de Mac.")
                        c.messages.append(m)
                    }
                    return
                }
            }
            chat.modelName = app.engine.model?.name ?? app.selectedModel?.name ?? chat.modelName
            chat.send(text: prompt, attachments: attachments, in: id, store: store, baseURL: app.engine.baseURL)
        }
    }
}
