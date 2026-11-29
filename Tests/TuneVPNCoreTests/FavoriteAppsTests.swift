import XCTest
@testable import TuneVPNCore

final class FavoriteAppsTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "TuneVPNFavoriteAppsTests"

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
    }

    func testToggleAddsThenRemovesAndPersistsAcrossLaunches() {
        let tvlok = InstalledApp(name: "TVLok", path: "/Applications/TVLok.app")
        var favorites = FavoriteApps(defaults: defaults)

        favorites.toggle(tvlok)
        XCTAssertTrue(favorites.contains(tvlok))
        XCTAssertTrue(FavoriteApps(defaults: defaults).contains(tvlok))

        favorites.toggle(tvlok)
        XCTAssertFalse(favorites.contains(tvlok))
        XCTAssertFalse(FavoriteApps(defaults: defaults).contains(tvlok))
    }

    func testListsOnlyInstalledFavoritesInTheAppListOrder() {
        let chrome = InstalledApp(name: "Google Chrome", path: "/Applications/Google Chrome.app")
        let tvlok = InstalledApp(name: "TVLok", path: "/Applications/TVLok.app")
        let gone = InstalledApp(name: "Gone", path: "/Applications/Gone.app")
        var favorites = FavoriteApps(defaults: defaults)
        favorites.toggle(tvlok)
        favorites.toggle(gone)
        favorites.toggle(chrome)

        XCTAssertEqual(favorites.apps(in: [chrome, tvlok]), [chrome, tvlok])
        XCTAssertTrue(favorites.contains(gone))
    }
}
