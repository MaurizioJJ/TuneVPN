import SwiftUI
import AppKit
import LocalAuthentication
import TuneVPNCore

@main
struct TuneVPNApp: App {
    @StateObject private var model = TuneVPNModel()

    init() {
        ProcessInfo.processInfo.disableAutomaticTermination("TuneVPN menu bar utility")
    }

    var body: some Scene {
        MenuBarExtra {
            // The palette is light only: in Dark mode, text without its own colour
            // would turn white on the white cards.
            TuneVPNMenu(model: model)
                .environment(\.colorScheme, .light)
        } label: {
            let routedCount = model.status.connection == .connected ? model.routedApps.count : 0
            Image(nsImage: TuneVPNMenuBarIcon.image(model.status.connection, routedCount: routedCount))
                .accessibilityLabel(routedCount > 0
                    ? "TuneVPN: \(routedCount) app\(routedCount == 1 ? "" : "s") in the VPN" : "TuneVPN")
        }
        .menuBarExtraStyle(.window)
    }
}

@MainActor
final class TuneVPNModel: ObservableObject {
    @Published private(set) var status = VPNStatus(connection: .disconnected)
    @Published private(set) var applications: [InstalledApp] = []
    @Published private(set) var routedProcessIDs: Set<Int>?
    @Published var searchText = ""
    @Published private(set) var showsSubmittedSearchResults = false
    @Published var selectedAppPaths: Set<String> = []
    /// Exit countries, most preferred first; empty means Automatic. Saved.
    @Published var preferredCountryCodes: [String] = {
        let saved = UserDefaults.standard.stringArray(forKey: VPNCountryPreference.defaultsKey) ?? []
        return VPNCountryPreference.isValid(saved) ? saved : []
    }() {
        didSet { UserDefaults.standard.set(preferredCountryCodes, forKey: VPNCountryPreference.defaultsKey) }
    }
    @Published private(set) var isWorking = false
    @Published var message: String?
    @Published private(set) var messageIsError = false
    @Published var statusReport: String?
    @Published private var favorites = FavoriteApps()
    @Published private(set) var outdatedHelperFiles: [String] = []
    @Published private(set) var helperInstalled = TuneVPNHelper.isUsable
    @Published private(set) var isInstallingHelper = false
    @Published private(set) var isCheckingStatus = false
    @Published private(set) var verification: VPNRouteVerification?
    @Published private(set) var verificationProblem: String?
    @Published private(set) var isVerifying = false
    @Published var quitAppsWhenVPNDrops = UserDefaults.standard.bool(forKey: VPNDropKillSwitch.defaultsKey) {
        didSet { UserDefaults.standard.set(quitAppsWhenVPNDrops, forKey: VPNDropKillSwitch.defaultsKey) }
    }

    private let engine: any VPNEngine
    private var lastAuthentication: Date?
    private var autoDisconnect = VPNAutoDisconnect()
    private var dropKillSwitch = VPNDropKillSwitch()
    private var lastFailedVerification: Date?
    /// Apps from the last launch that weren't confirmed yet. Slow apps join
    /// the VPN group after the first check, so the message is re-checked on
    /// every status reload until it is confirmed.
    private var pendingLaunch: (apps: [InstalledApp], message: String)?

