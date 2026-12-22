import Foundation

enum L10n {
    /// Where the texts come from: a test lays screens out in another language than its own.
    @TaskLocal static var bundle: Bundle = .main

    static func tr(_ key: String) -> String {
        NSLocalizedString(key, bundle: bundle, comment: "")
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: tr(key), locale: Locale.current, arguments: arguments)
    }
}
