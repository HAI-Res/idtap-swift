import SwiftUI
import IDTAPCanvas

struct MixPanel: View {
    @Bindable var document: DocumentSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mix").font(.headline)
            gainRow("Recording", value: Binding(get: { document.recordingGain }, set: { document.recordingGain = $0 }))
            gainRow("Master", value: Binding(get: { document.masterGain }, set: { document.masterGain = $0 }))
            Divider()
            ForEach(document.piece?.tracks ?? []) { track in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(track.id + 1). \(track.name)").font(.subheadline.weight(.medium))
                        Spacer()
                        Toggle("Show", isOn: Binding(get: { !document.hiddenTracks.contains(track.id) },
                                                     set: { if $0 { document.hiddenTracks.remove(track.id) } else { document.hiddenTracks.insert(track.id) } }))
                        Toggle("Sound", isOn: Binding(get: { !document.mutedTracks.contains(track.id) },
                                                      set: { if $0 { document.mutedTracks.remove(track.id) } else { document.mutedTracks.insert(track.id) } }))
                    }
                    .toggleStyle(.checkbox)
                    gainRow("Main", value: Binding(get: { document.trackGains[track.id] ?? 1 }, set: { document.setTrackGain(track.id, $0) }))
                    if track.hasSecondString {
                        gainRow("Second string", value: Binding(get: { document.secondStringGains[track.id] ?? 1 }, set: { document.setSecondStringGain(track.id, $0) }))
                    }
                    if track.hasChikari {
                        gainRow("Chikari", value: Binding(get: { document.chikariGains[track.id] ?? 1 }, set: { document.setChikariGain(track.id, $0) }))
                    }
                }
            }
            Divider()
            Text("Tuning").font(.subheadline.weight(.medium))
            if let tones = document.piece?.score.tuningTones, !tones.isEmpty {
                ForEach(Array(tones.enumerated()), id: \.offset) { i, tone in
                    HStack {
                        Text(tone.label).frame(width: 28, alignment: .leading)
                        Text(String(format: "%.1f Hz", tone.frequency)).font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        Slider(value: Binding(get: { Double(document.tuningGains[safe: i] ?? 0) }, set: { document.setTuningGain(i, Float($0)) }), in: 0...1)
                    }
                }
            } else {
                Text("No tuning tones").foregroundStyle(.secondary)
            }
        }
    }

    private func gainRow(_ label: String, value: Binding<Float>) -> some View {
        HStack {
            Text(label).frame(width: 100, alignment: .leading)
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Float($0) }), in: 0...1.5)
            Text(String(format: "%.2f", value.wrappedValue)).font(.caption.monospaced()).frame(width: 36)
        }
    }
}

struct DisplayPanel: View {
    @Bindable var document: DocumentSession
    private let colormaps = ["viridis", "magma", "inferno", "plasma", "cividis", "greys"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Display").font(.headline)
            Picker("Playhead", selection: Binding(get: { document.playheadStyle }, set: { document.playheadStyle = $0; document.restartTimerForStyle() })) {
                Text("Block").tag(PlayheadStyle.block)
                Text("Dotted").tag(PlayheadStyle.dotted)
                Text("None").tag(PlayheadStyle.none)
            }
            Toggle("Follow playhead (jumps, never slides)", isOn: $document.followPlayhead)
            Divider()
            Picker("Colormap", selection: $document.colormap) {
                ForEach(colormaps, id: \.self) { Text($0.capitalized).tag($0) }
            }
            HStack {
                Text("Intensity")
                Slider(value: $document.intensity, in: 0.2...3)
            }
            Divider()
            Toggle("Spectrogram", isOn: $document.showSpectrogram)
            Toggle("Melograph", isOn: $document.showMelograph)
            Toggle("Sargam lines", isOn: $document.showSargamLines)
            Toggle("Labels", isOn: $document.showLabels)
            Toggle("Phonemes and bols", isOn: $document.showPhonemes)
            Toggle("Meter", isOn: $document.showMeter)
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
