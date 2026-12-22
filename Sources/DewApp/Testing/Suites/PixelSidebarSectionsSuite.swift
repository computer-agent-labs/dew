#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Focused 2x real-app capture suite for how the sidebar's sections share the list: Pinned, Unpinned and Side pages, each
/// none / few / many, in a short and a tall window, at both spacing stops, light and dark. It records only: every shot
/// written and not blank. Each state's list, parts, section rows and how many rows of each section are fully in view
/// are logged (`sections {…}` lines) and written to `sections.jsonl` beside the shots. Explicit only:
/// `pixel-sidebar-sections`.
final class PixelSidebarSectionsSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-sidebar-sections", explicitOnly: true) { s in
      s.summary = "Sidebar section sizing captures: pinned / unpinned / Side counts x window height x spacing (light & dark)."
      let needs: Set<E2ERequirement> = [.shellDriver, .captures, .fixtures, .foreground]
      s.test("section matrix", timeout: 2200, requires: needs) { ctx in
        try await PixelSidebarSections.run(ctx)
      }
    }]
  }
}

@MainActor
private enum PixelSidebarSections {
  static let area = "sidebar-sections"
  static let schemes: [ColorSchemeSetting] = [.dark, .light]
  static let stops: [SidebarSpacing] = [.default, .spacious]
  static let width: CGFloat = 1200
  static let shortHeight: CGFloat = 720
  static let tallFloor: CGFloat = 1000
  static let sidebarWidth: CGFloat = 260
  static let pinCounts = [0, 3, 14]
  static let unpinCounts = [0, 3, 15]
  static let sideCounts = [0, 2, 10]

  /// Pinned pages: the first three for "few"; for "many", all eight and an open folder of six.
  static let pinnedNames = ["Inbox", "Linear: Sprint board", "Figma: Sidebar v4", "Stripe Dashboard", "Calendar",
                            "Notion: Team wiki", "GitHub Pull requests", "Slack"]
  static let folderName = "Finance"
  static let folderNames = ["Bank", "Cards", "Bookkeeping", "Invoices", "Budget", "Payroll"]
  static let unpinnedNames = ["Hacker News", "The Verge", "How to center a div in 2026 - Stack Overflow", "YouTube", "Weather",
                              "Apple Developer Documentation", "Google Docs: Q1 planning", "Amazon.com: Shopping cart",
                              "Wikipedia: Lighthouse", "Maps", "Reddit: r/macapps", "Release checklist", "Airbnb",
                              "Spotify", "Translate"]
  static let sideNames = ["Docs preview", "Checklist", "CI logs", "Notes", "Release notes draft", "Terminal output",
                          "Design tokens", "Calendar invite", "Analytics", "Support queue"]

  static func write(_ ctx: E2EContext, _ image: CGImage, _ path: String) -> Bool {
    if E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures { return false }
    guard ctx.environmentBlock == nil else { ctx.log("pixel \(path): not kept (ENV)"); return false }
    let url = root(ctx).appendingPathComponent(path + ".png")
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let png = E2ECapture.pngData(image) else { return false }
    do { try png.write(to: url) } catch { ctx.log("pixel \(path): write failed \(error)"); return false }
    ctx.log("pixel \(path): \(image.width)×\(image.height)")
    return true
  }

  static func root(_ ctx: E2EContext) -> URL {
    ctx.runner.outputDirectory.appendingPathComponent("artifacts", isDirectory: true)
      .appendingPathComponent("pixel", isDirectory: true)
      .appendingPathComponent(area, isDirectory: true)
  }

