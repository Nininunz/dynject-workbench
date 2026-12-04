// What the install review says about the apps a tweak runs in (docs/install-approval.md, "what a tweak
// inherits"). Workbench does not know what permissions an app holds, and nothing here says it checked.
import Foundation

public enum AppKind: String, Sendable, CaseIterable {
    case browser, mail, messaging, passwordManager, terminal, finance

    /// What follows "<app> is ". Plain words; no claim about a grant.
    func line(for name: String, fromCategory: Bool) -> String {
        switch self {
        case .browser: return "\(name) is a browser: that includes the pages you open and the passwords you type into them."
        case .mail: return "\(name) is a mail app: that includes your messages and the accounts it is signed in to."
        case .messaging:
            return fromCategory
                ? "\(name) is listed as a social or messaging app: that includes your conversations."
                : "\(name) is a messaging app: that includes your conversations."
        case .passwordManager: return "\(name) is a password manager: that includes the passwords it shows or fills in."
        case .terminal: return "\(name) is a terminal: that includes the commands you run and what they print."
        case .finance: return "\(name) is listed as a finance app: that includes the account and payment details it shows."
        }
    }
}

public struct TweakReach: Equatable, Sendable {
    public static let general = "This tweak runs inside the apps it is enabled for and can do whatever they can: "
        + "see what they show, read what you type into them, and use any access you have given them."

    /// Apps from Workbench's own list that load the tweak once this plan is carried out: the ones picked in the
    /// review and the ones rules already in the config enable it for.
    public var apps: [InstalledApp] = []
    /// One line per app of a named kind. An app without one is not thereby safe.
    public var kindLines: [String] = []

    public init(apps: [InstalledApp] = [], kindLines: [String] = []) {
        self.apps = apps
        self.kindLines = kindLines
    }

    /// The heading never says "all": a rule can match processes Workbench does not list.
    public var appsLine: String {
        apps.isEmpty
            ? "Apps Workbench knows about that will load it: none yet. A config rule can reach processes it does not list."
            : "Apps Workbench knows about that will load it: \(apps.map(\.displayName).joined(separator: ", ")). "
                + "A config rule can reach processes it does not list."
    }

    /// The block for `dw` and the review sheet.
    public var lines: [String] { [Self.general, appsLine] + kindLines }

    /// Bundle identifiers of well-known apps, lowercased. A variant with a further component also matches
    /// (com.google.chrome.beta). Short on purpose: no match means no extra line.
    static let table: [(AppKind, [String])] = [
        (.mail, ["com.apple.mail", "com.microsoft.outlook", "com.readdle.smartemail-mac", "com.freron.mailmate",
                 "org.mozilla.thunderbird", "com.superhuman.electron", "it.bloop.airmail2"]),
        (.browser, ["com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "org.mozilla.firefox",
                    "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "com.microsoft.edgemac",
                    "com.brave.browser", "company.thebrowser.browser", "company.thebrowser.dia",
                    "com.operasoftware.opera", "com.vivaldi.vivaldi", "com.kagi.kagimacos", "org.chromium.chromium",
                    "app.zen-browser.zen", "com.duckduckgo.macos.browser"]),
        (.messaging, ["com.apple.mobilesms", "org.whispersystems.signal-desktop", "net.whatsapp.whatsapp",
                      "ru.keepcoder.telegram", "com.tdesktop.telegram", "com.tinyspeck.slackmacgap", "com.hnc.discord",
                      "com.microsoft.teams2", "us.zoom.xos", "com.facebook.archon"]),
        (.passwordManager, ["com.apple.passwords", "com.apple.keychainaccess", "com.1password.1password",
                            "com.agilebits.onepassword7", "com.bitwarden.desktop", "org.keepassxc.keepassxc",
                            "com.lastpass.lastpassmacdesktop"]),
        (.terminal, ["com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
                     "dev.warp.warp-stable", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper"]),
    ]
    static let categories: [String: AppKind] = [
        "public.app-category.social-networking": .messaging,
        "public.app-category.finance": .finance,
    ]

    /// The table first, then the category the app's own Info.plist declares. `fromCategory` is true for the latter.
    public static func kind(bundleID: String, category: String?) -> (kind: AppKind, fromCategory: Bool)? {
        let id = bundleID.lowercased()
        for (kind, ids) in table where ids.contains(where: { id == $0 || id.hasPrefix($0 + ".") }) {
            return (kind, false)
        }
        if let category, let kind = categories[category.lowercased()] { return (kind, true) }
        return nil
    }

    /// LSApplicationCategoryType from the bundle's Info.plist. Many apps declare none.
    public static func category(bundlePath: String) -> String? {
        for relative in ["Contents/Info.plist", "Info.plist"] {
            let path = (bundlePath as NSString).appendingPathComponent(relative)
            guard let data = FileManager.default.contents(atPath: path), data.count <= 4 * 1024 * 1024,
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            return plist["LSApplicationCategoryType"] as? String
        }
        return nil
    }

    public static func describe(_ apps: [InstalledApp],
                                category: (InstalledApp) -> String? = { TweakReach.category(bundlePath: $0.bundlePath) }) -> TweakReach {
        var seen = Set<String>(), unique: [InstalledApp] = []
        for app in apps where seen.insert(app.id).inserted { unique.append(app) }
        let lines = unique.compactMap { app -> String? in
            kind(bundleID: app.bundleID, category: category(app)).map { $0.kind.line(for: app.displayName, fromCategory: $0.fromCategory) }
        }
        return TweakReach(apps: unique, kindLines: lines)
    }
}
