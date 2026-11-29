import XCTest
@testable import TuneVPNCore

final class InstalledAppSearchTests: XCTestCase {
    func testSubmittedSearchSelectsOnlyOneUniqueMatch() {
        let apps = [
            InstalledApp(name: "TVLok", path: "/Applications/TVLok.app"),
            InstalledApp(name: "TV", path: "/Applications/TV.app")
        ]

        XCTAssertEqual(
            InstalledAppSearch.uniqueSubmittedResult(for: "tvlok", in: apps),
            apps[0]
        )
        XCTAssertNil(InstalledAppSearch.uniqueSubmittedResult(for: "tv", in: apps))
        XCTAssertNil(InstalledAppSearch.uniqueSubmittedResult(for: "", in: apps))
        XCTAssertNil(InstalledAppSearch.uniqueSubmittedResult(for: "missing", in: apps))
    }

    func testResultsTrimWhitespaceAndMatchCaseInsensitively() {
        let apps = [
            InstalledApp(name: "TVLok", path: "/Applications/TVLok.app"),
            InstalledApp(name: "TV", path: "/Applications/TV.app"),
            InstalledApp(name: "Calendar", path: "/Applications/Calendar.app")
        ]

        XCTAssertEqual(
            InstalledAppSearch.results(for: "  tvlok  ", in: apps).map(\.name),
            ["TVLok"]
        )
    }

    func testEmptyQueryShowsAllAndWhitespaceOnlyQueryDoesNotRevealResults() {
        let apps = [
            InstalledApp(name: "TVLok", path: "/Applications/TVLok.app"),
            InstalledApp(name: "Calendar", path: "/Applications/Calendar.app")
        ]

        XCTAssertEqual(InstalledAppSearch.results(for: "", in: apps), apps)
        XCTAssertFalse(InstalledAppSearch.shouldRevealResults(for: " \t\n"))
    }

    func testSubmittingNonemptySearchRevealsDirectResults() {
        XCTAssertTrue(InstalledAppSearch.shouldRevealResults(for: "tvlok"))
    }
}
