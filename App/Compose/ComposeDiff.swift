import Foundation

struct ComposeDiff {
    // CollectionDifference can take quadratic time on unrelated documents.
    static let lineLimit = 1_000

    struct Row {
        let old: Int?
        let new: Int?
        let text: String
        let ending: String

        var sign: String { old == nil ? "+" : new == nil ? "-" : " " }
        var visibleEnding: String {
            switch ending {
            case "\r\n": "CRLF"
            case "\n": "LF"
            case "\r": "CR"
            case "": "EOF"
            default: "U+" + String(ending.unicodeScalars.first?.value ?? 0, radix: 16, uppercase: true)
            }
        }
    }

    let rows: [Row]
    let added: Int
    let removed: Int
    var identical: Bool { added == 0 && removed == 0 }

    init?(_ first: String, _ second: String) {
        guard let before = Self.lines(first), let after = Self.lines(second) else { return nil }

        // Intern exact bytes so canonically equivalent Unicode and different line endings
        // stay distinct, and comparing long lines inside the diff stays inexpensive.
        var keys = [Data: Int]()
        func key(_ line: Substring) -> Int {
            let bytes = Data(line.utf8)
            if let known = keys[bytes] { return known }
            let next = keys.count
            keys[bytes] = next
            return next
        }
        let changes = after.map(key).difference(from: before.map(key))
        var insertions = Set<Int>(), removals = Set<Int>()
        for change in changes {
            switch change {
            case .insert(let index, _, _): insertions.insert(index)
            case .remove(let index, _, _): removals.insert(index)
            }
        }
        added = insertions.count
        removed = removals.count

        var result: [Row] = []
        var i = 0, j = 0
        while i < before.count || j < after.count {
            let delete = removals.contains(i)
            let insert = !delete && insertions.contains(j)
            let line = insert ? after[j] : before[i]
            let terminated = line.last?.isNewline == true
            result.append(Row(old: insert ? nil : i + 1,
                              new: delete ? nil : j + 1,
                              text: String(terminated ? line.dropLast() : line),
                              ending: terminated ? String(line.suffix(1)) : ""))
            if !insert { i += 1 }
            if !delete { j += 1 }
        }
        rows = result
    }

    // Preserve the terminator as part of each line, including the absence of a final LF.
    private static func lines(_ text: String) -> [Substring]? {
        var lines = [Substring]()
        var start = text.startIndex
        for i in text.indices where text[i].isNewline {
            lines.append(text[start...i])
            guard lines.count <= lineLimit else { return nil }
            start = text.index(after: i)
        }
        if start != text.endIndex { lines.append(text[start...]) }
        return lines.count <= lineLimit ? lines : nil
    }

    var output: String {
        guard !identical else { return "" }
        // A single hunk, including context. The two numbers match the positions in the list.
        func range(_ count: Int) -> String { count == 0 ? "0,0" : "1,\(count)" }
        var text = "--- 1\n+++ 2\n@@ -\(range(rows.count - added)) +\(range(rows.count - removed)) @@\n"
        for row in rows {
            text += row.sign + row.text + row.ending
            if row.ending.isEmpty { text += "\n\\ No newline at end of file\n" }
            else if row.ending != "\n" && row.ending != "\r\n" { text += "\n" }
        }
        return text
    }
}
