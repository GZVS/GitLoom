import Foundation

/// Formats the captured comparison without consulting the live repository.
public enum MarkdownReleaseNotes {
    public static func render(_ comparison: RefComparison) -> String {
        var lines = [
            "# Release Notes",
            "",
            "- Base \(code(comparison.base.name)) at \(code(comparison.base.oid))",
            "- Head \(code(comparison.head.name)) at \(code(comparison.head.oid))"
        ]
        if comparison.isShallow {
            lines += ["", "This checkout is shallow. Commit lists and counts describe the history available locally."]
        }

        appendCommits(comparison.headOnly, count: comparison.headOnlyCount, title: "Commits Only in Head", to: &lines)
        appendCommits(comparison.baseOnly, count: comparison.baseOnlyCount, title: "Commits Only in Base", to: &lines)

        lines += ["", "## Net File Changes (\(comparison.files.count))", ""]
        if comparison.files.isEmpty {
            lines.append("The two revisions have identical file contents and modes.")
        } else {
            lines += comparison.files.map { file in
                let path = code(file.path)
                let location = file.previousPath.map { "\(code($0)) → \(path)" } ?? path
                let stat: String
                if file.isBinary {
                    stat = " (binary)"
                } else if let additions = file.additions, let deletions = file.deletions {
                    stat = " (+\(additions) / −\(deletions))"
                } else {
                    stat = ""
                }
                return "- **\(file.changeKind.rawValue.capitalized)** \(location)\(stat)"
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func appendCommits(_ commits: [CommitRecord], count: Int, title: String, to lines: inout [String]) {
        lines += ["", "## \(title) (\(count))", ""]
        if count == 0 {
            lines.append("None.")
        } else {
            lines += commits.map { commit in
                let subject = commit.subject.isEmpty ? "(No subject)" : plainText(commit.subject)
                return "- \(code(commit.shortOID)) \(subject)"
            }
            if count > commits.count {
                let remaining = count - commits.count
                lines.append("- \(remaining) additional \(remaining == 1 ? "commit omitted" : "commits omitted") from the displayed comparison.")
            }
        }
    }

    private static func code(_ value: String) -> String {
        let value = singleLine(value)
        var tickRun = 0
        var longestTickRun = 0
        for scalar in value.unicodeScalars {
            tickRun = scalar == "`" ? tickRun + 1 : 0
            longestTickRun = max(longestTickRun, tickRun)
        }
        let fence = String(repeating: "`", count: longestTickRun + 1)
        let ends = [value.unicodeScalars.first, value.unicodeScalars.last]
        let padding = ends.contains(where: { $0 == "`" || $0 == " " })
            ? " "
            : ""
        return "\(fence)\(padding)\(value)\(padding)\(fence)"
    }

    private static func plainText(_ value: String) -> String {
        let markdownPunctuation = Set("\\`*_{}[]<>()!|&~".unicodeScalars)
        return singleLine(value).unicodeScalars.map { markdownPunctuation.contains($0) ? "\\\($0)" : String($0) }.joined()
    }

    private static func singleLine(_ value: String) -> String {
        var line = ""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\t": line += "\\t"
            case "\n": line += "\\n"
            case "\r": line += "\\r"
            case let scalar where CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar):
                line += "\\u{\(String(scalar.value, radix: 16))}"
            default: line.unicodeScalars.append(scalar)
            }
        }
        return line
    }
}
