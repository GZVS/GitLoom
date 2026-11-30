import Foundation
import XCTest
@testable import GitLoomCore
@testable import GitLoomUI

@MainActor
final class ReportPresetStoreTests: XCTestCase {
    func testNamedPresetPersistsExactSettingsAndCanBeDeleted() throws {
        let suite = "GitLoomUITests.ReportPresets.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ReportPresetStore(defaults: defaults)
        var options = ReportVisibilityOptions.externalSummary
        options.includeWorkingTreeSection = false

        XCTAssertTrue(store.load().isEmpty)
        let expected = try store.save(name: "  Weekly Share  ", options: options)
        XCTAssertEqual(expected.name, "Weekly Share")
        XCTAssertThrowsError(try store.save(name: "weekly share", options: .init()))
        XCTAssertThrowsError(try store.save(name: "External Summary", options: .init()))
        XCTAssertThrowsError(try store.save(name: "  ", options: .init()))

        let reopened = ReportPresetStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(reopened.load(), [expected])
        XCTAssertTrue(reopened.load().first?.options.externalSummaryPrivacyMode == true)
        XCTAssertTrue(reopened.load().first?.options.includeWorkingTreeSection == false)

        try reopened.remove(id: expected.id)
        XCTAssertTrue(store.load().isEmpty)
        XCTAssertFalse(BuiltInReportPreset.summaryOnly.options.externalSummaryPrivacyMode)
        XCTAssertTrue(BuiltInReportPreset.summaryOnly.options.summaryOnlyPrivacyMode)
    }
}
