#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Focused 2x real-app capture suite for sidebar vertical row spacing consistency across standard, hover, folder/divider,
/// and Main+Side split states (light and dark). Explicit only: `pixel-sidebar-spacing`.
final class PixelSidebarSpacingSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-sidebar-spacing", explicitOnly: true) { s in
      s.summary = "Sidebar vertical spacing captures: standard, hover, folders/dividers, and Main+Side split (light & dark)."
      let needs: Set<E2ERequirement> = [.shellDriver, .captures, .fixtures, .foreground]
      s.test("spacing matrix: standard, hover, folders, split", timeout: 360, requires: needs) { ctx in
        try await PixelSidebarSpacing.run(ctx)
      }
    }]
  }
}

@MainActor
private enum PixelSidebarSpacing {
  static let area = "sidebar-spacing"
  static let schemes: [ColorSchemeSetting] = [.light, .dark]
  static let contentSize = NSSize(width: 1200, height: 700)
  static let sidebarWidth: CGFloat = 260

  static func sidebarRect(_ w: NSWindow) -> NSRect {
    let h = w.contentView?.bounds.height ?? contentSize.height
    return NSRect(x: 0, y: 0, width: sidebarWidth + 16, height: h)
  }

  static func write(_ ctx: E2EContext, _ image: CGImage, _ path: String) {
    if E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures { return }
    guard ctx.environmentBlock == nil else { ctx.log("pixel \(path): not kept (ENV)"); return }
    let root = ctx.runner.outputDirectory.appendingPathComponent("artifacts", isDirectory: true)
      .appendingPathComponent("pixel", isDirectory: true)
      .appendingPathComponent(area, isDirectory: true)
    let url = root.appendingPathComponent(path + ".png")
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let png = E2ECapture.pngData(image) else { return }
    do { try png.write(to: url) } catch { ctx.log("pixel \(path): write failed \(error)"); return }
    ctx.log("pixel \(path): \(image.width)×\(image.height)")
  }

  static func shoot(_ ctx: E2EContext, _ w: NSWindow, _ state: String, _ look: String, rect: NSRect? = nil) {
    let path = "\(state)/\(look)"
    guard let image = E2ESettledCapture.image(w, name: path).image else { ctx.log("pixel \(path): no image"); return }
    guard let cut = E2ERegion.crop(image, w, rect ?? sidebarRect(w)) else { ctx.log("pixel \(path): no crop"); return }
    write(ctx, cut, path)
  }

  static func makeTab(_ ctx: E2EContext, _ d: any E2EShellDriving, _ app: AppState, ws: Workspace, name: String,
                      parent: BrowserTab? = nil, inSide: Bool = false) async throws -> BrowserTab {
    let url = try ctx.fixture("/tab", ["n": name])
    if inSide {
      let tab = try ctx.unwrap(app.actions.createTab(in: ws, url: url, switchToTab: false, displayInSideView: true), "side \(name)")
      tab.overriddenTitle = name
      return tab
    }
    let id = await d.e2eCreateTab(url: url, workspaceID: ws.id.uuidString, parentID: parent?.id.uuidString, select: false)
    let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page \(name)")
    tab.overriddenTitle = name
    return tab
  }

  static func logFrames(_ ctx: E2EContext, _ d: any E2EShellDriving, _ w: NSWindow, label: String, tabs: [(String, BrowserTab)]) {
    let title = E2EViewFrames.frame("sidebar.workspaceTitle", in: w)
    let newPage = E2EViewFrames.frame("sidebar.newPage", in: w)
    let applets = E2EViewFrames.frame("applets", in: w)
    ctx.log("[\(label)] title=\(String(describing: title)) applets=\(String(describing: applets)) newPage=\(String(describing: newPage))")
    for (name, tab) in tabs {
      let row = d.e2eSidebarRowFrame(tabID: tab.id.uuidString)
      ctx.log("[\(label)] row \(name)=\(String(describing: row))")
    }
  }

  static func run(_ ctx: E2EContext) async throws {
    if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    try workspaceRowOn(ctx, app)

    let previousScheme = app.preferences.colorScheme
    let previousSpacing = app.sidebarSpacing
    let previousSize = w.contentView?.bounds.size ?? contentSize
    let previousWidth = app.layout.leftPanelWidth
    let previousShown = app.layout.sidebarVisible
    let previousFloating = app.layout.leftPanelFloatingEnabled
    let start = app.currentWorkspace
    ctx.onCleanup {
      app.commandSystem?.env.modals.dismiss()
      app.sidebarSpacing = previousSpacing
      app.colorScheme = previousScheme
      app.layout.leftPanelWidth = previousWidth
      app.setLeftPanel(showing: previousShown, floating: previousFloating)
      w.setContentSize(previousSize)
      if let start { app.actions.goToWorkspace(start) }
    }

    try await PixelScreen.moveToTwoX(w, ctx)
    app.sidebarSpacing = .default
    app.setLeftPanel(showing: true, floating: false)
    w.setContentSize(contentSize)
    app.layout.leftPanelWidth = sidebarWidth
    app.colorScheme = .light
    await ctx.sleep(0.6)

    let content = try ctx.unwrap(w.contentView, "content view")
    let away = NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY)
    await E2EInput.hover(to: away, in: w)

