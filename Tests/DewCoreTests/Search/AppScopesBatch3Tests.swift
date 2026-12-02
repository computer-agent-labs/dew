import XCTest
@testable import DewCore

/// The third set of web apps with places of their own: their hosts, their places and their searches.
final class AppScopesBatch3Tests: XCTestCase {
  private func place(_ appID: String, _ address: String, _ title: String) -> (kind: String, name: String, detail: String?, url: String)? {
    let url = URL(string: address)!
    guard AppScopes.app(for: url)?.id == appID else { XCTFail("\(address) isn't \(appID)'s"); return nil }
    return AppScopes.scope(for: appID).place(url, title).map { ($0.kind, $0.name, $0.detail, $0.url.absoluteString) }
  }

  func testTheAppsAreInTheCatalogWithTheirHosts() {
    let names = ["Tailscale", "Devin", "PostHog", "Datadog", "Heroku", "Twilio", "Bitbucket", "PlanetScale", "DigitalOcean", "Fly.io",
                 "Kaggle", "Bolt", "Mastodon", "Strava", "Tumblr", "Letterboxd", "Quora", "Plex", "Vimeo", "Bandcamp", "Google Photos",
                 "Robinhood", "Revolut", "TradingView", "Polymarket", "Goodreads", "Zotero"]
    for name in names {
      XCTAssertNotNil(FavoriteCatalog.all.first { $0.name == name }, name)
      XCTAssertTrue(AppScopes.batch3Scopes.contains { $0.appID == name.lowercased() }, "\(name) has its own scope")
    }
    XCTAssertEqual(AppScopes.batch3Scopes.count, names.count)
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://eu.posthog.com/project/2/insights/abc"))?.name, "PostHog")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://us5.datadoghq.com/dashboard/abc-def-ghi"))?.name, "Datadog", "a region's host")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://zephyrsound.bandcamp.com/album/tides"))?.name, "Bandcamp", "an artist's own host")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://quietlamp.tumblr.com/post/123"))?.name, "Tumblr")
    XCTAssertEqual(AppScopes.app(for: URL(string: "https://photos.google.com/album/AF1Qip"))?.name, "Google Photos")
    XCTAssertNotEqual(AppScopes.app(for: URL(string: "https://docs.google.com/document/d/1"))?.name, "Google Photos")
  }

  func testDeveloperPlaces() {
    XCTAssertEqual(place("tailscale", "https://login.tailscale.com/admin/machines/100.101.102.103", "Machines - Tailscale")?.name, "100.101.102.103")
    XCTAssertNil(place("tailscale", "https://login.tailscale.com/admin/settings/keys", "Keys - Tailscale"))
    XCTAssertEqual(place("tailscale", "https://console.tailscale.com/admin/machines/100.101.102.103", "Machines - Tailscale")?.url,
                   "https://console.tailscale.com/admin/machines/100.101.102.103", "its console's host since July 2026")
    XCTAssertEqual(place("devin", "https://app.devin.ai/sessions/266955553baf40cf", "Fix the flaky login test | Devin")?.name, "Fix the flaky login test")
    let insight = place("posthog", "https://us.posthog.com/project/12345/insights/AbCd1234?dashboard=1", "Weekly signups • Insights • PostHog")
    XCTAssertEqual(insight?.kind, "Insight")
    XCTAssertEqual(insight?.name, "Weekly signups")
    XCTAssertEqual(insight?.url, "https://us.posthog.com/project/12345/insights/AbCd1234")
    XCTAssertNil(place("posthog", "https://us.posthog.com/project/12345/insights/new", "New insight • PostHog"))
    let dashboard = place("datadog", "https://app.datadoghq.com/dashboard/pte-tos-7kc/escalations-report?from_ts=1", "Escalations report | Datadog")
    XCTAssertEqual(dashboard?.kind, "Dashboard")
    XCTAssertEqual(dashboard?.url, "https://app.datadoghq.com/dashboard/pte-tos-7kc")
    XCTAssertEqual(place("datadog", "https://app.datadoghq.com/monitors/123456", "High latency | Datadog")?.kind, "Monitor")
    XCTAssertEqual(place("heroku", "https://dashboard.heroku.com/apps/zephyr-api/resources", "zephyr-api · Resources | Heroku")?.url,
                   "https://dashboard.heroku.com/apps/zephyr-api")
    XCTAssertEqual(place("twilio", "https://console.twilio.com/us1/develop/phone-numbers/manage/incoming/PN0123456789abcdef/configure",
                         "+1 555 0100 | Twilio")?.url,
                   "https://console.twilio.com/us1/develop/phone-numbers/manage/incoming/PN0123456789abcdef")
    let repo = place("bitbucket", "https://bitbucket.org/zephyrteam/api/src/main/", "zephyrteam / api — Bitbucket")
    XCTAssertEqual(repo?.kind, "Repository")
    XCTAssertEqual(repo?.url, "https://bitbucket.org/zephyrteam/api")
    XCTAssertEqual(place("bitbucket", "https://bitbucket.org/zephyrteam/api/pull-requests/42", "Add retries — Bitbucket")?.kind, "Pull request")
    XCTAssertNil(place("bitbucket", "https://bitbucket.org/account/settings/", "Settings — Bitbucket"))
    XCTAssertEqual(place("planetscale", "https://app.planetscale.com/zephyr/orders-db/main", "orders-db | PlanetScale")?.url,
                   "https://app.planetscale.com/zephyr/orders-db")
    XCTAssertEqual(place("digitalocean", "https://cloud.digitalocean.com/droplets/123456789/graphs?period=hour", "web-1 | DigitalOcean")?.name, "web-1")
    XCTAssertNil(place("digitalocean", "https://cloud.digitalocean.com/droplets/new", "Create Droplets | DigitalOcean"))
    XCTAssertEqual(place("fly.io", "https://fly.io/apps/zephyr-web/monitoring", "zephyr-web · Fly")?.url, "https://fly.io/apps/zephyr-web")
    XCTAssertEqual(place("kaggle", "https://www.kaggle.com/datasets/zephyrlab/city-tides", "City Tides | Kaggle")?.detail, "zephyrlab")
    XCTAssertEqual(place("kaggle", "https://www.kaggle.com/competitions/tide-forecast/data", "Tide Forecast | Kaggle")?.kind, "Competition")
    XCTAssertEqual(place("bolt", "https://bolt.new/~/sb1-znmve1yh", "Recipe planner | Bolt")?.url, "https://bolt.new/~/sb1-znmve1yh")
  }

