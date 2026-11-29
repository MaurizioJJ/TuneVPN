import Foundation
import XCTest
@testable import TuneVPNCore

final class TuneVPNCLIEngineTests: XCTestCase {
    func testLaunchConfirmationDoesNotClaimSelectedAppIsRoutedWhenNoProcessesAreReported() {
        let selected = [InstalledApp(name: "TVLok", path: "/Applications/TVLok.app")]

        let feedback = VPNLaunchFeedback.make(selectedApps: selected, routedApps: [], verification: nil, verificationProblem: nil)

        XCTAssertEqual(feedback.message, "TuneVPN couldn't confirm TVLok in the VPN group after launch.")
        XCTAssertFalse(feedback.isConfirmed)
    }

    func testLaunchConfirmationNamesSelectedAppsConfirmedInVPNGroup() {
        let selected = [InstalledApp(name: "TVLok", path: "/Applications/TVLok.app")]

        let verification = VPNRouteVerification(interface: "utun11", exitIP: "185.1.2.3", directIP: "93.4.5.6", verifiedAt: Date())

        let feedback = VPNLaunchFeedback.make(selectedApps: selected, routedApps: selected, verification: verification, verificationProblem: nil)

        XCTAssertEqual(feedback.message, "TVLok is running through the VPN. Verified: exits as 185.1.2.3, not 93.4.5.6.")
        XCTAssertTrue(feedback.isConfirmed)
    }

    func testLaunchConfirmationRefusesToClaimRoutingWithoutVerification() {
        let selected = [InstalledApp(name: "TVLok", path: "/Applications/TVLok.app")]

        let feedback = VPNLaunchFeedback.make(selectedApps: selected, routedApps: selected, verification: nil, verificationProblem: "The kill-switch rule is missing.")

        XCTAssertEqual(feedback.message, "TVLok started in the VPN group, but TuneVPN couldn't prove its traffic uses the VPN. The kill-switch rule is missing.")
        XCTAssertFalse(feedback.isConfirmed)
    }

    func testLaunchConfirmationReportsPartialSelectionWithoutClaimingAllAppsAreRouted() {
        let selected = [
            InstalledApp(name: "TVLok", path: "/Applications/TVLok.app"),
            InstalledApp(name: "Player", path: "/Applications/Player.app")
        ]

        let feedback = VPNLaunchFeedback.make(selectedApps: selected, routedApps: [selected[0]], verification: nil, verificationProblem: nil)

        XCTAssertEqual(feedback.message, "Confirmed TVLok; couldn't confirm Player in the VPN group.")
        XCTAssertFalse(feedback.isConfirmed)
    }

    func testQuitPolicyOnlyAllowsExitWhenRoutedProcessScanIsAvailableAndEmpty() {
        XCTAssertFalse(TuneVPNQuitPolicy.canQuit(routedProcessIDs: nil))
        XCTAssertTrue(TuneVPNQuitPolicy.canQuit(routedProcessIDs: []))
        XCTAssertFalse(TuneVPNQuitPolicy.canQuit(routedProcessIDs: [123]))
    }

    func testRoutedProcessParserReturnsOnlyProcessesInTuneVPNGroup() {
        XCTAssertEqual(
            TuneVPNRoutedProcesses.parse(
                groupOutput: "PrimaryGroupID: 701\n",
                processOutput: "  20 101\n 701 202\n 701 303\n"
            ),
            [202, 303]
        )
    }

    func testRoutedProcessParserRejectsMalformedGroupAndProcessRows() {
        XCTAssertNil(TuneVPNRoutedProcesses.parse(groupOutput: "missing", processOutput: "701 5"))
        XCTAssertEqual(TuneVPNRoutedProcesses.parse(groupOutput: "PrimaryGroupID: 701", processOutput: "bad row\n702 8"), [])
    }

    func testInterfaceStateRecognizesUpRunningUTunFlags() {
        let output = "utun12: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1420\n"
        XCTAssertTrue(TuneVPNInterfaceState.isUp(output, interface: "utun12"))
    }

