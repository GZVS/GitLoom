import XCTest
@testable import GitLoomCore
@testable import GitLoomTestSupport

final class GitLoomGitBaselineTests: XCTestCase {
    func testSharedModelsBaseline() {
        let period = ReportingPeriod(
            startYear: 2026, startMonth: 11, startDay: 23,
            endYear: 2026, endMonth: 11, endDay: 29,
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        XCTAssertTrue(period.containsCommitterDate(period.startInstant))
        XCTAssertFalse(period.containsCommitterDate(period.endExclusiveInstant))
    }
}
