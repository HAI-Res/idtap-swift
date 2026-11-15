import Foundation
import IDTAPCore

/// The scale system and language chosen in Display ▸ Pitch Names, for every window.
extension PitchNotation {
    static let systemKey = "studio.swara.idtap.scaleSystem"
    static let languageKey = "studio.swara.idtap.scaleLanguage"
    /// Posted after the choice changes, so every open window renames its pitches.
    static let changed = Notification.Name("studio.swara.idtap.pitchNotationChanged")

    static var stored: PitchNotation {
        get {
            let d = UserDefaults.standard
            return PitchNotation(system: d.string(forKey: systemKey).flatMap(System.init(rawValue:)) ?? .sargam,
                                 language: d.string(forKey: languageKey).flatMap(Language.init(rawValue:)) ?? .automatic)
        }
        set {
            UserDefaults.standard.set(newValue.system.rawValue, forKey: systemKey)
            UserDefaults.standard.set(newValue.language.rawValue, forKey: languageKey)
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }
}
