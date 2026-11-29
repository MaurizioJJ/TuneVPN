import Foundation

/// Proof, gathered as root, that the VPN group's traffic really leaves
/// through the tunnel. TuneVPN only calls an app "Routed" while a
/// verification like this holds for the current tunnel.
public struct VPNRouteVerification: Equatable, Sendable {
    public let interface: String
    public let exitIP: String
    public let directIP: String
    public let verifiedAt: Date

    public init(interface: String, exitIP: String, directIP: String, verifiedAt: Date) {
        self.interface = interface
        self.exitIP = exitIP
        self.directIP = directIP
        self.verifiedAt = verifiedAt
    }

    /// How long a verification counts before it must be repeated.
    public static let lifetime: TimeInterval = 5 * 60

    public func isCurrent(interface currentInterface: String?, now: Date = Date()) -> Bool {
        currentInterface == interface && now.timeIntervalSince(verifiedAt) < Self.lifetime
    }
}

public enum VPNRouteVerificationError: LocalizedError, Equatable, Sendable {
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .failed(let reason): reason
        }
    }
}

/// Reads the `key=value` lines and `pf-rules` section printed by the
/// helper's verify command and decides whether routing is proven. Each check
/// closes one way the app could claim a route that isn't there.
public enum VPNRouteVerificationParser {
    public static func parse(_ output: String, now: Date = Date()) -> Result<VPNRouteVerification, VPNRouteVerificationError> {
        var values: [String: String] = [:]
        var rules: [String] = []
        var inRules = false
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line == "pf-rules-begin" { inRules = true; continue }
            if line == "pf-rules-end" { inRules = false; continue }
            if inRules {
                if !line.isEmpty { rules.append(line) }
                continue
            }
            guard let separator = line.firstIndex(of: "=") else { continue }
            values[String(line[..<separator])] = String(line[line.index(after: separator)...])
        }

        func fail(_ reason: String) -> Result<VPNRouteVerification, VPNRouteVerificationError> {
            .failure(.failed(reason))
        }

        guard let interface = values["tunnel-if"], interface.hasPrefix("utun"),
              interface.dropFirst(4).allSatisfy(\.isNumber), interface.count > 4 else {
            return fail("No VPN tunnel is recorded.")
        }
        guard values["tunnel-up"] == "1" else { return fail("The tunnel \(interface) is down.") }
        guard values["pf-enabled"] == "1" else { return fail("The macOS firewall (PF) is disabled, so nothing steers traffic into the tunnel.") }
        guard let groupID = values["group-id"].flatMap(Int.init) else { return fail("The tunevpn group does not exist.") }
        if let problem = ruleProblem(rules, interface: interface, groupID: groupID) { return fail(problem) }

        guard let directIP = values["direct-ip"].flatMap(ipAddress) else {
            return fail("Couldn't read this Mac's normal public IP, so the VPN exit can't be compared.")
        }
        guard let exitIP = values["vpn-ip"].flatMap(ipAddress) else {
            return fail("A test connection from the VPN group got no answer through the tunnel.")
        }
        guard exitIP != directIP else {
            return fail("The VPN group reaches the internet as \(exitIP), the same as without the VPN. Traffic is leaking.")
        }
        guard let before = counters(values["tunnel-counters-before"]),
              let after = counters(values["tunnel-counters-after"]),
              after.sent > before.sent, after.received > before.received else {
            return fail("The test connection did not pass through \(interface).")
        }

        return .success(VPNRouteVerification(interface: interface, exitIP: exitIP, directIP: directIP, verifiedAt: now))
    }

    /// The anchor must send the group's TCP and UDP into this tunnel and
    /// block everything else from the group, in that order.
    static func ruleProblem(_ rules: [String], interface: String, groupID: Int) -> String? {
        let group = "group = \(groupID)"
        let route = "route-to (\(interface) "
        func firstIndex(_ matches: (String) -> Bool) -> Int? { rules.firstIndex(where: matches) }

        let passTCP = firstIndex { $0.hasPrefix("pass out quick") && $0.contains(route) && $0.contains("proto tcp") && $0.contains(group) }
        let passUDP = firstIndex { $0.hasPrefix("pass out quick") && $0.contains(route) && $0.contains("proto udp") && $0.contains(group) }
        let block = firstIndex { $0.hasPrefix("block return out quick") && $0.contains(group) }

        guard let passTCP, let passUDP else {
            return "The firewall rule that sends the VPN group into \(interface) is missing."
        }
        guard let block else {
            return "The kill-switch rule is missing, so the VPN group could leak if the tunnel drops."
        }
        guard passTCP < block, passUDP < block else {
            return "The firewall rules are out of order."
        }
        // Any other pass rule for the group would let traffic around the tunnel.
        let stray = rules.enumerated().contains { index, rule in
            rule.hasPrefix("pass") && rule.contains(group) && index != passTCP && index != passUDP
        }
        return stray ? "An unexpected firewall rule lets VPN group traffic bypass \(interface)." : nil
    }

    static func ipAddress(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        guard inet_pton(AF_INET, trimmed, &ipv4) == 1 || inet_pton(AF_INET6, trimmed, &ipv6) == 1 else { return nil }
        return trimmed
    }

    /// `netstat -ibn -I utunN` link row: bytes received and sent.
    static func counters(_ row: String?) -> (received: Int, sent: Int)? {
        guard let row else { return nil }
        let fields = row.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let link = fields.firstIndex(where: { $0.hasPrefix("<Link") }) else { return nil }
        var numbers = Array(fields[(link + 1)...])
        if let first = numbers.first, first.contains(":") { numbers.removeFirst() }
        // Ipkts Ierrs Ibytes Opkts Oerrs Obytes
        guard numbers.count >= 6, let received = Int(numbers[2]), let sent = Int(numbers[5]) else { return nil }
        return (received, sent)
    }
}
