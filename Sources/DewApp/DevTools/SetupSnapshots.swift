import AppKit
import DewCore

/// `--ui-scenario=setup` and `setupapps` (each on a fresh profile): every page of the setup in the card, in light and
/// dark, named like the design mocks (`S2-import-light.png` …): the Arc path from the browsers to the welcome card (Look
/// with Personal's picker too), and
/// Pick your apps after a Chrome import. The import is the app's own (`ImportSystem`), reading `SetupFixtureHome`
/// instead of the Mac's browsers. The theme stays Magic; the Mac's appearance changes for each pair.
@MainActor
enum SetupSnapshots {
  /// The fixture home and what the importer had before (put back by `undo`).
  private static var restore: (() -> Void)?

  /// A setup on a throwaway state folder, the app's importer reading `SetupFixtureHome` (Arc and Chrome, with a scripted
  /// Keychain), nothing of the Mac touched.
  static func makeSystem(app: AppState) -> OnboardingSystem? {
    guard let commands = app.commandSystem, let importer = (NSApp.delegate as? AppDelegate)?.importer else { return nil }
    if restore == nil, let home = try? SetupFixtureHome.make() {
      let locator = importer.locator, keys = importer.keyProvider
      importer.locator = BrowserImportLocator(homeDirectory: home)
      importer.keyProvider = E2EScriptedKeychain(answers: Array(repeating: FixtureChromeHome.safeStoragePassword, count: 8))
      importer.webStore = E2EScriptedWebStore() // its extension "installs" with nothing fetched
      restore = {
        importer.locator = locator
        importer.keyProvider = keys
        importer.webStore = nil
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
      // Personal: the picker in the column (its first colour, then a gradient), then the tiles with Personal picked.
      let oldTheme = system.customTheme
      system.customTheme = .default
      system.editCustomTheme()
      await shot("S4b-look-custom", window)
      system.customTheme = CustomTheme.default.taking(CustomTheme.gradientPresets[4])
      await shot("S4c-look-custom-gradient", window)
      system.closeCustomTheme()
      await shot("S4d-look-custom-picked", window)
      system.customTheme = oldTheme
      system.colorScheme = .magic
      await system.model.next()
      await shot("S4e-app-icon", window)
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

/// A fake home for the setup's snapshots and E2E: Chrome (`FixtureChromeHome`, with a login and a cookie) and Arc with the
/// design mocks' sidebar — Personal 🌿 (Figma, Linear and Notion pinned, a Reading folder, two pages), Work 💼 (a split
/// view) and Design 🎨, six favorites — plus a little history, a login, a cookie, an extension and, in Arc, two loaded
/// from folders.
enum SetupFixtureHome {
  /// `extraPages`: that many more pages in Arc's Personal space (Set Up with Dew is offered from 15).
  static func make(extraPages: Int = 0) throws -> URL {
    let fm = FileManager.default
    let home = try FixtureChromeHome.make(withSecrets: true)
    let support = home.appendingPathComponent("Library/Application Support")
    let chrome = support.appendingPathComponent("Google/Chrome/Default")
    let arc = support.appendingPathComponent("Arc/User Data/Default")
    try fm.createDirectory(at: arc, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: ["profile": [:] as [String: Any]]).write(to: arc.appendingPathComponent("Preferences"))
    try fm.copyItem(at: chrome.appendingPathComponent("History"), to: arc.appendingPathComponent("History"))
    try fm.copyItem(at: chrome.appendingPathComponent("Extensions"), to: arc.appendingPathComponent("Extensions"))
    try FixtureChromeHome.addSecrets(profile: arc)
    // Two Arc loads from folders (developer mode), one turned off there: the done page offers them, unticked.
    try FixtureChromeHome.addUnpacked(home: home, profile: arc, name: "Fixture Dev Tool")
    try FixtureChromeHome.addUnpacked(home: home, profile: arc, name: "Fixture Page Ruler", enabled: false)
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
    let extras = (0..<extraPages).map { n in
      let site = ["github.com/sam-rivera/api/pull/\(n)", "www.figma.com/design/\(n)", "docs.google.com/document/d/\(n)", "www.notion.so/page-\(n)"][n % 4]
      let title = ["Pull request #\(n) · sam-rivera/api", "Design \(n) – Figma", "Notes \(n) - Google Docs", "Page \(n) – Notion"][n % 4]
      tab("extra\(n)", "https://\(site)", title)
      return "extra\(n)"
    }
    container("unpin1", ["airbnb", "insta"] + extras)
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
