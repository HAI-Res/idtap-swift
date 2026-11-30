import SwiftUI
import IDTAPCore

/// The Syllables panel: sung text for the selected notes of a vocal track, in the piece's
/// tradition (Hindustani, Cantonese, Kurmanji). Select the notes of one syllable on the plot
/// (click the first, shift-click the last), then type it and press Return, or pick its onset,
/// vowel and ending (and tone). The web's lyric mode, laid out as cards
/// (syllable-ui-design SPEC-provisional.md §5–§8). Nothing here moves or animates.
struct SyllablePanel: View {
    @Bindable var document: DocumentSession
    @State private var text = ""
    @State private var character = ""
    /// Kurmanji: each click adds a letter to the onset or ending instead of replacing it.
    @State private var cluster = false
    @State private var problem: String?
    @State private var info: String?
    @FocusState private var typing: Bool

    private var pack: PhonemePack? { document.piece?.model?.pack }

    var body: some View {
        let target = document.syllableTarget
        PanelCards {
            statusCard(target)
            if let pack, !isUnavailable(target) {
                slotCard("Onset", .onset, pack, target)
                slotCard("Vowel", .nucleus, pack, target)
                slotCard("Ending", .coda, pack, target)
                if pack.flag("tones") { toneCard(pack, target) }
            }
        }
        .onAppear { sync(target) }
        .onChange(of: key(target)) { _, _ in sync(document.syllableTarget) }
    }

    private func isSyllable(_ t: DocumentSession.SyllableTarget) -> Bool {
        if case .syllable = t { return true }
        return false
    }

    private func isUnavailable(_ t: DocumentSession.SyllableTarget) -> Bool {
        if case .unavailable = t { return true }
        return false
    }

    /// Changes whenever the thing being edited, or its text, does.
    private func key(_ t: DocumentSession.SyllableTarget) -> String {
        switch t {
        case .unavailable(let why): return "u:" + why
        case .nothing: return "n"
        case .run(let first, let last, _, _, _, _): return "r:\(first):\(last)"
        case .syllable(let s, _, _, _, _): return "s:\(s.anchorTraj):\(s.romanization ?? ""):\(s.orthography ?? "")"
        }
    }

    /// The boxes show the selected syllable as it is written.
    private func sync(_ t: DocumentSession.SyllableTarget) {
        problem = nil
        cluster = false
        if case .syllable(let s, _, _, _, _) = t {
            text = s.romanization ?? ""
            character = pack?.id == "jyutping" ? (s.orthography ?? "") : ""
        } else {
            text = ""
            character = ""
            info = nil
        }
    }

    // MARK: The syllable card