    func testInterfaceStateRejectsDownOrMismatchedInterfaces() {
        XCTAssertFalse(TuneVPNInterfaceState.isUp(
            "utun12: flags=8050<POINTOPOINT,RUNNING,MULTICAST> mtu 1420\n",
            interface: "utun12"
        ))
        XCTAssertFalse(TuneVPNInterfaceState.isUp(
            "utun120: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1420\n",
            interface: "utun12"
        ))
    }

    func testStatusUsesTheRecordedTuneVPNInterface() async throws {
        let home = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let configuration = home.appending(path: ".config/tunevpn")
        try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)
        try "utun12\n".write(to: configuration.appending(path: "tunnel-if"), atomically: true, encoding: .utf8)
        let system = FakeTuneVPNSystem(interfaceUp: true)
        let engine = TuneVPNCLIEngine(system: system, homeDirectory: home)

        let status = await engine.status()

        XCTAssertEqual(status, VPNStatus(connection: .connected, interface: "utun12"))
    }

    func testStatusReportsDisconnectedWhenRecordedInterfaceIsMissing() async throws {
        let home = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let configuration = home.appending(path: ".config/tunevpn")
        try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)
        try "utun12\n".write(to: configuration.appending(path: "tunnel-if"), atomically: true, encoding: .utf8)
        let system = FakeTuneVPNSystem(interfaceUp: false)
        let engine = TuneVPNCLIEngine(system: system, homeDirectory: home)

        let status = await engine.status()
        XCTAssertEqual(status, VPNStatus(connection: .disconnected))
    }

    func testStatusRejectsUnrecognizedInterfaceState() async throws {
        let home = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: home) }
        let configuration = home.appending(path: ".config/tunevpn")
        try FileManager.default.createDirectory(at: configuration, withIntermediateDirectories: true)
        try "utun12;touch /tmp/bad\n".write(to: configuration.appending(path: "tunnel-if"), atomically: true, encoding: .utf8)
        let system = FakeTuneVPNSystem(interfaceUp: true)
        let engine = TuneVPNCLIEngine(system: system, homeDirectory: home)

        let status = await engine.status()
        XCTAssertEqual(status, VPNStatus(connection: .failed("TuneVPN has invalid tunnel state")))
        let inspected = await system.inspectedInterfaces()
        XCTAssertTrue(inspected.isEmpty)
    }

    func testLaunchesSeveralAppsWithOneRequestAndSelectedCountry() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let appURLs = [root.appending(path: "Publisher's App.app"), root.appending(path: "Second App.app")]
        for appURL in appURLs { try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true) }
        let system = FakeTuneVPNSystem(interfaceUp: false)
        let engine = TuneVPNCLIEngine(system: system, homeDirectory: root)

        try await engine.launch(appPaths: appURLs.map(\.path), countryCodes: ["it"])

        let requests = await system.recordedRequests()
        XCTAssertEqual(requests, [.launch(appPaths: appURLs.map { $0.standardizedFileURL.path }, countryCodes: ["it"])])
    }

    func testLaunchCommandBringsTunnelUpThenRunsEachAppWithSelectedCountry() throws {
        let root = URL(fileURLWithPath: "/tmp/tunevpn-test")
        let scripts = root.appending(path: "tunnel-scripts")
        let apps = ["/Applications/Publisher's App.app", "/Applications/Second App.app"]
        let paths = TuneVPNScriptPaths(
            scriptsDirectory: scripts,
            shellCompatibilityScript: root.appending(path: "nohup-compat.sh"),
            detachHelper: root.appending(path: "tunevpn-detach")
        )

        let command = TuneVPNCommands.command(
            for: .launch(appPaths: apps, countryCodes: ["it"]),
            paths: paths,
            username: "test-user",
            configurationDirectory: root.appending(path: ".config/tunevpn")
        )

        XCTAssertTrue(command.hasPrefix("set -e\n"))
        XCTAssertTrue(command.contains("SUDO_USER='test-user'"))
        XCTAssertTrue(command.contains("BASH_ENV='\(root.appending(path: "nohup-compat.sh").path)'"))
        XCTAssertTrue(command.contains("TUNEVPN_DETACH_HELPER='\(root.appending(path: "tunevpn-detach").path)'"))
        XCTAssertTrue(command.contains("for TUNEVPN_COUNTRY in 'it'; do"))
        XCTAssertTrue(command.contains(shellQuote(scripts.appending(path: "up.sh").path)))
        XCTAssertTrue(command.contains("TUNEVPN_UID=$(/usr/bin/id -u 'test-user')"))
        XCTAssertEqual(
            command.components(separatedBy: "/bin/launchctl asuser \"$TUNEVPN_UID\" /usr/bin/env -u BASH_ENV -u TUNEVPN_DETACH_HELPER HOME=\"$TUNEVPN_HOME\" USER='test-user' LOGNAME='test-user' SHELL=\"$TUNEVPN_SHELL\" TMPDIR=\"$TUNEVPN_TMPDIR\" PATH=/usr/bin:/bin:/usr/sbin:/sbin __CF_USER_TEXT_ENCODING=\"$TUNEVPN_TEXT_ENCODING\" \(shellQuote(root.appending(path: "tunevpn-detach").path)) \(shellQuote(scripts.appending(path: "run.sh").path))").count - 1,
            2
        )
        // Apps must get the user's home, not root's, or they lose the login keychain.
        XCTAssertTrue(command.contains("TUNEVPN_HOME=$(/usr/bin/dscl . -read /Users/'test-user' NFSHomeDirectory"))
        XCTAssertTrue(command.contains("TUNEVPN_TMPDIR=$(/usr/bin/sudo -u 'test-user' /usr/bin/getconf DARWIN_USER_TEMP_DIR)"))
        for app in apps { XCTAssertTrue(command.contains(shellQuote(app))) }
        let upIndex = try XCTUnwrap(command.range(of: "up.sh")).lowerBound
        let runIndex = try XCTUnwrap(command.range(of: "run.sh")).lowerBound
        XCTAssertLessThan(upIndex, runIndex)
    }

    func testProtectedPathsSearchOnlyFoldersThatNeedAPasswordToChange() {
        let command = TuneVPNCommands.command(
            for: .status,
            paths: .protected,
            username: "test-user",
            configurationDirectory: URL(fileURLWithPath: "/Users/test-user/.config/tunevpn")
        )

        XCTAssertTrue(command.contains("PATH='/usr/bin:/bin:/usr/sbin:/sbin'"))
        XCTAssertFalse(command.contains("homebrew"))
        XCTAssertTrue(command.hasSuffix("'/Library/Application Support/TuneVPN/libexec/status.sh'"))
    }

    func testRequestValidationRejectsPathsThatAreNotPlainAppBundles() throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "Example.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)

        XCTAssertNoThrow(try TuneVPNPrivilegedRequest.launch(appPaths: [app.standardizedFileURL.path], countryCodes: []).validate())
        XCTAssertThrowsError(try TuneVPNPrivilegedRequest.launch(appPaths: [root.path + "/./Example.app"], countryCodes: []).validate())
        XCTAssertThrowsError(try TuneVPNPrivilegedRequest.launch(appPaths: ["/usr/bin/curl"], countryCodes: []).validate())
        XCTAssertThrowsError(try TuneVPNPrivilegedRequest.launch(appPaths: [app.standardizedFileURL.path], countryCodes: ["xx"]).validate())
        XCTAssertNoThrow(try TuneVPNPrivilegedRequest.disconnect.validate())
    }

    func testRequestsSurviveTheJSONTripToTheHelper() throws {
        let request = TuneVPNPrivilegedRequest.launch(appPaths: ["/Applications/TVLok.app"], countryCodes: [])
        let decoded = try JSONDecoder().decode(TuneVPNPrivilegedRequest.self, from: JSONEncoder().encode(request))
        XCTAssertEqual(decoded, request)
    }

    func testLaunchRejectsEmptySelectionBeforeRequestingAuthorization() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let system = FakeTuneVPNSystem(interfaceUp: false)
        let engine = TuneVPNCLIEngine(system: system, homeDirectory: root)

        do {
            try await engine.launch(appPaths: [], countryCodes: [])
            XCTFail("Expected empty selection to be rejected")
        } catch let error as VPNEngineError {
            XCTAssertEqual(error, .noAppsSelected)
        }
        let requests = await system.recordedRequests()
        XCTAssertTrue(requests.isEmpty)
    }

    func testLaunchRejectsUnsupportedCountryBeforeRequestingAuthorization() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let appURL = root.appending(path: "Example.app")
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        let system = FakeTuneVPNSystem(interfaceUp: false)
        let engine = TuneVPNCLIEngine(system: system, homeDirectory: root)

        do {
            try await engine.launch(appPaths: [appURL.path], countryCodes: ["xx"])
            XCTFail("Expected unsupported country to be rejected")
        } catch let error as VPNEngineError {
            XCTAssertEqual(error, .invalidCountryCode)
        }
        let requests = await system.recordedRequests()
        XCTAssertTrue(requests.isEmpty)
    }

    func testDisconnectSendsOnlyADisconnectRequest() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let system = FakeTuneVPNSystem(interfaceUp: false)
        let engine = TuneVPNCLIEngine(system: system, homeDirectory: root)

        try await engine.disconnect()

        let requests = await system.recordedRequests()
        XCTAssertEqual(requests, [.disconnect])
        let command = TuneVPNCommands.command(
            for: .disconnect,
            paths: TuneVPNScriptPaths(
                scriptsDirectory: URL(fileURLWithPath: "/opt/tunnel"),
                shellCompatibilityScript: URL(fileURLWithPath: "/dev/null"),
                detachHelper: URL(fileURLWithPath: "/usr/bin/false")
            ),
            username: "test-user",
            configurationDirectory: root
        )
        XCTAssertTrue(command.hasSuffix("'/opt/tunnel/down.sh'"))
    }

    func testDisconnectSurfacesKillSwitchForAppsStillRunning() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let system = FakeTuneVPNSystem(interfaceUp: false, commandOutput: "Still open, held offline by the kill switch")
        let engine = TuneVPNCLIEngine(system: system, homeDirectory: root)

        do {
            try await engine.disconnect()
            XCTFail("Expected the remaining kill switch to be reported")
        } catch let error as VPNEngineError {
            XCTAssertEqual(error, .appsRemainBlocked)
        }
    }

    func testLaunchRejectsNonAppPathsBeforeRequestingAuthorization() async throws {
        let root = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let system = FakeTuneVPNSystem(interfaceUp: false)
        let engine = TuneVPNCLIEngine(system: system, homeDirectory: root)

        do {
            try await engine.launch(appPaths: ["/usr/bin/curl"], countryCodes: [])
            XCTFail("Expected non-app path to be rejected")
        } catch let error as VPNEngineError {
            XCTAssertEqual(error, .invalidAppPath)
        }

        let requests = await system.recordedRequests()
        XCTAssertTrue(requests.isEmpty)
    }

    private func makeTemporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

