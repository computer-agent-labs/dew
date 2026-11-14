import AppKit
import DewCore
import GRDB
import ImageIO

/// `--ui-scenario=setup` and `setupapps` (DevTools/SetupSnapshots.swift's `SetupSnapshots`, for the twin; each on a fresh
/// profile): every page of the setup in the card, in light and dark, named like the design mocks (`S2-import-light.png`
/// …): the Arc path from the browsers to the welcome card, and Pick your apps after a Chrome import. The import is the
/// app's own (`ImportSystem`), reading `TwinSetupFixtureHome` instead of the Mac's browsers. The theme stays Magic; the
/// Mac's appearance changes for each pair. The same code as today's; the fixture homes it needs live in E2E suites the
/// twin leaves out for now (CommandTrackSuites.swift), so their copies are here.
@MainActor
enum TwinSetupSnapshots {
  /// The fixture home and what the importer had before (put back by `undo`).
  private static var restore: (() -> Void)?

  /// A setup on a throwaway state folder, the app's importer reading `TwinSetupFixtureHome` (Arc and Chrome, with a
  /// scripted Keychain), nothing of the Mac touched.
  static func makeSystem(app: AppState) -> OnboardingSystem? {
    guard let commands = app.commandSystem, let importer = (NSApp.delegate as? AppDelegate)?.importer else { return nil }
    if restore == nil, let home = try? TwinSetupFixtureHome.make() {
      let locator = importer.locator, keys = importer.keyProvider
      importer.locator = BrowserImportLocator(homeDirectory: home)
      importer.keyProvider = TwinScriptedKeychain(answers: Array(repeating: TwinFixtureChromeHome.safeStoragePassword, count: 8))
      restore = {
        importer.locator = locator
        importer.keyProvider = keys
        try? FileManager.default.removeItem(at: home)
      }
    }
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dew-setup-snapshot-\(UUID().uuidString)")
    let system = OnboardingSystem(commands: commands, importer: importer, userDataDirectory: directory)
    system.attach(to: app)
    system.allowsDefaultBrowserChange = false
    system.allowsDockChange = false
    system.dock = NoDock()
    system.accountForSnapshots = ("Ada", DateComponents(calendar: .current, year: 2026, month: 10, day: 1).date)
    system.defaultBrowserForSnapshots = SetupImport.appURL(.arc, in: importer)
    system.refreshDefaultBrowser()
    return system
  }

  /// `browser` picked and counted.
  private static func pick(_ browser: ImportBrowser, in system: OnboardingSystem) async {
    await until { !system.sources.isEmpty }
    system.chooseSource(browser)
    await until { system.importFlow?.scanning == false && system.importFlow?.scan != nil }
  }

  /// The Arc path, from the browsers to the welcome card.
  static func run(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app) else { return }
      app.onboarding = system
      await pick(.arc, in: system)
      await shot("S2-import", window)
      await system.showWhatComesOver()
      await shot("S2b-import-what", window)
      system.bringItOver()
      await until(seconds: 30) { system.model.importStage == .done && system.importFlow?.stage != .importing }
      await shot("S2b-import-done", window)
      system.leaveImport()
      await shot("S4-look", window)
      await system.model.next()
      await shot("S5-personalize", window)
      await system.model.next()
      await shot("S6-default", window)
      system.model.advance()
      await shot("S7-welcome", window)
    }
  }

  /// Pick your apps after a Chrome import (no favorites to bring), four picked. Its own launch: the import is a
  /// fresh profile's first.
  static func runApps(app: AppState, window: NSWindow) async {
    await withMagic(app) {
      guard let system = makeSystem(app: app) else { return }
      app.onboarding = system
      await pick(.chrome, in: system)
      await system.showWhatComesOver()
      system.bringItOver()
      await until(seconds: 30) { system.model.importStage == .done && system.importFlow?.stage != .importing }
      system.leaveImport()
      for id in ["gmail", "google calendar", "slack", "spotify"] { system.togglePick(id) }
      await shot("S3-apps", window)
    }
  }

  private static func withMagic(_ app: AppState, _ body: () async -> Void) async {
    let oldScheme = app.preferences.colorScheme
    app.colorScheme = .magic
    await body()
    app.colorScheme = oldScheme
  }

  /// The window in light, then in dark (the Mac's appearance; the theme stays Magic).
  private static func shot(_ name: String, _ window: NSWindow) async {
    for (appearance, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      NSApp.appearance = NSAppearance(named: appearance)
      try? await Task.sleep(for: .milliseconds(1100))
      WindowSnapshot.write(window: window, to: UIScenarios.snapshotDir.appendingPathComponent("\(name)-\(suffix).png"))
    }
    NSApp.appearance = nil
  }

  private static func until(seconds: Int = 6, _ condition: () -> Bool) async {
    for _ in 0..<(seconds * 10) where !condition() { try? await Task.sleep(for: .milliseconds(100)) }
  }

  /// Puts the importer back (a snapshot run's profile is thrown away with what came in).
  static func undo() {
    restore?()
    restore = nil
  }

  /// A Dock without Dew, that's never changed.
  struct NoDock: SetupDock {
    func contains(_ appURL: URL, bundleID: String?) -> Bool { false }
    func add(_ appURL: URL, bundleID: String?) -> Bool { false }
  }
}

