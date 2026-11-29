import XCTest
@testable import TuneVPNCore

final class VPNAutoDisconnectTests: XCTestCase {
    func testDisconnectsOnceAfterTheLastRoutedAppHasBeenGoneForSeveralChecks() {
        var policy = VPNAutoDisconnect()
        XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: [42]))
        XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: []))
        XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: []))
        XCTAssertTrue(policy.observe(connection: .connected, routedProcessIDs: []))
        XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: []))
    }

    func testNeverDisconnectsATunnelThatHasNotCarriedAnApp() {
        var policy = VPNAutoDisconnect()
        for _ in 0..<10 {
            XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: []))
        }
    }

    func testAnAppReturningResetsTheCountdown() {
        var policy = VPNAutoDisconnect()
        _ = policy.observe(connection: .connected, routedProcessIDs: [42])
        _ = policy.observe(connection: .connected, routedProcessIDs: [])
        _ = policy.observe(connection: .connected, routedProcessIDs: [])
        XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: [43]))
        XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: []))
        XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: []))
        XCTAssertTrue(policy.observe(connection: .connected, routedProcessIDs: []))
    }

    func testFailedProcessScansAndDisconnectsDoNotCount() {
        var policy = VPNAutoDisconnect()
        _ = policy.observe(connection: .connected, routedProcessIDs: [42])
        for _ in 0..<5 {
            XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: nil))
        }
        XCTAssertFalse(policy.observe(connection: .disconnected, routedProcessIDs: []))
        for _ in 0..<5 {
            XCTAssertFalse(policy.observe(connection: .connected, routedProcessIDs: []))
        }
    }
}
