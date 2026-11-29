import Foundation

public struct VPNLaunchFeedback: Equatable, Sendable {
    public let message: String
    public let isConfirmed: Bool

    /// Confirmed only when every selected app is in the VPN group and the
    /// group's traffic was just proven to exit through the tunnel.
    public static func make(
        selectedApps: [InstalledApp],
        routedApps: [InstalledApp],
        verification: VPNRouteVerification?,
        verificationProblem: String?
    ) -> VPNLaunchFeedback {
        let routedPaths = Set(routedApps.map(\.path))
        let confirmed = selectedApps.filter { routedPaths.contains($0.path) }
        guard confirmed.count == selectedApps.count else {
            let unconfirmed = selectedApps.filter { !routedPaths.contains($0.path) }
            let unconfirmedNames = unconfirmed.map(\.name).joined(separator: ", ")
            if confirmed.isEmpty {
                return VPNLaunchFeedback(
                    message: "TuneVPN couldn't confirm \(unconfirmedNames) in the VPN group after launch.",
                    isConfirmed: false
                )
            }
            return VPNLaunchFeedback(
                message: "Confirmed \(confirmed.map(\.name).joined(separator: ", ")); couldn't confirm \(unconfirmedNames) in the VPN group.",
                isConfirmed: false
            )
        }

        let names = confirmed.map(\.name).joined(separator: ", ")
        guard let verification else {
            let reason = verificationProblem ?? "The check did not run."
            return VPNLaunchFeedback(
                message: "\(names) started in the VPN group, but TuneVPN couldn't prove its traffic uses the VPN. \(reason)",
                isConfirmed: false
            )
        }
        let verb = confirmed.count == 1 ? "is" : "are"
        return VPNLaunchFeedback(
            message: "\(names) \(verb) running through the VPN. Verified: exits as \(verification.exitIP), not \(verification.directIP).",
            isConfirmed: true
        )
    }
}
