import Foundation

/// One privileged TuneVPN action. The app sends this, never a shell command,
/// so the root helper decides which scripts run and with which arguments.
public enum TuneVPNPrivilegedRequest: Codable, Equatable, Sendable {
    case launch(appPaths: [String], countryCodes: [String])
    case disconnect
    case status
    /// Read-only proof that the group's traffic leaves through the tunnel.
    case verify

    /// Rejects anything the scripts should never be handed. The app checks
    /// before asking for authorization; the helper checks again because it
    /// must not trust its caller's validation.
    public func validate() throws {
        guard case .launch(let appPaths, let countryCodes) = self else { return }
        guard !appPaths.isEmpty else { throw VPNEngineError.noAppsSelected }
        for path in appPaths {
            let url = URL(fileURLWithPath: path).standardizedFileURL
            var isDirectory = ObjCBool(false)
            guard url.path == path,
                  url.pathExtension == "app",
                  FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { throw VPNEngineError.invalidAppPath }
        }
        guard VPNCountryPreference.isValid(countryCodes) else { throw VPNEngineError.invalidCountryCode }
    }
}

/// Where the scripts a privileged command runs live.
public struct TuneVPNScriptPaths: Sendable {
    public let scriptsDirectory: URL
    public let shellCompatibilityScript: URL
    public let detachHelper: URL
    /// PATH for the scripts. Root must only search folders that need a
    /// password to change, or any program could plant a `curl` there.
    public let searchPath: String

    public init(scriptsDirectory: URL, shellCompatibilityScript: URL, detachHelper: URL,
                searchPath: String = "/opt/homebrew/bin:/opt/homebrew/sbin:/usr/bin:/bin:/usr/sbin:/sbin") {
        self.scriptsDirectory = scriptsDirectory
        self.shellCompatibilityScript = shellCompatibilityScript
        self.detachHelper = detachHelper
        self.searchPath = searchPath
    }

    /// Root-owned copies the helper runs, including wg and wireguard-go. The
    /// Homebrew originals are writable without a password, so running those
    /// as root would let any program that rewrites them borrow the helper's
    /// privileges.
    public static let protected = TuneVPNScriptPaths(
        scriptsDirectory: URL(fileURLWithPath: TuneVPNHelper.protectedDirectory),
        shellCompatibilityScript: URL(fileURLWithPath: TuneVPNHelper.protectedDirectory).appending(path: "nohup-compat.sh"),
        detachHelper: URL(fileURLWithPath: TuneVPNHelper.protectedDirectory).appending(path: "tunevpn-detach"),
        searchPath: "/usr/bin:/bin:/usr/sbin:/sbin"
    )
}

public enum TuneVPNHelper {
    public static let label = "io.github.mauriziojj.tunevpn.helper"
    public static let machServiceName = label
    public static let launchDaemonPlist = "/Library/LaunchDaemons/\(label).plist"
    public static let protectedDirectory = "/Library/Application Support/TuneVPN/libexec"

    public static let installedBinary = "/Library/PrivilegedHelperTools/\(label)"

    public static var isInstalled: Bool {
        FileManager.default.fileExists(atPath: launchDaemonPlist)
    }

    /// Whether this build carries the helper. The public build leaves it out:
    /// it is signed ad hoc, and the helper must only trust a team-signed app,
    /// so that build always asks for the administrator password instead.
    public static var isBundled: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundleURL.appending(path: "Contents/MacOS/tunevpn-helper").path)
    }

    /// The helper is used only by a build that carries it.
    public static var isUsable: Bool { isBundled && isInstalled }

    /// The bundled engine files the helper keeps root-owned copies of.
    public static let tunnelFiles = ["up.sh", "run.sh", "down.sh", "status.sh", "vpnrun", "parse-wg.py", "wireguard-go"]

    /// Files whose installed copy differs from the one in this app build,
    /// meaning install-helper.sh has not been rerun since the rebuild.
    public static func outdatedFiles(
        appBundle: URL = Bundle.main.bundleURL,
        installedBinary: URL = URL(fileURLWithPath: installedBinary),
        protectedDirectory: URL = URL(fileURLWithPath: protectedDirectory)
    ) -> [String] {
        let pairs = [
            ("tunevpn-helper", appBundle.appending(path: "Contents/MacOS/tunevpn-helper"), installedBinary),
            ("tunevpn-detach", appBundle.appending(path: "Contents/Resources/tunevpn-detach"), protectedDirectory.appending(path: "tunevpn-detach")),
            ("nohup-compat.sh", appBundle.appending(path: "Contents/Resources/nohup-compat.sh"), protectedDirectory.appending(path: "nohup-compat.sh"))
        ] + tunnelFiles.map { ($0, appBundle.appending(path: "Contents/Resources/tunnel/\($0)"), protectedDirectory.appending(path: $0)) }
        return pairs.compactMap { name, bundled, installed in
            guard let expected = FileManager.default.contents(atPath: bundled.path) else { return nil }
            return FileManager.default.contents(atPath: installed.path) == expected ? nil : name
        }
    }
}

