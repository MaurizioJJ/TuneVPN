import Foundation

public struct VPNStatus: Equatable, Sendable {
    public enum Connection: Equatable, Sendable {
        case disconnected
        case connecting
        case connected
        case failed(String)
    }

    public var connection: Connection
    public var country: String?
    /// The tunnel's utun interface while connected.
    public var interface: String?

    public init(connection: Connection, country: String? = nil, interface: String? = nil) {
        self.connection = connection
        self.country = country
        self.interface = interface
    }
}

public protocol VPNEngine: Sendable {
    /// True when the app must confirm the user (Touch ID) before privileged
    /// actions, because the system will not prompt on its own.
    var requiresAppAuthentication: Bool { get }
    func status() async -> VPNStatus
    func routedProcessIDs() async -> Set<Int>?
    func statusReport() async throws -> String
    /// Proves, as root, that the VPN group's traffic leaves through the
    /// tunnel. Throws VPNRouteVerificationError when it can't be proven.
    func verifyRouting() async throws -> VPNRouteVerification
    func launch(appPaths: [String], countryCodes: [String]) async throws
    func disconnect() async throws
}

public enum VPNEngineError: Error, Equatable, Sendable, LocalizedError {
    case invalidAppPath
    case noAppsSelected
    case invalidCountryCode
    case appsRemainBlocked

    public var errorDescription: String? {
        switch self {
        case .invalidAppPath: return "Choose an installed application bundle."
        case .noAppsSelected: return "Select at least one app to launch through VPN."
        case .invalidCountryCode: return "Choose a supported VPN exit country."
        case .appsRemainBlocked: return "VPN is disconnected. Apps still running in the VPN group remain blocked until they quit."
        }
    }
}

public struct VPNCountryOption: Identifiable, Equatable, Sendable {
    public let code: String
    public let name: String

    public var id: String { code }

    public init(code: String, name: String) {
        self.code = code
        self.name = name
    }
}

/// The user's exit countries, most preferred first. An empty list means
/// Automatic: the provider's default, or the config saved by import-conf.sh.
public enum VPNCountryPreference {
    public static let defaultsKey = "preferredCountryCodes"
    public static let maximumCount = 10

    /// Every ISO 3166 country, named in the user's language. The VPN
    /// provider decides which of them it serves; a country without servers
    /// fails and the next one in the list is tried.
    public static let options: [VPNCountryOption] = Locale.Region.isoRegions
        .map { $0.identifier.lowercased() }
        .filter { $0.count == 2 && $0.allSatisfy { ("a"..."z").contains($0) } }
        // Groupings and reserved codes, not countries.
        .filter { !["eu", "ez", "un", "qo", "ac", "cp", "dg", "ea", "ic", "ta"].contains($0) }
        .compactMap { code in
            Locale.current.localizedString(forRegionCode: code).map { VPNCountryOption(code: code, name: $0) }
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

    public static func isValid(_ codes: [String]) -> Bool {
        codes.count <= maximumCount
            && Set(codes).count == codes.count
            && codes.allSatisfy { code in options.contains { $0.code == code } }
    }

    public static func name(for code: String) -> String {
        options.first { $0.code == code }?.name ?? code.uppercased()
    }
}