    // --- State 1 & 4: Standard (favorites + pinned + hairline + New Page + selected + sub-pages + paired + plain) & Hover ---
    let work = app.actions.createWorkspace(title: "Work", icon: "briefcase.fill", goTo: false)
    let research = app.actions.createWorkspace(title: "Research", icon: "book.fill", goTo: false)
    let builder = app.actions.createWorkspace(title: "Builder", icon: "hammer.fill", goTo: false)
    let splitEmpty = app.actions.createWorkspace(title: "Split Clean", icon: "rectangle.split.2x1.fill", goTo: false)
    ctx.onLateCleanup {
      for ws in [work, research, builder, splitEmpty] { await d.e2eDeleteWorkspace(id: ws.id.uuidString) }
    }

    await d.e2eSelectWorkspace(id: work.id.uuidString)
    try await ctx.waitUntil("Work current", timeout: 3) { app.currentWorkspace === work }

    let favNames = ["Mail", "Docs", "Calendar"]
    var favTabs: [BrowserTab] = []
    for name in favNames {
      if let fav = app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": name]), title: name, open: false) { favTabs.append(fav) }
    }
    ctx.onCleanup { for fav in favTabs where fav.isFavorite { app.actions.unfavorite(fav) } }

    let pinned1 = try await makeTab(ctx, d, app, ws: work, name: "Inbox")
    let pinned2 = try await makeTab(ctx, d, app, ws: work, name: "Linear")
    let spec = try await makeTab(ctx, d, app, ws: work, name: "Product spec")
    let review = try await makeTab(ctx, d, app, ws: work, name: "Design review")
    let sub1 = try await makeTab(ctx, d, app, ws: work, name: "Spacing notes", parent: review)
    let sub2 = try await makeTab(ctx, d, app, ws: work, name: "Aside comparison", parent: review)
    let pr = try await makeTab(ctx, d, app, ws: work, name: "Pull request")
    let ciSide = try await makeTab(ctx, d, app, ws: work, name: "CI logs", inSide: true)
    let standup = try await makeTab(ctx, d, app, ws: work, name: "Weekly standup")
    let keepWork = Set([pinned1, pinned2, spec, review, sub1, sub2, pr, ciSide, standup].map(\.id))
    for extra in work.tabs where !keepWork.contains(extra.id) { await d.e2eCloseTab(id: extra.id.uuidString) }

    app.actions.togglePin(pinned1, notify: false)
    app.actions.togglePin(pinned2, notify: false)
    _ = app.actions.attach(ciSide, to: pr)
    await d.e2eSelectTab(id: spec.id.uuidString)
    _ = try? await ctx.readyBrowser(d, w, spec.id.uuidString, fixtureReady: false)
    await E2EInput.hover(to: away, in: w)
    await ctx.sleep(0.9)

    logFrames(ctx, d, w, label: "standard", tabs: [
      ("pinned1", pinned1), ("pinned2", pinned2), ("spec", spec), ("review", review),
      ("sub1", sub1), ("sub2", sub2), ("pr", pr), ("standup", standup),
    ])
    for scheme in schemes {
      app.colorScheme = scheme
      await ctx.sleep(0.8)
      shoot(ctx, w, "standard", scheme.rawValue)
    }

    // State 4: Hover on the row right below the selected row ("Design review")
    if let r = d.e2eSidebarRowFrame(tabID: review.id.uuidString) {
      for scheme in schemes {
        app.colorScheme = scheme
        await ctx.sleep(0.7)
        await E2EInput.hover(to: NSPoint(x: r.midX, y: r.midY), in: w)
        await ctx.sleep(0.7)
        shoot(ctx, w, "hover", scheme.rawValue)
      }
      await E2EInput.hover(to: away, in: w)
      await ctx.sleep(0.4)
    }

    // --- State 2: Folders & Dividers (pinned open folder above hairline + open folder with divider + closed folder + sibling) ---
    await d.e2eSelectWorkspace(id: research.id.uuidString)
    try await ctx.waitUntil("Research current", timeout: 3) { app.currentWorkspace === research }

