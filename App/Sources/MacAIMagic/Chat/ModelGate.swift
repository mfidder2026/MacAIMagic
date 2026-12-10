import Foundation

/// The model writes as many answers at once as the engine has slots: one, unless the Studio runs agents side by side
/// (`capacity`). Conversations take turns here, first come first served, and only while the model writes: a conversation
/// that waits for the user's approval, or runs a command, leaves the model to the others.
@MainActor
final class ModelGate: ObservableObject {
    /// The conversations the model is writing for now.
    @Published private(set) var holders: [UUID] = []
    /// The first of them (the only one with one slot).
    var holder: UUID? { holders.first }
    /// The conversations waiting their turn, in order.
    @Published private(set) var waiting: [UUID] = []
    /// How many answers the engine writes at once (its --parallel).
    var capacity = 1 {
        didSet { admit() }
    }
    private var queue: [(ticket: UUID, owner: UUID, go: CheckedContinuation<Bool, Never>)] = []

    /// Waits for the model. True: it is yours, call `release` when the answer is written. False: the task was
    /// cancelled while waiting.
    func acquire(_ owner: UUID) async -> Bool {
        if Task.isCancelled { return false }
        if holders.count < max(1, capacity) {
            holders.append(owner)
            return true
        }
        let ticket = UUID()
        let got = await withTaskCancellationHandler {
            await withCheckedContinuation { (go: CheckedContinuation<Bool, Never>) in
                queue.append((ticket, owner, go))
                waiting = queue.map(\.owner)
            }
        } onCancel: {
            Task { @MainActor in self.leave(ticket) }
        }
        return got
    }

    /// The answer of `owner` is written (without an owner: the oldest holder's, as with one slot).
    func release(_ owner: UUID? = nil) {
        if let owner, let i = holders.firstIndex(of: owner) {
            holders.remove(at: i)
        } else if !holders.isEmpty {
            holders.removeFirst()
        }
        admit()
    }

    /// Lets waiting conversations in while there is a free slot.
    private func admit() {
        while holders.count < max(1, capacity), !queue.isEmpty {
            let next = queue.removeFirst()
            waiting = queue.map(\.owner)
            holders.append(next.owner)
            next.go.resume(returning: true)
        }
    }

    /// A cancelled wait leaves the queue (if it was still in it).
    private func leave(_ ticket: UUID) {
        guard let i = queue.firstIndex(where: { $0.ticket == ticket }) else { return }
        let gone = queue.remove(at: i)
        waiting = queue.map(\.owner)
        gone.go.resume(returning: false)
    }
}