/// A fake home for the setup's snapshots (DevTools/SetupSnapshots.swift's `SetupFixtureHome`): Chrome
/// (`TwinFixtureChromeHome`, with a login and a cookie) and Arc with the design mocks' sidebar — Personal 🌿 (Figma,
/// Linear and Notion pinned, a Reading folder, two pages), Work 💼 (a split view) and Design 🎨, six favorites — plus a
/// little history, a login, a cookie and an extension.
enum TwinSetupFixtureHome {
  static func make() throws -> URL {
    let fm = FileManager.default
    let home = try TwinFixtureChromeHome.make(withSecrets: true)
    let support = home.appendingPathComponent("Library/Application Support")
    let chrome = support.appendingPathComponent("Google/Chrome/Default")
    let arc = support.appendingPathComponent("Arc/User Data/Default")
    try fm.createDirectory(at: arc, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["profile": [:] as [String: Any]]).write(to: arc.appendingPathComponent("Preferences"))
    try fm.copyItem(at: chrome.appendingPathComponent("History"), to: arc.appendingPathComponent("History"))
    try fm.copyItem(at: chrome.appendingPathComponent("Extensions"), to: arc.appendingPathComponent("Extensions"))
    try TwinFixtureChromeHome.addSecrets(profile: arc)
    // Chrome's bookmarks bar as people keep it (its pages land in a Favorites workspace).
    func mark(_ name: String, _ url: String) -> [String: Any] { ["type": "url", "name": name, "url": url] }
    try JSONSerialization.data(withJSONObject: ["roots": [
      "bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": [
        mark("My Drive – Google Drive", "https://drive.google.com/"), mark("Google Maps", "https://maps.google.com/"),
        mark("Pinterest", "https://www.pinterest.com/"), mark("The Verge", "https://www.theverge.com/"),
        mark("NYT Cooking", "https://cooking.nytimes.com/"), mark("Wikipedia", "https://www.wikipedia.org/"),
      ]],
      "other": ["type": "folder", "name": "Other", "children": [mark("LinkedIn", "https://www.linkedin.com/")]],
      "synced": ["type": "folder", "name": "Mobile", "children": [] as [Any]],
    ]]).write(to: chrome.appendingPathComponent("Bookmarks"))

