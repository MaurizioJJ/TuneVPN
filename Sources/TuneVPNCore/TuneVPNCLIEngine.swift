import Foundation

public protocol TuneVPNSystem: Sendable {
    func isInterfaceUp(_ interface: String) async -> Bool
    func routedProcessIDs() async -> Set<Int>?
    /// Whether privileged requests go to the root helper, which trusts only
    /// the signed app, so the app must confirm the user with Touch ID itself.
    var usesPrivilegedHelper: Bool { get }
    func runPrivileged(_ request: TuneVPNPrivilegedRequest) async throws -> String
}

public struct TuneVPNCLIEngine: VPNEngine {
    private let system: any TuneVPNSystem
    private let configurationDirectory: URL

    public init(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser, username: String = NSUserName()) {
        let configurationDirectory = homeDirectory.appending(path: ".config/tunevpn")
        let resources = Bundle.main.resourceURL
        self.init(
            system: MacTuneVPNSystem(
                askPassHelper: resources?.appending(path: "tunevpn-askpass") ?? URL(fileURLWithPath: "/usr/bin/false"),
                fallbackPaths: TuneVPNScriptPaths(
                    scriptsDirectory: resources?.appending(path: "tunnel") ?? URL(fileURLWithPath: "/nonexistent"),
                    shellCompatibilityScript: resources?.appending(path: "nohup-compat.sh") ?? URL(fileURLWithPath: "/dev/null"),
                    detachHelper: resources?.appending(path: "tunevpn-detach") ?? URL(fileURLWithPath: "/usr/bin/false")
                ),
                username: username,
                configurationDirectory: configurationDirectory
            ),
            homeDirectory: homeDirectory
        )
    }

    public init(system: any TuneVPNSystem, homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.system = system
        self.configurationDirectory = homeDirectory.appending(path: ".config/tunevpn")
    }

    public var requiresAppAuthentication: Bool { system.usesPrivilegedHelper }

    public func status() async -> VPNStatus {
        let stateURL = configurationDirectory.appending(path: "tunnel-if")
        guard let value = try? String(contentsOf: stateURL, encoding: .utf8) else {
            return VPNStatus(connection: .disconnected)
        }

        let interface = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isTuneVPNInterface(interface) else {
            return VPNStatus(connection: .failed("TuneVPN has invalid tunnel state"))
        }

        return await system.isInterfaceUp(interface)
            ? VPNStatus(connection: .connected, interface: interface)
            : VPNStatus(connection: .disconnected)
    }

    public func routedProcessIDs() async -> Set<Int>? {
        await system.routedProcessIDs()
    }

    /// What TuneVPN's own status.sh reports. It runs as root so it can also
    /// fetch the exit IP from inside the tunnel. It lists every process in the
    /// group, helpers included, not only apps.
    public func statusReport() async throws -> String {
        TuneVPNStatusReport.clean(try await system.runPrivileged(.status))
    }

    public func verifyRouting() async throws -> VPNRouteVerification {
        try VPNRouteVerificationParser.parse(try await system.runPrivileged(.verify)).get()
    }

    public func launch(appPaths: [String], countryCodes: [String]) async throws {
        let request = TuneVPNPrivilegedRequest.launch(
            appPaths: appPaths.map { URL(fileURLWithPath: $0).standardizedFileURL.path },
            countryCodes: countryCodes
        )
        try request.validate()
        _ = try await system.runPrivileged(request)
    }

    public func disconnect() async throws {
        let output = try await system.runPrivileged(.disconnect)
        if output.contains("Still open, held offline by the kill switch") {
            throw VPNEngineError.appsRemainBlocked
        }
    }

    private func isTuneVPNInterface(_ interface: String) -> Bool {
        guard interface.hasPrefix("utun") else { return false }
        let number = interface.dropFirst(4)
        return !number.isEmpty && number.allSatisfy(\.isNumber)
    }
}

private struct MacTuneVPNSystem: TuneVPNSystem {
    let askPassHelper: URL
    let fallbackPaths: TuneVPNScriptPaths
    let username: String
    let configurationDirectory: URL

    func isInterfaceUp(_ interface: String) async -> Bool {
        do {
            let output = try await TuneVPNProcess.run(executable: "/sbin/ifconfig", arguments: [interface])
            return TuneVPNInterfaceState.isUp(output, interface: interface)
        } catch {
            return false
        }
    }

    func routedProcessIDs() async -> Set<Int>? {
        do {
            async let groupOutput = TuneVPNProcess.run(executable: "/usr/bin/dscl", arguments: [".", "-read", "/Groups/tunevpn", "PrimaryGroupID"])
            // PF's `group` matches the effective group, so that is what counts.
            async let processOutput = TuneVPNProcess.run(executable: "/bin/ps", arguments: ["-axo", "gid=,pid="])
            return TuneVPNRoutedProcesses.parse(groupOutput: try await groupOutput, processOutput: try await processOutput)
        } catch {
            return nil
        }
    }

    var usesPrivilegedHelper: Bool { TuneVPNHelper.isUsable }

    func runPrivileged(_ request: TuneVPNPrivilegedRequest) async throws -> String {
        if usesPrivilegedHelper {
            return try await TuneVPNHelperClient.perform(request)
        }
        // Fail before the password prompt, not after it.
        let upScript = fallbackPaths.scriptsDirectory.appending(path: "up.sh").path
        guard FileManager.default.isExecutableFile(atPath: upScript) else {
            throw TuneVPNCommandError.commandFailed(
                "The tunnel scripts are missing from TuneVPN.app. Download and install TuneVPN again.")
        }
        return try await runWithSudo(TuneVPNCommands.command(
            for: request,
            paths: fallbackPaths,
            username: username,
            configurationDirectory: configurationDirectory
        ))
    }

