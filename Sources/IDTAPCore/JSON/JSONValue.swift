// JSONValue — the wire representation the model decodes from and encodes to.
//
// The IDTAP wire format is not Codable-shaped: the same document can arrive stripped (new TS
// output), legacy-embedded (old DB rows) or mixed, keys we do not model must survive a
// round-trip, and dates/ids come in three spellings each. So decoding is by hand, from this
// enum, and every entity keeps an `extra` bag of the keys it did not consume.
//
// One number case, like JavaScript. Integers are Doubles that happen to be integral; the
// encoder writes them without a decimal point exactly as `JSON.stringify` does, so
// `durTot: 1` stays `1` and not `1.0`.

import Foundation

public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])
}

// MARK: - Accessors

public extension JSONValue {
    var isNull: Bool { if case .null = self { return true }; return false }

    var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        default: return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .number(let d): return d
        default: return nil
        }
    }

    var intValue: Int? {
        guard let d = doubleValue, d.isFinite, d >= -9.2e18, d <= 9.2e18 else { return nil }
        return Int(d)
    }

    var stringValue: String? {
        switch self {
        case .string(let s): return s
        default: return nil
        }
    }

    var arrayValue: [JSONValue]? {
        switch self {
        case .array(let a): return a
        default: return nil
        }
    }

    var objectValue: [String: JSONValue]? {
        switch self {
        case .object(let o): return o
        default: return nil
        }
    }

    /// Subscript that treats "missing" and "null" alike, which is how the TS reader behaves:
    /// `obj.foo ?? fallback` sees `undefined` for an absent key and the model's `=== undefined`
    /// defaults kick in. A JSON `null` reaching a `?? default` in TS would *not* default, but no
    /// producer in this format writes null where a value is meaningful, and treating it as
    /// missing is what keeps hand-written fixtures loading.
    subscript(key: String) -> JSONValue? {
        guard case .object(let o) = self, let v = o[key], !v.isNull else { return nil }
        return v
    }
}

// MARK: - Literals

extension JSONValue: ExpressibleByStringLiteral {
    public init(stringLiteral value: String) { self = .string(value) }
}

extension JSONValue: ExpressibleByFloatLiteral {
    public init(floatLiteral value: Double) { self = .number(value) }
}

extension JSONValue: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: Int) { self = .number(Double(value)) }
}

extension JSONValue: ExpressibleByBooleanLiteral {
    public init(booleanLiteral value: Bool) { self = .bool(value) }
}

extension JSONValue: ExpressibleByArrayLiteral {
    public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
}

extension JSONValue: ExpressibleByDictionaryLiteral {
    public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(uniqueKeysWithValues: elements))
    }
}

// MARK: - Parsing

public enum JSONError: Error, CustomStringConvertible {
    case malformed(String)

    public var description: String {
        switch self {
        case .malformed(let m): return "malformed JSON: \(m)"
        }
    }
}

public extension JSONValue {
    static func parse(_ data: Data) throws -> JSONValue {
        let any = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return try JSONValue(any: any)
    }

    static func parse(_ string: String) throws -> JSONValue {
        try parse(Data(string.utf8))
    }

    init(any: Any) throws {
        switch any {
        case is NSNull:
            self = .null
        case let n as NSNumber:
            // NSNumber does not distinguish Bool from 0/1 by type; the CFTypeID does.
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                self = .bool(n.boolValue)
            } else {
                self = .number(n.doubleValue)
            }
        case let s as String:
            self = .string(s)
        case let a as [Any]:
            self = .array(try a.map { try JSONValue(any: $0) })
        case let o as [String: Any]:
            var out: [String: JSONValue] = [:]
            out.reserveCapacity(o.count)
            for (k, v) in o { out[k] = try JSONValue(any: v) }
            self = .object(out)
        default:
            throw JSONError.malformed("unsupported value of type \(type(of: any))")
        }
    }
}

// MARK: - Serialization

public extension JSONValue {
    /// Compact JSON text with JavaScript number formatting and sorted object keys.
    /// Sorted keys are not the web app's order (JS preserves insertion order) but they make
    /// output deterministic, which is what a round-trip test and a diff both want.
    func serialized() -> String {
        var out = ""
        write(into: &out)
        return out
    }

    func serializedData() -> Data { Data(serialized().utf8) }

