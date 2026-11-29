import XCTest
@testable import TuneVPNCore

final class VPNDropKillSwitchTests: XCTestCase {
    func testFiresOnceWhenTheTunnelStaysDownWithAppsRouted() {
        var policy = VPNDropKillSwitch()
        XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: [42], userAction: false))
        XCTAssertFalse(policy.observe(connection: .disconnected, routedProcessIDs: [42], userAction: false))
        XCTAssertTrue(policy.observe(connection: .disconnected, routedProcessIDs: [42], userAction: false))
        XCTAssertFalse(policy.observe(connection: .disconnected, routedProcessIDs: [42], userAction: false))
    }

    func testOneMissedReadingDoesNotFire() {
        var policy = VPNDropKillSwitch()
        _ = policy.observe(connection: .connected, routedProcessIDs: [42], userAction: false)
        XCTAssertFalse(policy.observe(connection: .failed("x"), routedProcessIDs: [42], userAction: false))
        XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: [42], userAction: false))
        XCTAssertFalse(policy.observe(connection: .disconnected, routedProcessIDs: [42], userAction: false))
    }

    func testStopAndConnectNeverCount() {
        var policy = VPNDropKillSwitch()
        _ = policy.observe(connection: .connected, routedProcessIDs: [42], userAction: false)
        _ = policy.observe(connection: .disconnected, routedProcessIDs: [42], userAction: true)
        for _ in 0..<5 {
            XCTAssertFalse(policy.observe(connection: .disconnected, routedProcessIDs: [42], userAction: false))
        }
    }

    func testNothingToQuitOrAnUnknownScanDoesNotFire() {
        var policy = VPNDropKillSwitch()
        _ = policy.observe(connection: .connected, routedProcessIDs: [], userAction: false)
        _ = policy.observe(connection: .disconnected, routedProcessIDs: [], userAction: false)
        XCTAssertFalse(policy.observe(connection: .disconnected, routedProcessIDs: [], userAction: false))

        var unknown = VPNDropKillSwitch()
        _ = unknown.observe(connection: .connected, routedProcessIDs: [42], userAction: false)
        XCTAssertFalse(unknown.observe(connection: .disconnected, routedProcessIDs: nil, userAction: false))
        XCTAssertFalse(unknown.observe(connection: .disconnected, routedProcessIDs: [42], userAction: false))
        XCTAssertTrue(unknown.observe(connection: .disconnected, routedProcessIDs: [42], userAction: false))
    }
}
