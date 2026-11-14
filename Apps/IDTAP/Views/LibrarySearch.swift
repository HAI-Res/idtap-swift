import Foundation
import IDTAPAPI

/// One row of the library table, with every column as a sortable value (missing values sort
/// as empty or oldest), whether it comes from swara.studio or from a file on this Mac.
struct LibraryRow: Identifiable {
    let summary: TranscriptionSummary
    /// Set for a transcription file on this Mac.
    let localItem: LocalLibrary.Item?
    var id: String { summary.id }

    var title: String { summary.title }
    var raga: String { summary.ragaName ?? "" }
    var instruments: String { summary.instrumentation.joined(separator: ", ") }
    var artist: String { summary.soloist ?? "" }
    /// Where it was recorded (#18); the web's default "Santa Cruz" shows as nothing.
    /// A file on this Mac has the rule applied already (LocalLibrary.reload).
    var location: String { localItem != nil ? (summary.location ?? "") : (LocalLibrary.meaningfulLocation(summary.location) ?? "") }
    var owner: String { summary.ownerName ?? "" }
    var length: Double { summary.durTot ?? 0 }
    var created: Date { summary.dateCreated ?? .distantPast }
    var modified: Date { summary.dateModified ?? .distantPast }
    var editable: Int { summary.canEdit ? 1 : 0 }
    var uploaded: Date { localItem?.uploadedDate ?? .distantPast }

    init(_ summary: TranscriptionSummary, local: LocalLibrary.Item? = nil) {
        self.summary = summary
        self.localItem = local
    }

    /// The text of each column, as searched.
    var searchFields: [String] {
        var f = [title, raga, instruments, artist, owner, location]
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        if let d = summary.dateModified { f.append(day.string(from: d)) }
        if let d = summary.dateCreated { f.append(day.string(from: d)) }
        return f
    }
}

/// Library search across every column. Plain text: each word must appear in some column,
/// ignoring case. Regular expression: a row matches when the pattern matches any one column
/// (so `^` and `$` mean the start and end of a column), ignoring case.
enum LibrarySearch {
    struct Result {
        var rows: [LibraryRow]
        /// Set when the regular expression does not compile; the rows are then unfiltered.
        var error: String?
    }

    static func filter(_ rows: [LibraryRow], query: String, regex: Bool) -> Result {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return Result(rows: rows) }
        if regex {
            let re: NSRegularExpression
            do { re = try NSRegularExpression(pattern: q, options: [.caseInsensitive]) }
            catch { return Result(rows: rows, error: "Not a valid regular expression") }
            return Result(rows: rows.filter { row in
                row.searchFields.contains { f in re.firstMatch(in: f, range: NSRange(f.startIndex..., in: f)) != nil }
            })
        }
        let words = q.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        return Result(rows: rows.filter { row in
            let fields = row.searchFields.map { $0.lowercased() }
            return words.allSatisfy { w in fields.contains { $0.contains(w) } }
        })
    }
}
