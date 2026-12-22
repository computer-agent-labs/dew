#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The setup's app picture beside the app it pictures: the picture's example profile (`SetupPreviewSpec.example`) built in
/// the real app at the picture's window size, light and dark, then the picture drawn on its own at the same size, for a
/// side-by-side look. Explicit only: `pixel-preview-parity`.
final class PixelPreviewParitySuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-preview-parity", explicitOnly: true) { s in
      s.summary = "The setup's app picture beside the real app with the same pages, light and dark."
      s.test("the example profile: the real app and its picture", timeout: 300, requires: [.shellDriver, .captures, .foreground]) { ctx in
        try await PixelPreviewParity.run(ctx)
      }
    }]
  }
}

@MainActor
private enum PixelPreviewParity {
  static func run(_ ctx: E2EContext) async throws {
    if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let previousScheme = app.preferences.colorScheme
    let previousSize = w.contentView?.bounds.size ?? SetupPreviewSpec.windowSize
    let start = app.currentWorkspace
    let previousShown = app.layout.sidebarVisible
    let previousFloating = app.layout.leftPanelFloatingEnabled
    ctx.onCleanup {
      app.colorScheme = previousScheme
      app.setLeftPanel(showing: previousShown, floating: previousFloating)
      w.setContentSize(previousSize)
      if let start { app.actions.goToWorkspace(start) }
    }
    let size = SetupPreviewSpec.windowSize
    w.setContentSize(size)
    // The sidebar docked, as the picture shows it (a window this small would hide it).
    app.setLeftPanel(showing: true, floating: false)
    app.colorScheme = .light

    // The example's workspace, favorites and pages, in its order.
    let home = app.actions.createWorkspace(title: "Home", icon: "🏠", goTo: false)
    ctx.onLateCleanup { await d.e2eDeleteWorkspace(id: home.id.uuidString) }
    await d.e2eSelectWorkspace(id: home.id.uuidString)
    try await ctx.waitUntil("Home current", timeout: 3) { app.currentWorkspace === home }
    var favorites: [BrowserTab] = []
    for (url, title) in [("https://mail.google.com/", "Gmail"), ("https://calendar.google.com/", "Calendar"), ("https://app.slack.com/", "Slack"),
                         ("https://www.notion.so/", "Notion"), ("https://www.figma.com/", "Figma"), ("https://open.spotify.com/", "Spotify")] {
      if let tab = app.actions.addFavorite(url: try ctx.unwrap(URL(string: url), url), title: title, open: false) { favorites.append(tab) }
    }
    ctx.onCleanup { for tab in favorites where tab.isFavorite { app.actions.unfavorite(tab) } }
    func page(_ url: String, _ title: String, parent: BrowserTab? = nil) async throws -> BrowserTab {
      let id = await d.e2eCreateTab(url: try ctx.unwrap(URL(string: url), url), workspaceID: home.id.uuidString,
                                    parentID: parent?.id.uuidString, select: false)
      let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, title)
      tab.overriddenTitle = title
      return tab
    }
    let pinned = [try await page("https://chatgpt.com/", "ChatGPT"), try await page("https://www.youtube.com/", "YouTube"),
                  try await page("https://www.pinterest.com/", "Pinterest")]
    let trip = [try await page("https://www.airbnb.com/s/Lisbon", "Lisbon · Stays · Airbnb"),
                try await page("https://www.google.com/travel/flights", "SFO → LIS · Google Flights"),
                try await page("https://www.timeout.com/lisbon", "51 best things to do in Lisbon")]
    let verge = try await page("https://www.theverge.com/", "The Verge")
    let cooking = try await page("https://cooking.nytimes.com/", "NYT Cooking")
    let nata = try await page("https://cooking.nytimes.com/recipes/pasteis-de-nata", "Pastéis de nata", parent: cooking)
    let unsplash = try await page("https://unsplash.com/", "Unsplash")
    let keep = Set((pinned + trip + [verge, cooking, nata, unsplash]).map(\.id))
    for extra in home.tabs where !keep.contains(extra.id) { await d.e2eCloseTab(id: extra.id.uuidString) }
    for tab in pinned { app.actions.togglePin(tab, notify: false) }
    if let folder = app.actions.createFolder(in: home, name: "Lisbon trip", pinned: false) {
      folder.icon = "✈️"
      app.actions.move(trip, into: folder)
    }
    UIScenarios.giveKnownSitesFixedIcons(app)
    await d.e2eSelectTab(id: trip[0].id.uuidString)
    let content = try ctx.unwrap(w.contentView, "content view")
    await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 40, y: content.bounds.midY), in: w)
    await ctx.sleep(3)
    ctx.log("sidebar shown \(app.layout.sidebarVisible), floating \(app.layout.leftPanelFloatingEnabled), width \(app.layout.leftPanelWidth)")
    for scheme in [ColorSchemeSetting.light, .dark] {
      app.colorScheme = scheme
      await ctx.sleep(1)
      _ = ctx.capture(w, "parity-real-\(scheme.rawValue)")
    }
    app.colorScheme = .light

    // The picture on its own, at the same size, on the fixed themes' window background.
    var spec = SetupPreviewSpec.example
    spec.workspaceRow = app.preferences.pinnedSectionEnabled
    let host = NSWindow(contentRect: CGRect(origin: w.frame.origin, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    // color: no theme here: the fixed themes' window background behind the picture
    host.backgroundColor = .staticBackground
    ctx.onCleanup { host.orderOut(nil) }
    for dark in [false, true] {
      let view = PreviewWindow(app: app, spec: spec)
      view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      host.appearance = view.appearance
      view.frame = CGRect(origin: .zero, size: size)
      host.contentView = view
      host.orderFront(nil)
      view.layoutSubtreeIfNeeded()
      await ctx.sleep(1.5)
      _ = ctx.capture(host, "parity-preview-\(dark ? "dark" : "light")")
    }
  }
}