  /// Whether `image` is one flat color (no row, no text): its brightest and darkest samples on a 24 x 96 grid within 6.
  static func isBlank(_ image: CGImage) -> Bool {
    let (w, h) = (24, 96)
    var px = [UInt8](repeating: 0, count: w * h)
    guard let gc = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return true }
    gc.interpolationQuality = .low
    gc.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return Int(px.max() ?? 0) - Int(px.min() ?? 0) < 6
  }

  /// The sidebar column, the window's full height.
  static func sidebarRect(_ w: NSWindow) -> NSRect {
    NSRect(x: 0, y: 0, width: sidebarWidth + 16, height: w.contentView?.bounds.height ?? shortHeight)
  }

  static func makeTab(_ ctx: E2EContext, _ d: any E2EShellDriving, _ app: AppState, ws: Workspace, name: String,
                      inSide: Bool = false) async throws -> BrowserTab {
    let url = try ctx.fixture("/tab", ["n": name])
    if inSide {
      let tab = try ctx.unwrap(app.actions.createTab(in: ws, url: url, switchToTab: false, displayInSideView: true), "side \(name)")
      tab.overriddenTitle = name
      return tab
    }
    let id = await d.e2eCreateTab(url: url, workspaceID: ws.id.uuidString, parentID: nil, select: false)
    let tab = try ctx.unwrap(UUID(uuidString: id).flatMap { app.library.tab(withID: $0) }, "page \(name)")
    tab.overriddenTitle = name
    return tab
  }

  // MARK: - Measuring

  /// A rect in `view`, as top / height from the window content's top edge.
  static func place(_ rect: NSRect, in view: NSView, _ content: NSView) -> (top: CGFloat, height: CGFloat) {
    let r = content.convert(rect, from: view)
    return (content.isFlipped ? r.minY : content.bounds.height - r.maxY, r.height)
  }

  static func round1(_ v: CGFloat) -> Double { (Double(v) * 10).rounded() / 10 }

  /// What is measured for the state on screen: the list's frame, each part's top and height, where each
  /// section's label, hairline and New … row are, the copies stuck on the parts' edges, and per section how many of its
  /// rows (pages, folders) are fully in view and how much of its rows' height shows.
  static func measure(_ app: AppState, _ w: NSWindow, state: String, extra: [String: Any]) -> [String: Any] {
    var out = extra
    out["state"] = state
    guard let list = app.dragController.tabList, let container = list.container, let content = w.contentView else {
      out["error"] = "no list"
      return out
    }
    out["windowContentHeight"] = round1(content.bounds.height)
    let listPlace = place(container.bounds, in: container, content)
    out["list"] = ["top": round1(listPlace.top), "height": round1(listPlace.height)]

    func partInfo(_ part: TabListContainerView.Part) -> [String: Any]? {
      guard !part.scroll.isHidden, part.frame.height > 0.5 else { return nil }
      let p = place(part.frame, in: container, content)
      var info: [String: Any] = ["top": round1(p.top), "height": round1(p.height),
                                 "offset": round1(part.scroll.contentView.bounds.minY)]
      if let sticky = part.sticky {
        info["sticky"] = ["section": sticky.section.rawValue, "top": round1(p.top + sticky.top), "height": round1(sticky.height),
                          "titleHeight": round1(sticky.titleHeight)]
      }
      if let label = part.label {
        info["stuckLabel"] = ["section": label.section.rawValue, "top": round1(p.top + label.top), "height": round1(label.height)]
      }
      return info
    }
    var parts: [String: Any] = [:]
    if let pinned = partInfo(container.pinned) { parts["pinned"] = pinned }
    if let main = partInfo(container.main) { parts["main"] = main }
    if let side = partInfo(container.side) { parts["side"] = side }
    out["parts"] = parts

    let rows = list.rows
    let sideStart = list.sideStart
    let actionsIndex = rows.firstIndex { $0.kind == .actions }
    let newMainIndex = rows.firstIndex { if case .createPage(let s) = $0.kind { return s == .main || s == nil } else { return false } }
    let pinnedEnd = actionsIndex ?? newMainIndex ?? sideStart

    /// A row's frame from the window's top, and how much of it shows: under the part's stuck label, above its bottom.
    func rowPlace(_ i: Int) -> (top: CGFloat, height: CGFloat, shown: CGFloat, full: Bool)? {
      guard let (table, row) = list.place(ofRow: i), row < table.numberOfRows else { return nil }
      let r = table.rect(ofRow: row)
      var visible = table.visibleRect
      if let labelBottom = list.stuckLabelBottom(in: table), labelBottom > visible.minY {
        visible.size.height = max(0, visible.maxY - labelBottom)
        visible.origin.y = labelBottom
      }
      let shownPart = r.intersection(visible)
      let shown = shownPart.isNull ? 0 : shownPart.height
      let p = place(r, in: table, content)
      return (p.top, p.height, shown, shown >= r.height - 0.5)
    }

    var chrome: [String: Any] = [:]
    func chromeRow(_ key: String, _ index: Int?) {
      guard let index, let p = rowPlace(index) else { return }
      chrome[key] = ["top": round1(p.top), "height": round1(p.height), "shown": round1(p.shown)]
    }
    chromeRow("mainLabel", rows.firstIndex { $0.kind == .header(.main) })
    chromeRow("hairline", actionsIndex)
    chromeRow("newPage", newMainIndex)
    chromeRow("sideLabel", rows.firstIndex { $0.kind == .header(.side) })
    chromeRow("newSidePage", rows.firstIndex { $0.kind == .createPage(.side) })
    out["chrome"] = chrome

    func isContent(_ row: SidebarRow) -> Bool {
      switch row.kind {
      case .tab, .folder, .divider: return true
      default: return false
      }
    }
    func section(_ indexes: [Int]) -> [String: Any] {
      var visible = 0, partial = 0
      var shown: CGFloat = 0
      var firstTop: CGFloat?, lastBottom: CGFloat?
      for i in indexes {
        guard let p = rowPlace(i) else { continue }
        if p.full { visible += 1 } else if p.shown > 0.5 { partial += 1 }
        shown += p.shown
        if firstTop == nil { firstTop = p.top }
        lastBottom = p.top + p.height
      }
      var info: [String: Any] = ["rows": indexes.count, "visible": visible, "partial": partial, "shownHeight": round1(shown)]
      if let firstTop, let lastBottom { info["top"] = round1(firstTop); info["bottom"] = round1(lastBottom) }
      return info
    }
    let pinned = (0..<min(pinnedEnd, rows.count)).filter { isContent(rows[$0]) }
    let unpinnedStart = (newMainIndex ?? pinnedEnd) + 1
    let unpinned = unpinnedStart < sideStart ? (unpinnedStart..<sideStart).filter { isContent(rows[$0]) } : []
    let side = sideStart < rows.count ? (sideStart..<rows.count).filter { isContent(rows[$0]) } : []
    out["sections"] = ["pinned": section(pinned), "unpinned": section(unpinned), "side": section(side)]
    out["rowKinds"] = rows.map { row -> String in
      switch row.kind {
      case .header(let s): return "label:\(s.rawValue)"
      case .actions: return "hairline"
      case .createPage(let s): return "new:\(s?.rawValue ?? "-")"
      case .tab(_, let s): return "page:\(s.rawValue)"
      case .folder: return "folder"
      case .divider: return "divider"
      case .emptyDropArea(let s): return "empty:\(s.rawValue)"
      default: return "other"
      }
    }
    return out
  }

  static func appendLine(_ ctx: E2EContext, _ line: String) {
    if E2EPrivacy.enabled && !E2EPrivacy.keepsCaptures { return }
    let url = root(ctx).appendingPathComponent("sections.jsonl")
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let data = (line + "\n").data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: url) {
      handle.seekToEndOfFile()
      handle.write(data)
      try? handle.close()
    } else {
      try? data.write(to: url)
    }
  }

  // MARK: - Run

  /// Every list part scrolled to its top.
  static func scrollToTop(_ app: AppState) {
    guard let container = app.dragController.tabList?.container else { return }
    for part in container.parts where !part.scroll.isHidden {
      let clip = part.scroll.contentView
      clip.scroll(to: NSPoint(x: clip.bounds.minX, y: -part.scroll.contentInsets.top))
      part.scroll.reflectScrolledClipView(clip)
    }
  }

  static func run(_ ctx: E2EContext) async throws {
    if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    try workspaceRowOn(ctx, app)

    let previousScheme = app.preferences.colorScheme
    let previousSpacing = app.sidebarSpacing
    let previousSize = w.contentView?.bounds.size ?? NSSize(width: width, height: shortHeight)
    let previousWidth = app.layout.leftPanelWidth
    let previousShown = app.layout.sidebarVisible
    let previousFloating = app.layout.leftPanelFloatingEnabled
    let previousPlacement = app.sidebarPlacement
    let previousAddress = app.preferences.addressBarInSidebar
    let start = app.currentWorkspace
    ctx.onCleanup {
      app.sidebarSpacing = previousSpacing
      app.colorScheme = previousScheme
      app.sidebarPlacement = previousPlacement
      app.setBoolPreference(.addressBarInSidebar, previousAddress)
      app.layout.leftPanelWidth = previousWidth
      app.setLeftPanel(showing: previousShown, floating: previousFloating)
      w.setContentSize(previousSize)
      if let start { app.actions.goToWorkspace(start) }
    }

    app.sidebarPlacement = .left
    app.setBoolPreference(.addressBarInSidebar, false)
    app.sidebarSpacing = .default
    app.setLeftPanel(showing: true, floating: false)
    w.setContentSize(NSSize(width: width, height: shortHeight))
    try await PixelScreen.moveToTwoX(w, ctx)
    app.layout.leftPanelWidth = sidebarWidth
    app.colorScheme = .light
    await ctx.sleep(0.6)

    // The tall window: as tall as the screen allows under its menu bar, 8 pt from its top and bottom edges. The Dock may
    // cover the window's bottom on screen; the shots are of the window's own pixels.
    let fallback = NSRect(x: 0, y: 0, width: 1600, height: 1200)
    let area = PixelScreen.area(of: w, fallback: fallback)
    let screenBottom = w.screen?.frame.minY ?? area.minY
    let screenArea = NSRect(x: area.minX, y: screenBottom, width: area.width, height: area.maxY - screenBottom)
    let chrome = w.frame.height - (w.contentView?.bounds.height ?? shortHeight)
    let tallHeight = max(shortHeight, (screenArea.height - 16 - chrome).rounded(.down))
    ctx.log("sections: screen area \(NSStringFromRect(screenArea)), window chrome \(chrome) pt, tall content height \(tallHeight) pt")
    if tallHeight < tallFloor { ctx.log("sections: the tall window is under \(Int(tallFloor)) pt (the screen's room)") }
    let heights: [(String, CGFloat)] = [("short", shortHeight), ("tall", tallHeight)]

    func size(_ height: CGFloat) async {
      w.setContentSize(NSSize(width: width, height: height))
      w.setFrameOrigin(NSPoint(x: screenArea.minX + 8, y: screenArea.maxY - w.frame.height - 8))
      await ctx.sleep(0.5)
    }

    var favorites: [BrowserTab] = []
    for name in ["Mail", "Docs"] {
      if let fav = app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": name]), title: name, open: false) { favorites.append(fav) }
    }
    ctx.onCleanup { for fav in favorites where fav.isFavorite { app.actions.unfavorite(fav) } }

    var made: [Workspace] = []
    ctx.onLateCleanup { for ws in made { await d.e2eDeleteWorkspace(id: ws.id.uuidString) } }

    var written = 0, expected = 0
    var blank: [String] = []
    var previous: Workspace?

    for sideCount in sideCounts {
      for pinCount in pinCounts {
        for unpinCount in unpinCounts {
          let cell = "pin\(pinCount)-unpin\(unpinCount)"
          let ws = app.actions.createWorkspace(title: "Sections", icon: "square.stack.fill", goTo: false)
          made.append(ws)
          await d.e2eSelectWorkspace(id: ws.id.uuidString)
          try await ctx.waitUntil("\(cell) workspace current", timeout: 3) { app.currentWorkspace === ws }
          if let previous {
            await d.e2eDeleteWorkspace(id: previous.id.uuidString)
            made.removeAll { $0 === previous }
          }
          previous = ws

          // Pinned: loose pages first, then (for many) the open folder of six.
          var pinnedTabs: [BrowserTab] = []
          let loose = pinCount >= 14 ? pinnedNames.count : pinCount
          for name in pinnedNames.prefix(loose) { pinnedTabs.append(try await makeTab(ctx, d, app, ws: ws, name: name)) }
          var folderTabs: [BrowserTab] = []
          if pinCount >= 14 {
            for name in folderNames { folderTabs.append(try await makeTab(ctx, d, app, ws: ws, name: name)) }
          }
          var unpinnedTabs: [BrowserTab] = []
          for name in unpinnedNames.prefix(unpinCount) { unpinnedTabs.append(try await makeTab(ctx, d, app, ws: ws, name: name)) }
          var sideTabs: [BrowserTab] = []
          for name in sideNames.prefix(sideCount) { sideTabs.append(try await makeTab(ctx, d, app, ws: ws, name: name, inSide: true)) }
          let keep = Set((pinnedTabs + folderTabs + unpinnedTabs + sideTabs).map(\.id))
          for extra in ws.tabs where !keep.contains(extra.id) { await d.e2eCloseTab(id: extra.id.uuidString) }

          for tab in pinnedTabs { app.actions.togglePin(tab, notify: false) }
          if !folderTabs.isEmpty, let folder = app.actions.createFolder(in: ws, name: folderName, pinned: true) {
            for tab in folderTabs { app.actions.togglePin(tab, notify: false) }
            app.actions.move(folderTabs, into: folder)
            folder.isCollapsed = false
          }
          await ctx.sleep(0.3)

          // Selected: the first pinned page in the list, else the first unpinned one, else the first Side page.
          let rows = app.dragController.tabList?.rows ?? []
          let firstPage: (TabListSection, Bool) -> BrowserTab? = { section, pinnedPart in
            let end = rows.firstIndex { $0.kind == .actions } ?? rows.count
            for (i, row) in rows.enumerated() {
              guard case .tab(let tab, let s) = row.kind, s == section else { continue }
              if section == .main && pinnedPart != (i < end) { continue }
              return tab
            }
            return nil
          }
          let selected = firstPage(.main, true) ?? firstPage(.main, false) ?? firstPage(.side, false)
          if let side = sideTabs.first { await d.e2eSelectTab(id: side.id.uuidString) }
          if let selected {
            await d.e2eSelectTab(id: selected.id.uuidString)
            // (A Side page's browser shows in the split screen's other pane: its load is waited for below.)
            if !sideTabs.contains(where: { $0 === selected }) {
              _ = try? await ctx.readyBrowser(d, w, selected.id.uuidString, fixtureReady: false)
            }
          }
          _ = await ctx.poll(timeout: 6) { !ws.tabs.contains { $0.liveState.isLoading } }
          let away = NSPoint(x: (w.contentView?.bounds.maxX ?? width) - 60, y: (w.contentView?.bounds.midY ?? 300))
          await E2EInput.hover(to: away, in: w)
          ctx.log("sections \(cell) side\(sideCount): selected \(selected?.overriddenTitle ?? "none"), "
                  + "\(ws.tabs.count) pages, loading \(ws.tabs.filter { $0.liveState.isLoading }.count)")

          for (heightName, height) in heights {
            await size(height)
            for stop in stops {
              app.sidebarSpacing = stop
              await ctx.sleep(0.4)
              scrollToTop(app)
              await E2EInput.hover(to: away, in: w)
              await ctx.sleep(0.5)
              let state = "\(heightName)/\(stop.rawValue)/side\(sideCount)/\(cell)"
              let info = measure(app, w, state: state, extra: [
                "height": heightName, "stop": stop.rawValue, "side": sideCount, "pin": pinCount, "unpin": unpinCount,
                "selected": selected?.overriddenTitle ?? "none",
              ])
              if let data = try? JSONSerialization.data(withJSONObject: info, options: [.sortedKeys]),
                 let line = String(data: data, encoding: .utf8) {
                ctx.log("sections \(line)")
                appendLine(ctx, line)
              }
              for scheme in schemes {
                app.colorScheme = scheme
                await ctx.sleep(0.6)
                expected += 1
                let path = "\(state)/\(scheme.rawValue)"
                guard let image = E2ESettledCapture.image(w, name: path).image,
                      let cut = E2ERegion.crop(image, w, sidebarRect(w)) else {
                  ctx.log("pixel \(path): no image")
                  continue
                }
                if isBlank(cut) { blank.append(path) }
                if write(ctx, cut, path) { written += 1 }
              }
            }
          }
        }
      }
    }
    if let previous { app.actions.goToWorkspace(previous) }

    ctx.log("sections: \(written) of \(expected) shots written, \(blank.count) blank, tall \(tallHeight) pt, short \(shortHeight) pt")
    ctx.expect(written == expected && expected == pinCounts.count * unpinCounts.count * sideCounts.count * 2 * 2 * 2,
               "every shot was written (\(written) of \(expected))")
    ctx.expect(blank.isEmpty, "no shot is blank", blank.prefix(5).joined(separator: ", "))
  }
}
