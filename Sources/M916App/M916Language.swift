import Foundation
import SwiftUI

enum M916Language: String, CaseIterable, Identifiable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: "English"
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁體中文"
        }
    }

    var locale: Locale { Locale(identifier: rawValue) }

    private static let translations: [Self: Bundle] = Dictionary(uniqueKeysWithValues:
        Self.allCases.compactMap { language in
            guard language != .english, let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
                  let bundle = Bundle(url: url) else { return nil }
            return (language, bundle)
        }
    )

    /// English keys are also the fallback copy. Select the resource bundle explicitly so
    /// changing this app's language takes effect independently of macOS language settings.
    func text(_ key: String, _ arguments: CVarArg...) -> String {
        let template = Self.translations[self]?.localizedString(forKey: key, value: nil, table: nil) ?? key
        guard !arguments.isEmpty else { return template }
        return String(format: template, locale: locale, arguments: arguments)
    }
}

private struct M916LanguageKey: EnvironmentKey {
    static let defaultValue: M916Language = .english
}

extension EnvironmentValues {
    var m916Language: M916Language {
        get { self[M916LanguageKey.self] }
        set { self[M916LanguageKey.self] = newValue }
    }
}