    init(engine: any VPNEngine = TuneVPNCLIEngine()) {
        self.engine = engine
        applications = AppList().applications()
        checkHelper()
        // An update restarts TuneVPN: never while the VPN or a routed app runs.
        Updater.shared.restartBlocker = { [weak self] in
            // No VPN group yet (never connected) means no routed apps: nil counts as none.
            guard let self, self.status.connection == .disconnected,
                  self.routedProcessIDs?.isEmpty ?? true else {
                return "Disconnect the VPN and quit the apps in it first. TuneVPN updates at the next check."
            }
            return nil
        }
        Updater.shared.start()
        // Watch in the background too, so the tunnel closes after the last
        // routed app quits even while the menu is closed.
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard let self else { return }
                if !self.isWorking { await self.reloadStatus() }
            }
        }
    }

    var filteredApplications: [InstalledApp] {
        InstalledAppSearch.results(for: searchText, in: applications)
    }

    func checkHelper() {
        helperInstalled = TuneVPNHelper.isUsable
        outdatedHelperFiles = helperInstalled ? TuneVPNHelper.outdatedFiles() : []
    }

    func installHelper() {
        isInstallingHelper = true
        Task {
            defer { isInstallingHelper = false }
            do {
                try await TuneVPNHelperInstaller.install()
                checkHelper()
                message = outdatedHelperFiles.isEmpty
                    ? "Helper installed. TuneVPN now asks for Touch ID."
                    : "The helper was installed but still differs from this build."
                messageIsError = !outdatedHelperFiles.isEmpty
            } catch {
                checkHelper()
                message = TuneVPNFailureMessage.summary(error.localizedDescription)
                messageIsError = true
            }
        }
    }

    var favoriteApps: [InstalledApp] {
        favorites.apps(in: applications)
    }

    func isFavorite(_ app: InstalledApp) -> Bool {
        favorites.contains(app)
    }

    func toggleFavorite(_ app: InstalledApp) {
        favorites.toggle(app)
    }

    func isRouted(_ app: InstalledApp) -> Bool {
        routedApps.contains { $0.path == app.path }
    }

    /// Being in the VPN group is not enough to say "Routed": that needs a
    /// current verification that the group's traffic exits through the tunnel.
    var isRoutingVerified: Bool {
        status.connection == .connected && verification?.isCurrent(interface: status.interface) == true
    }

    enum RouteBadge { case routed, checking, unverified, blocked }

    var routeBadge: RouteBadge {
        guard status.connection == .connected else { return .blocked }
        if isRoutingVerified { return .routed }
        if isVerifying || verificationProblem == nil { return .checking }
        return .unverified
    }

    var selectedApps: [InstalledApp] {
        applications.filter { selectedAppPaths.contains($0.id) }
    }

    var routedApps: [InstalledApp] {
        guard let routedProcessIDs else { return [] }
        let paths = Set(NSWorkspace.shared.runningApplications.compactMap { runningApp -> String? in
            guard routedProcessIDs.contains(Int(runningApp.processIdentifier)),
                  let bundleURL = runningApp.bundleURL else { return nil }
            return bundleURL.standardizedFileURL.path
        })
        return paths.map { path in
            applications.first(where: { $0.path == path })
                ?? InstalledApp(name: URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, path: path)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var countryName: String {
        guard let first = preferredCountryCodes.first else { return "Automatic" }
        let name = VPNCountryPreference.name(for: first)
        return preferredCountryCodes.count > 1 ? "\(name) +\(preferredCountryCodes.count - 1)" : name
    }

    func addCountry(_ code: String) {
        guard !preferredCountryCodes.contains(code),
              preferredCountryCodes.count < VPNCountryPreference.maximumCount else { return }
        preferredCountryCodes.append(code)
    }

    func moveCountry(_ code: String, by offset: Int) {
        guard let index = preferredCountryCodes.firstIndex(of: code) else { return }
        let target = index + offset
        guard preferredCountryCodes.indices.contains(target) else { return }
        preferredCountryCodes.swapAt(index, target)
    }

    func selectionBinding(for app: InstalledApp) -> Binding<Bool> {
        Binding(
            get: { self.selectedAppPaths.contains(app.id) },
            set: { selected in
                if selected { self.selectedAppPaths.insert(app.id) }
                else { self.selectedAppPaths.remove(app.id) }
            }
        )
    }

    func selectFiltered(_ selected: Bool) {
        for app in filteredApplications {
            if selected { selectedAppPaths.insert(app.id) }
            else { selectedAppPaths.remove(app.id) }
        }
    }

    func submitSearch() {
        showsSubmittedSearchResults = InstalledAppSearch.shouldRevealResults(for: searchText)
        if let app = InstalledAppSearch.uniqueSubmittedResult(for: searchText, in: applications) {
            selectedAppPaths.insert(app.id)
        }
    }

    func searchTextDidChange() {
        showsSubmittedSearchResults = InstalledAppSearch.shouldRevealResults(for: searchText)
    }

    func refresh() {
        checkHelper()
        Task {
            await reloadStatus()
            if status.connection == .connected, routedProcessIDs?.isEmpty == false {
                await verifyRouting()
            }
        }
    }

    /// Runs the root verification and records the result. Errors keep the
    /// reason so the UI can say why an app isn't shown as routed.
    func verifyRouting() async {
        guard !isVerifying else { return }
        isVerifying = true
        defer { isVerifying = false }
        do {
            verification = try await engine.verifyRouting()
            verificationProblem = nil
            lastFailedVerification = nil
        } catch {
            verification = nil
            verificationProblem = TuneVPNFailureMessage.summary(error.localizedDescription)
            lastFailedVerification = Date()
        }
    }

    /// Re-verifies on its own when routed apps are open and the proof is
    /// missing, stale, or for another tunnel. Only with the helper installed,
    /// which never prompts; failures are retried after a minute.
    private func verifyIfNeeded() {
        guard status.connection == .connected else {
            verification = nil
            verificationProblem = nil
            return
        }
        guard engine.requiresAppAuthentication,
              routedProcessIDs?.isEmpty == false,
              !isRoutingVerified, !isVerifying else { return }
        if let lastFailedVerification, Date().timeIntervalSince(lastFailedVerification) < 60 { return }
        Task { await verifyRouting() }
    }

    func reloadStatus() async {
        async let updatedStatus = engine.status()
        async let updatedProcessIDs = engine.routedProcessIDs()
        status = await updatedStatus
        routedProcessIDs = await updatedProcessIDs
        let dropped = dropKillSwitch.observe(
            connection: status.connection, routedProcessIDs: routedProcessIDs, userAction: isWorking
        )
        if dropped, quitAppsWhenVPNDrops { quitRoutedAppsAfterDrop() }
        if !isWorking {
            verifyIfNeeded()
            updatePendingLaunchFeedback()
        }
        if !isWorking,
           autoDisconnect.observe(connection: status.connection, routedProcessIDs: routedProcessIDs) {
            disconnectAutomatically()
        }
    }

    /// The kill switch: the tunnel went down without Stop, so quit the apps
    /// that were in it. PF already blocks them; quitting makes it obvious.
    /// A normal quit, so apps can still ask to save their work.
    private func quitRoutedAppsAfterDrop() {
        guard let routedProcessIDs else { return }
        let apps = NSWorkspace.shared.runningApplications.filter {
            routedProcessIDs.contains(Int($0.processIdentifier))
        }
        guard !apps.isEmpty else { return }
        let names = apps.compactMap(\.localizedName).sorted().joined(separator: ", ")
        apps.forEach { $0.terminate() }
        pendingLaunch = nil
        message = "The VPN dropped, so the kill switch quit \(names). Connect & Launch to start again."
        messageIsError = true
    }

    private func updatePendingLaunchFeedback() {
        guard let pendingLaunch else { return }
        // Something else replaced the message; stop rewriting it.
        guard message == pendingLaunch.message else {
            self.pendingLaunch = nil
            return
        }
        showLaunchFeedback(for: pendingLaunch.apps)
    }

    private func showLaunchFeedback(for apps: [InstalledApp]) {
        let feedback = VPNLaunchFeedback.make(
            selectedApps: apps,
            routedApps: routedApps,
            verification: isRoutingVerified ? verification : nil,
            verificationProblem: verificationProblem
        )
        message = feedback.message
        messageIsError = !feedback.isConfirmed
        pendingLaunch = feedback.isConfirmed ? nil : (apps, feedback.message)
    }

    private func disconnectAutomatically() {
        isWorking = true
        Task {
            defer { isWorking = false }
            guard await confirmUser("disconnect the VPN, now that no apps use it") else {
                message = "No apps use the VPN any more. It stays connected until you press Stop."
                messageIsError = false
                return
            }
            do {
                try await engine.disconnect()
                await reloadStatus()
                message = "Disconnected automatically: no apps were using the VPN."
                messageIsError = false
            } catch {
                await reloadStatus()
                message = error.localizedDescription
                messageIsError = true
            }
        }
    }

    /// With the root helper installed nothing else prompts, so TuneVPN asks
    /// for Touch ID (or the login password) itself. One confirmation covers
    /// two minutes, so connect then check status asks once.
    private func confirmUser(_ reason: String) async -> Bool {
        guard engine.requiresAppAuthentication else { return true }
        if let lastAuthentication, Date().timeIntervalSince(lastAuthentication) < 120 { return true }
        do {
            try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
            lastAuthentication = Date()
            return true
        } catch {
            message = "Authentication was cancelled."
            messageIsError = true
            return false
        }
    }

    func checkStatus() {
        isCheckingStatus = true
        Task {
            defer { isCheckingStatus = false }
            guard await confirmUser("check the VPN status") else { return }
            do {
                statusReport = try await engine.statusReport()
            } catch {
                statusReport = "Could not check the tunnel status: \(error.localizedDescription)"
            }
        }
    }

    func launchSelected() {
        guard !selectedApps.isEmpty else {
            message = "Select at least one app."
            messageIsError = true
            return
        }
        isWorking = true
        pendingLaunch = nil
        messageIsError = false
        message = "Starting the VPN and launching \(selectedApps.map(\.name).joined(separator: ", "))…"
        status = VPNStatus(connection: .connecting)
        let apps = selectedApps
        let countries = preferredCountryCodes
        Task {
            defer { isWorking = false }
            guard await confirmUser("connect the VPN and launch apps through it") else {
                await reloadStatus()
                return
            }
            do {
                try await engine.launch(appPaths: apps.map(\.path), countryCodes: countries)
                await reloadStatus()
                message = "Verifying that the VPN carries the traffic…"
                await verifyRouting()
                showLaunchFeedback(for: apps)
            } catch {
                status = VPNStatus(connection: .failed(error.localizedDescription))
                message = "Could not launch selected apps: \(TuneVPNFailureMessage.summary(error.localizedDescription))"
                checkHelper()
                messageIsError = true
            }
        }
    }

    func disconnect() {
        isWorking = true
        message = nil
        messageIsError = false
        Task {
            defer { isWorking = false }
            guard await confirmUser("disconnect the VPN") else { return }
            do {
                try await engine.disconnect()
                await reloadStatus()
            } catch {
                await reloadStatus()
                message = error.localizedDescription
                messageIsError = true
            }
        }
    }

    func disconnectAndQuit() {
        guard let routedProcessIDs else {
            message = "Couldn't check whether any apps are still in the VPN group. Refresh and try again."
            messageIsError = true
            return
        }
        guard TuneVPNQuitPolicy.canQuit(routedProcessIDs: routedProcessIDs) else {
            let appNames = routedApps.map(\.name)
            let apps = appNames.isEmpty ? "all apps launched through TuneVPN" : appNames.joined(separator: ", ")
            message = "Quit \(apps), then choose Disconnect & Quit again. This keeps them from being stranded offline."
            messageIsError = true
            return
        }

        isWorking = true
        message = nil
        messageIsError = false
        Task {
            defer { isWorking = false }
            guard await confirmUser("disconnect the VPN and quit") else { return }
            do {
                try await engine.disconnect()
                await reloadStatus()
                guard status.connection == .disconnected,
                      TuneVPNQuitPolicy.canQuit(routedProcessIDs: routedProcessIDs) else {
                    message = "TuneVPN couldn't verify a complete disconnect. It will stay open."
                    messageIsError = true
                    return
                }
                NSApplication.shared.terminate(nil)
            } catch {
                await reloadStatus()
                message = error.localizedDescription
                messageIsError = true
            }
        }
    }
}

/// Version, About panel and documentation links for the footer.
@MainActor
enum TuneVPNAbout {
    static let documentationURL = URL(string: "https://github.com/MaurizioJJ/TuneVPN#readme")!

    private static func info(_ key: String) -> String? {
        Bundle.main.object(forInfoDictionaryKey: key) as? String
    }

    static var version: String { info("CFBundleShortVersionString") ?? "dev" }
    static var build: String { info("CFBundleVersion") ?? "0" }

    static var versionLabel: String { "v\(version) (\(build))" }

    static func show() {
        let credits = NSMutableAttributedString(
            string: "Routes only the apps you choose through a WireGuard VPN.\n\n",
            attributes: [.font: NSFont.systemFont(ofSize: 11)]
        )
        func line(_ text: String, link: URL? = nil) {
            var attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11)]
            if let link { attributes[.link] = link }
            credits.append(NSAttributedString(string: text + "\n", attributes: attributes))
        }
        line("Commit \(info("TuneVPNCommit") ?? "unknown")")
        line("Helper: " + (!TuneVPNHelper.isBundled ? "not in this build (password only)" : !TuneVPNHelper.isInstalled ? "not installed" : TuneVPNHelper.outdatedFiles().isEmpty ? "installed, up to date" : "installed, needs update"))
        line("")
        line("Documentation", link: documentationURL)
        line("Third-party notices", link: Bundle.main.url(forResource: "THIRD-PARTY-NOTICES", withExtension: "txt"))

        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "TuneVPN",
            .applicationVersion: version,
            .version: "Build \(build)",
            .credits: credits
        ])
    }
}

