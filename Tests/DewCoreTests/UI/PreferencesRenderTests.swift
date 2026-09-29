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
    ("general", .general), ("dewAgent", .dewAgent), ("pages-and-links", .pagesAndLinks), ("websites", .websiteSettings(.settings)),
    ("websites-data", .websiteSettings(.manageWebsiteData)), ("passwords", .passwordManager), ("profiles", .profiles),
    ("shortcuts", .shortcuts), ("account", .account), ("advanced", .advanced),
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
    // Dew isn't the default browser: General offers "Set as default"; Pages & Links points there, its rules greyed.
    context.defaultBrowserStatus = .other
    _ = try render(modal(.general), name: "general-not-default", palette: Palette(setting: .dark), dark: true)
    _ = try render(modal(.pagesAndLinks), name: "pages-and-links-not-default", palette: Palette(setting: .dark), dark: true)
    // "Website settings" modal (`.preferencesList`, 548 wide).
    _ = try render(SitePreferencesModalView(sites: sites, env: env).frame(width: 548, height: 560, alignment: .top), name: "website-settings-modal")
  }

  /// Where renders go: `DEW_PREFS_RENDER_DIR`, when set.
  private static let renderDirectory: URL? = ProcessInfo.processInfo.environment["DEW_PREFS_RENDER_DIR"].map { URL(fileURLWithPath: $0) }

  // MARK: Rendering

  /// Renders `view` into an off-screen `NSHostingView` (never in a window): AppKit-backed controls (switches, menus,
  /// scroll views) draw as they do on screen, which `ImageRenderer` can't do on macOS.
  private func render(_ view: some View, name: String, palette: Palette = Palette(setting: .light), dark: Bool = false) throws -> NSBitmapImageRep {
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
    if let dir = Self.renderDirectory {
      let url = dir.appendingPathComponent("\(name).png")
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
    // The modal without the 20 pt margin.
    let result = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh, bitsPerSample: 8,
                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                  bitsPerPixel: 0)!
    result.size = CGSize(width: size.width - 40, height: size.height - 40)
    return result
  }
}
