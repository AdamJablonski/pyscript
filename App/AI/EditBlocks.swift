import Foundation

/// One SEARCH/REPLACE edit proposed by the model.
///
/// Format (one or more per reply):
///
///     path/to/file.js
///     <<<<<<< SEARCH
///     old lines
///     =======
///     new lines
///     >>>>>>> REPLACE
///
/// An empty SEARCH section creates the file (or replaces it completely).
struct EditBlock: Equatable {
    var path: String
    var search: String
    var replace: String

    var isWholeFile: Bool { search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

enum EditBlockParser {
    static func parse(_ reply: String) -> [EditBlock] {
        let lines = reply.components(separatedBy: "\n")
        var blocks: [EditBlock] = []
        var i = 0
        var lastPath: String?

        func isSearch(_ l: String) -> Bool { l.trimmingCharacters(in: .whitespaces).hasPrefix("<<<<<<< SEARCH") || l.trimmingCharacters(in: .whitespaces) == "<<<<<<<" }
        func isDivider(_ l: String) -> Bool { l.trimmingCharacters(in: .whitespaces) == "=======" }
        func isReplace(_ l: String) -> Bool { l.trimmingCharacters(in: .whitespaces).hasPrefix(">>>>>>> REPLACE") || l.trimmingCharacters(in: .whitespaces) == ">>>>>>>" }

        while i < lines.count {
            guard isSearch(lines[i]) else { i += 1; continue }

            // The path is the nearest non-empty, non-fence line above the marker.
            var path: String?
            var j = i - 1
            while j >= 0 {
                let candidate = cleanPath(lines[j])
                if candidate == nil, lines[j].trimmingCharacters(in: .whitespaces).hasPrefix("```") { j -= 1; continue }
                if lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j -= 1; continue }
                path = candidate
                break
            }
            path = path ?? lastPath

            var k = i + 1
            var search: [String] = []
            while k < lines.count, !isDivider(lines[k]) { search.append(lines[k]); k += 1 }
            guard k < lines.count else { break }
            k += 1
            var replace: [String] = []
            while k < lines.count, !isReplace(lines[k]) { replace.append(lines[k]); k += 1 }
            guard k < lines.count else { break }

            if let path {
                blocks.append(EditBlock(path: path, search: search.joined(separator: "\n"),
                                        replace: replace.joined(separator: "\n")))
                lastPath = path
            }
            i = k + 1
        }
        return blocks
    }

    /// Replaces SEARCH/REPLACE blocks with a one-line note; the diff is shown in the review sheet.
    static func summarizingEdits(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var out: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("<<<<<<<") {
                // The file name is the line before the block.
                let file = out.last.flatMap { EditBlockParser.cleanPath($0) }
                if file != nil { out.removeLast() }
                while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(">>>>>>>") { index += 1 }
                out.append("✎ Edit to \(file ?? "a file")")
            } else {
                out.append(line)
            }
            index += 1
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Accepts "app.js", "`app.js`", "**app.js**", "File: app.js", "```js app.js" → "app.js".
    static func cleanPath(_ line: String) -> String? {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("```") {
            s = String(s.dropFirst(3))
            if let space = s.firstIndex(of: " ") { s = String(s[s.index(after: space)...]) } else { return nil }
        }
        for prefix in ["File:", "file:", "Path:", "path:", "#"] where s.hasPrefix(prefix) {
            s = String(s.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "`*:#'\" "))
        guard !s.isEmpty, !s.contains(" "), s.count < 200,
              s.contains(".") || s.contains("/"),
              (try? ProjectPaths.normalize(s)) != nil else { return nil }
        return try? ProjectPaths.normalize(s)
    }
}

/// The result of applying edit blocks to the current files, ready for review.
struct EditPlan: Equatable {
    struct FileChange: Equatable, Identifiable {
        let path: String
        let before: String?   // nil = new file
        let after: String
        var id: String { path }
    }

    var changes: [FileChange] = []
    var failures: [String] = []

    var isEmpty: Bool { changes.isEmpty }
}

enum EditApplier {
    /// Applies blocks in order. `read` returns current contents or nil if the file doesn't exist.
    static func plan(_ blocks: [EditBlock], read: (String) -> String?) -> EditPlan {
        var working: [String: String] = [:]
        var original: [String: String?] = [:]
        var order: [String] = []
        var failures: [String] = []

        for block in blocks {
            if original[block.path] == nil {
                let current = read(block.path)
                original[block.path] = .some(current)
                if let current { working[block.path] = current }
                order.append(block.path)
            }
            let current = working[block.path]

            if block.isWholeFile {
                working[block.path] = block.replace.hasSuffix("\n") ? block.replace : block.replace + "\n"
                continue
            }
            guard let text = current else {
                failures.append("\(block.path): file does not exist, and the edit has a SEARCH section.")
                continue
            }
            if let updated = replaceOnce(in: text, search: block.search, with: block.replace) {
                working[block.path] = updated
            } else {
                let preview = block.search.split(separator: "\n").first.map(String.init) ?? ""
                failures.append("\(block.path): could not find the text to replace (\"\(preview.prefix(60))\").")
            }
        }

        let changes = order.compactMap { path -> EditPlan.FileChange? in
            guard let after = working[path] else { return nil }
            let before = original[path] ?? nil
            if before == after { return nil }
            return .init(path: path, before: before, after: after)
        }
        return EditPlan(changes: changes, failures: failures)
    }

    /// Exact match first, then a match that ignores leading/trailing whitespace on each line.
    static func replaceOnce(in text: String, search: String, with replacement: String) -> String? {
        if let range = text.range(of: search) {
            return text.replacingCharacters(in: range, with: replacement)
        }
        let textLines = text.components(separatedBy: "\n")
        var searchLines = search.components(separatedBy: "\n")
        while searchLines.first?.trimmingCharacters(in: .whitespaces).isEmpty == true { searchLines.removeFirst() }
        while searchLines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { searchLines.removeLast() }
        guard !searchLines.isEmpty, searchLines.count <= textLines.count else { return nil }
        let wanted = searchLines.map { $0.trimmingCharacters(in: .whitespaces) }
        for start in 0...(textLines.count - wanted.count) {
            var match = true
            for (offset, line) in wanted.enumerated()
            where textLines[start + offset].trimmingCharacters(in: .whitespaces) != line {
                match = false
                break
            }
            guard match else { continue }
            // Re-indent replacement relative to the first matched line.
            let indent = String(textLines[start].prefix { $0 == " " || $0 == "\t" })
            let searchIndent = String(searchLines[0].prefix { $0 == " " || $0 == "\t" })
            let replacementLines = replacement.components(separatedBy: "\n").map { line -> String in
                guard !line.isEmpty else { return line }
                if line.hasPrefix(searchIndent) { return indent + line.dropFirst(searchIndent.count) }
                return line
            }
            var result = textLines
            result.replaceSubrange(start..<(start + wanted.count), with: replacementLines)
            return result.joined(separator: "\n")
        }
        return nil
    }
}
