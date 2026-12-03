#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// A workspace switch draws the new workspace's sidebar as it ends up from the first frame that changes: its pinned pages,
/// the line under them and Favorites, with no frame in between (blank rows, the last workspace's rows, a jump). Each
/// switch is recorded as the window server shows it (`E2EWindowStream`), and the sidebar's frames are compared with the
/// last one.
extension UISuites {
  func addSidebarSwitchFlickerTests(_ s: E2ESuite) {
    s.test("sidebar: switching workspaces draws the pinned pages and Favorites as they end up from the first changed frame",
           timeout: 300, requires: [.shellDriver, .fixtures]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording: the switch can't be recorded") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      // Dew's Light theme, for the captures (as it was after).
      let scheme = app.colorScheme
      app.colorScheme = .light
      ctx.onCleanup { app.colorScheme = scheme }
      let film = SwitchFilm(ctx, w, app)

      // Two Favorites (shared, so both workspaces show them), removed after.
      let favoritesBefore = Set(app.library.allFavorites.map(\.id))
      ctx.onCleanup { UISuites.removeFavorites(app, except: favoritesBefore) }
      for path in ["/theme/green.html", "/theme/blue.html"] where app.actions.favoritePlacesLeft >= 1 {
        _ = app.actions.addFavorite(url: try ctx.fixture(path), open: false)
      }

      // A and B have pinned pages (3 and 2), N has none. Every page has a title of its own, so a row that shows another
      // page's title for a frame is seen; A's page in front is its first pinned page, B's and N's a page further down, so
      // the row of the page in front is another row after each switch.
      let a = try await ctx.workspace(d, "Flicker A", tree: (1...7).map { ("fa\($0)", []) })
      let b = try await ctx.workspace(d, "Flicker B", tree: (1...6).map { ("fb\($0)", []) })
      let n = try await ctx.workspace(d, "Flicker N", tree: (1...6).map { ("fn\($0)", []) })
      @MainActor func ws(_ t: E2ETree) throws -> Workspace { try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: t.ws)!), "workspace") }
      @MainActor func page(_ t: E2ETree, _ i: Int) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t.order[i]).flatMap(app.findTab), "page \(i)") }
      let words = ["Mail", "Calendar", "Docs", "Tracker", "Notes", "Design", "Music"]
      for (t, name) in [(a, "Alpha"), (b, "Bravo"), (n, "November")] {
        for i in t.order.indices { try page(t, i).title = "\(name) \(words[i % words.count])" }
      }
      let (wa, wb, wn) = (try ws(a), try ws(b), try ws(n))
      await d.e2eSelectWorkspace(id: a.ws)
      for i in 0..<3 { app.actions.togglePin(try page(a, i), notify: false) }
      app.actions.goToTab(try page(a, 0))
      await d.e2eSelectWorkspace(id: b.ws)
      for i in 0..<2 { app.actions.togglePin(try page(b, i), notify: false) }
      app.actions.goToTab(try page(b, 3))
      await d.e2eSelectWorkspace(id: n.ws)
      app.actions.goToTab(try page(n, 2))
      await ctx.sleep(0.5)

      var results: [SwitchFilm.Result] = []
      @MainActor func go(_ to: Workspace) async { app.actions.goToWorkspace(to) }
      // Visited once each first: the switches below are to workspaces already drawn this launch.
      for t in [wa, wb, wn, wa] { await go(t); await ctx.sleep(0.4) }

      results.append(try await film.record("tile-A-to-B", to: wb) { await go(wb) })
      results.append(try await film.record("tile-B-to-A", to: wa) { await go(wa) })
      results.append(try await film.record("tile-A-to-N", to: wn) { await go(wn) })
      results.append(try await film.record("tile-N-to-A", to: wa) { await go(wa) })

      // ⌃1-9: the workspace's number among those the sidebar draws.
      let drawn = SidebarWorkspaces.shown(in: app.library, window: app.currentWorkspace)
      if let i = drawn.firstIndex(where: { $0 === wb }), i < 9 {
        results.append(try await film.record("number-A-to-B", to: wb) { app.actions.goToWorkspace(number: i + 1) })
      } else {
        ctx.log("B isn't among the first nine workspaces: the number key's switch is the tile's (goToWorkspace)")
        results.append(try await film.record("tile-A-to-B-again", to: wb) { await go(wb) })
      }

      // The bottom bar's recent workspace button: back to the last one (A).
      if let recent = E2EViewFrames.frame("sidebar.bottomWorkspace.recent", in: w) {
        results.append(try await film.record("recent-button-B-to-A", to: wa) {
          await E2EInput.click(at: NSPoint(x: recent.midX, y: recent.midY), in: w)
        })
      } else {
        ctx.log("no recent workspace button in the bottom bar: not recorded")
      }

      // A swipe on the sidebar to the next workspace (A, B and N were made in that order): the rows slide, so it's
      // recorded for the eye, not checked frame by frame. Mid-slide, the previews' line starts with the pin, as the
      // list's does with pinned pages above it (it was drawn without it, so the pin went for the slide and came back).
      if let row = app.workspaceRow {
        await go(wa); await ctx.sleep(0.5)
        let visible = app.library.visibleWorkspacesInThisWindow
        if let i = visible.firstIndex(where: { $0 === wa }), i + 1 < visible.count {
          let target = visible[i + 1]
          let swipe = try await film.record("swipe-A-to-next", to: target, checked: false) {
            guard let token = row.debugBeginSwipe() else { ctx.log("the swipe didn't begin"); await go(target); return }
            // − is the next workspace (`debugSwipe`).
            for step in 1...12 {
              row.debugSwipe(token, amount: -0.05 * CGFloat(step))
              await ctx.sleep(0.016)
              if step == 6 {
                // A (parked under the column) has pinned pages above its line, and so does the next one when it has
                // any. The previews take no anchors, so the swipe view says what their lines drew.
                let current = row.swipe.view?.debugPreviewLineHasPin(at: 0)
                let next = row.swipe.view?.debugPreviewLineHasPin(at: 1)
                let nextPinned = app.preferences.pinnedSectionEnabled && PinnedSection.isShown(in: target)
                ctx.expect(current == true && next == nextPinned,
                           "mid-swipe, the line of a workspace with pinned pages starts with the pin",
                           "A's preview: \(String(describing: current)), the next one's: \(String(describing: next)) (pinned pages: \(nextPinned))")
              }
            }
            row.debugSwipe(token, amount: -0.6, ended: true)
            await ctx.sleep(0.048)
            row.debugSwipe(token, amount: -1, complete: true)
          }
          results.append(swipe)
        }
      }

      // Classic sidebar: the workspace column, the pinned pages in the list without the Pinned section.
      await ctx.classicSidebarOn()
      await go(wa); await ctx.sleep(0.6)
      results.append(try await film.record("classic-A-to-B", to: wb) { await go(wb) })
      results.append(try await film.record("classic-B-to-N", to: wn) { await go(wn) })
      results.append(try await film.record("classic-N-to-A", to: wa) { await go(wa) })

      ctx.attachJSON(results.map(\.json), name: "switch-flicker.json", allowedWhenPrivate: true)
      for r in results {
        ctx.log("\(r.name): \(r.frames) frames, \(r.changes.count) changed at \(r.changes.map { String(format: "%.0f", $0 * 1000) }.joined(separator: ", ")) ms; " +
                "\(r.between.count) between the first and the last: \(r.between.map(\.describe).joined(separator: " | "))")
      }
    }

    // A swipe's preview of a workspace with a Side section, where a page was pinned after the preview was built: its
    // rows are built again (the pinned page above Main's line), not left with the page under New Main Page until the
    // hand-off moves it up. Pinning Main's first page, then the page right under it: neither moves a page in the
    // workspace's order, and a Side section keeps the title's distance to the list.
    s.test("sidebar: a swipe's preview of a workspace with a Side section shows the pages pinned since it was built above Main's line",
           timeout: 200, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, _) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      let row: WorkspaceRowController = app.workspaceRow

      // Home: a pinned page and two more. Projects (made after, so it's the next one): three Main pages and a page in
      // Side, the page in front.
      let h = try await ctx.workspace(d, "Swipe Home", tree: (1...3).map { ("sh\($0)", []) })
      let p = try await ctx.workspace(d, "Swipe Projects", tree: (1...4).map { ("sp\($0)", []) })
      @MainActor func ws(_ t: E2ETree) throws -> Workspace { try ctx.unwrap(app.library.workspace(withID: UUID(uuidString: t.ws)!), "workspace") }
      @MainActor func page(_ t: E2ETree, _ i: Int) throws -> BrowserTab { try ctx.unwrap(UUID(uuidString: t.order[i]).flatMap(app.findTab), "page \(i)") }
      for (i, title) in ["Google", "Home Mail", "Home Docs"].enumerated() { try page(h, i).title = title }
      for (i, title) in ["Doorstep", "Connectors", "Ball Chain", "Microphone"].enumerated() { try page(p, i).title = title }
      let (home, projects) = (try ws(h), try ws(p))
      await d.e2eSelectWorkspace(id: h.ws)
      app.actions.togglePin(try page(h, 0), notify: false)
      app.actions.goToTab(try page(h, 1))
      await d.e2eSelectWorkspace(id: p.ws)
      app.actions.toggleTabInSideView(try page(p, 3))
      app.actions.goToTab(try page(p, 3))
      await ctx.sleep(0.4)
      ctx.log("Projects: \(projects.primaryTabs.count) Main pages, \(projects.secondaryTabs.count) in Side")
      @MainActor func go(_ to: Workspace) async { app.actions.goToWorkspace(to) }
      await go(home)
      let view = try ctx.unwrap(row.swipe.view, "the swipe view")
      try await ctx.waitUntil("the previews are built", timeout: 5) { view.previewsSettledForTesting }
      try ctx.require(view.debugPreviewID(at: 1) == projects.id, "Projects waits as the next workspace",
                      "\(String(describing: view.debugPreviewID(at: 1)))")

      /// The next preview's rows, its pages by title; and whether every one of `pinned` is above Main's line.
      @MainActor func previewRows(_ pinned: [BrowserTab]) -> (ok: Bool, rows: String) {
        let kinds = view.debugPreviewRows(at: 1) ?? []
        let line = kinds.firstIndex(of: "line")
        let ok = line != nil && pinned.allSatisfy { tab in kinds.firstIndex(of: "page:\(tab.id.uuidString)").map { $0 < line! } ?? false }
        let rows = kinds.map { kind in
          kind.hasPrefix("page:") ? (UUID(uuidString: String(kind.dropFirst(5))).flatMap(app.findTab)?.title ?? "?") : kind
        }
        return (ok, rows.joined(separator: ", "))
      }
      for (n, pinned) in [(1, [try page(p, 0)]), (2, [try page(p, 0), try page(p, 1)])] {
        await go(home)
        try await ctx.waitUntil("back on Home, the previews built", timeout: 5) { view.previewsSettledForTesting }
        // Pinned while Projects waits as Home's next workspace (its preview built).
        app.actions.togglePin(pinned[n - 1], notify: false)
        await ctx.sleep(0.4)
        let token = try ctx.unwrap(row.debugBeginSwipe(), "the swipe began")
        for step in 1...12 {
          row.debugSwipe(token, amount: -0.05 * CGFloat(step))
          await ctx.sleep(0.016)
          if step == 8 {
            let (ok, rows) = previewRows(pinned)
            ctx.expect(ok, "mid-swipe, Projects' preview shows its \(n) pinned page(s) above Main's line", rows)
          }
        }
        row.debugSwipe(token, amount: -0.6, ended: true)
        await ctx.sleep(0.048)
        row.debugSwipe(token, amount: -1, complete: true)
        try await ctx.waitUntil("the swipe landed on Projects", timeout: 5) {
          app.currentWorkspace === projects && !row.swipe.isActive && row.swipe.view?.isCovered != true
        }
      }
    }
  }
}

