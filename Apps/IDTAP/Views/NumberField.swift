import SwiftUI
#if os(macOS)
import AppKit

/// A number you can type, or scroll through: type a value and press Return (or click away);
/// scroll the wheel or trackpad over it, or press ↑/↓ while it has focus, to step it; hold Shift
/// for ten steps at a time. Values are clamped to `range`; steps land on multiples of `step`.
/// Each change calls `onChange` once (one undoable edit).
struct NumberField: NSViewRepresentable {
    var value: Double
    var range: ClosedRange<Double>
    var step: Double
    var format: String
    var onChange: (Double) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> ScrollableNumberField {
        let f = ScrollableNumberField()
        f.alignment = .right
        f.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize + 1, weight: .regular)
        f.controlSize = .small
        f.bezelStyle = .roundedBezel
        f.isBezeled = true
        f.isEditable = true
        f.focusRingType = .exterior
        f.delegate = context.coordinator
        f.target = context.coordinator
        f.action = #selector(Coordinator.commit(_:))
        f.owner = context.coordinator
        f.toolTip = "Type a value, or scroll over it to change it (Shift: ×10). ↑/↓ step it while typing."
        f.stringValue = context.coordinator.text(value)
        return f
    }

    func updateNSView(_ f: ScrollableNumberField, context: Context) {
        let c = context.coordinator
        c.parent = self
        c.current = value
        f.owner = c
        // Never overwrite what the user is typing.
        if f.currentEditor() == nil { f.stringValue = c.text(value) }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NumberField
        /// The latest value, ahead of SwiftUI's next update, so fast scrolling never steps from a stale one.
        var current: Double

        init(_ parent: NumberField) { self.parent = parent; self.current = parent.value }

        func text(_ v: Double) -> String { String(format: parent.format, v) }

        private func clamp(_ v: Double) -> Double { min(max(v, parent.range.lowerBound), parent.range.upperBound) }

        private func set(_ v: Double, in field: NSTextField) {
            let v = clamp(v)
            field.stringValue = text(v)
            guard abs(v - current) > 1e-12 else { return }
            current = v
            parent.onChange(v)
        }

        /// Move by whole steps, landing on the step grid.
        func nudge(_ steps: Double, in field: NSTextField) {
            let s = parent.step
            set(((current + steps * s) / s).rounded() * s, in: field)
        }

        @objc func commit(_ field: NSTextField) {
            let typed = field.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
            if let v = Double(typed) { set(v, in: field) } else { field.stringValue = text(current) }
        }

        func controlTextDidEndEditing(_ note: Notification) {
            if let f = note.object as? NSTextField { commit(f) }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            guard let f = control as? NSTextField else { return false }
            switch sel {
            case #selector(NSResponder.moveUp(_:)): commitThenNudge(1, f)
            case #selector(NSResponder.moveDown(_:)): commitThenNudge(-1, f)
            case #selector(NSResponder.moveUpAndModifySelection(_:)): commitThenNudge(10, f)
            case #selector(NSResponder.moveDownAndModifySelection(_:)): commitThenNudge(-10, f)
            case #selector(NSResponder.cancelOperation(_:)): f.stringValue = text(current); f.window?.makeFirstResponder(nil)
            default: return false
            }
            return true
        }

        private func commitThenNudge(_ steps: Double, _ f: NSTextField) {
            commit(f)
            nudge(steps, in: f)
            f.currentEditor()?.selectAll(nil)
        }
    }
}

/// The text field behind `NumberField`: scrolling over it steps the value instead of passing
/// the scroll to the panel behind.
final class ScrollableNumberField: NSTextField {
    weak var owner: NumberField.Coordinator?
    private var accumulated: CGFloat = 0
    /// Trackpad points per step: small, so a swipe runs through values quickly.
    static let pointsPerStep: CGFloat = 6

    override func scrollWheel(with event: NSEvent) {
        guard let owner, isEnabled else { super.scrollWheel(with: event); return }
        // A physical push up (wheel or fingers) raises the value, whatever the natural-scrolling setting.
        // macOS turns Shift + wheel into a sideways scroll of the same sign.
        var d = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        if event.isDirectionInvertedFromDevice { d = -d }
        let fast: Double = event.modifierFlags.contains(.shift) ? 10 : 1
        if !event.hasPreciseScrollingDeltas {
            // One wheel notch, one step.
            if d != 0 { owner.nudge((d > 0 ? 1 : -1) * fast, in: self) }
            return
        }
        if event.phase == .began { accumulated = 0 }
        accumulated += d
        while abs(accumulated) >= Self.pointsPerStep {
            let sign: CGFloat = accumulated > 0 ? 1 : -1
            accumulated -= sign * Self.pointsPerStep
            owner.nudge(Double(sign) * fast, in: self)
        }
    }
}

/// A label, a typeable / scrollable number, and the small ± arrows.
struct NumberRow: View {
    let label: String
    var labelWidth: CGFloat = 110
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String
    let set: (Double) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(label).frame(width: labelWidth, alignment: .leading)
            NumberField(value: value, range: range, step: step, format: format, onChange: set)
                .frame(width: 64)
            Stepper("", value: Binding(get: { value }, set: set), in: range, step: step)
                .labelsHidden()
        }
    }
}
#else
/// iPad: a typeable number with ± buttons.
struct NumberRow: View {
    let label: String
    var labelWidth: CGFloat = 110
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let format: String
    let set: (Double) -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text(label).frame(width: labelWidth, alignment: .leading)
            TextField("", value: Binding(get: { value }, set: { set(min(max($0, range.lowerBound), range.upperBound)) }),
                      format: .number.precision(.fractionLength(format.contains(".2") ? 2 : format.contains(".1") ? 1 : 0)))
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 64)
            Stepper("", value: Binding(get: { value }, set: set), in: range, step: step).labelsHidden()
        }
    }
}
#endif