    @ViewBuilder private func statusCard(_ target: DocumentSession.SyllableTarget) -> some View {
        PanelCard(title: "Syllable", symbol: "character.bubble", width: 330) {
            switch target {
            case .unavailable(let why):
                PanelNote(why)
                if document.piece?.model?.syllableTierEnabled == false, document.canEditTradition {
                    Button("Edit Tradition…") { document.showTradition = true }.controlSize(.small)
                }
            case .nothing:
                Text("No notes selected").font(.system(size: 12, weight: .semibold))
                PanelNote("Click the first note of a syllable on the plot, then shift-click its last note. Then type the syllable and press Return, or pick its sounds.")
                HStack(spacing: 6) { stepButtons }
            case .run(_, _, let n, let firstNote, let replaces, let heldBy):
                Text(n == 1 ? "New syllable · note \(firstNote)" : "New syllable · notes \(firstNote)–\(firstNote + n - 1)")
                    .font(.system(size: 12, weight: .semibold))
                if !replaces.isEmpty {
                    PanelNote("Replaces \(replaces.count == 1 ? "the syllable" : "\(replaces.count) syllables") \(replaces.map { Piece.syllableLabel($0) }.joined(separator: ", ")).")
                } else if let heldBy {
                    PanelNote("Held by \(Piece.syllableLabel(heldBy)) now. A syllable made here starts on this note.")
                } else {
                    PanelNote("Type it and press Return, or pick its sounds: the first pick makes the syllable.")
                }
                entry
                HStack(spacing: 6) {
                    stepButtons
                    Spacer(minLength: 4)
                    Text("Notes").foregroundStyle(WebTheme.secondaryText)
                    Button("−") { document.extendSyllableRun(by: -1) }.buttonStyle(WebButtonStyle()).disabled(n <= 1)
                        .tip("One note fewer in this syllable")
                    Button("+") { document.extendSyllableRun(by: 1) }.buttonStyle(WebButtonStyle())
                        .tip("One note more in this syllable (or shift-click its last note on the plot)")
                }
            case .syllable(let syl, let extent, let firstNote, let index, let count):
                HStack(spacing: 6) {
                    Text("Syllable \(index) of \(count)").font(.system(size: 12, weight: .semibold))
                    Text(extent.count <= 1 ? "note \(firstNote)" : "notes \(firstNote)–\(firstNote + extent.count - 1)")
                        .foregroundStyle(WebTheme.secondaryText)
                    Spacer(minLength: 0)
                    preview(syl)
                }
                entry
                HStack(spacing: 6) {
                    stepButtons
                    Spacer(minLength: 4)
                    Button("Start ◂") { document.moveSyllableStart(by: -1) }.buttonStyle(WebButtonStyle()).fixedSize()
                        .tip("This syllable starts one note earlier; the one before it gets shorter")
                    Button("Start ▸") { document.moveSyllableStart(by: 1) }.buttonStyle(WebButtonStyle()).fixedSize()
                        .tip("This syllable starts one note later; the one before it holds that note")
                    Button("Merge") { document.mergeSyllableIntoPrevious() }.buttonStyle(WebButtonStyle()).fixedSize()
                        .tip("Remove this syllable: its notes are held by the syllable before it. ⌘Z brings it back.")
                }
                PanelSwitch(label: "Begins a word", isOn: Binding(get: { syl.wordStart ?? false }, set: { on in
                    var parts = SyllableParts(of: syl)
                    parts.wordStart = on
                    document.commitSyllable(parts)
                }))
            }
            if let problem { Text(problem).font(.system(size: 10.5)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            else if let info { PanelNote(info) }
        }
    }

    /// Script, romanization and IPA of the syllable, as the pack derives them.
    private func preview(_ syl: Syllable) -> some View {
        var bits: [String] = []
        if let pack {
            if pack.id == "hindi-urdu" {
                let deva = syl.orthography ?? pack.devanagari(onset: syl.onset, nucleus: syl.nucleus, coda: syl.coda)
                if !deva.isEmpty { bits.append(deva) }
            } else if pack.id == "jyutping", let o = syl.orthography, !o.isEmpty {
                bits.append(o)
            }
            if let r = syl.romanization, !r.isEmpty { bits.append(r) }
            if let ipa = pack.deriveIPA(syl), !ipa.isEmpty { bits.append("[\(ipa)]") }
        }
        return Text(bits.isEmpty ? "nothing picked yet" : bits.joined(separator: "  "))
            .font(.system(size: 13, weight: .medium)).lineLimit(1)
    }

    private var stepButtons: some View {
        Group {
            Button("◂ Prev") { document.selectAdjacentSyllable(-1) }.buttonStyle(WebButtonStyle()).fixedSize()
                .tip("Select the syllable before this one")
            Button("Next ▸") { document.selectAdjacentSyllable(1) }.buttonStyle(WebButtonStyle()).fixedSize()
                .tip("Select the syllable after this one")
        }
    }

    private var entry: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($typing)
                .onSubmit(commitTyped)
                .onChange(of: text) { _, new in check(new) }
                .tip("Type one syllable and press Return. It is written on the selected notes, and the next notes are selected.")
            if pack?.id == "jyutping" {
                TextField("字", text: $character)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 44)
                    .onSubmit(commitCharacter)
                    .tip("The character for this syllable. It is kept as typed; the Jyutping is what is sung.")
            }
        }
    }

    private var placeholder: String {
        switch pack?.id {
        case "hindi-urdu": return "bā or बा, then Return"
        case "jyutping": return "sik6, then Return"
        default: return "xwe, then Return"
        }
    }

    // MARK: Typing

    /// What the typed text would give, said under the box as it is typed.
    private func check(_ new: String) {
        problem = nil
        guard let pack, !new.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        problem = Self.problem(in: pack.parseSyllableText(new), pack: pack)
    }

    private static func problem(in parsed: [ParsedSyllable], pack: PhonemePack) -> String? {
        if parsed.count > 1 {
            let said = parsed.map { pack.romanization(of: $0.parts) ?? "?" }.joined(separator: " · ")
            return "That is \(parsed.count) syllables (\(said)). Type one, or select fewer notes."
        }
        if let e = parsed.first?.errors.first { return "\(e.message) (\(e.code))" }
        return nil
    }

    private func commitTyped() {
        guard let pack else { return }
        let parsed = pack.parseSyllableText(text)
        guard let first = parsed.first else { problem = "Type a syllable first."; return }
        if let p = Self.problem(in: parsed, pack: pack) { problem = p; return }
        var parts = first.parts
        let target = document.syllableTarget
        if case .syllable = target { parts.wordStart = nil }          // it keeps whether it begins a word
        if pack.id == "jyutping", parts.orthography == nil, !character.isEmpty { parts.orthography = character }
        guard document.commitSyllable(parts) else { problem = document.lastEditMessage; return }
        info = first.notes.map(\.message).joined(separator: " ")
        if info?.isEmpty == true { info = nil }
        document.advanceAfterSyllable()
        typing = true
    }

    private func commitCharacter() {
        guard case .syllable(let syl, _, _, _, _) = document.syllableTarget else {
            info = "Type the Jyutping too, then press Return: the character goes with it."
            return
        }
        var parts = SyllableParts(of: syl)
        parts.orthography = character
        document.commitSyllable(parts)
    }

    // MARK: The sound cards

    private enum Slot { case onset, nucleus, coda }

    private func slotCard(_ title: String, _ slot: Slot, _ pack: PhonemePack, _ target: DocumentSession.SyllableTarget) -> some View {
        let parts = document.syllableTargetParts
        let table: PhonemePack.Table = slot == .onset ? .consonants : slot == .nucleus ? .vowels : .codas
        var keys = pack.orderedKeys(table).filter { $0 != "_" }
        // Kurmanji: Thackston's extra letters (not all speakers) go last.
        if pack.id == "kurmanji", slot != .nucleus {
            let extra: Set<String> = ["ç̱", "ḥ", "ḵ", "p̱", "ṯ", "x̱", "ʿ"]
            keys = keys.filter { !extra.contains($0) } + keys.filter { extra.contains($0) }
        }
        let current: [String] = slot == .onset ? (parts.onset?.keys ?? []) : slot == .nucleus ? (parts.nucleus.map { [$0] } ?? []) : (parts.coda?.keys ?? [])
        let clusters = slot != .nucleus && pack.flag(slot == .onset ? "onsetClusters" : "codaClusters")
        // "none": always for an onset or an ending; for the vowel only where the pack has
        // syllables without one (Hindi, and Cantonese's syllabic m and ng).
        let noneAllowed = slot != .nucleus || pack.flag("nucleusOptional") || pack.flag("syllabicNasals")
        let wide = pack.id == "hindi-urdu"
        return PanelCard(title: title, width: slot == .nucleus ? (wide ? 190 : 150) : (wide ? 300 : 250), scrolls: true) {
            if clusters {
                Toggle("Build a cluster\(cluster && !current.isEmpty ? " (now \(current.joined(separator: "+")))" : "")", isOn: $cluster)
                    .font(.system(size: 10.5)).controlSize(.mini)
                    .tip("On: each click adds a letter (x then w gives xw). Off: a click replaces the letter.")
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: wide ? 50 : 32), spacing: 3)], alignment: .leading, spacing: 3) {
                if noneAllowed {
                    keyButton("—", on: current.isEmpty && isSyllable(target), enabled: enabled(slot, nil, parts, pack),
                              tip: slot == .nucleus ? "None: no vowel" : "None: no \(title.lowercased())") { pick(slot, nil, pack) }
                }
                ForEach(keys, id: \.self) { k in
                    keyButton(label(table, k, pack), on: current.contains(k), enabled: enabled(slot, k, parts, pack),
                              tip: tip(table, k, pack) + (enabled(slot, k, parts, pack) ? "" : "\nNo final \(parts.nucleus ?? "")\(k).")) {
                        pick(slot, k, pack)
                    }
                }
            }
        }
    }

    private func toneCard(_ pack: PhonemePack, _ target: DocumentSession.SyllableTarget) -> some View {
        let parts = document.syllableTargetParts
        let checked = ["p", "t", "k"].contains(parts.coda?.single ?? "")
        return PanelCard(title: "Tone", width: 190, scrolls: true) {
            VStack(alignment: .leading, spacing: 2) {
            ForEach(pack.orderedKeys(.tones), id: \.self) { k in
                let e = pack.tones[k]
                let chao = (checked ? e?["checkedChao"]?.stringValue : nil) ?? e?["chao"]?.stringValue ?? ""
                let name = e?["name"]?.stringValue ?? ""
                Button { pickTone(k, parts) } label: {
                    HStack(spacing: 6) {
                        Text(k).font(.system(size: 12, weight: .semibold)).frame(width: 12)
                        Text(chao + (checked && e?["checkedChao"] != nil ? " short" : "")).font(.system(size: 11, design: .monospaced)).frame(width: 52, alignment: .leading)
                        Text(name).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                }
                .buttonStyle(KeyButtonStyle(on: parts.tone == k))
                .tip(tip(.tones, k, pack))
            }
            }
        }
    }

    private func keyButton(_ label: String, on: Bool, enabled: Bool, tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(label).lineLimit(1).frame(maxWidth: .infinity) }
            .buttonStyle(KeyButtonStyle(on: on))
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.35)
            .tip(tip)
    }

    /// Hindustani shows the Devanagari letter with its ISO letter; the others show the key.
    private func label(_ table: PhonemePack.Table, _ key: String, _ pack: PhonemePack) -> String {
        guard pack.id == "hindi-urdu" else { return key }
        let deva = pack.table(table)[key]?["display"]?["Deva"]?.stringValue ?? ""
        let latin = table == .vowels ? key : PhonemePack.hindiLetter(key)
        return deva.isEmpty ? latin : "\(deva) \(latin)"
    }

    /// IPA, the "sounds like" hint (marked unverified while it is only proposed) and an example.
    private func tip(_ table: PhonemePack.Table, _ key: String, _ pack: PhonemePack) -> String {
        let entry = pack.table(table)[key]
        var lines: [String] = []
        if let ipa = entry?["ipa"]?.stringValue { lines.append("\(key)  [\(ipa)]") } else { lines.append(key) }
        if let hint = pack.hint(table, key) {
            lines.append(hint.en + (hint.isReviewed ? "" : " (unverified)"))
            if let ex = hint.example, let t = ex["text"]?.stringValue {
                let more = [ex["romanization"]?.stringValue, ex["gloss"]?.stringValue].compactMap { $0 }.joined(separator: ", ")
                lines.append("e.g. \(t)" + (more.isEmpty ? "" : " (\(more))"))
            }
        }
        if let ex = entry?["example"]?.stringValue { lines.append("e.g. \(ex)") }
        return lines.joined(separator: "\n")
    }

    /// Cantonese: with a vowel chosen, an ending is offered only where vowel + ending is one of
    /// the pack's finals, and "none" only where the vowel alone is one.
    private func enabled(_ slot: Slot, _ key: String?, _ parts: SyllableParts, _ pack: PhonemePack) -> Bool {
        guard slot == .coda, let finals = pack.finals, let n = parts.nucleus else { return true }
        return finals[n + (key ?? "")] != nil
    }

    // MARK: Picking

    private func pick(_ slot: Slot, _ key: String?, _ pack: PhonemePack) {
        var parts = document.syllableTargetParts
        var note: String?
        func keys(_ cur: PhonemeKeys?, _ allowed: Bool) -> PhonemeKeys? {
            guard let key else { return nil }
            if cluster, allowed {
                let ks = (cur?.keys ?? []) + [key]
                return ks.count == 1 ? .single(key) : .cluster(ks)
            }
            return cur == .single(key) ? nil : .single(key)       // a click on the current key clears it
        }
        switch slot {
        case .onset: parts.onset = keys(parts.onset, pack.flag("onsetClusters"))
        case .coda: parts.coda = keys(parts.coda, pack.flag("codaClusters"))
        case .nucleus:
            parts.nucleus = key
            if let finals = pack.finals {
                if let key {
                    // a vowel that makes the ending impossible clears the ending
                    let c = parts.coda?.single ?? ""
                    if finals[key + c] == nil {
                        note = "No final \(key)\(c), so the ending was cleared."
                        parts.coda = nil
                    }
                } else {
                    // no vowel: a syllabic m or ng, which takes no onset
                    parts.onset = nil
                    if !["m", "ng"].contains(parts.coda?.single ?? "") { parts.coda = .single("m") }
                }
            }
        }
        if document.commitSyllable(parts) { info = note }
    }

    private func pickTone(_ key: String, _ parts: SyllableParts) {
        var parts = parts
        parts.tone = parts.tone == key ? nil : key
        document.commitSyllable(parts)
    }
}

/// A key in a sound card: lit when it is the syllable's current value.
struct KeyButtonStyle: ButtonStyle {
    var on: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5))
            .foregroundStyle(on ? Color.white : WebTheme.buttonText)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(on ? Color.accentColor : (configuration.isPressed ? WebTheme.buttonHover : WebTheme.button))
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
    }
}