/// Records the window across a workspace switch and reads the sidebar's frames.
@MainActor private struct SwitchFilm {
  let ctx: E2EContext
  let w: NSWindow
  let app: AppState

  init(_ ctx: E2EContext, _ w: NSWindow, _ app: AppState) {
    self.ctx = ctx
    self.w = w
    self.app = app
  }

  struct Between {
    let ms: Double
    /// Of the sidebar's pixels (at 1 a point), how many differ from the last frame.
    let fraction: Double
    /// Where they differ, in points from the sidebar's top left.
    let box: CGRect
    var describe: String {
      String(format: "%.0f ms %.1f%% x %.0f-%.0f y %.0f-%.0f", ms, fraction * 100, box.minX, box.maxX, box.minY, box.maxY)
    }
  }

  struct Result {
    let name: String
    let frames: Int
    /// Seconds from the switch to each frame that changed from the one before.
    let changes: [Double]
    /// The changed frames that are neither the frame before the switch nor the last one.
    let between: [Between]
    let marks: [String: CGRect]
    var json: [String: Any] {
      ["name": name, "frames": frames, "changes_ms": changes.map { ($0 * 1000).rounded() },
       "between": between.map { ["ms": $0.ms.rounded(), "fraction": $0.fraction, "box": [$0.box.minX, $0.box.minY, $0.box.maxX, $0.box.maxY]] },
       "marks": marks.mapValues { [$0.minX, $0.minY, $0.maxX, $0.maxY] }]
    }
  }

