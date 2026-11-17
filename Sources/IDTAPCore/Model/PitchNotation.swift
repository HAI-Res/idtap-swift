import Foundation

/// How pitches are named on the canvas, the pitch axis and in the panels: a scale system (the
/// web's "Scale System" menu, plus Carnatic) and, for the systems that have them, a language
/// or script. `.automatic` follows the Mac's language: Hindi shows Devanagari sargam, Tamil
/// Tamil Carnatic names, German H for B, French Do Ré Mi, Japanese iroha names; anything else
/// the Latin/English names.
public struct PitchNotation: Equatable, Hashable, Sendable {

    public enum System: String, CaseIterable, Sendable {
        case sargam = "Sargam"
        case carnatic = "Carnatic"
        case solfege = "Solfège"
        case western = "Western"
        case degree = "Scale degree"
        case number = "Number"

        /// The languages this system can be written in (the first is the fallback).
        public var languages: [Language] {
            switch self {
            case .sargam: return [.latin, .devanagari, .bengali, .gurmukhi, .gujarati, .urdu]
            case .carnatic: return [.latin, .tamil, .telugu, .kannada, .malayalam, .devanagari]
            case .western: return [.english, .german, .romance, .japanese]
            case .solfege, .degree, .number: return []
            }
        }

        /// One line on what the names are, for the settings.
        public var help: String {
            switch self {
            case .sargam: return "Hindustani sargam: Sa Re Ga Ma Pa Dha Ni; komal and tivra marked, octaves by dots."
            case .carnatic: return "Carnatic swaras with their variants: S R1 R2 G2 G3 M1 M2 P D1 D2 N2 N3."
            case .solfege: return "Movable-do solfège from Sa: Do Ra Re Me Mi Fa Fi Sol Le La Te Ti."
            case .western: return "Absolute note names from the frequency, with the octave number (Sa at 246 Hz is B3)."
            case .degree: return "Scale degrees from Sa: 1 ♭2 2 ♭3 3 4 ♯4 5 ♭6 6 ♭7 7."
            case .number: return "Semitones above Sa: 0 to 11."
            }
        }
    }

    public enum Language: String, CaseIterable, Sendable {
        case automatic = "Automatic"
        case latin = "Latin"
        case devanagari = "Devanagari"
        case bengali = "Bengali"
        case gurmukhi = "Gurmukhi"
        case gujarati = "Gujarati"
        case urdu = "Urdu"
        case tamil = "Tamil"
        case telugu = "Telugu"
        case kannada = "Kannada"
        case malayalam = "Malayalam"
        case english = "English"
        case german = "German"
        case romance = "Do Ré Mi"
        case japanese = "Japanese"
    }

    public var system: System
    public var language: Language

    public init(system: System = .sargam, language: Language = .automatic) {
        self.system = system
        self.language = language
    }

    /// The language names are written in: the chosen one if the system has it, else (and for
    /// `.automatic`) the one matching `preferredLanguages`, else the system's first.
    public func resolvedLanguage(preferredLanguages: [String] = Locale.preferredLanguages) -> Language? {
        let options = system.languages
        guard let fallback = options.first else { return nil }
        if language != .automatic { return options.contains(language) ? language : fallback }
        for code in preferredLanguages {
            let base = String(code.lowercased().prefix { $0 != "-" && $0 != "_" })
            if let l = Self.languageForCode[base], options.contains(l) { return l }
        }
        return fallback
    }

    static let languageForCode: [String: Language] = [
        "hi": .devanagari, "mr": .devanagari, "ne": .devanagari, "sa": .devanagari,
        "bn": .bengali, "as": .bengali, "pa": .gurmukhi, "gu": .gujarati, "ur": .urdu,
        "ta": .tamil, "te": .telugu, "kn": .kannada, "ml": .malayalam,
        "de": .german, "fr": .romance, "it": .romance, "es": .romance, "pt": .romance, "ro": .romance, "ca": .romance,
        "ja": .japanese, "en": .english,
    ]

    // MARK: - Names

    /// The name of `pitch`. `octave` adds the octave: dots above or below for the Indian
    /// systems, solfège, degrees and numbers; a number for Western names (which always have it).
    public func name(_ pitch: Pitch, octave: Bool = false, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let lang = resolvedLanguage(preferredLanguages: preferredLanguages)
        let mark = octave ? Pitch.octMark(pitch.oct) : ""
        switch system {
        case .sargam:
            return sargam(pitch, lang ?? .latin) + mark
        case .carnatic:
            return carnatic(pitch, lang ?? .latin) + mark
        case .solfege:
            return pitch.solfegeLetter + mark
        case .degree:
            return ["1", "♭2", "2", "♭3", "3", "4", "♯4", "5", "♭6", "6", "♭7", "7"][pitch.chroma] + mark
        case .number:
            return "\(pitch.chroma)" + mark
        case .western:
            return western(pitch, lang ?? .english, octave: octave)
        }
    }

