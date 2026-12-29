import Foundation
import CryptoKit

/// Splash (github.com/incoai/splash, Apache-2.0): a second engine for Apple silicon, M3 or newer on macOS 26.4 or later.
/// It runs some of MacAIMagic's models (Qwen3.6 and its Heretic, Qwen3.8-27B, Qwen3.8-Flash-Next, Qwen4-35B-A3B, Inkling-2-Mini,
/// Muse Glimmer 1.5, Mistral 5 Nano) with a trained DFlash2
/// draft and Metal kernels of its own: measured on the M3 Max with Qwen3.6, as fast on Dutch prose and 40-100% faster on
/// code and thinking than MacAIMagic's own engine (docs/RESEARCH.md section 32). It is not in the app: the user installs
/// it (about 120 MB, 378 MB unpacked) and the app fetches the version it was tested with, checked by its sha256.
///
/// It lives in Paths.appSupport/Splash: <version>/ is the unpacked release, home/ the HOME it runs with, so its prepared
/// models, locks and caches stay there (apart from a Splash the user may have installed, and on the USB drive for the
/// portable app).
@MainActor
final class SplashRuntime: ObservableObject {
    static let shared = SplashRuntime()

    enum State: Equatable {
        /// this Mac cannot run it, with the reason
        case unavailable(String)
        case notInstalled
        case installing(String)
        case installed
        case failed(String)
    }

    @Published private(set) var state: State = .notInstalled

    /// The version in the catalog: the one MacAIMagic was tested with.
    let download: EngineDownload?

    init(download: EngineDownload? = ModelCatalog.shared.engine("splash"), system: SystemInfo? = nil) {
        self.download = download
        refresh(system: system)
    }

    /// Why this Mac cannot run Splash, or nil when it can (its own check at start says the same: Apple GPU family 9).
    nonisolated static func unavailableReason(chip: String, os: OperatingSystemVersion) -> String? {
        guard let generation = SystemInfo.generation(of: chip), generation >= 3 else {
            return L("Splash heeft een Apple M3 of nieuwer nodig; deze Mac heeft een \(chip).")
        }
        guard os.majorVersion > 26 || (os.majorVersion == 26 && os.minorVersion >= 4) else {
            return L("Splash heeft macOS 26.4 of nieuwer nodig.")
        }
        return nil
    }

    static var folder: URL { Paths.appSupport.appendingPathComponent("Splash", isDirectory: true) }
    /// The HOME Splash runs with: its data folder (~/Library/Application Support/Splash) and caches land here.
    static var home: URL { folder.appendingPathComponent("home", isDirectory: true) }
    var root: URL? { download.map { Self.folder.appendingPathComponent($0.version, isDirectory: true) } }
    var python: URL? { root?.appendingPathComponent("python/bin/python3") }
    var launcher: URL? { root?.appendingPathComponent("install/launcher.py") }
    var version: String? { download?.version }

    var isInstalled: Bool {
        guard let root, let python else { return false }
        return FileManager.default.fileExists(atPath: root.appendingPathComponent("release.json").path)
            && FileManager.default.isExecutableFile(atPath: python.path)
    }

    /// The Mac can run it, it is installed, and the switch is on.
    var usable: Bool { state == .installed && Settings.shared.splash }

