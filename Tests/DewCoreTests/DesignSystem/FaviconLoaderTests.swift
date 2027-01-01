import AppKit
import CryptoKit
import XCTest
@testable import DewCore

/// The network for `FaviconLoader` in these tests: every request is answered by `StubNetwork.respond`.
final class StubNetwork: URLProtocol {
  enum Answer {
    case image(Data, status: Int = 200)
    case page(status: Int)
    case fail(URLError.Code)
    /// The image once the test opens `gate` (a slow network).
    case held(Data, Gate)
  }

  /// Holds a `held` answer on the loading thread until the test opens it.
  final class Gate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func open() { semaphore.signal() }
    /// On the loading thread; 10 s at most, so a test that fails before opening it frees the thread.
    fileprivate func pass() { _ = semaphore.wait(timeout: .now() + 10) }
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var answer: (URL) -> Answer = { _ in .fail(.notConnectedToInternet) }
  nonisolated(unsafe) private static var requests: [URL] = []

  static func reset(_ answer: @escaping (URL) -> Answer) {
    lock.withLock {
      self.answer = answer
      requests = []
    }
  }

  static var requestCount: Int { lock.withLock { requests.count } }

  static func session() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [StubNetwork.self]
    return URLSession(configuration: config)
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let url = request.url!
    let answer = Self.lock.withLock {
      Self.requests.append(url)
      return Self.answer(url)
    }
    switch answer {
    case .image(let data, let status):
      client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    case .page(let status):
      client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data("<html>not found</html>".utf8))
      client?.urlProtocolDidFinishLoading(self)
    case .fail(let code):
      client?.urlProtocol(self, didFailWithError: URLError(code))
    case .held(let data, let gate):
      gate.pass()   // on the loading thread; these tests make one request at a time
      client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

@MainActor
final class FaviconLoaderTests: XCTestCase {
  private var directory: URL!
  /// Kept for the length of a test (in the app the loader is the process-wide `shared` one).
  private var loaders: [FaviconLoader] = []
  private let favicon = URL(string: "https://app.example.com/favicon.png")!

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent("FaviconLoaderTests-\(UUID().uuidString)", isDirectory: true)
    StubNetwork.reset { _ in .fail(.notConnectedToInternet) }
  }

  override func tearDown() async throws {
    // A test can end with a lookup still on its way (a row asked again just before it ended): its request would reach
    // the stub network after the next test reset it, counted as that test's.
    try await lookupsEnded(loaders)
    try? FileManager.default.removeItem(at: directory)
    loaders = []
  }

  /// A loader as at launch: the profile's disk cache, the stub network, fast retries.
  private func makeLoader(retries: Int = 5) -> FaviconLoader {
    let loader = FaviconLoader(session: StubNetwork.session())
    loader.useDiskCache(at: directory)
    loader.retryDelays = Array(repeating: .milliseconds(2), count: retries)
    loaders.append(loader)
    return loader
  }

