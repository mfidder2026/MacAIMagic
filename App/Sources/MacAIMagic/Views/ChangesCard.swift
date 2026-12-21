import SwiftUI

/// Puts files of an answer back: the chat gives it to its rows, which know nothing of the conversation.
struct RestoreFiles {
    /// Runs the putting back and records it in the answer. Gives the files that could not be put back.
    var run: @MainActor (FileChange) async throws -> [String]
}

private struct RestoreFilesKey: EnvironmentKey { static let defaultValue: RestoreFiles? = nil }
extension EnvironmentValues {
    var restoreFiles: RestoreFiles? {
        get { self[RestoreFilesKey.self] }
        set { self[RestoreFilesKey.self] = newValue }
    }
}

extension ConversationStore {
    /// Puts back what `change` did and adds that as a step to the answer `message` is part of, so it shows, can be undone,
    /// and is still there after a restart. The model hears it with the next question (ChatClient.noteChanges).
    @MainActor func restore(_ change: FileChange, message: ChatMessage.ID, in id: Conversation.ID, snapshots: FileSnapshots = .shared) async throws -> [String] {
        let r = try await snapshots.restore(change)
        guard let made = r.change else { return r.failed }
        update(id) { c in
            guard let i = c.messages.firstIndex(where: { $0.id == message }) else { return }
            let names = made.files.map(\.path)
            c.messages[i].activities.append(ToolActivity(label: names.count == 1 ? L("Teruggezet: \(names[0])") : L("\(names.count) bestanden teruggezet"),
                                                         done: true, output: names.prefix(200).joined(separator: "\n"), change: made))
            var notes = c.notes ?? [:]
            var known = notes["restored"].map { $0.components(separatedBy: ", ") } ?? []
            for n in names.prefix(40) where !known.contains(n) { known.append(n) }
            notes["restored"] = known.joined(separator: ", ")
            c.notes = notes
        }
        save()
        return r.failed
    }
}

/// What an answer changed in the work folder, under it: the files, their changes, and a button to put them back.
struct ChangesCard: View {
    /// The changes of the answer's steps, in order.
    let steps: [FileChange]
    /// Steps without a snapshot, with the reason of the first.
    var missing: (count: Int, why: String)? = nil
    @State private var open = false

