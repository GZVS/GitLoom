import Foundation

/// Parsed reference record from `git for-each-ref`.
public struct ParsedRefRecord: Sendable, Equatable {
    public let fullRefName: String
    public let shortName: String
    public let objectName: String
    public let peeledObjectName: String
    public let upstreamFullRef: String
    public let upstreamShortName: String
    public let upstreamTrack: String

    public var targetOID: String {
        if fullRefName.hasPrefix("refs/tags/"), !peeledObjectName.isEmpty {
            return peeledObjectName
        }
        return objectName
    }

    public var kind: RefKind? {
        if fullRefName.hasPrefix("refs/heads/") {
            return .localBranch
        } else if fullRefName.hasPrefix("refs/remotes/") {
            return .remoteTrackingBranch
        } else if fullRefName.hasPrefix("refs/tags/") {
            return .tag
        }
        return nil
    }

    public func toRefBadge(isCurrentHead: Bool = false) -> RefBadge? {
        guard let kind else { return nil }
        return RefBadge(
            name: shortName,
            fullRefName: fullRefName,
            targetOID: targetOID,
            kind: kind,
            isCurrentHead: isCurrentHead
        )
    }
}

/// Pure NUL-delimited (`-z`) and record-separated parsers for Git CLI machine-readable outputs.
public enum GitOutputParsers {
    private static let nulByte: UInt8 = 0x00
    private static let newlineByte: UInt8 = 0x0A
    private static let recordSeparatorByte: UInt8 = 0x1E
    private static let tabByte: UInt8 = 0x09

    // MARK: - for-each-ref

    /// Parses output from:
    /// `git for-each-ref --format=%(refname)%00%(refname:short)%00%(objectname)%00%(*objectname)%00%(upstream)%00%(upstream:short)%00%(upstream:track)`
    /// Also supports pure NUL-terminated 7-field records when no newline record delimiter is present.
    public static func parseForEachRef(_ data: Data) -> [ParsedRefRecord] {
        guard !data.isEmpty else { return [] }

        if data.contains(newlineByte) {
            let lines = splitBytes(data, separator: newlineByte)
            var records: [ParsedRefRecord] = []
            records.reserveCapacity(lines.count)
            for line in lines where !line.isEmpty {
                let fields = splitBytes(line, separator: nulByte).map(decodeUTF8)
                guard fields.count >= 7, !fields[0].isEmpty else { continue }
                records.append(
                    ParsedRefRecord(
                        fullRefName: fields[0],
                        shortName: fields[1],
                        objectName: fields[2],
                        peeledObjectName: fields[3],
                        upstreamFullRef: fields[4],
                        upstreamShortName: fields[5],
                        upstreamTrack: fields[6]
                    )
                )
            }
            return records
        } else {
            var tokens = splitBytes(data, separator: nulByte).map(decodeUTF8)
            if tokens.last == "" {
                tokens.removeLast()
            }
            var records: [ParsedRefRecord] = []
            var idx = 0
            while idx + 6 < tokens.count {
                let fullRef = tokens[idx]
                if !fullRef.isEmpty {
                    records.append(
                        ParsedRefRecord(
                            fullRefName: fullRef,
                            shortName: tokens[idx + 1],
                            objectName: tokens[idx + 2],
                            peeledObjectName: tokens[idx + 3],
                            upstreamFullRef: tokens[idx + 4],
                            upstreamShortName: tokens[idx + 5],
                            upstreamTrack: tokens[idx + 6]
                        )
                    )
                }
                idx += 7
            }
            return records
        }
    }

    // MARK: - git log --parents -z

    static let commitLogFormat = "--format=%H%x00%P%x00%an%x00%ae%x00%at%x00%cn%x00%ce%x00%ct%x00%s%x00%b"