  func testSocialPlaces() {
    XCTAssertEqual(place("mastodon", "https://mastodon.social/@quietlamp", "Quiet Lamp (@quietlamp@mastodon.social) - Mastodon")?.name, "Quiet Lamp")
    XCTAssertEqual(place("mastodon", "https://mastodon.social/@quietlamp/113456789012345678", "Quiet Lamp: \"Low tide today\" - Mastodon")?.kind, "Post")
    XCTAssertNil(place("mastodon", "https://mastodon.social/explore", "Explore - Mastodon"))
    XCTAssertEqual(place("strava", "https://www.strava.com/activities/1234567890/overview", "Morning Run | Run | Strava")?.name, "Morning Run")
    XCTAssertNil(place("strava", "https://www.strava.com/settings/profile", "Settings | Strava"))
    XCTAssertEqual(place("tumblr", "https://www.tumblr.com/quietlamp/7654321/low-tide", "Low tide | Tumblr")?.url, "https://www.tumblr.com/quietlamp/7654321")
    XCTAssertEqual(place("tumblr", "https://quietlamp.tumblr.com/post/7654321/low-tide", "Low tide")?.url, "https://www.tumblr.com/quietlamp/7654321")
    XCTAssertEqual(place("tumblr", "https://www.tumblr.com/quietlamp", "Quiet Lamp | Tumblr")?.kind, "Blog")
    XCTAssertNil(place("tumblr", "https://www.tumblr.com/dashboard", "Dashboard | Tumblr"))
    let film = place("letterboxd", "https://letterboxd.com/film/the-tide-keeper/reviews/", "The Tide Keeper (2024) directed by Ana Mar • Letterboxd")
    XCTAssertEqual(film?.name, "The Tide Keeper (2024)")
    XCTAssertEqual(film?.url, "https://letterboxd.com/film/the-tide-keeper/")
    XCTAssertEqual(place("letterboxd", "https://letterboxd.com/quietlamp/list/sea-films/", "Sea films, a list of films by Quiet Lamp • Letterboxd")?.name,
                   "Sea films")
    XCTAssertEqual(place("quora", "https://www.quora.com/Why-is-the-sea-salty/answer/Quiet-Lamp", "Why is the sea salty? - Quora")?.url,
                   "https://www.quora.com/Why-is-the-sea-salty")
    XCTAssertNil(place("quora", "https://www.quora.com/notifications", "Notifications - Quora"))
  }

