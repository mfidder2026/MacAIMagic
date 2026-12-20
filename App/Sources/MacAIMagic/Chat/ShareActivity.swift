import Foundation

/// Who uses the shared page right now. The page asks the Mac something every 8 seconds while it is open and in front,
/// so a phone or a colleague whose last question is under 20 seconds old is connected. A phone that locks, or goes to
/// another app, stops asking and drops off after those 20 seconds.
struct Connections: Equatable {
    enum Kind: Equatable { case phone, colleague, program }

    struct Peer: Equatable, Identifiable {
        var id: String
        /// The phone's name, or the address a colleague or a program came from.
        var name: String
        var kind: Kind
        var last: Date
    }

    static let window: TimeInterval = 20
    private(set) var peers: [String: Peer] = [:]

    /// Notes a request. True when this one was not connected yet; a request from someone already connected only moves
    /// the time on, so the window is not redrawn for every question.
    mutating func saw(_ id: String, name: String, kind: Kind, at now: Date) -> Bool {
        let new = peers[id] == nil || peers[id]?.name != name
        peers[id] = Peer(id: id, name: name, kind: kind, last: now)
        return new
    }

    /// Who has been quiet for longer than the window: they are no longer connected.
    mutating func prune(at now: Date) -> [Peer] {
        let gone = peers.values.filter { now.timeIntervalSince($0.last) > Self.window }
        for p in gone { peers[p.id] = nil }
        return gone
    }

    mutating func forget(_ id: String) -> Bool { peers.removeValue(forKey: id) != nil }

    /// Phones first, then colleagues, then programs, each by name.
    var connected: [Peer] {
        func rank(_ k: Kind) -> Int { k == .phone ? 0 : k == .colleague ? 1 : 2 }
        return peers.values.sorted { (rank($0.kind), $0.name) < (rank($1.kind), $1.name) }
    }

    static func phoneID(_ device: OwnerDevice.ID) -> String { "phone:" + device.uuidString }
}

/// The connections as the window shows them: published only when someone connects or drops off, not at every request.
@MainActor
final class ShareActivity: ObservableObject {
    @Published private(set) var connected: [Connections.Peer] = []
    /// Called with who dropped off, so a phone's "laatst" can say when it was last there.
    var onGone: (([Connections.Peer]) -> Void)?
    private var list = Connections()
    private var pruning: Task<Void, Never>?

    func saw(_ id: String, name: String, kind: Connections.Kind) {
        if list.saw(id, name: name, kind: kind, at: Date()) { connected = list.connected }
        guard pruning == nil else { return }
        pruning = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                if self.prune() { self.pruning = nil; return }
            }
        }
    }

    func forget(_ id: String) {
        if list.forget(id) { connected = list.connected }
    }

    func clear() {
        pruning?.cancel()
        pruning = nil
        list = Connections()
        if !connected.isEmpty { connected = [] }
    }

    /// Drops who went quiet; true when nobody is left, so the check can stop.
    private func prune() -> Bool {
        let gone = list.prune(at: Date())
        if !gone.isEmpty {
            connected = list.connected
            onGone?(gone)
        }
        return list.peers.isEmpty
    }
}
