import Foundation
import TuneVPNCore

// Root LaunchDaemon for TuneVPN. It serves one XPC Mach service and performs
// only the fixed TuneVPN actions, with root-owned script copies. launchd
// passes the code-signing requirement callers must meet as the only argument;
// it lives in the root-owned daemon plist, so a caller cannot change it.

guard CommandLine.arguments.count == 2, !CommandLine.arguments[1].isEmpty else {
    FileHandle.standardError.write(Data("usage: tunevpn-helper <code-signing requirement>\n".utf8))
    exit(64)
}
let callerRequirement = CommandLine.arguments[1]

final class HelperService: NSObject, TuneVPNHelperProtocol {
    private let callerUID: uid_t

    init(callerUID: uid_t) {
        self.callerUID = callerUID
    }

    func perform(_ request: Data, withReply reply: @escaping @Sendable (String?, String?) -> Void) {
        let callerUID = callerUID
        Task {
            do {
                let request = try JSONDecoder().decode(TuneVPNPrivilegedRequest.self, from: request)
                try request.validate()
                // The user comes from the connection, never from the request.
                guard callerUID != 0, let account = getpwuid(callerUID) else {
                    throw TuneVPNCommandError.commandFailed("TuneVPN helper: unknown caller.")
                }
                let username = String(cString: account.pointee.pw_name)
                let home = URL(fileURLWithPath: String(cString: account.pointee.pw_dir))
                let command = TuneVPNCommands.command(
                    for: request,
                    paths: .protected,
                    username: username,
                    configurationDirectory: home.appending(path: ".config/tunevpn")
                )
                let output = try await TuneVPNProcess.run(
                    executable: "/bin/bash",
                    arguments: ["-c", command],
                    environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": "/var/root"],
                    replacingEnvironment: true
                )
                reply(output, nil)
            } catch {
                reply(nil, error.localizedDescription)
            }
        }
    }
}

final class ListenerDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        // Messages from a caller that fails the requirement are never
        // delivered; the connection is invalidated instead.
        connection.setCodeSigningRequirement(callerRequirement)
        connection.exportedInterface = NSXPCInterface(with: TuneVPNHelperProtocol.self)
        connection.exportedObject = HelperService(callerUID: connection.effectiveUserIdentifier)
        connection.resume()
        return true
    }
}

let delegate = ListenerDelegate()
let listener = NSXPCListener(machServiceName: TuneVPNHelper.machServiceName)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