    let pDoc1 = try await makeTab(ctx, d, app, ws: research, name: "API guide")
    let pDoc2 = try await makeTab(ctx, d, app, ws: research, name: "Architecture")
    let overview = try await makeTab(ctx, d, app, ws: research, name: "Overview")
    let r1 = try await makeTab(ctx, d, app, ws: research, name: "Typography guide")
    let r2 = try await makeTab(ctx, d, app, ws: research, name: "Layout notes")
    let r3 = try await makeTab(ctx, d, app, ws: research, name: "Color tokens")
    let a1 = try await makeTab(ctx, d, app, ws: research, name: "Old spec")
    let a2 = try await makeTab(ctx, d, app, ws: research, name: "Meeting log")
    let a3 = try await makeTab(ctx, d, app, ws: research, name: "Q3 plan")
    let scratch = try await makeTab(ctx, d, app, ws: research, name: "Scratchpad")
    let keepResearch = Set([pDoc1, pDoc2, overview, r1, r2, r3, a1, a2, a3, scratch].map(\.id))
    for extra in research.tabs where !keepResearch.contains(extra.id) { await d.e2eCloseTab(id: extra.id.uuidString) }

    if let pinnedFolder = app.actions.createFolder(in: research, name: "Docs", pinned: true) {
      app.actions.togglePin(pDoc1, notify: false)
      app.actions.togglePin(pDoc2, notify: false)
      app.actions.move([pDoc1, pDoc2], into: pinnedFolder)
    }
    var readingFolder: PageFolder?
    if let reading = app.actions.createFolder(in: research, name: "Reading", pinned: false) {
      readingFolder = reading
      app.actions.move([r1, r2, r3], into: reading)
      if let div = app.actions.createDivider(with: [r2, r3], in: reading) {
        app.actions.renameDivider(div, as: "Later")
      }
    }
    if let archive = app.actions.createFolder(in: research, name: "Archive", pinned: false) {
      app.actions.move([a1, a2, a3], into: archive)
      archive.isCollapsed = true
    }
    await d.e2eSelectTab(id: overview.id.uuidString)
    await E2EInput.hover(to: away, in: w)
    await ctx.sleep(0.9)

    logFrames(ctx, d, w, label: "folders", tabs: [
      ("pDoc1", pDoc1), ("pDoc2", pDoc2), ("overview", overview), ("r1", r1), ("r2", r2), ("r3", r3), ("scratch", scratch),
    ])
    for scheme in schemes {
      app.colorScheme = scheme
      await ctx.sleep(0.8)
      shoot(ctx, w, "folders", scheme.rawValue)
    }
    if let readingFolder, let fr = E2EViewFrames.frame("folderRow.\(readingFolder.id.uuidString)", in: w) {
      for scheme in schemes {
        app.colorScheme = scheme
        await ctx.sleep(0.6)
        await E2EInput.hover(to: NSPoint(x: fr.midX, y: fr.midY), in: w)
        await ctx.sleep(0.6)
        shoot(ctx, w, "folders-hover", scheme.rawValue)
      }
      await E2EInput.hover(to: away, in: w)
      await ctx.sleep(0.4)
    }

    // --- State 3: Split with pinned page SELECTED right under "Main" + hairline → New Main Page → YouTube + open folder → Side ---
    await d.e2eSelectWorkspace(id: builder.id.uuidString)
    try await ctx.waitUntil("Builder current", timeout: 3) { app.currentWorkspace === builder }

    let mPinned = try await makeTab(ctx, d, app, ws: builder, name: "Infisical")
    let m1 = try await makeTab(ctx, d, app, ws: builder, name: "YouTube")
    let mf1 = try await makeTab(ctx, d, app, ws: builder, name: "Sidebar rows")
    let mf2 = try await makeTab(ctx, d, app, ws: builder, name: "Settings")
    let s1 = try await makeTab(ctx, d, app, ws: builder, name: "Preview", inSide: true)
    let s2 = try await makeTab(ctx, d, app, ws: builder, name: "Checklist", inSide: true)
    let keepBuilder = Set([mPinned, m1, mf1, mf2, s1, s2].map(\.id))
    for extra in builder.tabs where !keepBuilder.contains(extra.id) { await d.e2eCloseTab(id: extra.id.uuidString) }

    app.actions.togglePin(mPinned, notify: false)
    if let comp = app.actions.createFolder(in: builder, name: "Components", pinned: false) {
      app.actions.move([mf1, mf2], into: comp)
    }
    await d.e2eSelectTab(id: s1.id.uuidString)
    await d.e2eSelectTab(id: mPinned.id.uuidString)
    await E2EInput.hover(to: away, in: w)
    await ctx.sleep(0.9)