  func testMediaMoneyAndReadingPlaces() {
    let plex = place("plex", "https://app.plex.tv/desktop/#!/server/abc123/details?key=%2Flibrary%2Fmetadata%2F4567&context=home", "▶ The Tide Keeper")
    XCTAssertEqual(plex?.name, "The Tide Keeper")
    XCTAssertEqual(plex?.url, "https://app.plex.tv/desktop/#!/server/abc123/details?key=/library/metadata/4567")
    XCTAssertEqual(place("vimeo", "https://vimeo.com/76979871", "Low Tide on Vimeo")?.name, "Low Tide")
    XCTAssertNil(place("vimeo", "https://vimeo.com/settings", "Settings on Vimeo"))
    XCTAssertEqual(place("vimeo", "https://vimeo.com/123456789/abcdef1234?share=copy", "Demo on Vimeo")?.url,
                   "https://vimeo.com/123456789/abcdef1234", "an unlisted video keeps its privacy hash")
    let album = place("bandcamp", "https://zephyrsound.bandcamp.com/album/tides?from=search", "Tides | Zephyr Sound")
    XCTAssertEqual(album?.name, "Tides")
    XCTAssertEqual(album?.detail, "Zephyr Sound")
    XCTAssertEqual(place("bandcamp", "https://zephyrsound.bandcamp.com/", "Music | Zephyr Sound")?.name, "Zephyr Sound")
    XCTAssertEqual(place("google photos", "https://photos.google.com/u/1/album/AF1QipXYZ", "Beach weekend - Google Photos")?.url,
                   "https://photos.google.com/u/1/album/AF1QipXYZ", "the album keeps its account")
    XCTAssertNil(place("google photos", "https://photos.google.com/", "Photos - Google Photos"))
    XCTAssertEqual(place("robinhood", "https://robinhood.com/us/en/stocks/HOOD/", "Robinhood Markets: HOOD Stock Price | Robinhood")?.url,
                   "https://robinhood.com/stocks/HOOD")
    XCTAssertEqual(place("robinhood", "https://robinhood.com/crypto/BTC", "Bitcoin | Robinhood")?.kind, "Crypto")
    XCTAssertNil(place("revolut", "https://app.revolut.com/home", "Revolut"), "no places")
    XCTAssertEqual(place("tradingview", "https://www.tradingview.com/symbols/NASDAQ-AAPL/", "AAPL Stock Price — TradingView")?.name, "NASDAQ:AAPL")
    XCTAssertEqual(place("polymarket", "https://polymarket.com/event/fed-decision-in-october/will-rates-fall", "Fed decision in October? | Polymarket")?.url,
                   "https://polymarket.com/event/fed-decision-in-october")
    let book = place("goodreads", "https://www.goodreads.com/book/show/12345.The_Tide_Keeper", "The Tide Keeper by Ana Mar | Goodreads")
    XCTAssertEqual(book?.name, "The Tide Keeper")
    XCTAssertEqual(book?.detail, "Ana Mar")
    XCTAssertEqual(place("goodreads", "https://www.goodreads.com/author/show/678.Ana_Mar", "Ana Mar (Author of The Tide Keeper) | Goodreads")?.name, "Ana Mar")
    XCTAssertNil(place("goodreads", "https://www.goodreads.com/review/list/1", "My books | Goodreads"))
    XCTAssertEqual(place("zotero", "https://www.zotero.org/quietlamp/collections/ABCD1234/items/EFGH5678", "Tides | Zotero")?.url,
                   "https://www.zotero.org/quietlamp/collections/ABCD1234")
    XCTAssertEqual(place("zotero", "https://www.zotero.org/groups/11/atom-probe_tomography/items", "Atom probe tomography | Zotero")?.kind, "Group")
  }

  func testTheirSearches() {
    XCTAssertEqual(AppScopes.scope(for: "goodreads").search, "https://www.goodreads.com/search?q=[searchTerms]")
    XCTAssertEqual(AppScopes.scope(for: "letterboxd").search, "https://letterboxd.com/search/[searchTerms]/")
    XCTAssertEqual(AppScopes.scope(for: "tumblr").search, "https://www.tumblr.com/search/[searchTerms]")
    // A site also in the shipped Site Search list searches the same way from either.
    for (app, keyword) in [("vimeo", "vimeo"), ("kaggle", "kaggle"), ("bandcamp", "bandcamp"), ("quora", "quora"), ("goodreads", "goodreads"),
                           ("letterboxd", "letterboxd")] {
      XCTAssertEqual(AppScopes.scope(for: app).search, SiteSearch.match(keyword, custom: [:])?.engine.searchURLTemplate, app)
    }
  }
}
