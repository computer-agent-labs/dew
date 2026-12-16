#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

extension UISuites {
  /// A file dragged from Finder or another app onto a page that takes drops reaches the page, wherever the sidebar is.
  /// AppKit gives a drag to the frontmost view under the pointer that registered for its types, whatever that view's
  /// `hitTest` says, so a window-sized view registered for files takes every file drag over the page. The test asks
  /// AppKit which view it would hand a file drag over the page's middle, then drags and drops a file there as AppKit
  /// does, and reads what the page got.
  func addPageFileDropTests(_ s: E2ESuite) {
    s.test("page file drop: a file dropped on the page reaches it with the sidebar on the left, at the top and at the bottom",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let findTarget = NSSelectorFromString("_findDragTargetFrom:")
      guard w.responds(to: findTarget) else {
        ctx.expect(false, "AppKit picks a drag's target with _findDragTargetFrom:", "the window doesn't answer it")
        return
      }
      Self.isolatePrivateFavoriteFixtures(ctx, app)
      let favoritesBefore = Set(app.library.allFavorites.map(\.id))
      let placement = app.sidebarPlacement
      let (floating, shown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      let (rows, frame) = (app.preferences.favoriteRows, w.frame)
      ctx.onCleanup {
        app.sidebar.stripDropDown = nil
        Self.removeFavorites(app, except: favoritesBefore)
        app.preferences.favoriteRows = rows
        app.sidebarPlacement = placement
        app.setLeftPanel(showing: shown, floating: floating)
        w.setFrame(frame, display: true)
      }
      await ctx.classicSidebarSwitchShown()
      let ids = try await ctx.workspace(d, "Page file drop", tree: [("drop", []), ("in folder", [])],
                                        urls: [try ctx.fixture("/drop/files.html"), try ctx.fixture("/nav/a.html")])
      await d.e2eSelectWorkspace(id: ids.ws)
      let workspace = try ctx.unwrap(app.library.workspaces.first { $0.id.uuidString == ids.ws }, "workspace")
      let dropTab = try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == ids["drop"] }, "the drop page")
      app.actions.goToTab(dropTab)
      let browser = try await ctx.readyBrowser(d, w, ids["drop"])
      let folder = try ctx.unwrap(app.actions.createFolder(in: workspace), "folder")
      app.actions.move([try ctx.unwrap(workspace.tabs.first { $0.id.uuidString == ids["in folder"] }, "the folder's page")], into: folder)
      let pages = Set(workspace.tabs.map(\.id))
      app.setLeftPanel(showing: true, floating: false)
      let page = browser.view

      let file = FileManager.default.temporaryDirectory.appendingPathComponent("dew-drop-\(Int.random(in: 1000...9999)).png")
      try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        .write(to: file)
      ctx.onCleanup { try? FileManager.default.removeItem(at: file) }
      let files = NSPasteboard(name: .init("dew-e2e-page-drop-\(UUID().uuidString)"))
      files.clearContents()
      files.writeObjects([file as NSURL])
      let links = NSPasteboard(name: .init("dew-e2e-page-drop-link-\(UUID().uuidString)"))
      links.clearContents()
      links.writeObjects([try ctx.fixture("/nav/b.html") as NSURL])
      ctx.onCleanup {
        files.releaseGlobally()
        links.releaseGlobally()
      }

      /// The view AppKit hands a drag at `info`'s point, as it looks for one.
      @MainActor func target(_ info: NSDraggingInfo) -> NSView? {
        w.perform(findTarget, with: info)?.takeUnretainedValue() as? NSView
      }
      @MainActor func strip(of view: NSView?) -> SidebarStrip? {
        var v = view
        while let next = v, !(next is SidebarStrip) { v = next.superview }
        return v as? SidebarStrip
      }
      /// A link dragged and dropped at `point` (window coordinates) through the view AppKit picks there: the strip takes
      /// it, and opens it as a page (`opens`) or refuses it.
      @MainActor func dropLink(_ what: String, at point: NSPoint, opens: Bool) {
        let info = PageDropDraggingInfo(window: w, location: point, pasteboard: links)
        let view = target(info)
        ctx.log("\(what): AppKit's drop target is \(view.map { "\(type(of: $0))" } ?? "none")")
        ctx.expect(strip(of: view) != nil, "\(what): a link dragged there goes to the strip", view.map { "\(type(of: $0))" } ?? "none")
        let dest = view as? NSDraggingDestination
        let op = dest?.draggingEntered?(info) ?? []
        let before = workspace.tabs.count
        let performed = op != [] && (dest?.performDragOperation?(info) ?? false)
        ctx.expectEqual(op, opens ? .copy : [], "\(what): the strip \(opens ? "offers a copy" : "refuses the link")")
        ctx.expectEqual(performed, opens, "\(what): the drop \(opens ? "is performed" : "isn't performed")")
        ctx.expectEqual(workspace.tabs.count, before + (opens ? 1 : 0), "\(what): \(opens ? "a page opens" : "no page opens")")
      }

      /// The panel tagged `tag` once it's open: over the page and no longer moving (it grows out of its pill or button).
      @MainActor func settledPanel(_ tag: String, _ what: String) async throws -> NSRect {
        var last = NSRect.null
        try await ctx.waitUntil("\(what) is open over the page", timeout: 5, poll: 0.1) {
          guard let now = E2EViewFrames.frame(tag, in: w) else { return false }
          defer { last = now }
          return now == last && now.height > 40 && now.intersects(page.convert(page.bounds, to: nil))
        }
        ctx.log("\(what): \(last)")
        return last
      }

      for where_ in [SidebarPlacement.left, .top, .bottom] {
        app.sidebar.stripDropDown = nil
        app.actions.goToTab(dropTab)
        app.sidebarPlacement = where_
        try await Self.waitForSidebar(ctx, w, where_, page: page)
        try await ctx.waitUntil("the drop page is shown", timeout: 5) { ctx.isDisplayed(d, w, ids["drop"]) }
        _ = try await ctx.js(browser, "(window.__result.drop = null, window.__result.dragover = 0, 1)")
        let point = page.convert(NSPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil)
        let info = PageDropDraggingInfo(window: w, location: point, pasteboard: files)

        // The views registered for a file drag under the point, front to back, as AppKit would look for one.
        var registered: [String] = []
        func walk(_ v: NSView) {
          guard !v.isHidden else { return }
          for sub in v.subviews.reversed() { walk(sub) }
          if !v.registeredDraggedTypes.isEmpty, v.convert(v.bounds, to: nil).contains(point) {
            registered.append("\(type(of: v)) \(NSStringFromRect(v.convert(v.bounds, to: nil)))")
          }
        }
        if let frame = w.contentView?.superview { walk(frame) }
        let found = target(info)
        let targetName = found.map { "\(type(of: $0))" } ?? "none"
        ctx.log("\(where_.rawValue): AppKit's drop target over the page is \(targetName); registered there, front first: \(registered)")
        ctx.expect(found.map { $0.isDescendant(of: page) } == true,
                   "\(where_.rawValue): a file drag over the page goes to the page", "it goes to \(targetName)")

        // Drag and drop the file there as AppKit does: entered, updated, then perform once a copy is offered.
        if let dest = found as? NSDraggingDestination {
          var op = dest.draggingEntered?(info) ?? []
          await ctx.sleep(0.3)
          op = dest.draggingUpdated?(info) ?? op
          await ctx.sleep(0.3)
          op = dest.draggingUpdated?(info) ?? op
          var performed = false
          if op != [] {
            _ = dest.prepareForDragOperation?(info)
            performed = dest.performDragOperation?(info) ?? false
            dest.concludeDragOperation?(info)
          } else {
            dest.draggingExited?(info)
          }
          var got: JSONValue = .null
          for _ in 0..<15 {
            got = try await ctx.js(browser, "JSON.stringify(window.__result.drop || null)")
            if case .string(let s) = got, s != "null" { break }
            await ctx.sleep(0.2)
          }
          let overs = try await ctx.js(browser, "String(window.__result.dragover || 0)")
          ctx.log("\(where_.rawValue): op \(op.rawValue), performed \(performed), page dragover \(overs), page drop \(got)")
          if case .string(let names) = got {
            ctx.expect(names.contains(file.lastPathComponent), "\(where_.rawValue): the page's drop event has the file", names)
          } else {
            ctx.expect(false, "\(where_.rawValue): the page's drop event has the file", "\(got)")
          }
        }
        guard where_ != .left else { continue }

        // The strip's own drops: a link on a pill, an open folder's drawer and the All Pages list opens as a page (each
        // shown, so the drop page goes behind). First, just beside the drawer's panel, in the room its shadow takes, a
        // drag goes to the page.
        app.sidebar.stripDropDown = folder.id
        let drawer = try await settledPanel("strip.drawer", "the folder's drawer")
        // 8 pt past the panel's edge on whichever side is over the page: below it at the top, above it at the bottom.
        let pageRect = page.convert(page.bounds, to: nil)
        let beside = try ctx.unwrap([NSPoint(x: drawer.midX, y: drawer.minY - 8), NSPoint(x: drawer.midX, y: drawer.maxY + 8),
                                     NSPoint(x: drawer.maxX + 8, y: drawer.minY + 20)].first { pageRect.contains($0) },
                                    "a spot over the page 8 pt from the drawer's panel")
        let besideTarget = target(PageDropDraggingInfo(window: w, location: beside, pasteboard: files))
        ctx.expect(besideTarget.map { $0.isDescendant(of: page) } == true,
                   "\(where_.rawValue): 8 pt beside the drawer's panel, a file drag goes to the page",
                   "\(besideTarget.map { "\(type(of: $0))" } ?? "none") at \(beside), the page \(page.convert(page.bounds, to: nil))")
        dropLink("\(where_.rawValue), the folder's drawer", at: NSPoint(x: drawer.midX, y: drawer.midY), opens: true)
        app.sidebar.stripDropDown = nil
        try await ctx.waitUntil("the folder's drawer is closed", timeout: 3) { E2EViewFrames.frame("strip.drawer", in: w) == nil }
        let pill = try ctx.unwrap(E2EViewFrames.frame("strip.pill.\(ids["drop"])", in: w), "the page's pill")
        dropLink("\(where_.rawValue), a pill", at: NSPoint(x: pill.midX, y: pill.midY), opens: true)
        app.sidebar.stripDropDown = SidebarUIState.stripAllPagesID
        let list = try await settledPanel("strip.allPages.list", "the All Pages list")
        dropLink("\(where_.rawValue), the All Pages list", at: NSPoint(x: list.midX, y: list.midY), opens: true)
        app.sidebar.stripDropDown = nil
        for tab in workspace.tabs where !pages.contains(tab.id) { app.actions.removeTab(tab, canUndo: false) }
      }

      // The favorites' drawer ("+N") hangs over the page too: a link or a file dropped on it opens nothing and doesn't
      // reach the page behind it.
      app.actions.goToTab(dropTab)
      app.sidebarPlacement = .top
      try await Self.waitForSidebar(ctx, w, .top, page: page)
      app.preferences.favoriteRows = 6
      var n = 400
      while app.library.favorites(for: app.currentWorkspace).count < 9 {
        n += 1
        _ = try ctx.unwrap(app.actions.addFavorite(url: try ctx.fixture("/tab", ["n": "\(n)"]), open: false), "applet \(n)")
      }
      w.setFrame(NSRect(x: frame.minX, y: frame.minY, width: 600, height: frame.height), display: true)
      try await ctx.waitUntil("the +N tile", timeout: 5) { E2EViewFrames.frame("strip.moreFavorites", in: w) != nil }
      let more = try ctx.unwrap(E2EViewFrames.frame("strip.moreFavorites", in: w), "the +N tile")
      await E2EInput.click(at: NSPoint(x: more.midX, y: more.midY), in: w)
      let favorites = try await settledPanel("strip.favoritesDrawer", "the favorites' drawer")
      let onFavorites = NSPoint(x: favorites.midX, y: favorites.midY)
      dropLink("the favorites' drawer", at: onFavorites, opens: false)
      let fileTarget = target(PageDropDraggingInfo(window: w, location: onFavorites, pasteboard: files))
      ctx.expect(strip(of: fileTarget) != nil, "a file dragged over the favorites' drawer doesn't reach the page behind it",
                 fileTarget.map { "\(type(of: $0))" } ?? "none")
    }

    s.test("page file drop: a file dragged from Finder onto the page reaches it with the sidebar on the left and at the top",
           timeout: 90, requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      guard AXIsProcessTrusted() else {
        ctx.log("no Accessibility for this build: Finder's item can't be found, so nothing is dragged")
        ctx.expect(false, "this build may read Finder's window (Accessibility)")
        return
      }
      let placement = app.sidebarPlacement
      let (floating, shown) = (app.layout.leftPanelFloatingEnabled, app.layout.showLeftPanel)
      let frame = w.frame
      ctx.onCleanup {
        app.sidebarPlacement = placement
        app.setLeftPanel(showing: shown, floating: floating)
        w.setFrame(frame, display: true)
      }
      await ctx.classicSidebarSwitchShown()
      let ids = try await ctx.workspace(d, "Page file drop from Finder", tree: [("drop", [])],
                                        urls: [try ctx.fixture("/drop/files.html")])
      await d.e2eSelectWorkspace(id: ids.ws)
      let browser = try await ctx.readyBrowser(d, w, ids["drop"])
      app.setLeftPanel(showing: true, floating: false)

      // A folder with the one file, shown in a Finder window on the screen's left; the window on its right.
      let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dew-drop-\(UUID().uuidString.prefix(8))")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      let file = folder.appendingPathComponent("dew-drop-\(Int.random(in: 1000...9999)).png")
      try Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        .write(to: file)
      ctx.onCleanup { try? FileManager.default.removeItem(at: folder) }
      let screen = try ctx.unwrap(w.screen ?? NSScreen.main, "screen").visibleFrame
      let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
      w.setFrame(NSRect(x: screen.minX + 480, y: screen.minY, width: screen.width - 480, height: screen.height), display: true)
      NSWorkspace.shared.activateFileViewerSelecting([file])
      let finder = try ctx.unwrap(NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first, "Finder")
      let axFinder = AXUIElementCreateApplication(finder.processIdentifier)
      func attribute<T>(_ e: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success else { return nil }
        return v as? T
      }
      func finderWindow() -> AXUIElement? {
        let windows: [AXUIElement] = attribute(axFinder, kAXWindowsAttribute) ?? []
        return windows.first { (attribute($0, kAXTitleAttribute) as String?) == folder.lastPathComponent }
      }
      // The item's icon in that window, in global top-left coordinates (the window server's, as events take them).
      func itemSpot(in window: AXUIElement) -> CGRect? {
        var best: CGRect?
        func visit(_ e: AXUIElement, _ depth: Int) {
          guard depth < 14, best == nil else { return }
          let names = [attribute(e, kAXTitleAttribute) as String?, attribute(e, kAXValueAttribute) as String?,
                       attribute(e, kAXDescriptionAttribute) as String?, attribute(e, kAXFilenameAttribute) as String?]
          let role: String = attribute(e, kAXRoleAttribute) ?? ""
          if names.contains(file.lastPathComponent) || names.contains(file.deletingPathExtension().lastPathComponent),
             role == kAXImageRole || role == kAXTextFieldRole || role == kAXStaticTextRole {
            var origin = CGPoint.zero, size = CGSize.zero
            if let p: AXValue = attribute(e, kAXPositionAttribute), let z: AXValue = attribute(e, kAXSizeAttribute),
               AXValueGetValue(p, .cgPoint, &origin), AXValueGetValue(z, .cgSize, &size), size.width > 4 {
              best = CGRect(origin: origin, size: size)
              return
            }
          }
          for child in (attribute(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] { visit(child, depth + 1) }
        }
        visit(window, 0)
        return best
      }
      var spot: CGRect?
      try await ctx.waitUntil("Finder shows the file in its own window, at the screen's left", timeout: 10) {
        guard let fw = finderWindow() else { return false }
        var origin = CGPoint(x: screen.minX + 20, y: primaryHeight - screen.maxY + 40)
        var size = CGSize(width: 420, height: 360)
        if let p = AXValueCreate(.cgPoint, &origin) { AXUIElementSetAttributeValue(fw, kAXPositionAttribute as CFString, p) }
        if let z = AXValueCreate(.cgSize, &size) { AXUIElementSetAttributeValue(fw, kAXSizeAttribute as CFString, z) }
        spot = itemSpot(in: fw)
        return spot.map { $0.maxX < screen.minX + 470 } ?? false
      }
      let from = try ctx.unwrap(spot, "Finder's item")
      ctx.log("Finder's item is at \(from) (global, top-left origin)")
      let source = CGEventSource(stateID: .hidSystemState)
      func post(_ type: CGEventType, _ p: CGPoint) {
        CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: .left)?.post(tap: .cghidEventTap)
      }

      for where_ in [SidebarPlacement.left, .top] {
        app.sidebarPlacement = where_
        try await Self.waitForSidebar(ctx, w, where_, page: browser.view)
        _ = try await ctx.js(browser, "(window.__result.drop = null, window.__result.dragover = 0, F.shown(), 1)")
        finder.activate()
        await ctx.sleep(0.6)
        let page = browser.view
        let mid = w.convertPoint(toScreen: page.convert(NSPoint(x: page.bounds.midX, y: page.bounds.midY), to: nil))
        let to = CGPoint(x: mid.x, y: primaryHeight - mid.y)
        let start = CGPoint(x: from.midX, y: from.midY)
        // Press on the item, move past the drag threshold, cross to the page, hover there, let go.
        post(.mouseMoved, start)
        await ctx.sleep(0.2)
        post(.leftMouseDown, start)
        await ctx.sleep(0.15)
        for step in 1...6 {
          post(.leftMouseDragged, CGPoint(x: start.x + CGFloat(step) * 3, y: start.y + CGFloat(step) * 2))
          await ctx.sleep(0.03)
        }
        let steps = 40
        for step in 1...steps {
          let t = CGFloat(step) / CGFloat(steps)
          post(.leftMouseDragged, CGPoint(x: start.x + 18 + (to.x - start.x - 18) * t, y: start.y + 12 + (to.y - start.y - 12) * t))
          await ctx.sleep(0.02)
        }
        for step in 0..<15 {
          post(.leftMouseDragged, CGPoint(x: to.x + CGFloat(step % 3), y: to.y))
          await ctx.sleep(0.05)
        }
        post(.leftMouseUp, to)
        var got: JSONValue = .null
        for _ in 0..<20 {
          got = try await ctx.js(browser, "JSON.stringify(window.__result.drop || null)")
          if case .string(let s) = got, s != "null" { break }
          await ctx.sleep(0.2)
        }
        let overs = try await ctx.js(browser, "String(window.__result.dragover || 0)")
        ctx.log("\(where_.rawValue): a drag from Finder, page dragover \(overs), page drop \(got)")
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        await ctx.sleep(0.5)
        ctx.capture(w, "finder drop - sidebar \(where_.rawValue)")
        if case .string(let names) = got {
          ctx.expect(names.contains(file.lastPathComponent), "\(where_.rawValue): the page's drop event has the file from Finder", names)
        } else {
          ctx.expect(false, "\(where_.rawValue): the page's drop event has the file from Finder", "\(got)")
        }
      }
    }
  }
}