@objc public protocol TuneVPNHelperProtocol {
    /// `request` is a JSON-encoded TuneVPNPrivilegedRequest. The reply carries
    /// the scripts' output, or an error message when they failed.
    func perform(_ request: Data, withReply reply: @escaping @Sendable (String?, String?) -> Void)
}

/// Installing or updating the helper needs an administrator once. The app
/// runs its bundled install-helper.sh through the macOS administrator prompt;
/// Touch ID cannot be used here because the helper does not exist yet.
public enum TuneVPNHelperInstaller {
    /// The AppleScript that runs the installer from `appBundle` as root.
    public static func appleScript(appBundle: URL) -> String {
        let installer = appBundle.appending(path: "Contents/Resources/install-helper.sh").path
        let command = "\(TuneVPNCommands.shellQuote(installer)) \(TuneVPNCommands.shellQuote(appBundle.path))"
        let prompt = "TuneVPN needs an administrator to install its helper, so it can use Touch ID from now on."
        return "do shell script \(appleScriptQuote(command)) with prompt \(appleScriptQuote(prompt)) with administrator privileges"
    }

    public static func install(appBundle: URL = Bundle.main.bundleURL) async throws {
        do {
            _ = try await TuneVPNProcess.run(executable: "/usr/bin/osascript", arguments: ["-e", appleScript(appBundle: appBundle)])
        } catch TuneVPNCommandError.commandFailed(let details) where details.contains("-128") {
            throw TuneVPNCommandError.commandFailed("Helper installation was cancelled.")
        }
    }

    static func appleScriptQuote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}

