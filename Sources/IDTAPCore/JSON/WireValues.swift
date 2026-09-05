// Wire-level spellings that are not entities: dates, Mongo ids, and the small helpers the
// hand-written decoders share.

import Foundation

// MARK: - Dates

/// ISO-8601 with milliseconds, always UTC, always `Z` — PROP-2's canonical date on the wire.
/// Accepts what the three producers emit: ISO strings (with or without milliseconds, with or
/// without an offset), legacy Mongo extended JSON `{"$date": …}` where the inner value is either
/// an ISO string or epoch milliseconds, and a bare epoch-milliseconds number.
public enum WireDate {
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoWhole: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    public static func parse(_ value: JSONValue?) -> Date? {
        guard let value else { return nil }
        switch value {
        case .string(let s):
            return parse(string: s)
        case .number(let ms):
            return Date(timeIntervalSince1970: ms / 1000)
        case .object(let o):
            if let inner = o["$date"] { return parse(inner) }
            return nil
        default:
            return nil
        }
    }

    public static func parse(string s: String) -> Date? {
        if let d = isoFractional.date(from: s) { return d }
        if let d = isoWhole.date(from: s) { return d }
        // "2024-01-02T03:04:05.678" with no zone: assume UTC, as `new Date(...)` does not but
        // every producer here means UTC.
        if let d = isoFractional.date(from: s + "Z") { return d }
        if let d = isoWhole.date(from: s + "Z") { return d }
        return nil
    }

    /// Always `yyyy-MM-ddTHH:mm:ss.SSSZ`, matching `Date.prototype.toISOString`.
    public static func string(_ date: Date) -> String {
        isoFractional.string(from: date)
    }

    /// JavaScript dates have millisecond precision; a `Date()` minted here has more. Rounding at
    /// construction keeps a model equal to itself after one trip through the wire.
    public static func milliseconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
    }

    public static func json(_ date: Date?) -> JSONValue {
        guard let date else { return .null }
        return .string(string(date))
    }
}

// MARK: - Object ids

/// `_id` arrives as a plain string from the API and as `{"$oid": …}` from mongoexport.
/// Always emitted as a plain string.
public enum WireObjectID {
    public static func parse(_ value: JSONValue?) -> String? {
        guard let value else { return nil }
        switch value {
        case .string(let s): return s
        case .object(let o): return o["$oid"]?.stringValue
        default: return nil
        }
    }
}

// MARK: - Decoding helpers

public extension JSONValue {
    func double(_ key: String) -> Double? { self[key]?.doubleValue }
    func int(_ key: String) -> Int? { self[key]?.intValue }
    func bool(_ key: String) -> Bool? { self[key]?.boolValue }
    func string(_ key: String) -> String? { self[key]?.stringValue }
    func array(_ key: String) -> [JSONValue]? { self[key]?.arrayValue }
    func object(_ key: String) -> [String: JSONValue]? { self[key]?.objectValue }

    func doubles(_ key: String) -> [Double]? {
        guard let a = array(key) else { return nil }
        return a.map { $0.doubleValue ?? 0 }
    }

    func strings(_ key: String) -> [String]? {
        guard let a = array(key) else { return nil }
        return a.compactMap { $0.stringValue }
    }

    /// Everything the caller did not consume, so `toJSON` can put it back.
    func extras(excluding consumed: Set<String>) -> [String: JSONValue] {
        guard case .object(let o) = self else { return [:] }
        return o.filter { !consumed.contains($0.key) }
    }
}

/// Builds an object, dropping nils, then folds any preserved unknown keys underneath so a
/// modelled field always wins over a stale one from `extra`.
public func jsonObject(_ pairs: [(String, JSONValue?)], extra: [String: JSONValue] = [:]) -> JSONValue {
    var out = extra
    for (k, v) in pairs {
        guard let v else { continue }
        out[k] = v
    }
    return .object(out)
}

public extension JSONValue {
    static func numbers(_ values: [Double]) -> JSONValue { .array(values.map { .number($0) }) }
    static func strings(_ values: [String]) -> JSONValue { .array(values.map { .string($0) }) }
    static func optional(_ value: String?) -> JSONValue? { value.map { .string($0) } }
    static func optional(_ value: Double?) -> JSONValue? { value.map { .number($0) } }
    static func optional(_ value: Int?) -> JSONValue? { value.map { .number(Double($0)) } }
    static func optional(_ value: Bool?) -> JSONValue? { value.map { .bool($0) } }
}

// MARK: - Array maths shared with `src/ts/utils.ts`

/// Exclusive prefix sums: `[0, d0, d0+d1, …]`, one per element.
@inlinable public func getStarts(_ durArray: [Double]) -> [Double] {
    var out: [Double] = []
    out.reserveCapacity(durArray.count)
    var sum = 0.0
    for (i, d) in durArray.enumerated() {
        if i == 0 { out.append(0) } else { sum += durArray[i - 1]; out.append(sum) }
        _ = d
    }
    return out
}

/// Inclusive prefix sums: `[d0, d0+d1, …]`.
@inlinable public func getEnds(_ durArray: [Double]) -> [Double] {
    var out: [Double] = []
    out.reserveCapacity(durArray.count)
    var sum = 0.0
    for d in durArray { sum += d; out.append(sum) }
    return out
}

/// `lodash.findLastIndex` — the last index whose element satisfies `predicate`, else -1.
@inlinable public func findLastIndex<T>(_ array: [T], where predicate: (T) -> Bool) -> Int {
    var i = array.count - 1
    while i >= 0 {
        if predicate(array[i]) { return i }
        i -= 1
    }
    return -1
}

@inlinable public func linSpace(_ start: Double, _ stop: Double, _ cardinality: Int) -> [Double] {
    guard cardinality > 1 else { return cardinality == 1 ? [start] : [] }
    let step = (stop - start) / Double(cardinality - 1)
    return (0..<cardinality).map { start + step * Double($0) }
}