  /// Every pixel of `image` drawn at `width` × `height` (RGBA).
  private static func pixels(_ image: CGImage, _ width: Int, _ height: Int) -> [UInt8] {
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: &buffer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return buffer }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return buffer
  }

  /// The fraction of pixels that differ by more than `threshold` levels, and their bounding box (top-left origin).
  private static func diff(_ a: [UInt8], _ b: [UInt8], _ width: Int, _ height: Int, threshold: Int = 10) -> (Double, CGRect) {
    var count = 0, minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
    for y in 0..<height {
      for x in 0..<width {
        let i = (y * width + x) * 4   // memory rows run from the top
        let d = max(abs(Int(a[i]) - Int(b[i])), abs(Int(a[i + 1]) - Int(b[i + 1])), abs(Int(a[i + 2]) - Int(b[i + 2])))
        guard d > threshold else { continue }
        count += 1
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
      }
    }
    guard count > 0 else { return (0, .zero) }
    return (Double(count) / Double(width * height), CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1))
  }

  /// Marks of the sidebar's parts in the last frame, in points from the sidebar's top left.
  private func marks(in sidebar: NSRect) -> [String: CGRect] {
    var out: [String: CGRect] = [:]
    for id in ["applets", "sidebar.workspaceTitle", "sidebar.workspaceActions", "sidebar.lockDropArea", "sidebar.create"] {
      guard let f = E2EViewFrames.frame(id, in: w) else { continue }
      out[id] = CGRect(x: f.minX - sidebar.minX, y: sidebar.maxY - f.maxY, width: f.width, height: f.height)
    }
    return out
  }

  /// `checked`: no frame between the one before the switch and the last may differ from both (a slide is recorded only).
  func record(_ name: String, to target: Workspace, checked: Bool = true, _ act: () async throws -> Void) async throws -> Result {
    // The pointer over the page, off the sidebar: no hover changes a row while it's recorded.
    let content = try ctx.unwrap(w.contentView, "content view").bounds
    await E2EInput.hover(to: NSPoint(x: content.maxX - 60, y: content.midY), in: w)
    await ctx.sleep(0.6)
    let stream = try await E2EWindowStream.start(w, maxFrames: 220)
    ctx.onCleanup { _ = await stream.stop() }
    try await ctx.waitUntil("\(name): the window stream's first frame", timeout: 3) { stream.frameCount > 0 }
    await ctx.sleep(0.12)
    let t0 = ProcessInfo.processInfo.systemUptime
    try await act()
    try await ctx.waitUntil("\(name): the switch landed", timeout: 5) { app.currentWorkspace === target }
    await ctx.sleep(0.9)
    let frames = await stream.stop().filter { $0.contentScale == 1 }
    // The sidebar down to its bottom bar: a button pressed there (the recent workspace's) eases its own look.
    let column = try ctx.unwrap(E2EViewFrames.frame("sidebar", in: w), "the sidebar")
    let barTop = ["sidebar.bottomWorkspace.recent", "sidebar.allWorkspaces", "sidebar.create"]
      .compactMap { E2EViewFrames.frame($0, in: w) }.filter { $0.minY < column.midY }.map(\.maxY).max()
    let sidebar = barTop.map { NSRect(x: column.minX, y: $0 + 4, width: column.width, height: column.maxY - $0 - 4) } ?? column
    let shot = NSRect(origin: .zero, size: w.frame.size)
    let (pw, ph) = (Int(sidebar.width.rounded()), Int(sidebar.height.rounded()))
    let crops: [(time: TimeInterval, image: CGImage, px: [UInt8])] = frames.compactMap { f in
      guard let image = E2EScreenSampler.crop(f.image, part: sidebar, of: shot) else { return nil }
      return (f.time, image, Self.pixels(image, pw, ph))
    }
    ctx.expect(crops.count >= 20, "\(name): the sidebar was recorded through the switch", "\(crops.count) frames")
    guard let first = crops.first, let last = crops.last else {
      return Result(name: name, frames: 0, changes: [], between: [], marks: [:])
    }
    var changes: [Double] = []
    var between: [Between] = []
    var kept = 0
    func save(_ crop: (time: TimeInterval, image: CGImage, px: [UInt8]), _ label: String) {
      guard let png = NSBitmapImageRep(cgImage: crop.image).representation(using: .png, properties: [:]) else { return }
      ctx.attach(png, name: String(format: "switch-%@-%02d-%+05.0fms-%@.png", name, kept, (crop.time - t0) * 1000, label), allowedWhenPrivate: true)
      kept += 1
    }
    save(first, "before")
    for (prev, cur) in zip(crops, crops.dropFirst()) {
      let (step, _) = Self.diff(prev.px, cur.px, pw, ph, threshold: 3)
      guard step > 0.0005 else { continue }
      changes.append(cur.time - t0)
      let (fromLast, box) = Self.diff(cur.px, last.px, pw, ph)
      let (fromFirst, _) = Self.diff(cur.px, first.px, pw, ph)
      if fromLast > 0.0005, fromFirst > 0.0005 {
        between.append(Between(ms: (cur.time - t0) * 1000, fraction: fromLast, box: box))
        if kept < 24 { save(cur, "between") }
      } else if kept < 24 {
        save(cur, fromLast <= 0.0005 ? "final" : "same-as-before")
      }
    }
    save(last, "last")
    if checked {
      ctx.expect(between.isEmpty, "\(name): the sidebar goes from the frame before the switch to how it ends up, with no frame in between",
                 between.map(\.describe).joined(separator: " | "))
    }
    return Result(name: name, frames: crops.count, changes: changes, between: between, marks: marks(in: sidebar))
  }
}
