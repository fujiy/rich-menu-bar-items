import Foundation

// The CLI sits alongside the packaged app and uses the same localization tables.
private let languageBundle: Bundle = {
    if Bundle.main.bundleURL.pathExtension == "app" { return .main }
    let appURL = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("Rich Menu Bar Items.app")
    return appURL.flatMap(Bundle.init(url:)) ?? .main
}()

func localized(_ key: String, _ arguments: CVarArg...) -> String {
    let format = languageBundle.localizedString(forKey:key, value:nil, table:nil)
    return arguments.isEmpty ? format : String(format:format, locale:Locale.current, arguments:arguments)
}