final class TuneVPNStatusReportTests: XCTestCase {
    func testHelperInstallerRunsTheBundledScriptForThisAppAsAdministrator() {
        let script = TuneVPNHelperInstaller.appleScript(appBundle: URL(fileURLWithPath: "/Applications/VPN \"only\".app"))

        XCTAssertTrue(script.hasPrefix("do shell script \"'/Applications/VPN \\\"only\\\".app/Contents/Resources/install-helper.sh' '/Applications/VPN \\\"only\\\".app'\""))
        XCTAssertTrue(script.hasSuffix("with administrator privileges"))
    }

    func testFailureSummaryKeepsOnlyTheLastLineWithoutColourCodes() {
        let output = "selected country: CZ\ninterface: utun11\n\n  \u{1B}[2mTunnel up.\u{1B}[0m\ntunevpn-detach: setsid: Operation not permitted\n"
        XCTAssertEqual(TuneVPNFailureMessage.summary(output), "tunevpn-detach: setsid: Operation not permitted")
    }

    func testOutdatedFilesNamesInstalledCopiesThatDifferFromTheAppBuild() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appending(path: "TuneVPN.app")
        let protected = root.appending(path: "libexec")
        for folder in [app.appending(path: "Contents/MacOS"), app.appending(path: "Contents/Resources"), protected] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try Data("helper".utf8).write(to: app.appending(path: "Contents/MacOS/tunevpn-helper"))
        try Data("detach v2".utf8).write(to: app.appending(path: "Contents/Resources/tunevpn-detach"))
        try Data("nohup".utf8).write(to: app.appending(path: "Contents/Resources/nohup-compat.sh"))
        let installedHelper = root.appending(path: "installed-helper")
        try Data("helper".utf8).write(to: installedHelper)
        try Data("detach v1".utf8).write(to: protected.appending(path: "tunevpn-detach"))
        try Data("nohup".utf8).write(to: protected.appending(path: "nohup-compat.sh"))

