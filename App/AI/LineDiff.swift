import Foundation

/// Minimal line diff (LCS) for reviewing AI edits.
enum LineDiff {
    enum Line: Equatable {
        case same(String)
        case added(String)
        case removed(String)
    }

    static func diff(_ old: String, _ new: String) -> [Line] {
        let a = old.components(separatedBy: "\n")
        let b = new.components(separatedBy: "\n")
        // Trim common prefix/suffix to keep the table small.
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
              a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let midA = Array(a[prefix..<(a.count - suffix)])
        let midB = Array(b[prefix..<(b.count - suffix)])

        var result = a[0..<prefix].map { Line.same($0) }
        if midA.count * midB.count > 4_000_000 {
            // Too large for LCS; show as full replacement.
            result += midA.map { .removed($0) } + midB.map { .added($0) }
        } else {
            let n = midA.count, m = midB.count
            var table = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
            if n > 0 && m > 0 {
                for i in stride(from: n - 1, through: 0, by: -1) {
                    for j in stride(from: m - 1, through: 0, by: -1) {
                        table[i][j] = midA[i] == midB[j] ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                    }
                }
            }
            var i = 0, j = 0
            while i < n || j < m {
                if i < n, j < m, midA[i] == midB[j] {
                    result.append(.same(midA[i])); i += 1; j += 1
                } else if i < n, j == m || table[i + 1][j] >= table[i][j + 1] {
                    result.append(.removed(midA[i])); i += 1   // removals first, like git diff
                } else {
                    result.append(.added(midB[j])); j += 1
                }
            }
        }
        result += a[(a.count - suffix)...].map { Line.same($0) }
        return result
    }

    /// Changed lines with `context` unchanged lines around them; gaps become nil.
    static func hunks(_ lines: [Line], context: Int = 3) -> [Line?] {
        var keep = Array(repeating: false, count: lines.count)
        for (i, line) in lines.enumerated() {
            if case .same = line { continue }
            for k in max(0, i - context)...min(lines.count - 1, i + context) { keep[k] = true }
        }
        var out: [Line?] = []
        var gap = false
        for (i, line) in lines.enumerated() {
            if keep[i] { out.append(line); gap = false } else if !gap { out.append(nil); gap = true }
        }
        return out
    }
}
