import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// Off-screen renders of every Preferences tab (the real `PreferencesModalView`, no window on screen), plus layout
/// checks on the modal's chrome.
///
/// Set `DEW_PREFS_RENDER_DIR` (xcodebuild: `TEST_RUNNER_DEW_PREFS_RENDER_DIR=/tmp/prefs-parity`) to write
/// `<category>.png` there.
@MainActor
final class PreferencesRenderTests: XCTestCase {
  private var context: PreviewCommandContext!
  private var env: CommandEnvironment!
  private var library: BrowserLibrary!

  override func setUp() async throws {
    context = PreviewCommandContext.sample()
    context.workspaces.append(WorkspaceSummary(id: Workspace.sharedWithMeWorkspaceId, title: "Shared with me", icon: "tray.fill", isSpecial: true))
    // The app's defaults (the preview context's own defaults differ).
    let defaults = Preferences(defaults: UserDefaults(suiteName: "prefs-render-\(UUID())")!)
    for key in AppPreference.allCases { context.boolPreferences[key] = defaults.bool(key) }
    context.websiteData = [
      WebsiteDataRecord(domain: "github.com", kinds: ["Cookies", "Local Storage"]),
      WebsiteDataRecord(domain: "linear.app", kinds: ["Cookies"]),
      WebsiteDataRecord(domain: "youtube.com", kinds: ["Cookies", "Cache"]),
    ]
    env = CommandEnvironment(context: context, settingsPersistence: InMemorySettingsPersistence())
    library = BrowserLibrary()
    let site = PagePreference(host: "github.com")
    site.zoomFactor = 1.1
    library.addPagePreference(site)
    library.addPagePreference(PagePreference(host: "www.figma.com"))
  }

  private var sites: SitePreferencesHost { SitePreferencesHost(store: LibrarySitePreferenceStore(library: library), engine: nil) }

  private func modal(_ category: PreferencesCategory) -> some View {
    PreferencesModalView(env: env, selected: category, sites: sites, passwords: { AnyView(Color.clear) },
                         profiles: { AnyView(Color.clear) })
  }

  private static let categories: [(String, PreferencesCategory)] = [
    ("general", .general), ("pages-and-links", .pagesAndLinks), ("websites", .websiteSettings(.settings)),
    ("websites-data", .websiteSettings(.manageWebsiteData)), ("passwords", .passwordManager), ("profiles", .profiles),
    ("shortcuts", .shortcuts), ("account", .account), ("advanced", .advanced), ("agent-access", .agentAccess),
    ("site-search", .siteSearch),
  ]

  func testEveryCategoryRendersAt814PointsWideAndTheSameHeight() throws {
    var heights: [String: CGFloat] = [:]
    for (name, category) in Self.categories {
      let image = try render(modal(category), name: name)
      // 784 pt content + 2 × 15 pt padding (old `.frame(width: 784)` + `.padding(15)`).
      XCTAssertEqual(image.size.width, 814, accuracy: 0.5, name)
      heights[name] = image.size.height
      // Dark too (written as `<category>-dark.png` for side-by-side review).
      _ = try render(modal(category), name: "\(name)-dark", palette: Palette(setting: .dark), dark: true)
    }
    // Settings redesign (2026-10-30): every tab is the same height, so switching tabs never resizes the sheet.
    XCTAssertEqual(Set(heights.values).count, 1, "tab heights differ: \(heights)")
  }

  func testVariantsRender() throws {
    try skipUnlessRendering()
    // Dew isn't the default browser: General offers "Set as default"; Pages & Links points there, its rules greyed.
    context.defaultBrowserStatus = .other
    _ = try render(modal(.general), name: "general-not-default", palette: Palette(setting: .dark), dark: true)
    _ = try render(modal(.pagesAndLinks), name: "pages-and-links-not-default", palette: Palette(setting: .dark), dark: true)
    // "Website settings" modal (`.preferencesList`, 548 wide).
    _ = try render(SitePreferencesModalView(sites: sites, env: env).frame(width: 548, height: 560, alignment: .top), name: "website-settings-modal")
  }

  /// General › Site Search with keywords of the person's own (renders for review, light and dark): one new, one that
  /// replaces a built-in keyword; the page is as tall as every tab, so opening it never resizes the sheet.
  func testSiteSearchWithOwnKeywords() throws {
    env.settings.settings.siteSearchShortcuts = ["hn": "https://hn.algolia.com/?q=%s", "yt": "https://music.youtube.com/search?q=%s"]
    let light = try render(modal(.siteSearch), name: "site-search-own")
    _ = try render(modal(.siteSearch), name: "site-search-own-dark", palette: Palette(setting: .dark), dark: true)
    XCTAssertEqual(light.size.height, try render(modal(.general), name: "general-site-search-row").size.height, accuracy: 0.5)
    _ = try render(modal(.general), name: "general-site-search-row-dark", palette: Palette(setting: .dark), dark: true)
  }

