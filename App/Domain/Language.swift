import Foundation
import os

enum AppLanguage: String, CaseIterable, Sendable {
    case system, ru, en

    var title: String {
        switch self {
        case .system: tr("Как в системе", "System default")
        case .ru: "Русский"
        case .en: "English"
        }
    }

    var isRussian: Bool {
        switch self {
        case .system: Locale.preferredLanguages.first?.hasPrefix("ru") == true
        case .ru: true
        case .en: false
        }
    }

    var locale: Locale { Locale(identifier: isRussian ? "ru_RU" : "en_US") }

    private static let selected = OSAllocatedUnfairLock(initialState:
        AppLanguage(rawValue: UserDefaults.standard.string(forKey: "language") ?? "") ?? .system)

    static var current: Self {
        get { selected.withLock { $0 } }
        set { selected.withLock { $0 = newValue } }
    }
}

/// UI strings are paired at the point of use. Content and user-defined names never pass through here.
func tr(_ ru: String, _ en: String) -> String { AppLanguage.current.isRussian ? ru : en }

enum Product {
    static let name = "Capyko"
    static let authorChannel = URL(string: "https://t.me/tiredaboutai")!
    static let authorWebsite = URL(string: "https://tired.solutions/")!
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1" }
}