    /// Komal is a line under the swara and tivra a line over it in Bhatkhande notation; the
    /// Devanagari has its own signs for both.
    static let komalMark = "\u{0331}", tivraMark = "\u{030D}"

    private func sargam(_ p: Pitch, _ lang: Language) -> String {
        if lang == .latin { return p.sargamLetter }
        let syllables: [Language: [String]] = [
            .devanagari: ["सा", "रे", "ग", "म", "प", "ध", "नि"],
            .bengali: ["সা", "রে", "গা", "মা", "পা", "ধা", "নি"],
            .gurmukhi: ["ਸਾ", "ਰੇ", "ਗਾ", "ਮਾ", "ਪਾ", "ਧਾ", "ਨੀ"],
            .gujarati: ["સા", "રે", "ગ", "મ", "પ", "ધ", "નિ"],
            .urdu: ["سا", "رے", "گا", "ما", "پا", "دھا", "نی"],
        ]
        guard let names = syllables[lang], names.indices.contains(p.swara) else { return p.sargamLetter }
        let base = names[p.swara]
        let komal = [1, 2, 5, 6].contains(p.swara) && !p.raised
        let tivra = p.swara == 3 && p.raised
        if lang == .devanagari { return base + (komal ? "\u{0952}" : tivra ? "\u{0951}" : "") }
        return base + (komal ? Self.komalMark : tivra ? Self.tivraMark : "")
    }

    private func carnatic(_ p: Pitch, _ lang: Language) -> String {
        // The twelve positions from Sa: the swara and its variant number.
        let positions: [(Int, Int?)] = [(0, nil), (1, 1), (1, 2), (2, 2), (2, 3), (3, 1), (3, 2), (4, nil), (5, 1), (5, 2), (6, 2), (6, 3)]
        let (swara, variant) = positions[p.chroma]
        let letters: [Language: [String]] = [
            .latin: ["S", "R", "G", "M", "P", "D", "N"],
            .tamil: ["ஸ", "ரி", "க", "ம", "ப", "த", "நி"],
            .telugu: ["స", "రి", "గ", "మ", "ప", "ద", "ని"],
            .kannada: ["ಸ", "ರಿ", "ಗ", "ಮ", "ಪ", "ದ", "ನಿ"],
            .malayalam: ["സ", "രി", "ഗ", "മ", "പ", "ധ", "നി"],
            .devanagari: ["स", "रि", "ग", "म", "प", "ध", "नि"],
        ]
        let base = (letters[lang] ?? letters[.latin]!)[swara]
        guard let v = variant else { return base }
        return base + (lang == .latin ? "\(v)" : ["", "₁", "₂", "₃"][v])
    }

    /// The twelve Western note names from C in `lang`.
    static func westernNames(_ lang: Language) -> [String] {
        switch lang {
        case .german: return ["C", "Cis", "D", "Dis", "E", "F", "Fis", "G", "Gis", "A", "B", "H"]
        case .romance: return ["Do", "Do♯", "Ré", "Ré♯", "Mi", "Fa", "Fa♯", "Sol", "Sol♯", "La", "La♯", "Si"]
        case .japanese: return ["ハ", "嬰ハ", "ニ", "嬰ニ", "ホ", "ヘ", "嬰ヘ", "ト", "嬰ト", "イ", "嬰イ", "ロ"]
        default: return ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"]
        }
    }

    /// For Western names, the twelve note names from C (the pitch axis becomes a piano
    /// keyboard); nil for the other systems.
    public func pianoKeyNames(preferredLanguages: [String] = Locale.preferredLanguages) -> [String]? {
        guard system == .western else { return nil }
        return Self.westernNames(resolvedLanguage(preferredLanguages: preferredLanguages) ?? .english)
    }

    private func western(_ p: Pitch, _ lang: Language, octave: Bool) -> String {
        let midi = Int((69 + 12 * log2(p.nonOffsetFrequency / 440)).rounded())
        let pc = ((midi % 12) + 12) % 12
        let names = Self.westernNames(lang)
        let oct = Int((Double(midi) / 12).rounded(.down)) - 1
        return names[pc] + (octave ? "\(oct)" : "")
    }
}
