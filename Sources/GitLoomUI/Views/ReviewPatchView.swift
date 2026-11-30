import SwiftUI

/// Presents the Git-produced patch as selectable text and displays the line
/// numbers from each unified hunk. File identity comes from the Git reader.
struct ReviewPatchView: View, Equatable {
    let text: String

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(Self.rows(for: text).enumerated()), id: \.offset) { _, row in
                    switch row {
                    case .header(let text):
                        Text(verbatim: text)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(GitLoomTheme.mutedSage)
                            .textSelection(.enabled)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(GitLoomTheme.toolbar)
                            .accessibilityAddTraits(.isHeader)
                    case .line(let kind, let old, let new, let text):
                        patchLine(kind, old: old, new: new, text: text)
                    }
                }
            }
        }
        .background(GitLoomTheme.surfaceCard)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Unified patch")
    }

    private func patchLine(_ kind: LineKind, old: Int?, new: Int?, text: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            gutter(old, label: "Old line")
            gutter(new, label: "New line")
            Text(kind.sign)
                .frame(width: 18)
                .accessibilityLabel(kind.accessibilityLabel)
            Text(verbatim: text.isEmpty ? " " : text)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(kind.ink)
        .padding(.vertical, 5)
        .frame(minHeight: 24, alignment: .top)
        .background(kind.background)
        .accessibilityElement(children: .combine)
    }

    private func gutter(_ line: Int?, label: String) -> some View {
        Text(line.map(String.init) ?? "")
            .monospacedDigit()
            .foregroundStyle(GitLoomTheme.mutedSage)
            .padding(.trailing, 6)
            .frame(width: 47, alignment: .trailing)
            .overlay(alignment: .trailing) { Rectangle().fill(GitLoomTheme.hairline).frame(width: 1) }
            .accessibilityLabel("\(label) \(line.map(String.init) ?? "")")
            .accessibilityHidden(line == nil)
    }

    private static func rows(for text: String) -> [Row] {
        let lines = text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false)
            .map { String(decoding: $0.last == 0x0D ? $0.dropLast() : $0[...], as: UTF8.self) }
        var rows: [Row] = []
        var lineNumbers: (old: Int, new: Int)?
        var hasFileHeader = false
        for line in lines where !line.isEmpty {
            if line.hasPrefix("diff --git ") {
                if hasFileHeader { rows.append(.header(line)) }
                hasFileHeader = true
                lineNumbers = nil
            } else if let starts = beginningOfHunk(line) {
                rows.append(.header(line))
                lineNumbers = starts
            } else if var positions = lineNumbers, let sign = line.first, let kind = LineKind(rawValue: sign) {
                let old = kind == .added ? nil : positions.old
                let new = kind == .removed ? nil : positions.new
                rows.append(.line(kind, old: old, new: new, text: String(line.dropFirst())))
                if old != nil { positions.old += 1 }
                if new != nil { positions.new += 1 }
                lineNumbers = positions
            } else if line.hasPrefix("\\ ") || line.hasPrefix("rename ") || line.hasPrefix("copy ")
                        || line.hasPrefix("old mode ") || line.hasPrefix("new mode ") {
                rows.append(.header(line))
            }
        }
        // Use the complete output for changes whose records contain no unified hunks.
        return rows.isEmpty ? lines.filter { !$0.isEmpty }.map(Row.header) : rows
    }

    private static func beginningOfHunk(_ line: String) -> (old: Int, new: Int)? {
        guard line.hasPrefix("@@ ") else { return nil }
        let fields = line.split(separator: " ", maxSplits: 4)
        guard fields.count >= 4, fields[1].first == "-", fields[2].first == "+", fields[3] == "@@",
              let old = Int(fields[1].dropFirst().prefix { $0 != "," }),
              let new = Int(fields[2].dropFirst().prefix { $0 != "," }) else { return nil }
        return (old, new)
    }

    private enum Row {
        case header(String)
        case line(LineKind, old: Int?, new: Int?, text: String)
    }

    private enum LineKind: Character {
        case added = "+"
        case removed = "-"
        case context = " "

        var sign: String { self == .context ? " " : String(rawValue) }

        var accessibilityLabel: String {
            switch self {
            case .added: "Added"
            case .removed: "Removed"
            case .context: "Unchanged"
            }
        }

        var ink: Color {
            switch self {
            case .added: GitLoomTheme.mint
            case .removed: GitLoomTheme.coral
            case .context: GitLoomTheme.primaryInk
            }
        }

        var background: Color {
            switch self {
            case .added: GitLoomTheme.additionBackground
            case .removed: GitLoomTheme.deletionBackground
            case .context: GitLoomTheme.surfaceCard
            }
        }
    }
}
