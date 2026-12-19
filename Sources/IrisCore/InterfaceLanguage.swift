import Foundation

/// Only Iris-owned labels use this preference. Dictation, speech, stored
/// conversation text and the language chosen by iOS for system UI are separate.
enum InterfaceLanguage: String, CaseIterable, Sendable {
    case system
    case chinese = "zh-Hans"
    case english = "en"

    static let key = "iris.interfaceLanguage"

    static func read(_ defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey:key).flatMap(Self.init(rawValue:)) ?? .system
    }

    func save(to defaults: UserDefaults) {
        if self == .system { defaults.removeObject(forKey:Self.key) }
        else { defaults.set(rawValue,forKey:Self.key) }
    }

    var locale:Locale {
        self == .system ? .autoupdatingCurrent : Locale(identifier:rawValue)
    }

    func text(_ key:String, in bundle:Bundle = .main) -> String {
        if self == .system {
            return bundle.localizedString(forKey:key,value:key,table:nil)
        }
        if #available(iOS 18.4, macOS 15.4, *) {
            return bundle.localizedString(forKey:key,value:key,table:nil,
                                          localizations:[Locale.Language(identifier:rawValue)])
        }
        guard let directory = bundle.url(forResource:rawValue,withExtension:"lproj"),
              let languageBundle = Bundle(url:directory) else { return key }
        return languageBundle.localizedString(forKey:key,value:key,table:nil)
    }
}

extension String {
    /// SwiftUI localizes literal labels via its environment. Foundation strings
    /// created by services and view models must select the same language.
    init(iris key:String) {
        self = InterfaceLanguage.read().text(key)
    }
}
