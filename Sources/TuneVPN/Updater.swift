import AppKit
import Combine

/// Updates the app from its GitHub releases. The same file is in every
/// MaurizioJJ menu-bar app. It is on only when Info.plist has `UpdateRepo`
/// ("owner/name"): the download build adds it, a build from source does not.
///
/// The app checks at launch and every 24 h. A newer release shows
/// "Install Update…" in the menu; with "Update Automatically" on, it installs
/// by itself. Install = download the release DMG, check that the app inside
/// has the same bundle ID and a valid signature, replace this app, relaunch.
@MainActor
final class Updater: ObservableObject {
    static let shared = Updater()

    let repo = Bundle.main.object(forInfoDictionaryKey: "UpdateRepo") as? String
    var isEnabled: Bool { repo != nil }
    let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"

    @Published var automatic = UserDefaults.standard.bool(forKey: "UpdateAutomatically") {
        didSet {
            UserDefaults.standard.set(automatic, forKey: "UpdateAutomatically")
            refreshMenus()
            if automatic { Task { await check(manual: false) } }
        }
    }
    /// A newer release found by the last check.
    @Published private(set) var available: Release? { didSet { refreshMenus() } }
    @Published private(set) var busy = false { didSet { refreshMenus() } }

    struct Release: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }
        let tag_name: String
        let html_url: URL
        let assets: [Asset]
        var version: String { tag_name.hasPrefix("v") ? String(tag_name.dropFirst()) : tag_name }
    }

    /// Set by an app that must not restart now: returns the reason, or nil.
    /// Automatic updates wait for the next check; a manual one shows it.
    var restartBlocker: () -> String? = { nil }

    private var timer: Timer?

    /// Call once at launch.
    func start() {
        guard isEnabled, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { _ in
            Task { @MainActor in await Updater.shared.check(manual: false) }
        }
        Task {
            try? await Task.sleep(for: .seconds(20))
            await check(manual: false)
        }
    }

    /// Adds "Check for Updates…", "Update Automatically" and, when a newer
    /// release is known, "Install Update…" at the end of the menu. The items
    /// stay current in a menu that is built once. Nothing when off.
    func addMenuItems(to menu: NSMenu) {
        guard isEnabled else { return }
        menus.add(menu)
        insertItems(in: menu, at: menu.numberOfItems)
    }

    private static let menuTag = 0x5550
    private let menus = NSHashTable<NSMenu>.weakObjects()

    private func insertItems(in menu: NSMenu, at index: Int) {
        var items: [NSMenuItem] = []
        if let available {
            items.append(MenuAction("Install Update \(available.version)…") { Task { await Updater.shared.install(available) } })
        }
        items.append(MenuAction(busy ? "Checking for Updates…" : "Check for Updates…") {
            Task { await Updater.shared.check(manual: true) }
        })
        let auto = MenuAction("Update Automatically") { Updater.shared.automatic.toggle() }
        auto.state = automatic ? .on : .off
        items.append(auto)
        for (offset, item) in items.enumerated() {
            item.tag = Self.menuTag
            menu.insertItem(item, at: index + offset)
        }
    }

    private func refreshMenus() {
        for menu in menus.allObjects {
            guard let first = menu.items.firstIndex(where: { $0.tag == Self.menuTag }) else { continue }
            menu.items.filter { $0.tag == Self.menuTag }.forEach(menu.removeItem)
            insertItems(in: menu, at: first)
        }
    }

    /// `manual` shows the result in an alert, and asks before installing.
    func check(manual: Bool) async {
        guard let repo, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 30
            let (data, _) = try await URLSession.shared.data(for: request)
            let release = try JSONDecoder().decode(Release.self, from: data)
            guard Self.isNewer(release.version, than: currentVersion) else {
                available = nil
                if manual { alert("\(appName) is up to date", "You have version \(currentVersion), the latest.") }
                return
            }
            available = release
            if automatic && !manual {
                busy = false
                await install(release, manual: false)
            } else if manual {
                NSApp.activate(ignoringOtherApps: true)
                let ask = NSAlert()
                ask.messageText = "\(appName) \(release.version) is available"
                ask.informativeText = "You have version \(currentVersion). The app restarts after the update."
                ask.addButton(withTitle: "Install and Restart")
                ask.addButton(withTitle: "Release Notes")
                ask.addButton(withTitle: "Later")
                switch ask.runModal() {
                case .alertFirstButtonReturn: busy = false; await install(release)
                case .alertSecondButtonReturn: NSWorkspace.shared.open(release.html_url)
                default: break
                }
            }
        } catch {
            if manual { alert("Could not check for updates", error.localizedDescription) }
        }
    }

    /// Downloads, checks and installs the release, then relaunches the app.
    /// On a manual failure: an alert, and the release page opens.
    func install(_ release: Release, manual: Bool = true) async {
        guard !busy else { return }
        if let reason = restartBlocker() {
            if manual { alert("\(appName) cannot update now", reason) }
            return
        }
        busy = true
        defer { busy = false }
        do {
            guard let dmg = release.assets.first(where: { $0.name.hasSuffix(".dmg") }) else {
                throw UpdateError("The release has no DMG file.")
            }
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("update-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }
            let (download, _) = try await URLSession.shared.download(from: dmg.browser_download_url)
            let image = work.appendingPathComponent("update.dmg")
            try FileManager.default.moveItem(at: download, to: image)
            let mount = work.appendingPathComponent("mount")
            let target = Bundle.main.bundleURL
            let current = currentVersion
            let staged = target.deletingLastPathComponent().appendingPathComponent(".\(target.lastPathComponent).update")
            try await Self.background {
                try Self.run("/usr/bin/hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, image.path)
                defer { try? Self.run("/usr/bin/hdiutil", "detach", "-force", mount.path) }
                let apps = try FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
                guard let new = apps.first(where: { $0.pathExtension == "app" }),
                      let bundle = Bundle(url: new),
                      bundle.bundleIdentifier == Bundle.main.bundleIdentifier
                else { throw UpdateError("The DMG does not hold this app.") }
                // Never install an older or equal build: that would update again at every launch.
                guard let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                      Self.isNewer(version, than: current)
                else { throw UpdateError("The app in the DMG is not newer than this one.") }
                try Self.run("/usr/bin/codesign", "--verify", "--deep", "--strict", new.path)
                try? FileManager.default.removeItem(at: staged)
                try Self.run("/usr/bin/ditto", new.path, staged.path)
            }
            _ = try FileManager.default.replaceItemAt(target, withItemAt: staged)
            relaunch(target)
        } catch {
            // Automatic mode stays quiet: "Install Update…" stays in the menu.
            guard manual else { return }
            alert("\(appName) could not update itself",
                  "\(error.localizedDescription)\n\nThe release page opens, so you can install the update by hand.")
            NSWorkspace.shared.open(release.html_url)
        }
    }

    /// True when `a` is a higher version than `b` ("1.0.10" > "1.0.9", "1.1" > "1.0.9").
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }
        let y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    // MARK: - Helpers

    private var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "The app"
    }

    /// A shell waits for this process to end, then opens the new app.
    private func relaunch(_ app: URL) {
        let script = "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\""
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", script, app.path]
        try? shell.run()
        NSApp.terminate(nil)
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    nonisolated private static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global().async { done.resume(with: Result { try work() }) }
        }
    }

    nonisolated private static func run(_ tool: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let errors = Pipe()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errors
        try process.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw UpdateError("\((tool as NSString).lastPathComponent) failed: \(message.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}

struct UpdateError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

/// An NSMenuItem that runs a closure.
final class MenuAction: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func fire() { handler() }
}