  private func waitUntil(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      if Date() > deadline { XCTFail("timed out: \(what)"); return }
      try await Task.sleep(for: .milliseconds(2))
    }
  }

  /// Once every lookup the loaders started has ended, whatever it asked for (not after a fixed time: a loaded Mac ends
  /// them late), so one a bug sends to a server is counted too. A load starts on the main actor when it's asked for, and
  /// a finished try that goes on to the network starts it as it finishes: none is left out.
  private func lookupsEnded(_ loaders: [FaviconLoader]) async throws {
    try await waitUntil("every lookup came back") { loaders.allSatisfy { $0.loadsFinished == $0.loadsStarted } }
  }

  private var store: FaviconStore { FaviconStore(directory: directory) }
  private var storedFile: URL { store.fileURL(for: favicon) }
  private func dataURL(_ png: Data) -> URL { URL(string: "data:image/png;base64,\(png.base64EncodedString())")! }

  func testDataURLIconsNeedNoNetwork() async throws {
    let entry = makeLoader().entry(for: dataURL(FaviconTestImages.png(width: 32, height: 32)))
    try await waitUntil("image") { entry.image != nil }
    XCTAssertFalse(entry.failed)
    XCTAssertEqual(StubNetwork.requestCount, 0)
  }

  func testEngineIconShowsAtTheNextLaunchWithoutTheNetwork() async throws {
    makeLoader().store(FaviconTestImages.image(red: 0, green: 0.5, blue: 1), for: favicon)
    try await waitUntil("written") { FileManager.default.fileExists(atPath: storedFile.path) }

    let entry = makeLoader().entry(for: favicon)   // the next launch, offline
    try await waitUntil("image") { entry.image != nil }
    XCTAssertLessThan(try XCTUnwrap(FaviconTestImages.red(of: try XCTUnwrap(entry.image))), 30, "the stored blue icon")
    XCTAssertEqual(StubNetwork.requestCount, 0, "from the disk cache")
  }

  func testEngineDataURLsAreNotKept() async throws {
    let loader = makeLoader()
    for n in 0..<5 {   // Slack's badge: a new data: URL for every unread count
      loader.store(FaviconTestImages.image(), for: dataURL(FaviconTestImages.png(width: 16 + n, height: 16)))
    }
    XCTAssertEqual(loader.memorySummary.entries, 0, "no entries pushed out of the 500 for them")
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
  }

  func testIconsAskedForWithoutPersistStayOffDisk() async throws {
    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 16, height: 16)) }
    let loader = makeLoader()
    let entry = loader.entry(for: favicon)   // persist defaults to false (a private page, or a caller that can't tell)
    try await waitUntil("image") { entry.image != nil }
    // Whether it's written is settled with the image (the write itself comes later, off the main actor).
    XCTAssertFalse(entry.onDisk)
    XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))

    // The same icon asked for by a page that isn't private: written then.
    _ = loader.entry(for: favicon, persist: true)
    try await waitUntil("written") { FileManager.default.fileExists(atPath: storedFile.path) }
  }

  /// Account switch: an icon still loading for the last account's data isn't saved into the next account's folder
  /// (nor shown from its cache).
  func testAnIconStillLoadingForTheLastAccountIsntSavedForTheNext() async throws {
    let gate = StubNetwork.Gate()
    StubNetwork.reset { _ in .held(FaviconTestImages.png(width: 32, height: 32), gate) }
    let loader = makeLoader()
    let first = loader.entry(for: favicon, persist: true)   // the last account's page asks
    try await waitUntil("requested") { StubNetwork.requestCount == 1 }
    loader.forgetAll()
    let next = directory.appendingPathComponent("next-account", isDirectory: true)
    loader.useDiskCache(at: next)
    gate.open()   // its icon arrives after the switch
    try await waitUntil("the last account's load came back") { loader.loadsFinished == 1 }
    XCTAssertNil(first.image, "the forgotten entry gets nothing")
    XCTAssertFalse(first.onDisk, "nor a save")
    XCTAssertFalse(FileManager.default.fileExists(atPath: FaviconStore(directory: next).fileURL(for: favicon).path),
                   "nothing written into the next account's icons")
    XCTAssertFalse(FileManager.default.fileExists(atPath: storedFile.path), "nor into the last one's")
    XCTAssertEqual(loader.memorySummary.entries, 0)
    // The next account's own page asking for it: loaded and kept in its folder.
    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 32, height: 32)) }
    let own = loader.entry(for: favicon, persist: true)
    try await waitUntil("image") { own.image != nil }
    try await waitUntil("written for the next account") {
      FileManager.default.fileExists(atPath: FaviconStore(directory: next).fileURL(for: favicon).path)
    }
  }

  func testNetworkIconsAreKeptOnDisk() async throws {
    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 64, height: 64)) }
    let entry = makeLoader().entry(for: favicon, persist: true)
    try await waitUntil("image") { entry.image != nil }
    try await waitUntil("written") { FileManager.default.fileExists(atPath: storedFile.path) }

    StubNetwork.reset { _ in .fail(.notConnectedToInternet) }
    let next = makeLoader().entry(for: favicon)
    try await waitUntil("image at the next launch") { next.image != nil }
    XCTAssertEqual(StubNetwork.requestCount, 0)
  }

  func testTheEngineIconWinsOverASlowerDownload() async throws {
    let gate = StubNetwork.Gate()
    StubNetwork.reset { _ in .held(FaviconTestImages.png(width: 32, height: 32, red: 1, green: 0, blue: 0), gate) }
    let loader = makeLoader()
    let entry = loader.entry(for: favicon, persist: true)   // a red icon on its way
    try await waitUntil("requested") { StubNetwork.requestCount == 1 }
    loader.store(FaviconTestImages.image(red: 0, green: 0, blue: 1), for: favicon)   // the page loads: its blue icon
    gate.open()   // then the download arrives
    try await waitUntil("the download came back") { loader.loadsFinished == 1 }
    try await waitUntil("written") { store.load(favicon) != nil }
    XCTAssertLessThan(try XCTUnwrap(entry.image.flatMap(FaviconTestImages.red(of:))), 30, "the engine's icon on screen")
    XCTAssertLessThan(try XCTUnwrap(store.load(favicon).flatMap { FaviconTestImages.red(of: $0.image) }), 30, "…and on disk")
  }

  func testOfflineAtLaunchIsRetried() async throws {
    var failures = 2
    StubNetwork.reset { _ in
      // Called on the URL loading thread, one request at a time here (each retry waits for the previous failure).
      if failures > 0 { failures -= 1; return .fail(.notConnectedToInternet) }
      return .image(FaviconTestImages.png(width: 32, height: 32))
    }
    let entry = makeLoader().entry(for: favicon)
    try await waitUntil("failed (the fallback shows meanwhile)") { entry.failed }
    try await waitUntil("image after retries") { entry.image != nil }
    XCTAssertFalse(entry.failed)
    XCTAssertEqual(StubNetwork.requestCount, 3)
  }

  func testMissingIconIsNotRetried() async throws {
    StubNetwork.reset { _ in .page(status: 404) }
    let entry = makeLoader().entry(for: favicon)
    try await waitUntil("failed") { entry.failed && !entry.loading }
    XCTAssertNil(entry.retry, "no retry on its way")
    XCTAssertEqual(StubNetwork.requestCount, 1)
    XCTAssertNil(entry.image)
  }

  /// Google's fallback service answers a site it has no icon for with 404 and a globe: no icon, final (no retries; the
  /// row shows the Dew mark). Its 200 is an icon, and so is a site's own image whatever its status.
  func testGooglesUnknownSiteGlobeIsNoIcon() async throws {
    let google = try XCTUnwrap(FaviconLoader.faviconURL(forSite: URL(string: "https://wiki.intranet.example/")!))
    for (url, status, shows) in [(google, 404, false), (google, 200, true), (favicon, 404, true)] {
      StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 32, height: 32), status: status) }
      switch await FaviconLoader.fetch(url, store: nil, session: StubNetwork.session()) {
      case .image: XCTAssertTrue(shows, "\(url) \(status)")
      case .unknownToGoogle: XCTAssertFalse(shows, "\(url) \(status)")
      case .rememberedMiss, .answeredWithoutIcon: XCTFail("\(url) \(status): nothing remembers misses here")
      case .failed(let retry): XCTFail("\(url) \(status): \(retry)")
      }
    }
  }

  /// A globe Google's service gave before it stopped counting, kept on disk under its URL, isn't shown.
  func testAGoogleGlobeKeptBeforeIsNotShown() async throws {
    let google = try XCTUnwrap(FaviconLoader.faviconURL(forSite: URL(string: "https://wiki.intranet.example/")!))
    let digest = SHA256.hash(data: Data(google.absoluteString.utf8)).map { String(format: "%02x", $0) }.joined()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try FaviconTestImages.png(width: 32, height: 32).write(to: directory.appendingPathComponent("\(digest).png"))
    guard case .failed = await FaviconLoader.fetch(google, store: store, session: nil) else { return XCTFail("the old globe was shown") }
  }

  /// A row's icon is "loading" until its sources have answered, never the Dew mark meanwhile; once none has an icon it's
  /// "none" (the mark). Dew's own pages are "none" at once.
  func testARowShowsTheMarkOnlyOnceItsIconIsKnownMissing() async throws {
    StubNetwork.reset { _ in .page(status: 404) }
    let loader = makeLoader()
    let page = URL(string: "https://app.example.com/inbox")!
    func icon() -> FaviconLoader.RowIcon { loader.rowIcon(engineImage: nil, faviconURL: favicon, pageURL: page, isPrivate: false) }
    XCTAssertEqual(icon(), .loading)
    try await waitUntil("its favicon and Google's both answered 404") { icon() == .none }
    XCTAssertEqual(StubNetwork.requestCount, 2)
    XCTAssertEqual(loader.rowIcon(engineImage: nil, faviconURL: nil, pageURL: BrowserTab.newPageURL, isPrivate: false), .none)
  }

  /// A favorite whose page never gave an icon (Set Up adds them unloaded): its site's own `/favicon.ico` when it's big
  /// enough for the 18 pt tile, else Set Up's bundled icon, else Google's service (which has only its "G" for Gmail),
  /// else the small own icon. While its page first loads, only what's on this Mac. The server's answer with no icon is
  /// remembered for a week (the next launch asks nothing); a failed connection isn't. Colors tell the sources apart: own blue (red 0), bundled
  /// red 128, Google's red 255.
  func testAFavoriteWithoutAnIconAsksItsSiteThenSetUpsIconThenGoogle() async throws {
    enum Source: String { case own, bundled, google }
    struct Row { let name: String; let own: StubNetwork.Answer; let bundled: Bool; let google: StubNetwork.Answer
      let shows: Source; let requests: Int
      /// Its page is first loading (`preferOffline`).
      var firstLoad = false
      /// Its own icon is on this Mac already.
      var stored = false
      /// Then the next launch: shows the same, asking nothing.
      var relaunch = false
      /// Its miss isn't remembered: the next launch asks again.
      var forgotten = false }
    let googleG = StubNetwork.Answer.image(FaviconTestImages.png(width: 64, height: 64, red: 1))
    let rows = [
      Row(name: "Gmail: its own 32 px icon", own: .image(FaviconTestImages.png(width: 32, height: 32, red: 0)), bundled: true,
          google: googleG, shows: .own, requests: 1),
      Row(name: "Calendar: its /favicon.ico is a page", own: .page(status: 200), bundled: true, google: googleG,
          shows: .bundled, requests: 1),
      Row(name: "a 16 px own icon is too small", own: .image(FaviconTestImages.png(width: 16, height: 16, red: 0)), bundled: true,
          google: googleG, shows: .bundled, requests: 1),
      Row(name: "no own icon, none bundled", own: .page(status: 404), bundled: false, google: googleG, shows: .google, requests: 2),
      Row(name: "Google has none: the small own icon", own: .image(FaviconTestImages.png(width: 16, height: 16, red: 0)),
          bundled: false, google: .image(FaviconTestImages.png(width: 16, height: 16), status: 404), shows: .own, requests: 2),
      Row(name: "first load, nothing on this Mac: Set Up's icon, nothing asked", own: .image(FaviconTestImages.png(width: 32, height: 32, red: 0)),
          bundled: true, google: googleG, shows: .bundled, requests: 0, firstLoad: true),
      Row(name: "first load, its own icon on this Mac", own: .page(status: 404), bundled: true, google: googleG, shows: .own,
          requests: 0, firstLoad: true, stored: true),
      Row(name: "Calendar at the next launch: its miss remembered", own: .page(status: 200), bundled: true, google: googleG,
          shows: .bundled, requests: 1, relaunch: true),
      Row(name: "a captive Wi-Fi's certificate: not remembered", own: .fail(.serverCertificateUntrusted), bundled: true,
          google: googleG, shows: .bundled, requests: 1, forgotten: true),
    ]
    for (n, row) in rows.enumerated() {
      let answer: (URL) -> StubNetwork.Answer = { $0.path == "/favicon.ico" ? row.own : row.google }
      StubNetwork.reset(answer)
      let page = URL(string: "https://app\(n).example.com/mail/u/0/")!
      let ownURL = URL(string: "https://app\(n).example.com/favicon.ico")!
      if row.stored { store.save(FaviconTestImages.image(red: 0, green: 0.4, blue: 1), for: ownURL) }
      let bundled = FaviconTestImages.image(width: 64, height: 64, red: 0.5)
      func shown(by loader: FaviconLoader, _ what: String) async throws -> Source {
        loader.bundledIcon = { _ in row.bundled ? bundled : nil }
        func icon() -> FaviconLoader.RowIcon {
          loader.rowIcon(engineImage: nil, faviconURL: nil, pageURL: page, isPrivate: false, preferOffline: row.firstLoad, favorite: true)
        }
        try await waitUntil(what) { icon() != .loading }
        let red = try XCTUnwrap(FaviconTestImages.red(of: try XCTUnwrap(icon().image, what)), what)
        return red < 40 ? .own : red < 200 ? .bundled : .google
      }
      let first = try await shown(by: makeLoader(), row.name)
      XCTAssertEqual(first, row.shows, row.name)
      XCTAssertEqual(StubNetwork.requestCount, row.requests, row.name)
      if row.forgotten {
        let loader = try XCTUnwrap(loaders.last)
        XCTAssertGreaterThanOrEqual(loader.loadsFinished, 1, row.name)   // shown after its own icon's load finished
        XCTAssertEqual(loader.missesRemembered, 0, row.name)
      }
      guard row.relaunch else { continue }
      try await waitUntil("\(row.name): its miss written") { store.knownMissing(ownURL) }
      XCTAssertFalse(store.knownMissing(ownURL, now: Date().addingTimeInterval(8 * 86_400)), "\(row.name): asked again after a week")
      StubNetwork.reset(answer)
      let relaunched = try await shown(by: makeLoader(), "\(row.name), relaunched")
      XCTAssertEqual(relaunched, row.shows, "\(row.name), relaunched")
      XCTAssertEqual(StubNetwork.requestCount, 0, "\(row.name), relaunched: nothing asked")
    }
  }

  func testDeadSitesAndServerErrorsGetTwoMoreTries() async throws {
    for answer in [StubNetwork.Answer.fail(.cannotFindHost), .page(status: 503)] {
      StubNetwork.reset { _ in answer }
      let entry = makeLoader(retries: 5).entry(for: favicon)
      try await waitUntil("three tries") { StubNetwork.requestCount == 3 && !entry.loading }
      XCTAssertNil(entry.retry, "no fourth on its way: \(answer)")
      XCTAssertEqual(StubNetwork.requestCount, 3, "not the whole ladder: \(answer)")
      XCTAssertTrue(entry.failed)
    }
  }

  func testRetriedWhenTheNetworkChangesAfterTheLastRetry() async throws {
    let loader = makeLoader(retries: 1)
    let entry = loader.entry(for: favicon)
    try await waitUntil("both tries failed") { StubNetwork.requestCount == 2 && entry.failed && !entry.loading }
    XCTAssertNil(entry.retry, "no more timed retries")
    XCTAssertEqual(StubNetwork.requestCount, 2)

    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 32, height: 32)) }
    loader.networkDidChange()
    try await waitUntil("image") { entry.image != nil }
    XCTAssertFalse(entry.failed)
  }

  func testAFinalFailureEndsTheRetries() async throws {
    var offline = true
    StubNetwork.reset { _ in
      defer { offline = false }
      return offline ? .fail(.notConnectedToInternet) : .page(status: 404)
    }
    let loader = makeLoader()
    let entry = loader.entry(for: favicon)
    try await waitUntil("offline, then a 404") { StubNetwork.requestCount == 2 && entry.failed && !entry.loading }
    XCTAssertNil(entry.retry)
    loader.networkDidChange()
    XCTAssertFalse(entry.loading, "a missing icon isn't asked for again when the network changes")
    XCTAssertEqual(StubNetwork.requestCount, 2)
  }

  func testDiskIconsAreNotDownloadedAgain() async throws {
    store.save(FaviconTestImages.image(), for: favicon)
    store.touch(favicon, now: Date().addingTimeInterval(-60 * 86_400))
    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 32, height: 32)) }
    let entry = makeLoader().entry(for: favicon, persist: true)
    try await waitUntil("image") { entry.image != nil }
    XCTAssertFalse(entry.loading)
    XCTAssertNil(entry.retry, "nothing more on its way")
    XCTAssertEqual(StubNetwork.requestCount, 0, "an old icon too: the engine stores it again when its page loads")
  }

  /// A sidebar page's icon stays in memory whatever else comes in (an unloaded pinned page's row draws it at every
  /// visit to its workspace: let go of, the row showed the placeholder until the disk read came back); past 500
  /// others, the one looked up longest ago goes, at the end of the turn that went past. Once its page is gone, it goes
  /// like any other.
  func testASidebarPagesIconStaysWhileItsPageIsThere() throws {
    let loader = makeLoader()
    var trims: [@MainActor @Sendable () -> Void] = []
    loader.scheduleTrim = { trims.append($0) }
    /// Looks up `urls` in one turn, then ends it (the trim queued in it runs).
    func lookUp(_ urls: ArraySlice<URL>, beforeTheTurnEnds: () -> Void = {}) {
      for url in urls { _ = loader.offlineEntry(for: url) }
      beforeTheTurnEnds()
      let due = trims
      trims = []
      for trim in due { trim() }
    }
    let page = BrowserTab(url: URL(string: "https://example.com/inbox"))
    page.faviconURL = favicon
    var pages = [page]
    loader.keptPages = { pages }
    loader.store(FaviconTestImages.image(red: 0, green: 0, blue: 1), for: favicon)   // its page loaded once
    let shown = loader.entry(for: favicon)
    // Other icons looked up since (files that don't exist: nothing goes to the network).
    let others = (0..<2_000).map { directory.appendingPathComponent("other-\($0).png") }
    let recent = loader.offlineEntry(for: others[0])
    lookUp(others[1..<400])
    XCTAssertTrue(loader.offlineEntry(for: others[0]) === recent)   // looked up again
    lookUp(others[400..<800])
    XCTAssertTrue(loader.offlineEntry(for: others[0]) === recent, "800 made since, 400 since it was looked up: kept")
    lookUp(others[800..<1_400]) {
      XCTAssertGreaterThan(loader.memorySummary.entries, 501, "trimmed after the turn, not inside the lookup")
    }
    XCTAssertFalse(loader.offlineEntry(for: others[0]) === recent, "600 looked up since: let go of")
    XCTAssertTrue(loader.entry(for: favicon) === shown, "1,400 others since: the sidebar's stays")
    XCTAssertNotNil(shown.image)
    XCTAssertLessThanOrEqual(loader.memorySummary.entries, 501, "500 others at most, besides it")

    pages = []   // its page closed
    lookUp(others[1_400...])
    XCTAssertFalse(loader.offlineEntry(for: favicon) === shown, "its page gone: let go of")
    XCTAssertEqual(StubNetwork.requestCount, 0)
  }

  /// Every address a page's row looks up (`rowIcon`: its favicon, a favorite's site's own icon, Google's for its site,
  /// online or not) is one `rowIconURLs` names, so the sidebar's icons are all kept (above): one it missed would be let
  /// go of while still drawn.
  func testTheKeptAddressesAreEveryAddressARowLooksUp() async throws {
    let loader = makeLoader(retries: 0)
    loader.bundledIcon = { _ in nil }
    let library = BrowserLibrary()
    let favorite = BrowserTab(url: URL(string: "https://mail.example.com/inbox"))
    library.insertFavorite(favorite, in: .shared)
    let favoriteWithIcon = BrowserTab(url: URL(string: "https://calendar.example.com/"))
    favoriteWithIcon.faviconURL = URL(string: "https://calendar.example.com/icon.png")
    library.insertFavorite(favoriteWithIcon, in: .shared)
    let pageWithIcon = BrowserTab(url: URL(string: "https://news.example.com/today"))
    pageWithIcon.faviconURL = URL(string: "https://news.example.com/favicon.png")
    let pages = [favorite, favoriteWithIcon, pageWithIcon, BrowserTab(url: URL(string: "https://docs.example.com/a"))]
    XCTAssertTrue(favorite.isFavorite && favoriteWithIcon.isFavorite)
    // Each row asked again once its last lookups failed (the stub network is offline), down to the last fallback.
    for _ in 0..<3 {
      for page in pages {
        for offline in [false, true] {
          _ = loader.rowIcon(engineImage: nil, faviconURL: page.faviconURL, pageURL: page.url, isPrivate: false,
                             preferOffline: offline, favorite: page.isFavorite)
        }
      }
      try await lookupsEnded([loader])
    }
    let named = Set(pages.flatMap(FaviconLoader.rowIconURLs(of:)))
    XCTAssertGreaterThanOrEqual(loader.entryURLs.count, 6, "the fallbacks were reached")
    XCTAssertEqual(loader.entryURLs.subtracting(named), [], "looked up by a row, but not kept")
  }

  func testPrivateRowsAskNoServer() async throws {
    // A private page's row: the engine's image (Chromium fetched it in the page's own off-the-record profile), else an
    // icon already on this Mac, else nothing (the row's fallback). Never the app's network, nor Google's service.
    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 32, height: 32)) }
    let loader = makeLoader()
    let page = URL(string: "https://secret.example/clinic")!
    let missing = URL(string: "https://secret.example/favicon.ico")!
    XCTAssertNil(loader.rowImage(engineImage: nil, faviconURL: missing, pageURL: page, isPrivate: true))
    XCTAssertNil(loader.rowImage(engineImage: nil, faviconURL: nil, pageURL: page, isPrivate: true))
    let engineImage = FaviconTestImages.image()
    XCTAssertTrue(loader.rowImage(engineImage: engineImage, faviconURL: missing, pageURL: page, isPrivate: true) === engineImage)
    store.save(FaviconTestImages.image(red: 0, green: 0, blue: 1), for: favicon)
    _ = loader.rowImage(engineImage: nil, faviconURL: favicon, pageURL: page, isPrivate: true)
    try await waitUntil("the icon on disk") { loader.rowImage(engineImage: nil, faviconURL: favicon, pageURL: page, isPrivate: true) != nil }
    try await lookupsEnded([loader])
    XCTAssertNil(loader.rowImage(engineImage: nil, faviconURL: missing, pageURL: page, isPrivate: true), "not fetched meanwhile")
    XCTAssertEqual(StubNetwork.requestCount, 0, "nothing asked of the network")

    // A normal page with the same icon URL loads it as before.
    let entry = loader.entry(for: missing, persist: true)
    try await waitUntil("loaded for a normal page") { entry.image != nil }
    XCTAssertEqual(StubNetwork.requestCount, 1)
    XCTAssertNotNil(loader.rowImage(engineImage: nil, faviconURL: missing, pageURL: page, isPrivate: true), "then shown, from memory")
  }

  func testArchivedIncognitoPagesIconsStayOffline() async throws {
    // An incognito workspace archived (and the app relaunched: its pages have no favicon URL any more).
    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 32, height: 32)) }
    let library = Fixture.library()
    let incognito = Fixture.workspace("Incognito", in: library)
    incognito.isPrivate = true
    let secret = Fixture.tab("https://clinic.example/booking", in: incognito)
    let normal = Fixture.workspace("Home", in: library)
    let page = Fixture.tab("https://news.example/", in: normal)
    WorkspaceArchivalUseCase.archive(incognito, in: library)
    XCTAssertFalse(library.allTabs.contains(secret))
    let pages = library.allTabsIncludingArchived
    XCTAssertTrue(pages.contains(secret), "lookups see archived pages")

    // Its card's rows name no site to Google; their icons come only from this Mac.
    let row = TabSummary(workspaceID: incognito.id, url: secret.url, isPrivate: secret.isPrivatePage)
    XCTAssertEqual(row.rowIcon, .symbol(DewMark.symbol))
    XCTAssertEqual(TabSummary(url: page.url).rowIcon, .favicon(page: try XCTUnwrap(page.url), fallback: DewMark.symbol), "normal pages as before")

    // Whatever asks for its site's icon from Google, or its favicon, gets it offline only.
    let site = try XCTUnwrap(secret.url)
    for url in [FaviconURL.forPage(site), FaviconLoader.faviconURL(forSite: site)].compactMap({ $0 }) {
      XCTAssertTrue(FaviconLoader.isPrivateIcon(url, among: pages, isPrivate: \.isPrivatePage))
    }
    secret.faviconURL = favicon
    XCTAssertTrue(FaviconLoader.isPrivateIcon(favicon, among: pages, isPrivate: \.isPrivatePage))
    XCTAssertFalse(FaviconLoader.isPrivateIcon(try XCTUnwrap(FaviconURL.forPage(try XCTUnwrap(page.url))), among: pages,
                                               isPrivate: \.isPrivatePage))
    let loader = makeLoader()
    let missing = await loader.offlineImage(for: favicon, among: pages)
    XCTAssertNil(missing, "not on this Mac: none")
    let engineImage = FaviconTestImages.image()
    secret.liveState.faviconImage = engineImage
    let fromMemory = await loader.offlineImage(for: favicon, among: pages)
    XCTAssertTrue(fromMemory === engineImage, "the engine's image, kept in memory")
    XCTAssertEqual(StubNetwork.requestCount, 0)
  }

  func testThePrivateIconsOfCommandViewsAreNeverFetched() async throws {
    // Rename (or any command view) shows a private page's icon before the engine gave its image, without asking for it
    // offline: the app's loader misses offline, and the cache's own fallback must not fetch it either.
    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 32, height: 32)) }
    let library = Fixture.library()
    let incognito = Fixture.workspace("Incognito", in: library)
    incognito.isPrivate = true
    let secret = Fixture.tab("https://clinic.example/booking", in: incognito)
    secret.faviconURL = URL(string: "https://clinic.example/favicon.ico")
    let page = Fixture.tab("https://news.example/", in: Fixture.workspace("Home", in: library))
    page.faviconURL = URL(string: "https://news.example/favicon.ico")
    @MainActor final class Asked { var urls: [URL] = [] }
    let asked = Asked()
    let cache = CommandImageCache { url in asked.urls.append(url); return nil }   // the app's loader, missing
    cache.fallbackSession = StubNetwork.session()
    cache.offlineLoader = { _ in nil }
    cache.isOfflineOnly = { FaviconLoader.isPrivateIcon($0, among: library.allTabsIncludingArchived, isPrivate: \.isPrivatePage) }

    let privateURLs = [secret.faviconURL, FaviconURL.forPage(try XCTUnwrap(secret.url))].compactMap { $0 }
    for url in privateURLs {
      XCTAssertNil(cache.image(for: url))
      XCTAssertNil(cache.accentColor(for: url))
    }
    try await Task.sleep(for: .milliseconds(150))
    for url in privateURLs { XCTAssertNil(cache.image(for: url)) }
    XCTAssertEqual(StubNetwork.requestCount, 0, "no network request for a private page's icon")
    XCTAssertEqual(asked.urls, [], "nor the app's loader (offline lookups only)")

    // A normal page's icon: the loader, then the fallback, as before.
    let normal = try XCTUnwrap(page.faviconURL)
    _ = cache.image(for: normal)
    try await waitUntil("fetched") { cache.image(for: normal) != nil }
    XCTAssertEqual(asked.urls, [normal])
    XCTAssertEqual(StubNetwork.requestCount, 1)
  }

  /// Lazy Search's and the command bar's cache: Google's "unknown site" 404 is found nothing, for good: a draw after the
  /// retry interval asks no server again (an offline miss still is: `testACommandIconThatFoundNothingIsAskedForAgainLater`).
  func testACommandIconGoogleHasNoneForIsNotAskedForAgain() async throws {
    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 32, height: 32), status: 404) }
    let loader = makeLoader()
    loader.otherCachesSession = StubNetwork.session()
    @MainActor final class Asks { var count = 0 }
    let asks = Asks()
    let cache = CommandImageCache { url in
      asks.count += 1
      return await loader.image(for: url)
    }
    cache.fallbackSession = StubNetwork.session()
    var clock = Date(timeIntervalSinceReferenceDate: 0)
    cache.now = { clock }
    let google = try XCTUnwrap(FaviconLoader.faviconURL(forSite: URL(string: "https://wiki.intranet.example/")!))

    XCTAssertNil(cache.image(for: google))
    XCTAssertFalse(cache.foundNothing(for: google), "still looking: the placeholder, not the Dew mark")
    try await waitUntil("found nothing") { cache.foundNothing(for: google) }
    XCTAssertEqual(StubNetwork.requestCount, 1, "Google once, and not again on the cache's own session")

    clock = clock.addingTimeInterval(cache.failureRetryInterval)
    XCTAssertNil(cache.image(for: google))
    try await waitUntil("the loader asked again") { asks.count == 2 }
    let again = await loader.image(for: google)
    XCTAssertNil(again)
    XCTAssertEqual(StubNetwork.requestCount, 1, "a final miss: no new request")
    XCTAssertTrue(cache.foundNothing(for: google))

    // Only Google's 404 is kept: its 200 that isn't an image (or a canceled request) is asked for again.
    let other = try XCTUnwrap(FaviconLoader.faviconURL(forSite: URL(string: "https://docs.intranet.example/")!))
    StubNetwork.reset { _ in .page(status: 200) }
    _ = await loader.image(for: other)
    _ = await loader.image(for: other)
    XCTAssertEqual(StubNetwork.requestCount, 2, "not kept as a miss")
  }

  func testImageForOtherCachesReadsTheDiskAndDataURLs() async throws {
    let loader = makeLoader()
    store.save(FaviconTestImages.image(), for: favicon)
    let fromDisk = await loader.image(for: favicon)
    XCTAssertNotNil(fromDisk)
    let fromData = await loader.image(for: dataURL(FaviconTestImages.png(width: 16, height: 16)))
    XCTAssertNotNil(fromData)
    XCTAssertEqual(StubNetwork.requestCount, 0)
    XCTAssertEqual(loader.memorySummary.entries, 0, "kept by the caller, not here")
  }

  func testACommandIconThatFoundNothingIsAskedForAgainLater() async throws {
    // Offline at first (the loader finds nothing), then back online: the command bar's icon came back only after a
    // relaunch, since one miss marked it failed for good.
    @MainActor final class Network { var online = false; var asks = 0 }
    let network = Network()
    let cache = CommandImageCache { _ in
      network.asks += 1
      return network.online ? FaviconTestImages.image() : nil
    }
    cache.allowsNetwork = false
    var clock = Date(timeIntervalSinceReferenceDate: 0)
    cache.now = { clock }
    let url = try XCTUnwrap(URL(string: "https://news.example/favicon.ico"))

    XCTAssertNil(cache.image(for: url))
    try await waitUntil("the first try") { network.asks == 1 }
    try await Task.sleep(for: .milliseconds(50))
    network.online = true
    XCTAssertNil(cache.image(for: url), "a draw right after a miss doesn't ask again")
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertEqual(network.asks, 1)

    clock = clock.addingTimeInterval(cache.failureRetryInterval)
    _ = cache.image(for: url)
    try await waitUntil("asked again, found") { cache.image(for: url) != nil }
    XCTAssertEqual(network.asks, 2)
  }

  func testRowImagePreferOfflineAndLoopbackSkipNetwork() async throws {
    StubNetwork.reset { _ in .image(FaviconTestImages.png(width: 32, height: 32)) }
    let loader = makeLoader()
    let publicPage = URL(string: "https://example.org/article")!
    let missingIcon = URL(string: "https://example.org/favicon.ico")!
    let loopbackPage = URL(string: "http://127.0.0.1:8080/page")!

    // While a live browser is loading (preferOffline: true), never fire speculative URLSession fetches.
    XCTAssertNil(loader.rowImage(engineImage: nil, faviconURL: missingIcon, pageURL: publicPage, isPrivate: false, preferOffline: true))
    XCTAssertNil(loader.rowImage(engineImage: nil, faviconURL: nil, pageURL: publicPage, isPrivate: false, preferOffline: true))
    // Loopback and local names (typed, they're addresses: Go to's row) never query Google S2 even when preferOffline is
    // false: the name would go to Google, which can't reach the site anyway.
    for page in [loopbackPage, URL(string: "http://mars.local/")!, URL(string: "http://shop.test/")!,
                 URL(string: "http://grafana.corp.internal/d/1")!, URL(string: "http://api.localhost:3000/")!] {
      XCTAssertNil(loader.rowImage(engineImage: nil, faviconURL: nil, pageURL: page, isPrivate: false, preferOffline: false), "\(page)")
    }
    try await lookupsEnded([loader])
    XCTAssertEqual(StubNetwork.requestCount, 0, "no speculative network fetch while loading or for loopback hosts")

    // Disk-cached icons still resolve immediately under preferOffline: true without hitting the network.
    store.save(FaviconTestImages.image(red: 0, green: 0.8, blue: 0), for: favicon)
    _ = loader.rowImage(engineImage: nil, faviconURL: favicon, pageURL: publicPage, isPrivate: false, preferOffline: true)
    try await waitUntil("disk icon shown while loading") {
      loader.rowImage(engineImage: nil, faviconURL: favicon, pageURL: publicPage, isPrivate: false, preferOffline: true) != nil
    }
    XCTAssertEqual(StubNetwork.requestCount, 0)
  }
}