    /// Releases of Splash in `folder` other than `keep`: what an earlier MacAIMagic installed. Only a folder holding a
    /// release.json counts, so `home` (the prepared models and caches) and anything else stay.
    nonisolated static func otherVersions(in folder: URL, keep: String) -> [URL] {
        let fm = FileManager.default
        let items = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return items.filter {
            $0.lastPathComponent != keep && $0.lastPathComponent != "home" && !$0.lastPathComponent.hasPrefix(".")
                && fm.fileExists(atPath: $0.appendingPathComponent("release.json").path)
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// After an update of MacAIMagic that names a newer Splash: install it when an earlier one is there and the switch is
    /// on, so the models that ran on Splash keep doing so (otherwise they would run on the own engine until the user
    /// installed it again by hand). The download happens in the background; until it is done the own engine runs them.
    /// When the new version is there already (unpacked by hand, or an install that stopped before cleaning up), only the
    /// earlier releases go.
    func upgradeIfNeeded() async {
        guard let download else { return }
        refresh()
        let older = Self.otherVersions(in: Self.folder, keep: download.version)
        guard !older.isEmpty else { return }
        if state == .installed {
            for old in older { try? FileManager.default.removeItem(at: old) }
        } else if state == .notInstalled, Settings.shared.splash {
            AppLog.info("splash", "an earlier version is installed: installing \(download.version)")
            await install()
        }
    }

    func refresh(system: SystemInfo? = nil) {
        let sys = system ?? SystemInfo.current()
        if let reason = Self.unavailableReason(chip: sys.chip, os: ProcessInfo.processInfo.operatingSystemVersion) {
            state = .unavailable(reason)
        } else if download == nil {
            state = .unavailable(L("Deze versie van MacAIMagic kent geen Splash-versie."))
        } else if case .installing = state {
            return
        } else {
            state = isInstalled ? .installed : .notInstalled
        }
    }

    /// Download, check and unpack the catalog's version, then let Splash check this Mac itself.
    func install() async {
        guard let download, let root else { return }
        if case .installing = state { return }
        state = .installing(L("Splash downloaden (\(download.size.gb))…"))
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            let (tmp, response) = try await URLSession.shared.download(from: URL(string: download.url)!)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(L("De server gaf geen Splash-download.")) }
            state = .installing(L("Splash controleren…"))
            let sha = try await Task.detached { try Self.sha256(of: tmp) }.value
            guard sha == download.sha256 else {
                try? fm.removeItem(at: tmp)
                throw Failure(L("De download klopt niet (een andere checksum); er is niets geïnstalleerd."))
            }
            state = .installing(L("Splash uitpakken…"))
            let unpack = Self.folder.appendingPathComponent(".unpack", isDirectory: true)
            try? fm.removeItem(at: unpack)
            try fm.createDirectory(at: unpack, withIntermediateDirectories: true)
            guard await Self.run("/usr/bin/tar", ["-xzf", tmp.path, "-C", unpack.path]).code == 0 else {
                throw Failure(L("Uitpakken van Splash is niet gelukt."))
            }
            try? fm.removeItem(at: tmp)
            // the tarball holds one folder, splash-<version>-arm64-macos26
            guard let top = try fm.contentsOfDirectory(at: unpack, includingPropertiesForKeys: nil).first(where: {
                fm.fileExists(atPath: $0.appendingPathComponent("release.json").path)
            }) else { throw Failure(L("Het Splash-pakket heeft een onverwachte vorm.")) }
            try? fm.removeItem(at: root)
            try fm.moveItem(at: top, to: root)
            try? fm.removeItem(at: unpack)
            try fm.createDirectory(at: Self.home, withIntermediateDirectories: true)
            // its own check of the GPU and macOS, the same one `splash serve` makes
            let check = await Self.run(root.appendingPathComponent("engine/splash").path, ["device-check"], home: Self.home)
            guard check.code == 0 else {
                throw Failure(L("Splash kan op deze Mac niet draaien: \(check.output.trimmingCharacters(in: .whitespacesAndNewlines))"))
            }
            // the release an earlier MacAIMagic used is not needed any more (its prepared models and caches in home stay)
            for old in Self.otherVersions(in: Self.folder, keep: download.version) { try? fm.removeItem(at: old) }
            state = .installed
        } catch let failure as Failure {
            state = .failed(failure.text)
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    /// Remove Splash: the release, its home with prepared models and caches. Drafts stay with their models.
    func remove() {
        try? FileManager.default.removeItem(at: Self.folder)
        refresh()
    }

    /// What the Splash folder takes on disk.
    func sizeOnDisk() -> UInt64 {
        guard let e = FileManager.default.enumerator(at: Self.folder, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return 0 }
        var total: UInt64 = 0
        for case let url as URL in e {
            total += UInt64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    struct Failure: Error { let text: String; init(_ t: String) { text = t } }

    nonisolated static func sha256(of url: URL) throws -> String {
        let h = try FileHandle(forReadingFrom: url)
        defer { try? h.close() }
        var hasher = SHA256()
        while let chunk = try h.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Runs a command and gives its exit code and everything it wrote. Reads while the command runs: a pipe holds 64 KB, and
    /// a command that writes more waits until somebody reads, so reading after its end would wait forever.
    nonisolated static func run(_ exe: String, _ args: [String], home: URL? = nil) async -> (code: Int32, output: String) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                if let home {
                    var env = ProcessInfo.processInfo.environment
                    env["HOME"] = home.path
                    p.environment = env
                }
                let pipe = Pipe()
                p.standardOutput = pipe
                p.standardError = pipe
                do { try p.run() } catch {
                    cont.resume(returning: (-1, error.localizedDescription))
                    return
                }
                let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                p.waitUntilExit()
                cont.resume(returning: (p.terminationStatus, out))
            }
        }
    }
}
