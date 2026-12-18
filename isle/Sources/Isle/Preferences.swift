import Foundation

enum Preferences {
    private static let defaults = UserDefaults.standard

    static let initial: [String: Any] = [
        "expandOnHover": false,
        "hideFromCapture": false,
        "compactSide": 72.0,
        "alert.audio": true,
        "alert.battery": true,
        "alert.downloads": true,
        "alert.calendar": true,
        "alert.agentDone": true,
        "alert.charging": true,
        "alert.levels": true,
        "music.show": true,
        "music.tint": true,
        "music.hideBrowsers": false,
        "agents.quietInFront": true,
        "agents.sounds": false,
        "agents.limits": true,
        "shelf.keepDays": 0,
        "clipboard.enabled": true,
        "clipboard.limit": 30,
        "timer.sound": "Glass",
    ]

    static func register() {
        defaults.register(defaults: initial)
    }

    static func bool(_ key: String) -> Bool { defaults.bool(forKey: key) }
    static func int(_ key: String) -> Int { defaults.integer(forKey: key) }
    static func double(_ key: String) -> Double { defaults.double(forKey: key) }
    static func string(_ key: String) -> String { defaults.string(forKey: key) ?? "" }

    static var expandOnHover: Bool { bool("expandOnHover") }
    static func alert(_ key: String) -> Bool { bool("alert.\(key)") }

    static let browsers: Set<String> = [
        "com.apple.Safari", "com.google.Chrome", "company.thebrowser.Browser", "org.mozilla.firefox",
        "com.microsoft.edgemac", "com.brave.Browser", "com.operasoftware.Opera", "ru.yandex.desktop.yandex-browser",
        "com.vivaldi.Vivaldi", "app.zen-browser.zen",
    ]
}