public enum TuneVPNCommands {
    /// The bash script that carries out `request` as root for `username`.
    public static func command(for request: TuneVPNPrivilegedRequest, paths: TuneVPNScriptPaths, username: String, configurationDirectory: URL) -> String {
        let environment = """
        PATH=\(shellQuote(paths.searchPath))
        export PATH
        SUDO_USER=\(shellQuote(username))
        export SUDO_USER
        """
        let scripts = paths.scriptsDirectory

        switch request {
        case .launch(let appPaths, let countryCodes):
            let tunnelState = shellQuote(configurationDirectory.appending(path: "tunnel-if").path)
            let upScript = shellQuote(scripts.appending(path: "up.sh").path)
            let runScript = shellQuote(scripts.appending(path: "run.sh").path)
            let shellCompatibility = shellQuote(paths.shellCompatibilityScript.path)
            let detachHelperPath = shellQuote(paths.detachHelper.path)
            let user = shellQuote(username)
            let downScript = shellQuote(scripts.appending(path: "down.sh").path)
            // Automatic runs up.sh as it is. Otherwise each preferred country
            // is tried in order; a failed attempt is cleaned up before the next.
            let bringUp = countryCodes.isEmpty ? upScript : """
            TUNEVPN_CONNECTED=0
              for TUNEVPN_COUNTRY in \(countryCodes.map(shellQuote).joined(separator: " ")); do
                if COUNTRY="$TUNEVPN_COUNTRY" \(upScript); then TUNEVPN_CONNECTED=1; break; fi
                \(downScript) >/dev/null 2>&1 || true
              done
              if [ "$TUNEVPN_CONNECTED" -ne 1 ]; then
                echo "The VPN could not connect in any of your preferred countries." >&2
                exit 1
              fi
            """
            // `launchctl asuser` runs each launch in the user's login session.
            // From the helper, a LaunchDaemon, the app would otherwise start
            // outside it, cannot reach the desktop, and quits at once.
            // The CLI's vpnrun keeps the caller's environment, which here is
            // root's (HOME=/var/root), so the app would miss the user's login
            // keychain and saved sign-ins. `env` gives it the environment a
            // normal launch has; BASH_ENV only served up.sh.
            let userEnvironment = [
                "HOME=\"$TUNEVPN_HOME\"", "USER=\(user)", "LOGNAME=\(user)", "SHELL=\"$TUNEVPN_SHELL\"",
                "TMPDIR=\"$TUNEVPN_TMPDIR\"", "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
                "__CF_USER_TEXT_ENCODING=\"$TUNEVPN_TEXT_ENCODING\""
            ].joined(separator: " ")
            let launchCommands = appPaths.map {
                "/bin/launchctl asuser \"$TUNEVPN_UID\" /usr/bin/env -u BASH_ENV -u TUNEVPN_DETACH_HELPER \(userEnvironment) \(detachHelperPath) \(runScript) \(shellQuote($0))"
            }.joined(separator: "\n")

            return """
            set -e
            \(environment)
            BASH_ENV=\(shellCompatibility)
            export BASH_ENV
            TUNEVPN_DETACH_HELPER=\(detachHelperPath)
            export TUNEVPN_DETACH_HELPER
            TUNEVPN_UID=$(/usr/bin/id -u \(user))
            TUNEVPN_HOME=$(/usr/bin/dscl . -read /Users/\(user) NFSHomeDirectory | /usr/bin/awk '{print $2}')
            TUNEVPN_SHELL=$(/usr/bin/dscl . -read /Users/\(user) UserShell | /usr/bin/awk '{print $2}')
            TUNEVPN_TMPDIR=$(/usr/bin/sudo -u \(user) /usr/bin/getconf DARWIN_USER_TEMP_DIR)
            TUNEVPN_TEXT_ENCODING=$(/usr/bin/printf '0x%X:%s' "$TUNEVPN_UID" "$(/bin/cat "$TUNEVPN_HOME/.CFUserTextEncoding" 2>/dev/null || echo 0x0:0x0)")
            IF=$(/bin/cat \(tunnelState) 2>/dev/null || true)
            UP=0
            case "$IF" in
              utun[0-9]*) if /sbin/ifconfig "$IF" >/dev/null 2>&1; then UP=1; fi ;;
            esac
            if [ "$UP" -ne 1 ]; then
              \(bringUp)
            fi
            \(launchCommands)
            """

        case .disconnect:
            return "\(environment)\n\(shellQuote(scripts.appending(path: "down.sh").path))"

        case .status:
            return "\(environment)\n\(shellQuote(scripts.appending(path: "status.sh").path))"

        case .verify:
            // Prints what VPNRouteVerificationParser checks. The probe runs
            // curl inside the group through run.sh, exactly as an app would,
            // and the tunnel counters are read on either side of it.
            let tunnelState = shellQuote(configurationDirectory.appending(path: "tunnel-if").path)
            let runScript = shellQuote(scripts.appending(path: "run.sh").path)
            let counters = "/usr/sbin/netstat -ibn -I \"$IF\" 2>/dev/null | /usr/bin/awk '/<Link/{print; exit}'"
            return """
            \(environment)
            IF=$(/bin/cat \(tunnelState) 2>/dev/null || true)
            echo "tunnel-if=$IF"
            case "$IF" in utun[0-9]*) ;; *) exit 0 ;; esac
            if /sbin/ifconfig "$IF" >/dev/null 2>&1; then echo "tunnel-up=1"; else echo "tunnel-up=0"; exit 0; fi
            if /sbin/pfctl -s info 2>/dev/null | /usr/bin/grep -q '^Status: Enabled'; then echo "pf-enabled=1"; else echo "pf-enabled=0"; fi
            echo "group-id=$(/usr/bin/dscl . -read /Groups/tunevpn PrimaryGroupID 2>/dev/null | /usr/bin/awk '{print $2}')"
            echo "pf-rules-begin"
            /sbin/pfctl -a com.apple/tunevpn -sr 2>/dev/null || true
            echo "pf-rules-end"
            echo "direct-ip=$(/usr/bin/curl -s --max-time 8 https://api.ipify.org 2>/dev/null || true)"
            echo "tunnel-counters-before=$(\(counters))"
            echo "vpn-ip=$(\(runScript) /usr/bin/curl -s --max-time 8 https://api.ipify.org 2>/dev/null || true)"
            echo "tunnel-counters-after=$(\(counters))"
            """
        }
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