    var body: some View {
        let total = FileChange.total(steps)
        let undo = steps.last.flatMap { $0.restore == true ? $0 : nil }
        VStack(alignment: .leading, spacing: 6) {
            if !total.isEmpty || undo != nil {
                HStack(spacing: 8) {
                    Button { open.toggle() } label: {
                        HStack(spacing: 6) {
                            Image(systemName: undo != nil && total.isEmpty ? "arrow.uturn.backward.circle" : "doc.badge.ellipsis").foregroundStyle(Theme.accent)
                            Text(title(total, undone: undo != nil)).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                            if !total.isEmpty {
                                Image(systemName: "chevron.right").font(.caption2.weight(.bold)).foregroundStyle(.tertiary).rotationEffect(.degrees(open ? 90 : 0))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(total.isEmpty)
                    Spacer()
                    if let undo { RestoreButton(changes: [undo], title: L("Maak ongedaan")) }
                    if !total.isEmpty { RestoreButton(changes: total, title: L("Zet alles terug")) }
                }
                if open { ForEach(total, id: \.folder) { ChangedFiles(change: $0) } }
            }
            if let missing {
                Text(missing.count == 1 ? L("Van 1 stap is geen momentopname: \(missing.why).") : L("Van \(missing.count) stappen is geen momentopname: \(missing.why)."))
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
        .padding(total.isEmpty && undo == nil ? 0 : 10)
        .background(.white.opacity(total.isEmpty && undo == nil ? 0 : 0.05), in: RoundedRectangle(cornerRadius: 10))
    }

    private func title(_ total: [FileChange], undone: Bool) -> String {
        let n = total.reduce(0) { $0 + $1.files.count + ($1.skipped?.count ?? 0) }
        if n == 0 { return L("Bestanden teruggezet") }
        return n == 1 ? L("1 bestand gewijzigd") : L("\(n) bestanden gewijzigd")
    }
}

/// The files of a change, each with its text changes behind a click.
struct ChangedFiles: View {
    let change: FileChange
    @State private var shown: String?
    @State private var text = ""
    @State private var all = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(all ? change.files : Array(change.files.prefix(30))) { f in
                Button { show(f) } label: {
                    HStack(spacing: 6) {
                        Text(f.before == nil ? "+" : f.after == nil ? "−" : "~").font(.callout.monospaced().weight(.bold))
                            .foregroundStyle(f.before == nil ? Theme.mint : f.after == nil ? Theme.pink : Theme.amber).frame(width: 12)
                        Text(f.path).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        if let a = f.added, let r = f.removed { Text("+\(a) −\(r)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary) }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(f.before == nil ? L("Nieuw") : f.after == nil ? L("Verwijderd") : L("Gewijzigd"))
                if shown == f.path {
                    ScrollView([.vertical, .horizontal]) { Text(Self.colored(text)).font(.caption.monospaced()).textSelection(.enabled).padding(8).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 260)
                        .background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                }
            }
            if !all && change.files.count > 30 {
                Button(L("Toon alle \(change.files.count) bestanden")) { all = true }.buttonStyle(.link).font(.caption)
            }
            if let big = change.skipped, !big.isEmpty {
                Text(L("Te groot om te bewaren, dus niet terug te zetten: \(big.prefix(5).joined(separator: ", "))")).font(.caption).foregroundStyle(Theme.amber)
            }
        }
    }

    private func show(_ f: FileChange.File) {
        if shown == f.path { shown = nil; return }
        text = "…"
        shown = f.path
        Task {
            let t: String
            do { t = try await FileSnapshots.shared.diff(f, folder: change.folder) } catch { t = L("Deze momentopname is er niet meer (na 30 dagen worden ze opgeruimd).") }
            if shown == f.path { text = t }
        }
    }

    /// Added lines green, removed ones red.
    static func colored(_ diff: String) -> AttributedString {
        var out = AttributedString()
        for (n, line) in diff.components(separatedBy: "\n").enumerated() {
            var a = AttributedString((n == 0 ? "" : "\n") + line)
            if line.hasPrefix("+") { a.foregroundColor = Theme.mint } else if line.hasPrefix("-") { a.foregroundColor = Theme.pink }
            else if line.hasPrefix("@@") { a.foregroundColor = Theme.accent }
            out += a
        }
        return out
    }
}

/// Puts files back after a question that names what would be lost.
struct RestoreButton: View {
    let changes: [FileChange]
    let title: String
    @Environment(\.restoreFiles) private var restore
    @State private var asking = false
    @State private var later: [String] = []
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        if let restore, changes.contains(where: { !$0.files.isEmpty }) {
            Button(title) { ask() }.controlSize(.small).disabled(busy)
                .confirmationDialog(L("Bestanden terugzetten?"), isPresented: $asking) {
                    Button(L("Zet terug"), role: .destructive) { go(restore) }
                    Button(L("Annuleer"), role: .cancel) {}
                } message: { Text(question) }
                .alert(L("Terugzetten"), isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
                    Button("OK") {}
                } message: { Text(problem ?? "") }
        }
    }

    private var question: String {
        let names = changes.flatMap(\.files).map(\.path)
        var t = names.prefix(8).joined(separator: "\n") + (names.count > 8 ? "\n" + L("en nog \(names.count - 8)") : "")
        if !later.isEmpty {
            t += "\n\n" + L("Daarna nog veranderd, dat gaat ook terug: \(later.prefix(8).joined(separator: ", ")).")
        }
        return t + "\n\n" + L("Je kunt dit daarna weer ongedaan maken.")
    }

    private func ask() {
        busy = true
        Task {
            defer { busy = false }
            do {
                later = []
                for c in changes { later += try await FileSnapshots.shared.plan(c).changedLater }
                asking = true
            } catch { problem = error.localizedDescription }
        }
    }

    private func go(_ restore: RestoreFiles) {
        busy = true
        Task {
            defer { busy = false }
            var failed: [String] = []
            do { for c in changes { failed += try await restore.run(c) } } catch { problem = error.localizedDescription; return }
            if !failed.isEmpty { problem = L("Niet teruggezet: \(failed.prefix(10).joined(separator: ", "))") }
        }
    }
}