    /// Parses fixed-width NUL-terminated fields from `git log -z`, including the previous RS-prefixed format.
    public static func parseCommitLog(
        _ data: Data,
        shallowParentsByOID: [String: Set<String>] = [:]
    ) -> [CommitRecord] {
        guard !data.isEmpty else { return [] }

        let records: [[Data]]
        let fieldCount = 10
        if data.first == recordSeparatorByte {
            records = splitBytes(data, separator: recordSeparatorByte).map { splitBytes($0, separator: nulByte) }
        } else {
            let fields = splitBytes(data, separator: nulByte)
            records = stride(from: 0, to: fields.count - fieldCount, by: fieldCount).map { start in
                Array(fields[start..<(start + fieldCount)])
            }
        }
        var commits: [CommitRecord] = []
        commits.reserveCapacity(records.count)

        for fields in records where fields.count >= fieldCount {

            let oid = decodeUTF8(fields[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !oid.isEmpty else { continue }

            let parentsRaw = decodeUTF8(fields[1])
            let parentOIDs = parentsRaw
                .split(separator: " ", omittingEmptySubsequences: true)
                .map(String.init)

            let authorName = decodeUTF8(fields[2])
            let authorEmail = decodeUTF8(fields[3])
            let authorTimestamp = TimeInterval(decodeUTF8(fields[4])) ?? 0
            let committerName = decodeUTF8(fields[5])
            let committerEmail = decodeUTF8(fields[6])
            let committerTimestamp = TimeInterval(decodeUTF8(fields[7])) ?? 0
            let subject = decodeUTF8(fields[8])
            let rawBody = decodeUTF8(fields[9])
            let body = rawBody.trimmingCharacters(in: CharacterSet(charactersIn: "\n\r"))

            let shallowParents = shallowParentsByOID[oid] ?? []
            let isShallowBoundary = !shallowParents.isEmpty
            let isTrueRoot = parentOIDs.isEmpty && !isShallowBoundary

            commits.append(
                CommitRecord(
                    oid: oid,
                    parentOIDs: parentOIDs,
                    unavailableShallowParentOIDs: shallowParents,
                    isShallowBoundary: isShallowBoundary,
                    isMerge: parentOIDs.count >= 2,
                    isTrueRoot: isTrueRoot,
                    subject: subject,
                    body: body,
                    authorName: authorName,
                    authorEmail: authorEmail,
                    authorDate: Date(timeIntervalSince1970: authorTimestamp),
                    committerName: committerName,
                    committerEmail: committerEmail,
                    committerDate: Date(timeIntervalSince1970: committerTimestamp)
                )
            )
        }

        return commits
    }

    // MARK: - numstat -z & name-status -z

    /// Parses `--numstat -z` output into `[ChangedFileStat]`.
    public static func parseNumstatZ(_ data: Data) -> [ChangedFileStat] {
        guard !data.isEmpty else { return [] }

        var results: [ChangedFileStat] = []
        var offset = data.startIndex
        let end = data.endIndex

        while offset < end {
            // Skip any leading newline/NUL padding if present
            if data[offset] == newlineByte || data[offset] == nulByte {
                offset = data.index(after: offset)
                continue
            }

            // Read up to first tab (additions)
            guard let firstTab = data[offset..<end].firstIndex(of: tabByte) else { break }
            let addText = decodeUTF8(data[offset..<firstTab])
            let afterFirstTab = data.index(after: firstTab)

            // Read up to second tab (deletions)
            guard afterFirstTab < end,
                  let secondTab = data[afterFirstTab..<end].firstIndex(of: tabByte) else { break }
            let delText = decodeUTF8(data[afterFirstTab..<secondTab])
            let afterSecondTab = data.index(after: secondTab)

            // Read path up to NUL
            guard afterSecondTab <= end else { break }
            let firstNul = data[afterSecondTab..<end].firstIndex(of: nulByte) ?? end
            let firstPath = decodeUTF8(data[afterSecondTab..<firstNul])
            offset = firstNul < end ? data.index(after: firstNul) : end

            let isBinary = (addText == "-" || delText == "-")
            let additions = isBinary ? nil : Int(addText)
            let deletions = isBinary ? nil : Int(delText)

            if firstPath.isEmpty {
                // Rename or copy: two NUL-terminated paths follow: <oldPath>\0<newPath>\0
                guard offset < end else { break }
                let oldNul = data[offset..<end].firstIndex(of: nulByte) ?? end
                let oldPath = decodeUTF8(data[offset..<oldNul])
                offset = oldNul < end ? data.index(after: oldNul) : end

                guard offset < end else { break }
                let newNul = data[offset..<end].firstIndex(of: nulByte) ?? end
                let newPath = decodeUTF8(data[offset..<newNul])
                offset = newNul < end ? data.index(after: newNul) : end

                results.append(
                    ChangedFileStat(
                        path: newPath,
                        previousPath: oldPath,
                        changeKind: .renamed,
                        isBinary: isBinary,
                        additions: additions,
                        deletions: deletions,
                        folderBucket: ChangedFileStat.deriveFolderBucket(for: newPath)
                    )
                )
            } else {
                results.append(
                    ChangedFileStat(
                        path: firstPath,
                        previousPath: nil,
                        changeKind: .modified,
                        isBinary: isBinary,
                        additions: additions,
                        deletions: deletions,
                        folderBucket: ChangedFileStat.deriveFolderBucket(for: firstPath)
                    )
                )
            }
        }

        return results
    }

    public struct NameStatusEntry: Sendable, Equatable {
        public let path: String
        public let previousPath: String?
        public let changeKind: FileChangeKind
    }

    /// Parses `--name-status -z` output.
    public static func parseNameStatusZ(_ data: Data) -> [NameStatusEntry] {
        guard !data.isEmpty else { return [] }

        var tokens = splitBytes(data, separator: nulByte).map(decodeUTF8)
        if tokens.last == "" {
            tokens.removeLast()
        }

        var entries: [NameStatusEntry] = []
        var idx = 0
        while idx < tokens.count {
            let statusToken = tokens[idx]
            idx += 1
            if statusToken.isEmpty { continue }

            let code = statusToken.first ?? "M"
            switch code {
            case "R", "C":
                guard idx + 1 < tokens.count else { break }
                let oldPath = tokens[idx]
                let newPath = tokens[idx + 1]
                idx += 2
                let kind: FileChangeKind = (code == "R") ? .renamed : .copied
                entries.append(NameStatusEntry(path: newPath, previousPath: oldPath, changeKind: kind))
            case "A":
                guard idx < tokens.count else { break }
                let path = tokens[idx]
                idx += 1
                entries.append(NameStatusEntry(path: path, previousPath: nil, changeKind: .added))
            case "D":
                guard idx < tokens.count else { break }
                let path = tokens[idx]
                idx += 1
                entries.append(NameStatusEntry(path: path, previousPath: nil, changeKind: .deleted))
            case "T":
                guard idx < tokens.count else { break }
                let path = tokens[idx]
                idx += 1
                entries.append(NameStatusEntry(path: path, previousPath: nil, changeKind: .typeChanged))
            case "U":
                guard idx < tokens.count else { break }
                let path = tokens[idx]
                idx += 1
                entries.append(NameStatusEntry(path: path, previousPath: nil, changeKind: .unmerged))
            default:
                guard idx < tokens.count else { break }
                let path = tokens[idx]
                idx += 1
                entries.append(NameStatusEntry(path: path, previousPath: nil, changeKind: .modified))
            }
        }
        return entries
    }

    /// Merges `--numstat -z` line/binary data with `--name-status -z` change kinds.
    public static func mergeNumstat(
        _ numstats: [ChangedFileStat],
        withNameStatus nameStatuses: [NameStatusEntry]
    ) -> [ChangedFileStat] {
        guard !nameStatuses.isEmpty else { return numstats }

        struct Key: Hashable {
            let previousPath: String?
            let path: String
        }

        var kindByExact = [Key: FileChangeKind]()
        var kindByPath = [String: FileChangeKind]()
        for entry in nameStatuses {
            kindByExact[Key(previousPath: entry.previousPath, path: entry.path)] = entry.changeKind
            kindByPath[entry.path] = entry.changeKind
        }

        var seenKeys = Set<Key>()
        var merged: [ChangedFileStat] = numstats.map { stat in
            let key = Key(previousPath: stat.previousPath, path: stat.path)
            seenKeys.insert(key)
            let kind = kindByExact[key] ?? kindByPath[stat.path] ?? stat.changeKind
            return ChangedFileStat(
                path: stat.path,
                previousPath: stat.previousPath,
                changeKind: kind,
                isBinary: stat.isBinary,
                additions: stat.additions,
                deletions: stat.deletions,
                folderBucket: ChangedFileStat.deriveFolderBucket(for: stat.path)
            )
        }

        // Include any entries present in name-status that didn't emit a numstat line (e.g., mode/type-only edge cases)
        for entry in nameStatuses {
            let key = Key(previousPath: entry.previousPath, path: entry.path)
            if !seenKeys.contains(key) && !merged.contains(where: { $0.path == entry.path && $0.previousPath == entry.previousPath }) {
                merged.append(
                    ChangedFileStat(
                        path: entry.path,
                        previousPath: entry.previousPath,
                        changeKind: entry.changeKind,
                        isBinary: false,
                        additions: 0,
                        deletions: 0,
                        folderBucket: ChangedFileStat.deriveFolderBucket(for: entry.path)
                    )
                )
            }
        }

        return merged
    }

    /// Parses batched `git log --no-walk --stdin --root -M --no-ext-diff --no-textconv --numstat -z --format=%x1e%H%x00`
    /// into `[oid: [ChangedFileStat]]`.
    public static func parseBatchedNumstatLog(_ data: Data) -> [String: [ChangedFileStat]] {
        guard !data.isEmpty else { return [:] }

        let records = splitBytes(data, separator: recordSeparatorByte)
        var result: [String: [ChangedFileStat]] = [:]
        result.reserveCapacity(records.count)

        for record in records where !record.isEmpty {
            guard let nulIndex = record.firstIndex(of: nulByte) else { continue }
            let oid = decodeUTF8(record[record.startIndex..<nulIndex])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !oid.isEmpty else { continue }

            var bodyStart = record.index(after: nulIndex)
            while bodyStart < record.endIndex && (record[bodyStart] == nulByte || record[bodyStart] == newlineByte) {
                bodyStart = record.index(after: bodyStart)
            }

            if bodyStart < record.endIndex {
                let slice = Data(record[bodyStart..<record.endIndex])
                result[oid] = parseNumstatZ(slice)
            } else {
                result[oid] = []
            }
        }

        return result
    }

    // MARK: - git status --porcelain=v2 -z

    /// Parses `git status --porcelain=v2 -z --untracked-files=all`.
    public static func parseStatusPorcelainV2Z(_ data: Data) -> [WorkingTreeEntry] {
        guard !data.isEmpty else { return [] }

        var tokens = splitBytes(data, separator: nulByte).map(decodeUTF8)
        if tokens.last == "" {
            tokens.removeLast()
        }

        var entries: [WorkingTreeEntry] = []
        var idx = 0
        while idx < tokens.count {
            let token = tokens[idx]
            idx += 1
            guard !token.isEmpty else { continue }

            if token.hasPrefix("# ") || token.hasPrefix("! ") {
                continue
            } else if token.hasPrefix("? ") {
                let path = String(token.dropFirst(2))
                entries.append(
                    WorkingTreeEntry(
                        path: path,
                        originalPath: nil,
                        isStaged: false,
                        isUnstaged: false,
                        isUntracked: true,
                        isConflicted: false,
                        stagedStatusCode: "?",
                        unstagedStatusCode: "?"
                    )
                )
            } else if token.hasPrefix("1 ") {
                // 1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>
                let parts = token.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: false)
                guard parts.count == 9 else { continue }
                let xy = parts[1]
                let xCode = xy.first ?? "."
                let yCode = xy.dropFirst().first ?? "."
                let path = String(parts[8])
                entries.append(
                    WorkingTreeEntry(
                        path: path,
                        originalPath: nil,
                        isStaged: xCode != ".",
                        isUnstaged: yCode != ".",
                        isUntracked: false,
                        isConflicted: false,
                        stagedStatusCode: xCode,
                        unstagedStatusCode: yCode
                    )
                )
            } else if token.hasPrefix("2 ") {
                // 2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X><score> <path>\0<origPath>\0
                let parts = token.split(separator: " ", maxSplits: 9, omittingEmptySubsequences: false)
                guard parts.count == 10 else { continue }
                let xy = parts[1]
                let xCode = xy.first ?? "."
                let yCode = xy.dropFirst().first ?? "."
                let path = String(parts[9])
                let origPath: String?
                if idx < tokens.count {
                    origPath = tokens[idx]
                    idx += 1
                } else {
                    origPath = nil
                }
                entries.append(
                    WorkingTreeEntry(
                        path: path,
                        originalPath: origPath,
                        isStaged: xCode != ".",
                        isUnstaged: yCode != ".",
                        isUntracked: false,
                        isConflicted: false,
                        stagedStatusCode: xCode,
                        unstagedStatusCode: yCode
                    )
                )
            } else if token.hasPrefix("u ") {
                // u <XY> <sub> <m1> <m2> <m3> <mW> <h1> <h2> <h3> <path>
                let parts = token.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false)
                guard parts.count == 11 else { continue }
                let xy = parts[1]
                let xCode = xy.first ?? "U"
                let yCode = xy.dropFirst().first ?? "U"
                let path = String(parts[10])
                entries.append(
                    WorkingTreeEntry(
                        path: path,
                        originalPath: nil,
                        isStaged: false,
                        isUnstaged: false,
                        isUntracked: false,
                        isConflicted: true,
                        stagedStatusCode: xCode,
                        unstagedStatusCode: yCode
                    )
                )
            }
        }

        return entries
    }