  /// General › Look's App icon cards (2026-11-05): 5 across Theme's width, each a Light and a Dark picture, the
  /// app's pick raised with the check (renders for review). The in-app click is `UIPreferencesTests`.
  func testAppIconCards() throws {
    func icon(_ color: NSColor) -> NSImage {
      NSImage(size: CGSize(width: 64, height: 64), flipped: false) { rect in
        color.setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: 7, dy: 7), xRadius: 12, yRadius: 12).fill()
        return true
      }
    }
    let choices = AppIconChoices(options: [("dew", NSColor.systemOrange), ("luna", .systemPink), ("nebula", .systemPurple),
                                           ("neptune", .systemTeal), ("mars", .systemRed)].map { id, color in
      AppIconChoices.Option(id: id, title: id.capitalized, detail: "\(id.capitalized) sun", light: icon(color), dark: icon(color.withAlphaComponent(0.6)))
    }, selected: { "dew" }, select: { _ in })
    let row = { SettingsGroup("Look") { AppIconPickerRow(choices: choices) }.frame(width: 744) }
    let light = try render(row(), name: "general-app-icons")
    XCTAssertEqual(light.size.width, 744, accuracy: 0.5)
    _ = try render(row(), name: "general-app-icons-dark", palette: Palette(setting: .dark), dark: true)
    // 5 cards and their gaps fit Theme's 716 pt.
    XCTAssertLessThanOrEqual(5 * AppIconPickerRow.tileWidth + 4 * 10, 716)
  }

  /// Signed in (settings redesign, 2026-10-30): the letter avatar 40 pt across in the profile row, with or without a
  /// picture URL (it was 80 / 50 pt over a plan column and two full-width buttons), the tab the same height as the others.
  func testAccountSignedIn() throws {
    var profile = DewAccount.Profile(email: "ada@example.com", name: "Ada", signInMethod: .google)
    profile.profileURL = URL(fileURLWithPath: "/nonexistent/avatar.png")
    let palette = Palette(setting: .light)
    let rep = try draw(try signedIn(as: profile), name: "account-signed-in", palette: palette)
    let scale = CGFloat(rep.pixelsWide) / rep.size.width
    // The letter fills the avatar.
    let tint = NSColor(AccountAvatar.tint(for: profile.email))
    XCTAssertEqual(CGFloat(Self.extent(in: rep, of: tint)) / scale, AccountPreferencesView.avatarSize, accuracy: 3, "letter avatar with a picture URL")
    profile.profileURL = nil
    let noPicture = try draw(try signedIn(as: profile), name: "account-signed-in-no-picture", palette: palette)
    XCTAssertEqual(CGFloat(Self.extent(in: noPicture, of: tint)) / scale, AccountPreferencesView.avatarSize, accuracy: 3, "letter avatar without one")
    _ = try draw(try signedIn(as: profile), name: "account-signed-in-dark", palette: Palette(setting: .dark), dark: true)
    // Same height as a signed-out tab: the page never resizes the sheet.
    XCTAssertEqual(rep.size.height, try render(modal(.general), name: "general-for-height").size.height + 40, accuracy: 0.5)
  }

  /// The Account tab signed in as `profile` from a stored session (nothing is fetched).
  private func signedIn(as profile: DewAccount.Profile, tab: PreferencesCategory = .account) throws -> some View {
    try useBackend(signedInAs: profile)
    return modal(tab)
  }

  /// A mock backend, signed in as `profile` from a stored session (nil: signed out). Nothing is fetched.
  private func useBackend(signedInAs profile: DewAccount.Profile?) throws {
    // One suite, cleared before and after (not registered defaults: those are process-wide).
    let suite = "prefs-render-account"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defaults.removePersistentDomain(forName: suite)
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
    if let profile { defaults.set(try JSONEncoder().encode(profile), forKey: DewAccount.profileDefaultsKey) }
    let config = DewBackendConfig.mock(api: URL(string: "https://api.test")!)
    env.backend = DewBackend(config: config, tokenStore: MemoryDewTokenStore(token: profile == nil ? nil : "dew_t"), defaults: defaults)
  }

  // MARK: Pages & Links › link rules

  /// Three "always open in" rules, the last one's workspace archived (paused).
  private func addLinkRules() {
    let work = context.workspaces[0], personal = context.workspaces[1]
    let old = WorkspaceSummary(title: "Old projects", icon: "📦", lastAccessed: Date())
    context.archivedWorkspaces = [old]
    context.linkRules = [
      LinkRule(match: .contains, text: "github.com", workspaceID: work.id),
      LinkRule(match: .contains, text: "meet.google.com", workspaceID: personal.id),
      LinkRule(match: .exactly, text: "linear.app/acme", workspaceID: old.id),
    ]
  }

  /// Pages & Links' whole column (no scroll view), 744 pt wide as in the sheet.
  private func pagesAndLinksFull() -> some View {
    PagesAndLinksPreferencesView(env: env, sites: sites) { _ in }
      .environment(\.settingsPageFullLength, true)
      .frame(width: 744)
  }

  /// Renders for review: the tab as it opens, and its whole column, with rules and without.
  func testPagesAndLinksRules() throws {
    try skipUnlessRendering()
    let dark = Palette(setting: .dark)
    addLinkRules()
    _ = try render(modal(.pagesAndLinks), name: "links-closed")
    _ = try render(modal(.pagesAndLinks), name: "links-closed-dark", palette: dark, dark: true)
    _ = try render(pagesAndLinksFull(), name: "links-full")
    _ = try render(pagesAndLinksFull(), name: "links-full-dark", palette: dark, dark: true)
    context.linkRules = []
    _ = try render(pagesAndLinksFull(), name: "links-full-empty-dark", palette: dark, dark: true)
  }

  /// Variant B (a sheet over Settings): Settings › Pages & Links with Waypoints' sheet over it.
  func testPagesAndLinksRulesOpen() throws {
    let dark = Palette(setting: .dark)
    addLinkRules()
    func withSheet() -> some View {
      PreferencesModalView(PreferencesModalView(env: env, selected: .pagesAndLinks, sites: sites, passwords: { AnyView(Color.clear) },
                                                profiles: { AnyView(Color.clear) }),
                           sheet: PagesAndLinksPreferencesView.waypointsSheet(env: env, editor: nil))
    }
    let closed = try render(modal(.pagesAndLinks), name: "links-closed-for-size")
    let open = try render(withSheet(), name: "links-open")
    XCTAssertEqual(open.size, closed.size, "the sheet never resizes Settings")
    _ = try render(withSheet(), name: "links-open-dark", palette: dark, dark: true)
    context.linkRules.append(LinkRule(match: .contains, text: "docs.google.com/document/d/1x9Fq-quarterly-planning-2027", workspaceID: context.workspaces[0].id))
    for i in 0..<5 { context.linkRules.append(LinkRule(text: "site\(i).example.com", workspaceID: context.workspaces[1].id)) }
    _ = try render(withSheet(), name: "links-open-long-dark", palette: dark, dark: true)
    // Dew isn't the default browser: the rules greyed, and a line at the sheet's top says why (2026-11-17).
    let notDefault = try render(PreferencesModalView(PreferencesModalView(env: env, selected: .pagesAndLinks, sites: sites,
                                                                          passwords: { AnyView(Color.clear) }, profiles: { AnyView(Color.clear) }),
                                                     sheet: PagesAndLinksPreferencesView.waypointsSheet(env: env, editor: nil, routes: false)),
                                name: "links-open-not-default", palette: dark, dark: true)
    XCTAssertEqual(notDefault.size, closed.size, "the line doesn't resize the sheet")
    // 100 rules (2026-11-17): the sheet keeps its size; the rules scroll, the add row stays under them.
    let many = context.linkRules
    for i in 0..<92 { context.linkRules.append(LinkRule(text: "page\(i).example.com", workspaceID: context.workspaces[i % 2].id)) }
    let hundred = try render(withSheet(), name: "links-open-100-dark", palette: dark, dark: true)
    XCTAssertEqual(hundred.size, closed.size, "100 rules don't resize the sheet or Settings")
    context.linkRules = many
    context.linkRules = []
    _ = try render(withSheet(), name: "links-open-empty-dark", palette: dark, dark: true)
  }

  // MARK: Rendering

  /// The longest horizontal run of pixels close to `color` in any row.
  private static func longestRun(in rep: NSBitmapImageRep, of color: NSColor) -> Int {
    var best = 0, run = 0, last = (x: -2, y: -1)
    forEachPixel(in: rep, of: color) { x, y in
      run = (y == last.y && x == last.x + 1) ? run + 1 : 1
      best = max(best, run)
      last = (x, y)
    }
    return best
  }

  /// The width of the columns holding pixels close to `color` (0 when there are none).
  private static func extent(in rep: NSBitmapImageRep, of color: NSColor) -> Int {
    var minX = Int.max, maxX = Int.min
    forEachPixel(in: rep, of: color) { x, _ in
      minX = min(minX, x)
      maxX = max(maxX, x)
    }
    return minX <= maxX ? maxX - minX + 1 : 0
  }

  /// Calls `body` (row by row, left to right) for every pixel within 10 / 255 of `color` in sRGB, read from the bytes.
  private static func forEachPixel(in rep: NSBitmapImageRep, of color: NSColor, _ body: (_ x: Int, _ y: Int) -> Void) {
    // Match the explicit light appearance used by these pixel assertions, even when the Mac is in dark mode.
    var resolved: NSColor?
    NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { resolved = color.usingColorSpace(.sRGB) }
    guard let target = resolved, let srgb = rep.converting(to: .sRGB, renderingIntent: .default),
          srgb.bitsPerSample == 8, let data = srgb.bitmapData else { return XCTFail("no 8-bit sRGB pixels") }
    let goal = [target.redComponent, target.greenComponent, target.blueComponent].map { Int(($0 * 255).rounded()) }
    let bytesPerPixel = srgb.bitsPerPixel / 8
    let red = srgb.hasAlpha && srgb.bitmapFormat.contains(.alphaFirst) ? 1 : 0
    for y in 0..<srgb.pixelsHigh {
      for x in 0..<srgb.pixelsWide {
        let pixel = data + y * srgb.bytesPerRow + x * bytesPerPixel + red
        if abs(Int(pixel[0]) - goal[0]) <= 10, abs(Int(pixel[1]) - goal[1]) <= 10, abs(Int(pixel[2]) - goal[2]) <= 10 {
          body(x, y)
        }
      }
    }
  }

  /// Renders `view` into an off-screen `NSHostingView` (never in a window): AppKit-backed controls (switches, menus,
  /// scroll views) draw as they do on screen, which `ImageRenderer` can't do on macOS.
  private func render(_ view: some View, name: String, palette: Palette = Palette(setting: .light), dark: Bool = false) throws -> NSBitmapImageRep {
    let rep = try draw(view, name: name, palette: palette, dark: dark)
    // The modal without the 20 pt margin.
    let result = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                  bitsPerPixel: 0)!
    result.size = CGSize(width: rep.size.width - 40, height: rep.size.height - 40)
    return result
  }

  /// A render sheet asserts nothing, so it runs only when its pictures are wanted (like
  /// `IconClipAuditTests`): `DEW_PREFS_RENDER_DIR`, `DEW_PREFS_RENDER` (or `/tmp/dew-prefs-render`), or `DEW_PREFS_ATTACH`.
  private func skipUnlessRendering() throws {
    try XCTSkipIf(Self.renderDirectory == nil && ProcessInfo.processInfo.environment["DEW_PREFS_ATTACH"] == nil,
                  "a render sheet for design rounds: set DEW_PREFS_RENDER_DIR (TEST_RUNNER_DEW_PREFS_RENDER_DIR) or DEW_PREFS_ATTACH to run it")
  }

  /// Where renders go: `DEW_PREFS_RENDER_DIR`, else (when `DEW_PREFS_RENDER` or the marker file
  /// `/tmp/dew-prefs-render` exists) the test's own temporary folder, which a sandboxed test host can write to. The
  /// folder is printed as `PREFS_RENDER_DIR=<path>` so a script can collect the files.
  private static let renderDirectory: URL? = {
    let env = ProcessInfo.processInfo.environment
    let dir: URL
    if let path = env["DEW_PREFS_RENDER_DIR"] {
      dir = URL(fileURLWithPath: path)
    } else if env["DEW_PREFS_RENDER"] != nil || FileManager.default.fileExists(atPath: "/tmp/dew-prefs-render") {
      dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("dew-prefs-render")
    } else {
      return nil
    }
    print("PREFS_RENDER_DIR=\(dir.path)")
    return dir
  }()

  /// The drawn pixels, with the 20 pt margin (written to `renderDirectory` when there is one).
  private func draw(_ view: some View, name: String, palette: Palette = Palette(setting: .light), dark: Bool = false) throws -> NSBitmapImageRep {
    let root = view
      .environment(palette)
      .environment(\.colorScheme, dark ? .dark : .light)
      .padding(20)
      .background(Color(nsColor: .windowBackgroundColor))
    let host = NSHostingView(rootView: root)
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let size = host.fittingSize
    host.frame = CGRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds), name)
    host.cacheDisplay(in: host.bounds, to: rep)
    // Attached to the result bundle when asked (`TEST_RUNNER_DEW_PREFS_ATTACH=1`), for runs on a Mac whose files
    // can't be reached otherwise.
    if ProcessInfo.processInfo.environment["DEW_PREFS_ATTACH"] != nil, let png = rep.representation(using: .png, properties: [:]) {
      let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
      attachment.name = name
      attachment.lifetime = .keepAlways
      add(attachment)
    }
    if let dir = Self.renderDirectory {
      let url = dir.appendingPathComponent("\(name).png")
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
    return rep
  }
}
