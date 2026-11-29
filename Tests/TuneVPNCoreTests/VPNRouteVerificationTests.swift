import Foundation
import XCTest
@testable import TuneVPNCore

final class VPNRouteVerificationTests: XCTestCase {
    static let rules = """
    pf-rules-begin
    pass out quick on ! lo0 route-to (utun11 10.5.0.2) inet proto tcp all group = 501 flags S/SA keep state
    pass out quick on ! lo0 route-to (utun11 10.5.0.2) inet proto udp all group = 501 keep state
    block return out quick on ! lo0 all group = 501
    pf-rules-end
    """

    static let provenOutput = """
    tunnel-if=utun11
    tunnel-up=1
    pf-enabled=1
    group-id=501
    \(rules)
    direct-ip=93.4.5.6
    tunnel-counters-before=utun11     1420  <Link#28>                          100     0      34496       51     0       8924     0
    vpn-ip=185.1.2.3
    tunnel-counters-after=utun11     1420  <Link#28>                          120     0      40000       70     0       9900     0
    """

    private func reason(_ output: String) -> String? {
        if case .failure(.failed(let reason)) = VPNRouteVerificationParser.parse(output) { return reason }
        return nil
    }

    func testProvenOutputVerifiesWithTheTunnelExitIP() throws {
        let now = Date()
        let verification = try VPNRouteVerificationParser.parse(Self.provenOutput, now: now).get()

        XCTAssertEqual(verification, VPNRouteVerification(interface: "utun11", exitIP: "185.1.2.3", directIP: "93.4.5.6", verifiedAt: now))
    }

    func testSameExitIPAsTheNormalConnectionIsALeak() {
        let output = Self.provenOutput.replacingOccurrences(of: "vpn-ip=185.1.2.3", with: "vpn-ip=93.4.5.6")

        XCTAssertEqual(reason(output), "The VPN group reaches the internet as 93.4.5.6, the same as without the VPN. Traffic is leaking.")
    }

    func testNoAnswerFromInsideTheGroupFails() {
        let output = Self.provenOutput.replacingOccurrences(of: "vpn-ip=185.1.2.3", with: "vpn-ip=")

        XCTAssertEqual(reason(output), "A test connection from the VPN group got no answer through the tunnel.")
    }

    func testProbeThatNeverCrossedTheTunnelFails() {
        let output = Self.provenOutput.replacingOccurrences(
            of: "120     0      40000       70     0       9900",
            with: "100     0      34496       51     0       8924"
        )

        XCTAssertEqual(reason(output), "The test connection did not pass through utun11.")
    }

    func testDisabledFirewallFails() {
        let output = Self.provenOutput.replacingOccurrences(of: "pf-enabled=1", with: "pf-enabled=0")

        XCTAssertEqual(reason(output), "The macOS firewall (PF) is disabled, so nothing steers traffic into the tunnel.")
    }

    func testRulesForAnotherTunnelDoNotCount() {
        let output = Self.provenOutput.replacingOccurrences(of: "route-to (utun11 ", with: "route-to (utun9 ")

        XCTAssertEqual(reason(output), "The firewall rule that sends the VPN group into utun11 is missing.")
    }

    func testMissingKillSwitchFails() {
        let output = Self.provenOutput.replacingOccurrences(of: "block return out quick on ! lo0 all group = 501\n", with: "")

        XCTAssertEqual(reason(output), "The kill-switch rule is missing, so the VPN group could leak if the tunnel drops.")
    }

    func testBlockBeforePassMeansNothingIsRouted() {
        XCTAssertEqual(
            VPNRouteVerificationParser.ruleProblem([
                "block return out quick on ! lo0 all group = 501",
                "pass out quick on ! lo0 route-to (utun11 10.5.0.2) inet proto tcp all group = 501 flags S/SA keep state",
                "pass out quick on ! lo0 route-to (utun11 10.5.0.2) inet proto udp all group = 501 keep state"
            ], interface: "utun11", groupID: 501),
            "The firewall rules are out of order."
        )
    }

    func testStrayPassRuleForTheGroupFails() {
        XCTAssertEqual(
            VPNRouteVerificationParser.ruleProblem([
                "pass out quick on ! lo0 route-to (utun11 10.5.0.2) inet proto tcp all group = 501 flags S/SA keep state",
                "pass out quick on ! lo0 route-to (utun11 10.5.0.2) inet proto udp all group = 501 keep state",
                "pass out quick on en0 inet proto icmp all group = 501",
                "block return out quick on ! lo0 all group = 501"
            ], interface: "utun11", groupID: 501),
            "An unexpected firewall rule lets VPN group traffic bypass utun11."
        )
    }

    func testDownTunnelAndMissingStateFail() {
        XCTAssertEqual(reason("tunnel-if=\n"), "No VPN tunnel is recorded.")
        XCTAssertEqual(reason("tunnel-if=utun11\ntunnel-up=0\n"), "The tunnel utun11 is down.")
    }

    func testVerificationExpiresAndBelongsToOneTunnel() {
        let now = Date()
        let verification = VPNRouteVerification(interface: "utun11", exitIP: "185.1.2.3", directIP: "93.4.5.6", verifiedAt: now)

        XCTAssertTrue(verification.isCurrent(interface: "utun11", now: now.addingTimeInterval(60)))
        XCTAssertFalse(verification.isCurrent(interface: "utun12", now: now))
        XCTAssertFalse(verification.isCurrent(interface: "utun11", now: now.addingTimeInterval(VPNRouteVerification.lifetime + 1)))
    }
}
