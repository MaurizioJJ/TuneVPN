import Foundation

/// Decides when to take the tunnel down because the last routed app quit.
/// It only arms once something has been routed, so a tunnel that was just
/// brought up, or never carried an app, is left alone. It waits for several
/// empty checks in a row so an app being relaunched does not trigger it.
public struct VPNAutoDisconnect: Sendable {
    public static let requiredEmptyChecks = 3

    private var armed = false
    private var emptyChecks = 0

    public init() {}

    /// Feed each status refresh. Returns true once, when it is time to
    /// disconnect; it then stays disarmed until an app is routed again.
    public mutating func observe(connection: VPNStatus.Connection, routedProcessIDs: Set<Int>?) -> Bool {
        guard connection == .connected else {
            armed = false
            emptyChecks = 0
            return false
        }
        // A failed process scan says nothing about whether apps are gone.
        guard let routedProcessIDs else { return false }
        guard routedProcessIDs.isEmpty else {
            armed = true
            emptyChecks = 0
            return false
        }
        guard armed else { return false }
        emptyChecks += 1
        guard emptyChecks >= Self.requiredEmptyChecks else { return false }
        armed = false
        emptyChecks = 0
        return true
    }
}