    private func write(into out: inout String) {
        switch self {
        case .null:
            out += "null"
        case .bool(let b):
            out += b ? "true" : "false"
        case .number(let d):
            // JSON has no NaN/Infinity; JSON.stringify emits null, so do the same.
            out += d.isFinite ? jsNumberString(d) : "null"
        case .string(let s):
            writeJSONString(s, into: &out)
        case .array(let a):
            out += "["
            for (i, v) in a.enumerated() {
                if i > 0 { out += "," }
                v.write(into: &out)
            }
            out += "]"
        case .object(let o):
            out += "{"
            var first = true
            for k in o.keys.sorted() {
                if !first { out += "," }
                first = false
                writeJSONString(k, into: &out)
                out += ":"
                o[k]!.write(into: &out)
            }
            out += "}"
        }
    }
}

private func writeJSONString(_ s: String, into out: inout String) {
    out += "\""
    for scalar in s.unicodeScalars {
        switch scalar {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        default:
            if scalar.value < 0x20 {
                out += String(format: "\\u%04x", scalar.value)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
    }
    out += "\""
}

// MARK: - JavaScript number formatting

/// `String(number)` as ECMAScript defines it (Number::toString, radix 10).
///
/// This is not cosmetic. Trajectory articulation keys are produced in TS by using a Double as an
/// object key — `articulations[starts[1]]` with `starts[1] === 1/3` yields the key
/// `"0.3333333333333333"` — and those keys are what land in the JSON and what the score builder
/// parses back. A Swift `"\(d)"` agrees with JS on ordinary magnitudes but not on integral values
/// ("1.0" vs "1") nor at the exponent-notation boundaries, so the digits are re-rendered here
/// against the spec's rules.
public func jsNumberString(_ d: Double) -> String {
    if d.isNaN { return "NaN" }
    if d.isInfinite { return d > 0 ? "Infinity" : "-Infinity" }
    if d == 0 { return "0" }  // String(-0) === "0"

    let negative = d < 0
    let m = abs(d)

    // Shortest round-tripping decimal digits, via Swift's own description, re-parsed into
    // (digits, exponent) so the spec's formatting rules can be applied.
    guard let (digits, n) = shortestDecimal(m) else { return "\(d)" }
    let k = digits.count
    var body: String

    if k <= n && n <= 21 {
        body = digits + String(repeating: "0", count: n - k)
    } else if 0 < n && n <= 21 {
        let idx = digits.index(digits.startIndex, offsetBy: n)
        body = String(digits[..<idx]) + "." + String(digits[idx...])
    } else if -6 < n && n <= 0 {
        body = "0." + String(repeating: "0", count: -n) + digits
    } else {
        let e = n - 1
        let sign = e >= 0 ? "+" : "-"
        let mantissa: String
        if k == 1 {
            mantissa = digits
        } else {
            let idx = digits.index(digits.startIndex, offsetBy: 1)
            mantissa = String(digits[..<idx]) + "." + String(digits[idx...])
        }
        body = mantissa + "e" + sign + String(abs(e))
    }
    return negative ? "-" + body : body
}

/// Decomposes a positive finite Double into its shortest round-tripping decimal digits `s` and
/// the exponent `n` for which `0.s × 10^n == d`.
private func shortestDecimal(_ m: Double) -> (digits: String, n: Int)? {
    let repr = "\(m)"  // Swift emits the shortest form that round-trips
    var mantissa = repr
    var exponent = 0
    if let eIdx = repr.firstIndex(where: { $0 == "e" || $0 == "E" }) {
        mantissa = String(repr[..<eIdx])
        guard let e = Int(repr[repr.index(after: eIdx)...]) else { return nil }
        exponent = e
    }
    var intPart = mantissa
    var fracPart = ""
    if let dot = mantissa.firstIndex(of: ".") {
        intPart = String(mantissa[..<dot])
        fracPart = String(mantissa[mantissa.index(after: dot)...])
    }
    var digits = intPart + fracPart
    // n counts the digits before the decimal point once trailing/leading zeros are stripped.
    var n = intPart.count + exponent
    let leading = digits.prefix(while: { $0 == "0" }).count
    if leading == digits.count { return ("0", 1) }
    digits.removeFirst(leading)
    n -= leading
    while digits.count > 1 && digits.hasSuffix("0") { digits.removeLast() }
    return (digits, n)
}

/// `Number(string)` for the object keys the model uses as times ("0.00", "0.3333333333333333").
/// Returns nil for keys that are not numeric, which the callers skip.
public func jsNumber(_ s: String) -> Double? {
    let t = s.trimmingCharacters(in: .whitespaces)
    if t.isEmpty { return 0 }
    return Double(t)
}
