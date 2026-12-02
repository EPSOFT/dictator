import Foundation

package struct LocalizationBundles {
    private let bundle: Bundle
    private let languages: [String]
    private let tables: [String: Bundle]

    package init(bundle: Bundle, languages: [String]) {
        self.bundle = bundle
        self.languages = languages
        var tables: [String: Bundle] = [:]
        for language in languages {
            tables[language] = Self.table(for: language, in: bundle)
        }
        self.tables = tables
    }

    private static func table(for language: String, in bundle: Bundle) -> Bundle? {
        bundle.url(forResource: language, withExtension: "lproj").flatMap(Bundle.init(url:))
    }

    package func selectedLanguage(for preferred: String) -> String {
        if languages.contains(preferred) { return preferred }
        return Bundle.preferredLocalizations(from: languages, forPreferences: [preferred]).first ?? "en"
    }

    package func string(_ key: String, language: String, in resourceBundle: Bundle) -> String {
        func table(_ language: String) -> Bundle? {
            resourceBundle === bundle ? tables[language] : Self.table(for: language, in: resourceBundle)
        }
        let english = table("en")?.localizedString(forKey: key, value: key, table: nil) ?? key
        guard language != "en" else { return english }
        return table(language)?.localizedString(forKey: key, value: english, table: nil) ?? english
    }
}
