import Foundation
import XCTest
@testable import GitLoomCore

final class MarkdownReleaseNotesTests: XCTestCase {
    func testReleaseNotesIncludeComparisonAndEscapeRepoText() {
        let date = Date(timeIntervalSince1970: 0)
        let commit = CommitRecord(
            oid: "abcdef0123456789",
            parentOIDs: [],
            subject: "Handle [links](https://example.com) and *markup*",
            authorName: "Author",
            authorEmail: "author@example.com",
            authorDate: date,
            committerName: "Author",
            committerEmail: "author@example.com",
            committerDate: date
        )
        let comparison = RefComparison(
            base: ReviewRef(name: "v1.0", oid: "1234"),
            head: ReviewRef(name: "v1.1", oid: commit.oid),
            baseOnly: [],
            headOnly: [commit],
            files: [
                ChangedFileStat(path: "Docs/read\nme.md", previousPath: "Docs/old`name.md", changeKind: .renamed, additions: 2, deletions: 1),
                ChangedFileStat(path: "Resources/icon.png", changeKind: .added, isBinary: true)
            ],
            headOnlyCount: 2,
            isShallow: true
        )

        let notes = MarkdownReleaseNotes.render(comparison)

        XCTAssertTrue(notes.contains("- Base `v1.0` at `1234`"))
        XCTAssertTrue(notes.contains("- Head `v1.1` at `abcdef0123456789`"))
        XCTAssertTrue(notes.contains("This checkout is shallow."))
        XCTAssertTrue(notes.contains("## Commits Only in Head (2)"))
        XCTAssertTrue(notes.contains("## Commits Only in Base (0)\n\nNone."))
        XCTAssertTrue(notes.contains(#"Handle \[links\]\(https://example.com\) and \*markup\*"#))
        XCTAssertTrue(notes.contains("1 additional commit omitted"))
        XCTAssertTrue(notes.contains(#"**Renamed** ``Docs/old`name.md`` → `Docs/read\nme.md`"#))
        XCTAssertTrue(notes.contains("**Added** `Resources/icon.png` (binary)"))
    }
}
