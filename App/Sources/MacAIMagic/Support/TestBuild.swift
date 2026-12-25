import Foundation

/// MacAIMagic Test: the same program beside the installed app, to try a version before it takes that app's place
/// (scripts/install_test_app.sh). It has a bundle id of its own (app.fremen.macaimagic.test), so macOS keeps its settings
/// and permissions apart, and folders, ports and Keychain items of its own. What works on its own or listens for others
/// stays off: scheduled tasks, the heartbeat, sharing, Telegram, the cluster helper and starting at login.
enum TestBuild {
    static let isActive: Bool = Bundle.main.object(forInfoDictionaryKey: "MacAIMagicTest") as? Bool == true

    /// The name of its folders (Application Support, Documents, Pictures); the installed app's is "MacAIMagic".
    static let name = "MacAIMagic Test"
    static var folderName: String { isActive ? name : "MacAIMagic" }

    /// The installed app's data, closed to everything the model can do in the test version.
    static func installedData(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [String] {
        ["Library/Application Support/MacAIMagic", "Library/Preferences/app.fremen.macaimagic.test.plist"].map { home.appendingPathComponent($0).path }
    }

    static func isInstalledData(_ path: String, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let own = CommandSandbox.real(installedData(home: home)[0]).lowercased(), path = CommandSandbox.real(path).lowercased()
        return path == own || path.hasPrefix(own + "/")
    }

    /// Ports of its own: the engines use the first three, the installed app has 8080-8082 and 8090.
    static let ports = ["port": 8180, "sharePort": 8190]
    /// Set back at every start.
    static let off = ["featureTelegram", "heartbeat", "shareEnabled", "sharePhone", "sharePhoneLAN", "autoStart", "clusterAllowLAN"]

    /// Before anything reads a setting.
    static func start(_ d: UserDefaults = .standard) {
        d.register(defaults: ports)
        for key in off { d.set(false, forKey: key) }
    }
}
