import Foundation

/// The apps pinned with a heart, kept by path in the app's preferences.
public struct FavoriteApps {
    public static let defaultsKey = "favoriteAppPaths"

    private let defaults: UserDefaults
    public private(set) var paths: Set<String>

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        paths = Set(defaults.stringArray(forKey: Self.defaultsKey) ?? [])
    }

    public func contains(_ app: InstalledApp) -> Bool {
        paths.contains(app.path)
    }

    /// Adds or removes the app and saves the change straight away.
    public mutating func toggle(_ app: InstalledApp) {
        if paths.remove(app.path) == nil { paths.insert(app.path) }
        defaults.set(paths.sorted(), forKey: Self.defaultsKey)
    }

    /// Favourites that are still installed, in the order of `applications`.
    /// An uninstalled favourite stays saved and comes back if reinstalled.
    public func apps(in applications: [InstalledApp]) -> [InstalledApp] {
        applications.filter { paths.contains($0.path) }
    }
}
