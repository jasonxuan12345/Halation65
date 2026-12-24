import Foundation
import Observation

enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en = "en"

    var id: String { rawValue }

    var nativeDisplayName: String {
        switch self {
        case .system: L10n.tr("lang.follow_system")
        case .zhHans: "简体中文"
        case .en: "English"
        }
    }
}

@Observable @MainActor
final class AppLanguageManager {
    static let shared = AppLanguageManager()

    private static let storageKey = "appLanguage"

    private static var isTestHarness: Bool {
        ProcessInfo.processInfo.arguments.contains("--ui-testing")
            || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var language: AppLanguage {
        didSet { UserDefaults.standard.set(language.rawValue, forKey: Self.storageKey) }
    }

    private init() {
        if let raw = UserDefaults.standard.string(forKey: Self.storageKey),
           let stored = AppLanguage(rawValue: raw) {
            language = stored
        } else if Self.isTestHarness {
            language = .zhHans
        } else {
            language = .system
        }
    }

    var effectiveLocale: Locale {
        switch language {
        case .system: .autoupdatingCurrent
        case .zhHans: Locale(identifier: "zh-Hans")
        case .en: Locale(identifier: "en")
        }
    }

    var effectiveBundle: Bundle {
        switch language {
        case .system: .main
        case .zhHans, .en:
            let code = language.rawValue
            if let path = Bundle.main.path(forResource: code, ofType: "lproj"),
               let bundle = Bundle(path: path) {
                return bundle
            }
            return .main
        }
    }

    func localized(_ key: String, defaultValue: String? = nil) -> String {
        let _ = language
        let fallback = defaultValue ?? key
        let value = effectiveBundle.localizedString(forKey: key, value: fallback, table: nil)
        return value
    }

    func localized(_ key: String, args: [CVarArg]) -> String {
        let _ = language
        let format = effectiveBundle.localizedString(forKey: key, value: key, table: nil)
        return String(format: format, locale: effectiveLocale, arguments: args)
    }

    func localizedCount(_ key: String, count: Int) -> String {
        let _ = language
        let format = effectiveBundle.localizedString(forKey: key, value: key, table: nil)
        return String.localizedStringWithFormat(format, count)
    }
}

enum L10n {
    @MainActor static func tr(_ key: String) -> String {
        AppLanguageManager.shared.localized(key)
    }

    @MainActor static func tr(_ key: String, _ args: CVarArg...) -> String {
        AppLanguageManager.shared.localized(key, args: args)
    }

    @MainActor static func plural(_ key: String, count: Int) -> String {
        AppLanguageManager.shared.localizedCount(key, count: count)
    }
}