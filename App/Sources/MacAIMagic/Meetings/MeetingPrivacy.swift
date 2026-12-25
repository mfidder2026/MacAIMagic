import Foundation

/// Whether the engine may get a conversation: checked before every request to the model. It must run on this Mac alone,
/// be reachable from this Mac alone, and write nothing of what it reads to the disk.
enum MeetingPrivacy {
    enum Refusal: LocalizedError, Equatable {
        case elsewhere, cluster, network, diskCache
        var errorDescription: String? {
            switch self {
            case .elsewhere: return L("Het model draait niet op deze Mac. Een gesprek gaat daar niet heen.")
            case .cluster: return L("Het model is verdeeld over meer computers (Cluster). Een gesprek blijft op deze Mac: zet de helpers uit en start het model opnieuw.")
            case .network: return L("De engine is bereikbaar vanaf het netwerk. Zet het adres in de instellingen op 127.0.0.1 en start het model opnieuw.")
            case .diskCache: return L("Het model draait met Splash, dat het begin van een gesprek op de schijf bewaart. Stop het model en klik opnieuw op Verwerk; de app start het dan zonder.")
            }
        }
    }

    private static let here: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]

    /// `arguments`: what the engine was started with. `cluster`: helpers that take part.
    static func check(url: URL, arguments: [String], cluster: String?) throws {
        guard let host = url.host?.lowercased(), here.contains(host) else { throw Refusal.elsewhere }
        if cluster?.isEmpty == false || arguments.contains("--rpc") { throw Refusal.cluster }
        if let i = arguments.firstIndex(of: "--host"), i + 1 < arguments.count, !here.contains(arguments[i + 1].lowercased()) { throw Refusal.network }
        if arguments.contains("--persistent-cache") { throw Refusal.diskCache }
    }
}