extension UISuites {
  /// Waits for the sidebar to be in its `placement` (the strip's height at the top or bottom, the column's on the side)
  /// and the page to stop moving.
  @MainActor
  static func waitForSidebar(_ ctx: E2EContext, _ w: NSWindow, _ placement: SidebarPlacement, page: NSView) async throws {
    try await ctx.waitUntil("the sidebar is \(placement.rawValue)", timeout: 5) {
      let strip = E2EViewFrames.frame("sidebar", in: w).map { abs($0.height - ShellGeometry.stripHeight) < 1 } ?? false
      return strip == (placement != .left)
    }
    var last = NSRect.null
    try await ctx.waitUntil("the page stops moving", timeout: 5, poll: 0.1) {
      let now = page.convert(page.bounds, to: nil)
      defer { last = now }
      return now == last
    }
  }
}

private final class PageDropDraggingInfo: NSObject, NSDraggingInfo {
  private let window: NSWindow
  private let location: NSPoint
  private let pasteboard: NSPasteboard

  init(window: NSWindow, location: NSPoint, pasteboard: NSPasteboard) {
    self.window = window
    self.location = location
    self.pasteboard = pasteboard
  }

  var draggingDestinationWindow: NSWindow? { window }
  var draggingSourceOperationMask: NSDragOperation { [.copy, .link, .generic] }
  var draggingLocation: NSPoint { location }
  var draggedImageLocation: NSPoint { location }
  var draggedImage: NSImage? { nil }
  var draggingPasteboard: NSPasteboard { pasteboard }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 4243 }
  var draggingFormation: NSDraggingFormation { get { .default } set {} }
  var animatesToDestination: Bool { get { false } set {} }
  var numberOfValidItemsForDrop: Int { get { 1 } set {} }
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func enumerateDraggingItems(options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                              classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                              using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
  func resetSpringLoading() {}
}
