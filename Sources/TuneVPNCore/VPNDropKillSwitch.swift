import Foundation

/// Decides when the tunnel has dropped on its own while apps were routed, so
/// the app can quit them. Connect and Stop are the user's own changes and
/// never count. It waits for several down checks in a row so one missed
/// reading does not quit anything.
public struct VPNDropKillSwitch: Sendable {
    public static let defaultsKey = "quitAppsWhenVPNDrops"
    public static let requiredDownChecks = 2

    private var wasConnected = false
    private var downChecks = 0

    public init() {}

    /// Feed each status refresh. Returns true once per drop, and only when
    /// routed apps are known to be running.
    public mutating func observe(
        connection: VPNStatus.Connection,
        routedProcessIDs: Set<Int>?,
        userAction: Bool
    ) -> Bool {
        if userAction {
            wasConnected = false
            downChecks = 0
            return false
        }
        switch connection {
        case .connected:
            wasConnected = true
            downChecks = 0
            return false
        case .connecting:
            return false
        case .disconnected, .failed:
            guard wasConnected else { return false }
            // A failed process scan says nothing about which apps to quit.
            guard let routedProcessIDs else { return false }
            downChecks += 1
            guard downChecks >= Self.requiredDownChecks else { return false }
            wasConnected = false
            downChecks = 0
            return !routedProcessIDs.isEmpty
        }
    }
}
