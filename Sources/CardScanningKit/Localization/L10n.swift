import Foundation
import SwiftUI

/// Supported interface languages. `system` follows the device language and
/// falls back to English when the device language isn't supported.
public nonisolated enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case system
    case en
    case tr
    case ru
    case de
    case fr
    case es

    public static let storageKey = "businesscard.appLanguage"

    public var id: String { rawValue }

    /// Native-language display name shown in the picker.
    public var displayName: String {
        switch self {
        case .system: return I18n.string("language.system")
        case .en: return "English"
        case .tr: return "Türkçe"
        case .ru: return "Русский"
        case .de: return "Deutsch"
        case .fr: return "Français"
        case .es: return "Español"
        }
    }

    /// The 2-letter code actually used for lookups.
    public var resolvedCode: String {
        guard self == .system else { return rawValue }
        let preferred = Locale.preferredLanguages.first ?? "en"
        let code = String(preferred.prefix(2)).lowercased()
        return I18n.supported.contains(code) ? code : "en"
    }

    /// Locale used for dates and other formatters.
    public var locale: Locale {
        self == .system ? Locale.autoupdatingCurrent : Locale(identifier: rawValue)
    }
}

/// Nonisolated string lookup so services, enums, and error types can
/// localize without touching the main actor.
public nonisolated enum I18n {
    public static let supported: Set<String> = ["en", "tr", "ru", "de", "fr", "es"]

    public static func currentCode() -> String {
        let raw = UserDefaults.standard.string(forKey: AppLanguage.storageKey) ?? AppLanguage.system.rawValue
        return (AppLanguage(rawValue: raw) ?? .system).resolvedCode
    }

    public static func string(_ key: String) -> String {
        string(key, code: currentCode())
    }

    public static func string(_ key: String, code: String) -> String {
        let table: [String: String]
        switch code {
        case "tr": table = I18nTR.table
        case "ru": table = I18nRU.table
        case "de": table = I18nDE.table
        case "fr": table = I18nFR.table
        case "es": table = I18nES.table
        default: table = I18nEN.table
        }
        return table[key] ?? I18nEN.table[key] ?? key
    }
}

/// Observable language store. View bodies that call `tr()` read the
/// `language` property, so they re-render immediately when it changes.
@Observable
public final class L10n {
    public static let shared = L10n()

    public var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: AppLanguage.storageKey)
        }
    }

    private init() {
        let raw = UserDefaults.standard.string(forKey: AppLanguage.storageKey) ?? AppLanguage.system.rawValue
        language = AppLanguage(rawValue: raw) ?? .system
    }

    public func t(_ key: String) -> String {
        I18n.string(key, code: language.resolvedCode)
    }
}

/// Global localized-string lookup for SwiftUI code.
public func tr(_ key: String) -> String {
    L10n.shared.t(key)
}

/// Format-string variant, e.g. `tr("list.sendTo", 3, "HubSpot")`.
public func tr(_ key: String, _ args: CVarArg...) -> String {
    String(format: L10n.shared.t(key), arguments: args)
}

/// Count-aware helper: picks the `.one` or `.many` variant of a key pair.
public func trCount(_ baseKey: String, _ count: Int) -> String {
    String(format: L10n.shared.t(count == 1 ? "\(baseKey).one" : "\(baseKey).many"), count)
}
