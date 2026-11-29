import Foundation

public struct AppList {
    public init() {}

    public func applications(in directories: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications"),
        URL(fileURLWithPath: "/Applications/Utilities")
    ]) -> [InstalledApp] {
        let fileManager = FileManager.default
        let apps = directories.flatMap { directory in
            (try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )) ?? []
        }

        var seen = Set<String>()
        return apps
            .filter { $0.pathExtension == "app" }
            .filter { !["Safari.app", "Safari Technology Preview.app"].contains($0.lastPathComponent) }
            .filter { seen.insert($0.path).inserted }
            .map { InstalledApp(name: $0.deletingPathExtension().lastPathComponent, path: $0.path) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