    // Without the helper: sudo, whose PAM stack may offer Touch ID, falling
    // back to the bundled askpass password dialog.
    private func runWithSudo(_ command: String) async throws -> String {
        do {
            return try await TuneVPNProcess.run(
                executable: "/usr/bin/sudo",
                arguments: ["-A", "--", "/bin/bash", "-c", command],
                environment: ["SUDO_ASKPASS": askPassHelper.path]
            )
        } catch TuneVPNCommandError.commandFailed(let details)
            where details.contains("no password was provided") || details.contains("a password is required") {
            throw TuneVPNCommandError.commandFailed("Authorization was cancelled.")
        }
    }
}

/// Talks to the root helper over XPC. The helper accepts only callers signed
/// as this app by the same team, so an unsigned or other build is refused.
enum TuneVPNHelperClient {
    static func perform(_ request: TuneVPNPrivilegedRequest) async throws -> String {
        let payload = try JSONEncoder().encode(request)
        return try await withCheckedThrowingContinuation { continuation in
            let connection = NSXPCConnection(machServiceName: TuneVPNHelper.machServiceName, options: .privileged)
            connection.remoteObjectInterface = NSXPCInterface(with: TuneVPNHelperProtocol.self)
            let reply = OneShot(continuation: continuation, connection: connection)
            connection.invalidationHandler = {
                reply.finish(.failure(TuneVPNCommandError.commandFailed("The TuneVPN helper refused the connection. Reinstall it with scripts/install-helper.sh.")))
            }
            connection.resume()
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                reply.finish(.failure(TuneVPNCommandError.commandFailed("The TuneVPN helper is unavailable: \(error.localizedDescription)")))
            } as? TuneVPNHelperProtocol
            guard let proxy else {
                reply.finish(.failure(TuneVPNCommandError.commandFailed("The TuneVPN helper has an unexpected interface.")))
                return
            }
            proxy.perform(payload) { output, error in
                if let error {
                    reply.finish(.failure(TuneVPNCommandError.commandFailed(error)))
                } else {
                    reply.finish(.success(output ?? ""))
                }
            }
        }
    }

    /// Resumes the continuation once, whichever XPC callback arrives first.
    private final class OneShot: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String, Error>?
        private let connection: NSXPCConnection

        init(continuation: CheckedContinuation<String, Error>, connection: NSXPCConnection) {
            self.continuation = continuation
            self.connection = connection
        }

        func finish(_ result: Result<String, Error>) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            guard let pending else { return }
            pending.resume(with: result)
            connection.invalidate()
        }
    }
}

public enum TuneVPNProcess {
    /// Runs a program with stdin closed and returns its combined output.
    /// Throws with that output when the program exits non-zero.
    public static func run(executable: String, arguments: [String], environment: [String: String]? = nil, replacingEnvironment: Bool = false) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            let process = Process()
            let output = Pipe()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            if let environment {
                process.environment = replacingEnvironment
                    ? environment
                    : ProcessInfo.processInfo.environment.merging(environment) { $1 }
            }
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = output
            try process.run()

            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let result = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard process.terminationStatus == 0 else {
                throw TuneVPNCommandError.commandFailed(result)
            }
            return result
        }.value
    }
}

public enum TuneVPNRoutedProcesses {
    public static func parse(groupOutput: String, processOutput: String) -> Set<Int>? {
        let groupFields = groupOutput.split(whereSeparator: \.isWhitespace)
        guard let groupID = groupFields.last.flatMap({ Int($0) }) else { return nil }

        return Set(processOutput.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 2, Int(fields[0]) == groupID else { return nil }
            return Int(fields[1])
        })
    }
}

public enum TuneVPNFailureMessage {
    /// The scripts print progress before failing; the reason is their last
    /// line. Colour codes are dropped.
    public static func summary(_ output: String) -> String {
        TuneVPNStatusReport.clean(output)
            .split(whereSeparator: \.isNewline)
            .last
            .map { $0.trimmingCharacters(in: .whitespaces) } ?? output
    }
}

public enum TuneVPNStatusReport {
    /// Drops terminal colour codes and blank lines from TuneVPN's output.
    public static func clean(_ output: String) -> String {
        output
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).isEmpty ? "" : String($0) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

public enum TuneVPNQuitPolicy {
    public static func canQuit(routedProcessIDs: Set<Int>?) -> Bool {
        guard let routedProcessIDs else { return false }
        return routedProcessIDs.isEmpty
    }
}

enum TuneVPNInterfaceState {
    static func isUp(_ output: String, interface: String) -> Bool {
        guard let firstLine = output.split(whereSeparator: \.isNewline).first,
              firstLine.hasPrefix("\(interface):"),
              let openingBracket = firstLine.firstIndex(of: "<"),
              let closingBracket = firstLine[openingBracket...].firstIndex(of: ">") else {
            return false
        }

        let flags = Set(firstLine[firstLine.index(after: openingBracket)..<closingBracket].split(separator: ","))
        return flags.contains("UP") && flags.contains("RUNNING")
    }
}

public enum TuneVPNCommandError: LocalizedError {
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .commandFailed(let details):
            details.isEmpty ? "The tunnel command failed" : details
        }
    }
}