    var items: [Any] = []
    func tab(_ id: String, _ url: String, _ title: String) {
      items += [id, ["id": id, "childrenIds": [] as [String], "data": ["tab": ["savedTitle": title, "savedURL": url]]]]
    }
    func container(_ id: String, _ children: [String], _ kind: String = "itemContainer", title: String? = nil) {
      var item: [String: Any] = ["id": id, "childrenIds": children, "data": [kind: [:] as [String: Any]]]
      if let title { item["title"] = title }
      items += [id, item]
    }
    let favorites = [("mail", "https://mail.google.com/", "Gmail"), ("cal", "https://calendar.google.com/", "Google Calendar"),
                     ("wa", "https://web.whatsapp.com/", "WhatsApp"), ("spot", "https://open.spotify.com/", "Spotify"),
                     ("yt", "https://www.youtube.com/", "YouTube"), ("gpt", "https://chatgpt.com/", "ChatGPT")]
    favorites.forEach { tab($0.0, $0.1, $0.2) }
    container("fav", favorites.map(\.0))
    tab("figma", "https://www.figma.com/files", "Figma – Launch site")
    tab("linear", "https://linear.app/", "Linear")
    tab("notion", "https://www.notion.so/", "Notion – Home")
    tab("verge", "https://www.theverge.com/", "The Verge")
    tab("nyt", "https://cooking.nytimes.com/", "NYT Cooking")
    container("reading", ["verge", "nyt"], "list", title: "Reading")
    container("pin1", ["figma", "linear", "notion", "reading"])
    tab("airbnb", "https://www.airbnb.com/lisbon", "Lisbon · Stays · Airbnb")
    tab("insta", "https://www.instagram.com/", "Instagram")
    container("unpin1", ["airbnb", "insta"])
    tab("linear2", "https://linear.app/team", "Linear – Team")
    container("pin2", ["linear2"])
    tab("doc", "https://docs.google.com/document/", "Launch plan")
    tab("sheet", "https://docs.google.com/spreadsheets/", "Launch numbers")
    container("split", ["doc", "sheet"], "splitView")
    container("unpin2", ["split"])
    container("pin3", [])
    tab("dribbble", "https://dribbble.com/", "Dribbble")
    tab("pinterest", "https://www.pinterest.com/", "Pinterest")
    container("unpin3", ["dribbble", "pinterest"])
    func space(_ id: String, _ title: String, _ emoji: String, _ pinned: String, _ unpinned: String) -> [Any] {
      [id, ["id": id, "title": title, "customInfo": ["iconType": ["emoji_v2": emoji]], "profile": ["default": [:] as [String: Any]],
            "containerIDs": ["pinned", pinned, "unpinned", unpinned]] as [String: Any]]
    }
    let spaces = space("s1", "Personal", "🌿", "pin1", "unpin1") + space("s2", "Work", "💼", "pin2", "unpin2")
      + space("s3", "Design", "🎨", "pin3", "unpin3")
    try JSONSerialization.data(withJSONObject: ["sidebar": ["containers": [
      ["global": [:] as [String: Any]], ["items": items, "spaces": spaces, "topAppsContainerIDs": [["default": [:] as [String: Any]], "fav"]],
    ]]]).write(to: support.appendingPathComponent("Arc/StorableSidebar.json"))
    return home
  }
}

/// A fake home with a Chrome profile ("Personal"; CommandBar/E2E/CommandTrackSuites.swift's `FixtureChromeHome`, which
/// the twin leaves out for now): 2 visited pages, a bookmarks bar (Mail, Work/Tracker) + other bookmark, a session with
/// one window, one Web Store extension.
private enum TwinFixtureChromeHome {
  static let safeStoragePassword = "e2e-fixture-safe-storage"

