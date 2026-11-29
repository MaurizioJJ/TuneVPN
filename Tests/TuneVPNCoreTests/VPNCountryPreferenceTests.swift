import XCTest
@testable import TuneVPNCore

final class VPNCountryPreferenceTests: XCTestCase {
    func testListRules() {
        XCTAssertTrue(VPNCountryPreference.isValid([]), "empty means Automatic")
        XCTAssertTrue(VPNCountryPreference.isValid(["it", "de", "us"]))
        XCTAssertFalse(VPNCountryPreference.isValid(["it", "it"]), "no duplicates")
        XCTAssertFalse(VPNCountryPreference.isValid(["eu"]), "groupings are not countries")
        XCTAssertFalse(VPNCountryPreference.isValid(["it; rm -rf /"]), "only known codes reach the shell")
        let eleven = Array(VPNCountryPreference.options.prefix(11).map(\.code))
        XCTAssertFalse(VPNCountryPreference.isValid(eleven), "at most ten")
    }
}