private struct TuneVPNMenu: View {
    @ObservedObject var model: TuneVPNModel
    @ObservedObject private var updater = Updater.shared
    @AppStorage("exitCardExpanded") private var exitExpanded = false
    @State private var cardsHeight: CGFloat = 300
    @State private var windowHeight: CGFloat = 0

    /// The cards scroll only when they would push the window past the
    /// screen; otherwise the window is exactly as tall as its content.
    private var maxCardsHeight: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(240, screen - 260)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            if TuneVPNHelper.isBundled, !model.helperInstalled || !model.outdatedHelperFiles.isEmpty { helperCard }
            if let message = model.message { feedbackCard(message) }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if let report = model.statusReport { statusReportCard(report) }
                    routedAppsCard
                    favoritesCard
                    applicationsCard
                    exitCard
                    killSwitchCard
                }
                .padding(.bottom, 2)
                .background(
                    GeometryReader { proxy in
                        Color.clear.preference(key: CardsHeightKey.self, value: proxy.size.height)
                    }
                )
            }
            .scrollIndicators(.automatic)
            .frame(height: min(cardsHeight, maxCardsHeight))
            .onPreferenceChange(CardsHeightKey.self) { cardsHeight = $0 }
            actions
        }
        .padding(14)
        .frame(width: 384)
        .fixedSize(horizontal: false, vertical: true)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: WindowHeightKey.self, value: proxy.size.height)
            }
        )
        .onPreferenceChange(WindowHeightKey.self) { windowHeight = $0 }
        .background(MenuWindowSizer(contentHeight: windowHeight))
        .frame(maxHeight: .infinity, alignment: .top)
        .background(
            LinearGradient(
                colors: [VPNPalette.canvasTop, VPNPalette.canvasBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
        .task {
            while !Task.isCancelled {
                // A connect in flight owns the status; polling would flip
                // "Connecting…" back to the old state mid-operation.
                if !model.isWorking { await model.reloadStatus() }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(.white.opacity(0.22))
                    .frame(width: 46, height: 46)
                Image(systemName: model.status.connection.symbolName)
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(model.status.connection.title)
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                Text(model.isRoutingVerified ? "Verified · exits as \(model.verification?.exitIP ?? "")" : "Only selected apps use VPN")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
            }
            Spacer(minLength: 0)
            Button(action: model.checkStatus) {
                Group {
                    if model.isCheckingStatus { ProgressView().controlSize(.small).tint(.white) }
                    else { Image(systemName: "stethoscope") }
                }
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.2), in: Circle())
                .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Check status: the tunnel report, including the VPN exit IP")
            .disabled(model.isCheckingStatus)
            Button(action: model.refresh) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(.white.opacity(0.2), in: Circle())
                    .overlay(Circle().stroke(.white.opacity(0.35), lineWidth: 1))
            }
            .buttonStyle(.plain)
            .help("Refresh, and re-verify that routed apps use the VPN")
        }
        .padding(12)
        .background(
            LinearGradient(
                colors: model.status.connection.bannerColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .shadow(color: model.status.connection.statusColor.opacity(0.35), radius: 8, y: 3)
    }

    private var routedAppsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle(model.status.connection == .connected ? "IN VPN NOW" : "VPN GROUP", symbol: "point.3.connected.trianglepath.dotted", tint: VPNPalette.routed)
                Spacer()
                Text(model.routedProcessIDs == nil ? "—" : "\(model.routedApps.count)")
                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(VPNPalette.ink)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.white.opacity(0.72), in: Capsule())
            }
            if model.routedProcessIDs == nil {
                emptyState("Couldn't read the VPN app list.", detail: "Refresh to check again.", symbol: "questionmark.circle")
            } else if model.routedApps.isEmpty {
                emptyState("No apps are using the VPN", detail: "Choose an app below to route it.", symbol: "network.slash")
            } else {
                VStack(spacing: 7) {
                    ForEach(model.routedApps) { app in
                        HStack(spacing: 9) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
                                .resizable().frame(width: 25, height: 25)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                            Text(app.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 4)
                            routeBadgeLabel
                        }
                        .padding(8)
                        .background(.white.opacity(0.68), in: RoundedRectangle(cornerRadius: 11))
                    }
                    if model.routeBadge == .unverified, let problem = model.verificationProblem {
                        Label(problem, systemImage: "exclamationmark.shield.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(VPNPalette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    } else if model.isRoutingVerified, let verification = model.verification {
                        Text("Verified \(verification.verifiedAt.formatted(date: .omitted, time: .shortened)): exits as \(verification.exitIP), not \(verification.directIP).")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(VPNPalette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(12)
        .cardSurface()
    }

    /// "Routed" only with a current proof; otherwise say what is known.
    private var routeBadgeLabel: some View {
        let (title, symbol, color): (String, String, Color) = switch model.routeBadge {
        case .routed: ("Routed", "checkmark.shield.fill", VPNPalette.routed)
        case .checking: ("Checking…", "hourglass", VPNPalette.secondaryInk)
        case .unverified: ("Not verified", "exclamationmark.shield.fill", VPNPalette.warning)
        case .blocked: ("Blocked", "pause.circle.fill", model.status.connection.statusColor)
        }
        return Label(title, systemImage: symbol)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(color)
            .help(model.verificationProblem ?? "")
    }

    private var favoritesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("FAVORITES", symbol: "heart.fill", tint: VPNPalette.favorite)
                Spacer()
                Text("\(model.favoriteApps.count)")
                    .font(.system(size: 12, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(VPNPalette.ink)
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .background(.white.opacity(0.72), in: Capsule())
            }
            if model.favoriteApps.isEmpty {
                emptyState("No favorites yet", detail: "Search for an app and tap its heart to pin it here.", symbol: "heart")
            } else {
                VStack(spacing: 5) {
                    ForEach(model.favoriteApps) { app in
                        HStack(spacing: 8) {
                            Toggle(isOn: model.selectionBinding(for: app)) {
                                HStack(spacing: 8) {
                                    appIcon(app, size: 22)
                                    Text(app.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                }
                            }
                            .toggleStyle(.checkbox)
                            Spacer(minLength: 4)
                            if model.isRouted(app) { routeBadgeLabel }
                            favoriteButton(app)
                        }
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(
                            model.selectedAppPaths.contains(app.id) ? VPNPalette.favorite.opacity(0.1) : Color.white.opacity(0.68),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                    }
                }
            }
        }
        .padding(12)
        .cardSurface()
    }

    private func favoriteButton(_ app: InstalledApp) -> some View {
        let isFavorite = model.isFavorite(app)
        return Button { model.toggleFavorite(app) } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isFavorite ? VPNPalette.favorite : VPNPalette.secondaryInk)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isFavorite ? "Remove \(app.name) from favorites" : "Add \(app.name) to favorites")
    }

    private func appIcon(_ app: InstalledApp, size: CGFloat) -> some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
            .resizable()
            .frame(width: size, height: size)
    }

    private var applicationsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                sectionTitle("ROUTE APPS", symbol: "square.stack.3d.up.fill", tint: VPNPalette.apps)
                Spacer()
                Text(model.selectedApps.isEmpty ? "None selected" : "\(model.selectedApps.count) selected")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(model.selectedApps.isEmpty ? VPNPalette.secondaryInk : VPNPalette.apps)
            }

            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(VPNPalette.secondaryInk)
                TextField("Search installed apps", text: $model.searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onSubmit { model.submitSearch() }
                    .onChange(of: model.searchText) { _, _ in model.searchTextDidChange() }
                if !model.searchText.isEmpty {
                    Button { model.searchText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(VPNPalette.secondaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 11).padding(.vertical, 10)
            .background(.white.opacity(0.8), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(VPNPalette.apps.opacity(0.35), lineWidth: 1))

            if model.showsSubmittedSearchResults {
                ScrollView {
                    VStack(spacing: 1) {
                        if model.filteredApplications.isEmpty {
                            Text("No matching apps")
                                .font(.system(size: 12)).foregroundStyle(VPNPalette.secondaryInk)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(9)
                        } else {
                            ForEach(model.filteredApplications) { app in
                                HStack(spacing: 6) {
                                    Toggle(isOn: model.selectionBinding(for: app)) {
                                        HStack(spacing: 6) {
                                            appIcon(app, size: 16)
                                            Text(app.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                        }
                                    }
                                    .toggleStyle(.checkbox)
                                    Spacer(minLength: 4)
                                    favoriteButton(app)
                                }
                                .padding(.horizontal, 8).padding(.vertical, 5)
                            }
                        }
                    }
                }
                .frame(maxHeight: 118)
                .background(.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
            }

            Menu {
                Button("Select all matching apps") { model.selectFiltered(true) }
                    .disabled(model.filteredApplications.isEmpty)
                Button("Clear matching selection") { model.selectFiltered(false) }
                    .disabled(model.filteredApplications.isEmpty)
                Divider()
                if model.filteredApplications.isEmpty {
                    Text("No matching apps")
                } else {
                    ForEach(model.filteredApplications) { app in
                        Toggle(app.name, isOn: model.selectionBinding(for: app))
                    }
                }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "square.stack.3d.up")
                        .foregroundStyle(VPNPalette.apps)
                    Text(selectionLabel).lineLimit(1)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(VPNPalette.ink)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(VPNPalette.secondaryInk)
                }
                .padding(.horizontal, 11).padding(.vertical, 10)
                .background(.white.opacity(0.8), in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(VPNPalette.border, lineWidth: 1))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .disabled(model.applications.isEmpty)

            if !model.selectedApps.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(model.selectedApps.prefix(2))) { app in
                        HStack(spacing: 5) {
                            Text(app.name).lineLimit(1)
                            Button { model.selectedAppPaths.remove(app.id) } label: {
                                Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            }
                            .buttonStyle(.plain)
                        }
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(VPNPalette.apps, in: Capsule())
                    }
                    if model.selectedApps.count > 2 {
                        Text("+\(model.selectedApps.count - 2)")
                            .font(.system(size: 10, weight: .bold)).foregroundStyle(VPNPalette.secondaryInk)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(12)
        .cardSurface()
    }

    private var exitCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { exitExpanded.toggle() }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "globe.europe.africa.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(VPNPalette.exit, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text("VPN EXIT").font(.system(size: 10, weight: .heavy)).tracking(0.7).foregroundStyle(VPNPalette.exit)
                    Spacer(minLength: 4)
                    Text(model.countryName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(VPNPalette.ink)
                        .lineLimit(1)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(VPNPalette.secondaryInk)
                        .rotationEffect(.degrees(exitExpanded ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(exitExpanded ? "Hide exit country" : "Choose the exit country")

            if exitExpanded {
                ForEach(Array(model.preferredCountryCodes.enumerated()), id: \.element) { index, code in
                    HStack(spacing: 6) {
                        Text("\(index + 1).").font(.system(size: 11, weight: .bold).monospacedDigit())
                            .foregroundStyle(VPNPalette.secondaryInk)
                        Text(VPNCountryPreference.name(for: code)).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 4)
                        Button { model.moveCountry(code, by: -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(index == 0).help("Try earlier")
                        Button { model.moveCountry(code, by: 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(index == model.preferredCountryCodes.count - 1).help("Try later")
                        Button { model.preferredCountryCodes.removeAll { $0 == code } } label: { Image(systemName: "xmark") }
                            .help("Remove")
                    }
                    .buttonStyle(.borderless)
                    .font(.system(size: 10, weight: .bold))
                }
                Menu(model.preferredCountryCodes.isEmpty ? "Automatic · Add a country…" : "Add a country…") {
                    ForEach(VPNCountryPreference.options.filter { !model.preferredCountryCodes.contains($0.code) }) { country in
                        Button(country.name) { model.addCountry(country.code) }
                    }
                }
                .disabled(model.preferredCountryCodes.count >= VPNCountryPreference.maximumCount)
                .menuStyle(.borderlessButton)
                .tint(VPNPalette.exit)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.white.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(VPNPalette.border, lineWidth: 1))
                Text(model.preferredCountryCodes.isEmpty
                     ? "Automatic: your provider picks the server. Add countries to try them in order."
                     : "Tried in this order; if one fails, the next is used. Applies the next time you connect.")
                    .font(.system(size: 10, weight: .medium)).foregroundStyle(VPNPalette.secondaryInk)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .cardSurface()
    }

    private var killSwitchCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: $model.quitAppsWhenVPNDrops) {
                HStack(spacing: 9) {
                    Image(systemName: "bolt.shield.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(VPNPalette.stop, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Text("KILL SWITCH").font(.system(size: 10, weight: .heavy)).tracking(0.7).foregroundStyle(VPNPalette.stop)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(VPNPalette.stop)
            Text(model.quitAppsWhenVPNDrops
                 ? "Quits the routed apps if the VPN drops without you pressing Stop."
                 : "Off: if the VPN drops, routed apps stay open but are blocked offline.")
                .font(.system(size: 10, weight: .medium)).foregroundStyle(VPNPalette.secondaryInk)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .cardSurface()
    }

    private var actions: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: model.launchSelected) {
                    HStack(spacing: 8) {
                        if model.isWorking { ProgressView().controlSize(.small).tint(.white) }
                        else { Image(systemName: "lock.shield.fill") }
                        Text(model.isWorking ? "Connecting & launching…" : "Connect & Launch")
                            .font(.system(size: 13, weight: .bold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .foregroundStyle(.white)
                    .background(
                        LinearGradient(colors: [VPNPalette.accent, VPNPalette.accentDeep], startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                    .shadow(color: VPNPalette.accent.opacity(0.35), radius: 6, y: 2)
                    .contentShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .disabled(model.isWorking || model.selectedAppPaths.isEmpty)
                .opacity(model.isWorking || model.selectedAppPaths.isEmpty ? 0.45 : 1)

                Button(action: model.disconnect) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(VPNPalette.stop)
                        .frame(width: 46, height: 44)
                        .background(.white.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(VPNPalette.border, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .help("Disconnect VPN")
                .disabled(model.isWorking || model.status.connection == .disconnected)
            }

            HStack(spacing: 6) {
                footerIcon("info.circle", help: "About TuneVPN", action: TuneVPNAbout.show)
                Text(TuneVPNAbout.versionLabel)
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(VPNPalette.secondaryInk)
                Spacer(minLength: 4)
                Button(action: model.disconnectAndQuit) {
                    Label("Disconnect & Quit", systemImage: "power")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(VPNPalette.secondaryInk)
                        .frame(height: 28)
                }
                .buttonStyle(.plain)
                .disabled(model.isWorking)
                Spacer(minLength: 4)
                if updater.isEnabled {
                    footerIcon(updater.available == nil ? "arrow.down.circle" : "arrow.down.circle.fill",
                               help: updater.available.map { "TuneVPN \($0.version) is available" } ?? "Updates") {
                        let menu = NSMenu()
                        Updater.shared.addMenuItems(to: menu)
                        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
                    }
                }
                footerIcon("questionmark.circle", help: "Open the TuneVPN documentation on GitHub") {
                    NSWorkspace.shared.open(TuneVPNAbout.documentationURL)
                }
            }
        }
    }

    private func footerIcon(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(VPNPalette.secondaryInk)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func statusReportCard(_ report: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("TUNNEL STATUS", symbol: "stethoscope", tint: VPNPalette.routed)
                Spacer()
                Button { model.statusReport = nil } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(VPNPalette.secondaryInk)
                }
                .buttonStyle(.plain)
                .help("Hide status report")
            }
            ScrollView([.vertical, .horizontal]) {
                Text(report)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(VPNPalette.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(maxHeight: 170)
            .background(Color(red: 0.95, green: 0.97, blue: 0.96), in: RoundedRectangle(cornerRadius: 9))
        }
        .padding(12)
        .cardSurface()
    }

    private func sectionTitle(_ title: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(tint, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Text(title)
                .font(.system(size: 10, weight: .heavy))
                .tracking(0.7)
                .foregroundStyle(tint)
        }
    }

    private func emptyState(_ title: String, detail: String, symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(VPNPalette.secondaryInk)
                .frame(width: 34, height: 34)
                .background(VPNPalette.canvasBottom, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(VPNPalette.ink)
                Text(detail).font(.system(size: 10, weight: .medium)).foregroundStyle(VPNPalette.secondaryInk)
            }
            Spacer(minLength: 0)
        }
    }

    private var helperCard: some View {
        let isUpdate = model.helperInstalled
        return HStack(spacing: 10) {
            Image(systemName: isUpdate ? "arrow.triangle.2.circlepath" : "touchid")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(VPNPalette.exit, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(isUpdate ? "Helper out of date" : "Use Touch ID")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(VPNPalette.ink)
                Text(isUpdate
                     ? "This build changed \(model.outdatedHelperFiles.joined(separator: ", "))."
                     : "Install the helper once instead of typing your password each time.")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(VPNPalette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(action: model.installHelper) {
                Group {
                    if model.isInstallingHelper { ProgressView().controlSize(.small).tint(.white) }
                    else { Text(isUpdate ? "Update" : "Set up") }
                }
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
                .frame(minWidth: 64, minHeight: 28)
                .padding(.horizontal, 6)
                .background(VPNPalette.exit, in: RoundedRectangle(cornerRadius: 8))
            }
            .buttonStyle(.plain)
            .disabled(model.isInstallingHelper)
            .help("Asks for an administrator password once")
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VPNPalette.exit.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(VPNPalette.exit.opacity(0.4), lineWidth: 1))
    }

    private func feedbackCard(_ message: String) -> some View {
        Label(
            message,
            systemImage: model.isWorking
                ? "arrow.triangle.2.circlepath"
                : (model.messageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        )
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(model.messageIsError ? Color(red: 0.67, green: 0.20, blue: 0.15) : VPNPalette.accent)
            .fixedSize(horizontal: false, vertical: true)
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((model.messageIsError ? Color.red : VPNPalette.accent).opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private var selectionLabel: String {
        switch model.selectedApps.count {
        case 0: return "Choose apps…"
        case 1: return model.selectedApps[0].name
        default: return "\(model.selectedApps.count) apps selected"
        }
    }
}

private struct WindowHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// MenuBarExtra grows its window when the content grows but never shrinks
/// it, which leaves empty bands around the content. This sets the window's
/// height to the content's, keeping the top edge under the menu bar.
private struct MenuWindowSizer: NSViewRepresentable {
    let contentHeight: CGFloat

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        let height = contentHeight
        DispatchQueue.main.async {
            guard height > 0, let window = view.window else { return }
            var frame = window.frame
            let target = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: frame.width, height: height)).height
            guard abs(frame.height - target) > 0.5 else { return }
            frame.origin.y += frame.height - target
            frame.size.height = target
            window.setFrame(frame, display: true)
        }
    }
}

private struct CardsHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private enum VPNPalette {
    static let canvasTop = Color(red: 0.93, green: 0.96, blue: 1.00)
    static let canvasBottom = Color(red: 0.95, green: 0.92, blue: 1.00)
    static let card = Color.white.opacity(0.9)
    static let ink = Color(red: 0.10, green: 0.12, blue: 0.22)
    static let secondaryInk = Color(red: 0.40, green: 0.43, blue: 0.55)
    static let accent = Color(red: 0.00, green: 0.66, blue: 0.52)
    static let accentDeep = Color(red: 0.00, green: 0.47, blue: 0.62)
    static let routed = Color(red: 0.05, green: 0.60, blue: 0.40)
    static let apps = Color(red: 0.38, green: 0.30, blue: 0.95)
    static let exit = Color(red: 0.96, green: 0.45, blue: 0.10)
    static let stop = Color(red: 0.86, green: 0.15, blue: 0.27)
    static let favorite = Color(red: 0.93, green: 0.20, blue: 0.47)
    static let warning = Color(red: 0.85, green: 0.45, blue: 0.00)
    static let border = Color(red: 0.80, green: 0.82, blue: 0.95).opacity(0.8)
}

private extension View {
    func cardSurface() -> some View {
        background(VPNPalette.card, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(VPNPalette.border, lineWidth: 1))
    }
}

private extension VPNStatus.Connection {
    var title: String {
        switch self {
        case .disconnected: return "VPN disconnected"
        case .connecting: return "Connecting…"
        case .connected: return "VPN connected"
        case .failed: return "VPN needs attention"
        }
    }

    var symbolName: String {
        switch self {
        case .connected: return "lock.shield.fill"
        case .connecting: return "arrow.triangle.2.circlepath"
        case .failed: return "exclamationmark.triangle.fill"
        case .disconnected: return "shield.lefthalf.filled"
        }
    }

    var statusColor: Color {
        switch self {
        case .connected: return Color(red: 0.02, green: 0.66, blue: 0.40)
        case .connecting: return Color(red: 0.96, green: 0.58, blue: 0.05)
        case .failed: return Color(red: 0.90, green: 0.16, blue: 0.24)
        case .disconnected: return Color(red: 0.40, green: 0.44, blue: 0.60)
        }
    }

    var bannerColors: [Color] {
        switch self {
        case .connected: return [Color(red: 0.02, green: 0.70, blue: 0.42), Color(red: 0.00, green: 0.50, blue: 0.62)]
        case .connecting: return [Color(red: 0.99, green: 0.66, blue: 0.10), Color(red: 0.93, green: 0.40, blue: 0.10)]
        case .failed: return [Color(red: 0.95, green: 0.25, blue: 0.30), Color(red: 0.72, green: 0.10, blue: 0.35)]
        case .disconnected: return [Color(red: 0.42, green: 0.46, blue: 0.66), Color(red: 0.30, green: 0.32, blue: 0.52)]
        }
    }
}

/// The menu-bar icon: a shield. Outline = not protected, dots = connecting,
/// filled with a tunnel mouth = protected, "!" = needs attention. While apps
/// use the VPN, their number follows the shield. A template image, so macOS
/// tints it for light and dark menu bars.
enum TuneVPNMenuBarIcon {
    static func image(_ connection: VPNStatus.Connection, routedCount: Int = 0) -> NSImage {
        let label = routedCount > 0 && connection == .connected ? (routedCount > 9 ? "9+" : "\(routedCount)") as NSString : nil
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.black]
        let labelSize = label?.size(withAttributes: attributes) ?? .zero
        let width = label == nil ? 18 : 18 + ceil(labelSize.width) + 2
        let image = NSImage(size: NSSize(width: width, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let outline = shield()
            outline.stroke()
            switch connection {
            case .disconnected:
                break
            case .connecting:
                [5.9, 9, 12.1].forEach { dot($0, 9.6, 0.95) }
            case .connected:
                let mouth = NSBezierPath()
                mouth.move(to: NSPoint(x: 6.75, y: 6))
                mouth.line(to: NSPoint(x: 6.75, y: 9.75))
                mouth.appendArc(withCenter: NSPoint(x: 9, y: 9.75), radius: 2.25, startAngle: 180, endAngle: 0, clockwise: true)
                mouth.line(to: NSPoint(x: 11.25, y: 6))
                mouth.close()
                outline.append(mouth)
                outline.windingRule = .evenOdd
                outline.fill()
                label?.draw(at: NSPoint(x: 18, y: (18 - labelSize.height) / 2), withAttributes: attributes)
            case .failed:
                let mark = NSBezierPath()
                mark.move(to: NSPoint(x: 9, y: 12.4))
                mark.line(to: NSPoint(x: 9, y: 8.6))
                mark.lineWidth = 1.9
                mark.lineCapStyle = .round
                mark.stroke()
                dot(9, 5.7, 1.1)
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func shield() -> NSBezierPath {
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 9, y: 16.25))
        path.curve(to: NSPoint(x: 15, y: 13.7), controlPoint1: NSPoint(x: 10.8, y: 15.1), controlPoint2: NSPoint(x: 13, y: 14.1))
        path.curve(to: NSPoint(x: 9, y: 1.75), controlPoint1: NSPoint(x: 15.4, y: 7.5), controlPoint2: NSPoint(x: 12.7, y: 3.5))
        path.curve(to: NSPoint(x: 3, y: 13.7), controlPoint1: NSPoint(x: 5.3, y: 3.5), controlPoint2: NSPoint(x: 2.6, y: 7.5))
        path.curve(to: NSPoint(x: 9, y: 16.25), controlPoint1: NSPoint(x: 5, y: 14.1), controlPoint2: NSPoint(x: 7.2, y: 15.1))
        path.close()
        path.lineWidth = 1.5
        path.lineJoinStyle = .round
        return path
    }

    private static func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) {
        NSBezierPath(ovalIn: NSRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)).fill()
    }
}