  static func make(withSecrets: Bool = false) throws -> URL {
    let fm = FileManager.default
    let home = fm.temporaryDirectory.appendingPathComponent("dew-e2e-import-\(UUID().uuidString)")
    let chrome = home.appendingPathComponent("Library/Application Support/Google/Chrome")
    let profile = chrome.appendingPathComponent("Default")
    try fm.createDirectory(at: profile.appendingPathComponent("Sessions"), withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["profile": ["info_cache": ["Default": ["name": "Personal"]]]])
      .write(to: chrome.appendingPathComponent("Local State"))

    // History
    let base = Int64((Date().addingTimeInterval(-3600).timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
    let sql = """
      CREATE TABLE urls(id INTEGER PRIMARY KEY, url LONGVARCHAR, title LONGVARCHAR);
      CREATE TABLE visits(id INTEGER PRIMARY KEY, url INTEGER NOT NULL, visit_time INTEGER NOT NULL);
      INSERT INTO urls VALUES (1, 'https://e2e-import.example.com/', 'E2E Import Home'), (2, 'https://e2e-import.example.com/docs', 'E2E Import Docs');
      INSERT INTO visits VALUES (1, 1, \(base)), (2, 1, \(base + 60_000_000)), (3, 2, \(base + 120_000_000));
      """
    try Self.writeSQLite(profile.appendingPathComponent("History"), sql)

    // Bookmarks
    let bookmarks: [String: Any] = ["roots": [
      "bookmark_bar": ["type": "folder", "name": "Bookmarks bar", "children": [
        ["type": "url", "name": "Mail", "url": "https://mail.example.com/"],
        ["type": "folder", "name": "Work", "children": [["type": "url", "name": "Tracker", "url": "https://tracker.example.com/"]]],
      ]],
      "other": ["type": "folder", "name": "Other", "children": [["type": "url", "name": "Recipes", "url": "https://recipes.example.com/"]]],
      "synced": ["type": "folder", "name": "Mobile", "children": [] as [Any]],
    ]]
    try JSONSerialization.data(withJSONObject: bookmarks).write(to: profile.appendingPathComponent("Bookmarks"))

    // Session: one window, two tabs.
    func le32(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
    func pad(_ b: [UInt8]) -> [UInt8] { b + [UInt8](repeating: 0, count: (4 - b.count % 4) % 4) }
    func navigation(tab: UInt32, url: String, title: String) -> [UInt8] {
      let body = le32(tab) + le32(0) + pad(le32(UInt32(url.utf8.count)) + Array(url.utf8))
        + pad(le32(UInt32(title.utf16.count)) + title.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }) + le32(0)
      return le32(UInt32(body.count)) + body
    }
    var snss = Array("SNSS".utf8) + le32(3)
    for (id, payload) in [(UInt8(0), le32(1) + le32(10)), (0, le32(1) + le32(11)),
                          (6, navigation(tab: 10, url: "https://open-tab-1.example.com/", title: "Open 1")),
                          (6, navigation(tab: 11, url: "https://open-tab-2.example.com/", title: "Open 2"))] {
      let size = UInt16(payload.count + 1)
      snss += [UInt8(size & 0xFF), UInt8(size >> 8), id] + payload
    }
    try Data(snss).write(to: profile.appendingPathComponent("Sessions/Session_13400000000000000"))

    // Extension
    let ext = profile.appendingPathComponent("Extensions/aaaabbbbccccddddeeeeffffgggghhhh/1.0_0")
    try fm.createDirectory(at: ext, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["name": "Fixture Helper", "version": "1.0"]).write(to: ext.appendingPathComponent("manifest.json"))
    if withSecrets { try addSecrets(profile: profile) }
    return home
  }

  /// A cookie store (v24, domain-hashed values) and a login, encrypted with `safeStoragePassword`.
  static func addSecrets(profile: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: profile.appendingPathComponent("Network"), withIntermediateDirectories: true)
    let crypto = ChromiumCookieDecryptor(password: safeStoragePassword)
    func hex(_ data: Data) -> String { "X'" + data.map { String(format: "%02X", $0) }.joined() + "'" }
    let future = Int64((Date().addingTimeInterval(86_400 * 30).timeIntervalSince1970 + 11_644_473_600) * 1_000_000)
    let cookies = """
      CREATE TABLE meta(key LONGVARCHAR NOT NULL UNIQUE PRIMARY KEY, value LONGVARCHAR);
      INSERT INTO meta VALUES ('version', '24');
      CREATE TABLE cookies(creation_utc INTEGER NOT NULL, host_key TEXT NOT NULL, name TEXT NOT NULL, value TEXT NOT NULL, encrypted_value BLOB NOT NULL,
        path TEXT NOT NULL, expires_utc INTEGER NOT NULL, is_secure INTEGER NOT NULL, is_httponly INTEGER NOT NULL, is_persistent INTEGER NOT NULL,
        samesite INTEGER NOT NULL);
      INSERT INTO cookies VALUES (0, '.e2e-import.example.com', 'e2e_sid', '', \(hex(crypto.encrypt("fixture", hostKey: ".e2e-import.example.com", hashPrefix: true))),
        '/', \(future), 1, 1, 1, 1);
      """
    try writeSQLite(profile.appendingPathComponent("Network/Cookies"), cookies)
    let logins = """
      CREATE TABLE logins (origin_url VARCHAR NOT NULL, username_value VARCHAR, password_value BLOB, signon_realm VARCHAR NOT NULL,
        blacklisted_by_user INTEGER NOT NULL);
      INSERT INTO logins VALUES ('https://e2e-import.example.com/login', 'e2e-user', \(hex(crypto.encrypt("e2e-pass", hostKey: "", hashPrefix: false))),
        'https://e2e-import.example.com/', 0);
      """
    try writeSQLite(profile.appendingPathComponent("Login Data"), logins)
  }

  /// A plain SQLite file with `sql` run in it, through GRDB (the app's SQLite, SQLCipher's build: nothing in Dew links
  /// the system's, so the two never run side by side).
  static func writeSQLite(_ url: URL, _ sql: String) throws {
    let queue = try DatabaseQueue(path: url.path)
    try queue.writeWithoutTransaction { db in try db.execute(sql: sql) }
    try queue.close()
  }
}

/// Answers the import's Keychain asks from a script (nil = the user declined), counting them (CommandTrackSuites.swift's
/// `E2EScriptedKeychain`).
private final class TwinScriptedKeychain: SafeStorageKeyProvider, @unchecked Sendable {
  private let lock = NSLock()
  private var answers: [String?]
  private var _asked = 0
  var asked: Int { lock.withLock { _asked } }
  init(answers: [String?]) { self.answers = answers }
  func safeStoragePassword(for browser: ImportBrowser) throws(BrowserImportError) -> String {
    let answer: String? = lock.withLock {
      _asked += 1
      return answers.isEmpty ? nil : answers.removeFirst()
    }
    guard let answer else { throw .keychainDenied }
    return answer
  }
}

/// The stand-in desktop under the sign-in and setup card in snapshots (DevTools/UIScenarios+SwiftUI.swift's
/// `SetupStandInDesktop`, in AppKit): the Mac's purple wallpaper (what the design mocks were rendered over), filling the
/// window (aspect fill, clipped), else the shell's stand-in (`TwinStandInDesktop`). The card fills its window, so this
/// only shows through its glass. Never hit.
@MainActor
final class TwinSetupStandInDesktop: NSView {
  /// The wallpaper's file (a 6016 × 6016 HEIC on macOS 26 and 27).
  private static let wallpaperURL: URL? = ["Mac Purple.heic", "Mac Purple.png"].lazy
    .map { URL(fileURLWithPath: "/System/Library/Desktop Pictures/\($0)") }
    .first { FileManager.default.fileExists(atPath: $0.path) }