    logFrames(ctx, d, w, label: "split", tabs: [
      ("mPinned", mPinned), ("m1", m1), ("mf1", mf1), ("mf2", mf2), ("s1", s1), ("s2", s2),
    ])
    for scheme in schemes {
      app.colorScheme = scheme
      await ctx.sleep(0.8)
      shoot(ctx, w, "split", scheme.rawValue)
    }

    // --- State 5: Split without pinned pages ("Main" → hairline → New Main Page → selected Spec doc → Side) ---
    await d.e2eSelectWorkspace(id: splitEmpty.id.uuidString)
    try await ctx.waitUntil("Split Clean current", timeout: 3) { app.currentWorkspace === splitEmpty }

    let se1 = try await makeTab(ctx, d, app, ws: splitEmpty, name: "Spec doc")
    let se2 = try await makeTab(ctx, d, app, ws: splitEmpty, name: "Roadmap")
    let ses1 = try await makeTab(ctx, d, app, ws: splitEmpty, name: "Notes", inSide: true)
    let keepSplitEmpty = Set([se1, se2, ses1].map(\.id))
    for extra in splitEmpty.tabs where !keepSplitEmpty.contains(extra.id) { await d.e2eCloseTab(id: extra.id.uuidString) }

    await d.e2eSelectTab(id: ses1.id.uuidString)
    await d.e2eSelectTab(id: se1.id.uuidString)
    await E2EInput.hover(to: away, in: w)
    await ctx.sleep(0.9)

    logFrames(ctx, d, w, label: "split-unpinned", tabs: [("se1", se1), ("se2", se2), ("ses1", ses1)])
    for scheme in schemes {
      app.colorScheme = scheme
      await ctx.sleep(0.8)
      shoot(ctx, w, "split-unpinned", scheme.rawValue)
    }

    // Optional extras (`DEW_E2E_PIXEL_EXTRAS=1`): Spacious counterparts + Settings › Appearance › Look row.
    guard ProcessInfo.processInfo.environment["DEW_E2E_PIXEL_EXTRAS"] == "1" else { return }

    app.sidebarSpacing = .spacious
    await ctx.sleep(0.6)
    for (ws, label, select) in [(work, "spacious-standard", spec), (research, "spacious-folders", overview), (builder, "spacious-split", mPinned)] {
      await d.e2eSelectWorkspace(id: ws.id.uuidString)
      try await ctx.waitUntil("\(label) current", timeout: 3) { app.currentWorkspace === ws }
      await d.e2eSelectTab(id: select.id.uuidString)
      await E2EInput.hover(to: away, in: w)
      await ctx.sleep(0.7)
      for scheme in schemes {
        app.colorScheme = scheme
        await ctx.sleep(0.7)
        shoot(ctx, w, label, scheme.rawValue)
      }
    }

    app.sidebarSpacing = .default
    await d.e2eSelectWorkspace(id: work.id.uuidString)
    if let env = app.commandSystem?.env {
      for scheme in schemes {
        app.colorScheme = scheme
        env.modals.dismiss()
        await ctx.sleep(0.3)
        env.modals.present(.accountPreferences(.appearance))
        _ = await ctx.poll(timeout: 4) { UIAnchors.frame("preferences.appearance.list", in: w) != nil }
        await ctx.sleep(0.5)
        if let listFrame = UIAnchors.frame("preferences.appearance.list", in: w),
           let root = w.contentView?.superview ?? w.contentView,
           let scroll = findScrollView(covering: listFrame, in: root, window: w) {
          let maxY = max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height)
          scroll.contentView.scroll(to: NSPoint(x: 0, y: min(320, maxY)))
          scroll.reflectScrolledClipView(scroll.contentView)
        }
        await E2EInput.hover(to: away, in: w)
        await ctx.sleep(0.8)
        let full = NSRect(origin: .zero, size: w.contentView?.bounds.size ?? contentSize)
        shoot(ctx, w, "settings-appearance", scheme.rawValue, rect: full)
      }
      env.modals.dismiss()
    }
  }

  static func findScrollView(covering target: NSRect, in view: NSView, window: NSWindow) -> NSScrollView? {
    if let scroll = view as? NSScrollView {
      let f = scroll.convert(scroll.bounds, to: nil)
      if abs(f.minX - target.minX) < 4 && abs(f.minY - target.minY) < 4 && abs(f.width - target.width) < 4 { return scroll }
    }
    for sub in view.subviews {
      if let hit = findScrollView(covering: target, in: sub, window: window) { return hit }
    }
    return nil
  }
}