    // MARK: - Shallow parent header parser

    /// Extracts `parent <oid>` header lines from `git cat-file commit <oid>`.
    public static func parseCatFileCommitParents(_ data: Data) -> Set<String> {
        let text = decodeUTF8(data)
        var parents = Set<String>()
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.isEmpty { break } // End of commit header block
            if line.hasPrefix("parent ") {
                let oid = line.dropFirst("parent ".count).trimmingCharacters(in: .whitespacesAndNewlines)
                if !oid.isEmpty {
                    parents.insert(oid)
                }
            }
        }
        return parents
    }

    // MARK: - Helpers

    private static func splitBytes(_ data: Data, separator: UInt8) -> [Data] {
        guard !data.isEmpty else { return [] }
        var slices: [Data] = []
        var start = data.startIndex
        let end = data.endIndex

        while start <= end {
            if let sep = data[start..<end].firstIndex(of: separator) {
                slices.append(Data(data[start..<sep]))
                start = data.index(after: sep)
                if start == end {
                    // Preserve trailing empty slice when needed (e.g. trailing empty fields in for-each-ref)
                    slices.append(Data())
                    break
                }
            } else {
                slices.append(Data(data[start..<end]))
                break
            }
        }
        return slices
    }

    private static func decodeUTF8(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self)
    }
}