  /// The wallpaper decoded at `pixels` on its longer side: what an aspect fill of the window shows, pixel for pixel, without
  /// the whole 6016 × 6016 picture in memory (it was rasterised at that size in half float, 1.4 s at launch).
  private static func wallpaper(pixels: CGFloat) -> CGImage? {
    guard let url = wallpaperURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                    kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: max(1, Int(pixels.rounded(.up)))]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }
  private var decodedPixels: CGFloat = 0

  private let picture = TwinStillLayer()
  private let fallback: TwinStandInDesktop?

  override init(frame frameRect: NSRect) {
    fallback = TwinSetupStandInDesktop.wallpaperURL == nil ? TwinStandInDesktop() : nil
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.masksToBounds = true
    if let fallback {
      addSubview(fallback)
    } else {
      picture.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
      picture.contentsGravity = .resizeAspectFill
      layer?.addSublayer(picture)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    fallback?.frame = bounds
    guard fallback == nil else { return }
    let scale = window?.backingScaleFactor ?? 2
    picture.frame = bounds
    // A square picture filling the window: as many pixels on a side as the window's longer side has.
    let needed = max(bounds.width, bounds.height) * scale
    guard needed > 0, needed > decodedPixels, let image = Self.wallpaper(pixels: needed) else { return }
    decodedPixels = needed
    picture.contents = image
  }
}