        XCTAssertEqual(
            TuneVPNHelper.outdatedFiles(appBundle: app, installedBinary: installedHelper, protectedDirectory: protected),
            ["tunevpn-detach"]
        )
    }

    func testStatusReportAsksForTheStatusActionAndStripsColour() async throws {
        let system = FakeTuneVPNSystem(
            interfaceUp: true,
            commandOutput: "tunnel:   up on utun11 (10.5.0.2)\n\n\u{1B}[2min vpn:\u{1B}[0m\n  20585  /Applications/TVLok.app/Contents/MacOS/TVLok\n"
        )
        let engine = TuneVPNCLIEngine(system: system)

        let report = try await engine.statusReport()

        XCTAssertEqual(report, "tunnel:   up on utun11 (10.5.0.2)\nin vpn:\n  20585  /Applications/TVLok.app/Contents/MacOS/TVLok")
        let requests = await system.recordedRequests()
        XCTAssertEqual(requests, [.status])
    }

    func testVerifyRoutingSendsTheVerifyActionAndParsesItsProof() async throws {
        let system = FakeTuneVPNSystem(interfaceUp: true, commandOutput: VPNRouteVerificationTests.provenOutput)
        let engine = TuneVPNCLIEngine(system: system)

        let verification = try await engine.verifyRouting()

        XCTAssertEqual(verification.exitIP, "185.1.2.3")
        let requests = await system.recordedRequests()
        XCTAssertEqual(requests, [.verify])
    }

    func testVerifyCommandProbesFromInsideTheGroupBetweenTunnelCounterReads() throws {
        let root = URL(fileURLWithPath: "/tmp/tunevpn-test")
        let paths = TuneVPNScriptPaths(
            scriptsDirectory: root.appending(path: "scripts"),
            shellCompatibilityScript: root.appending(path: "nohup-compat.sh"),
            detachHelper: root.appending(path: "tunevpn-detach")
        )

        let command = TuneVPNCommands.command(for: .verify, paths: paths, username: "test-user", configurationDirectory: root.appending(path: ".config/tunevpn"))

        XCTAssertTrue(command.contains("/sbin/pfctl -a com.apple/tunevpn -sr"))
        XCTAssertTrue(command.contains("/sbin/pfctl -s info"))
        let before = try XCTUnwrap(command.range(of: "tunnel-counters-before=")).lowerBound
        let probe = try XCTUnwrap(command.range(of: "vpn-ip=$(\(TuneVPNCommands.shellQuote(root.appending(path: "scripts/run.sh").path)) /usr/bin/curl")).lowerBound
        let after = try XCTUnwrap(command.range(of: "tunnel-counters-after=")).lowerBound
        XCTAssertLessThan(before, probe)
        XCTAssertLessThan(probe, after)
    }
}

private actor FakeTuneVPNSystem: TuneVPNSystem {
    private let interfaceUp: Bool
    private let commandOutput: String
    private var requests: [TuneVPNPrivilegedRequest] = []
    private var interfaces: [String] = []

    init(interfaceUp: Bool, commandOutput: String = "") {
        self.interfaceUp = interfaceUp
        self.commandOutput = commandOutput
    }

    func isInterfaceUp(_ interface: String) async -> Bool {
        interfaces.append(interface)
        return interfaceUp
    }

    func routedProcessIDs() async -> Set<Int>? { [] }

    nonisolated var usesPrivilegedHelper: Bool { false }

    func runPrivileged(_ request: TuneVPNPrivilegedRequest) async throws -> String {
        requests.append(request)
        return commandOutput
    }

    func recordedRequests() -> [TuneVPNPrivilegedRequest] {
        requests
    }

    func inspectedInterfaces() -> [String] {
        interfaces
    }
}
