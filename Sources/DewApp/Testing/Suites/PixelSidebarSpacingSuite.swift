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
      s.test("layout matrix: placements, address, favorites, pins", timeout: 1800, requires: needs) { ctx in
        try await PixelSidebarSpacing.runLayouts(ctx)
      }
      s.test("title icons: a picture, an emoji and a symbol are seen as tall as each other", timeout: 240, requires: needs) { ctx in
        try await PixelSidebarSpacing.runTitleIcons(ctx)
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
    let askDew = E2EViewFrames.frame("topbar.dewAgent", in: w)
    let address = E2EViewFrames.frame("sidebar.address.titleBar", in: w)
    ctx.log("[\(label)] title=\(String(describing: title)) applets=\(String(describing: applets)) newPage=\(String(describing: newPage))")
    ctx.log("[\(label)] askDew=\(String(describing: askDew)) address=\(String(describing: address))")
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

    await expectPreviewInPlace(ctx, app, "split-unpinned")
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
    for (ws, label, select) in [(work, "spacious-standard", spec), (research, "spacious-folders", overview), (builder, "spacious-split", mPinned),
                                (splitEmpty, "spacious-split-unpinned", se1)] {
      await d.e2eSelectWorkspace(id: ws.id.uuidString)
      try await ctx.waitUntil("\(label) current", timeout: 3) { app.currentWorkspace === ws }
      await d.e2eSelectTab(id: select.id.uuidString)
      await E2EInput.hover(to: away, in: w)
      await ctx.sleep(0.7)
      await expectPreviewInPlace(ctx, app, label)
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
        _ = try await ctx.visibleControl("preferences.sidebarSpacing.default", in: w,
                                         "Default spacing card", scrollingIn: "preferences.appearance.list")
        var spaciousVisible = try await ctx.visibleControl("preferences.sidebarSpacing.spacious", in: w,
                                                           "Spacious spacing card", scrollingIn: "preferences.appearance.list")
        // Clear SettingsPage's 24 pt bottom fade so neither card is dimmed at the viewport edge.
        let fadeMargin: CGFloat = 24
        if let viewport = E2EViewFrames.scrollViewport("preferences.sidebarSpacing.spacious", in: w),
           spaciousVisible.minY < viewport.minY + fadeMargin {
          let extra = viewport.minY + fadeMargin + 12 - spaciousVisible.minY
          E2EInput.scroll(dy: -extra, at: NSPoint(x: viewport.midX, y: viewport.midY), in: w)
          await ctx.sleep(0.25)
          if let updated = UIAnchors.visibleFrame("preferences.sidebarSpacing.spacious", in: w) {
            spaciousVisible = updated
          }
        }
        let defaultVisible = UIAnchors.visibleFrame("preferences.sidebarSpacing.default", in: w)
        let defaultFull = UIAnchors.frame("preferences.sidebarSpacing.default", in: w)
        let spaciousFull = UIAnchors.frame("preferences.sidebarSpacing.spacious", in: w)
        let viewport = E2EViewFrames.scrollViewport("preferences.sidebarSpacing.spacious", in: w)
        let clearOfFade = viewport.map { vp in
          (defaultVisible?.minY ?? 0) >= vp.minY + fadeMargin && spaciousVisible.minY >= vp.minY + fadeMargin
        } ?? false
        let defaultFullyVisible = defaultVisible != nil && defaultFull != nil
          && defaultVisible!.width >= defaultFull!.width - 1 && defaultVisible!.height >= defaultFull!.height - 1
        let spaciousFullyVisible = spaciousFull != nil
          && spaciousVisible.width >= spaciousFull!.width - 1 && spaciousVisible.height >= spaciousFull!.height - 1
        ctx.expect(defaultFullyVisible && spaciousFullyVisible && clearOfFade,
                   "Sidebar spacing visual cards are fully visible and clear of bottom fade (\(scheme.rawValue))")
        await E2EInput.hover(to: away, in: w)
        await ctx.sleep(0.5)
        let full = NSRect(origin: .zero, size: w.contentView?.bounds.size ?? contentSize)
        shoot(ctx, w, "settings-appearance", scheme.rawValue, rect: full)
        if scheme == .light, defaultFullyVisible, spaciousFullyVisible, let defaultCard = defaultVisible {
          await E2EInput.click(at: NSPoint(x: spaciousVisible.midX, y: spaciousVisible.midY), in: w)
          await ctx.sleep(0.3)
          ctx.expect(app.sidebarSpacing == .spacious, "clicking Spacious card selects Spacious")
          await E2EInput.hover(to: away, in: w)
          await ctx.sleep(0.2)
          shoot(ctx, w, "settings-appearance-spacious", scheme.rawValue, rect: full)
          await E2EInput.click(at: NSPoint(x: defaultCard.midX, y: defaultCard.midY), in: w)
          await ctx.sleep(0.3)
          ctx.expect(app.sidebarSpacing == .default, "clicking Default card restores Default")
          // Verify Tab traversal and Space activation through the window's normal event delivery.
          if let root = w.contentView?.superview ?? w.contentView,
             let spaciousView = findView(accessibilityID: "preferences.sidebarSpacing.spacious", in: root),
             let defaultView = findView(accessibilityID: "preferences.sidebarSpacing.default", in: root) {
            ctx.expect(spaciousView.focusRingType == .exterior && !spaciousView.focusRingMaskBounds.isEmpty,
                       "spacing card advertises an exterior focus ring")
            let prevFKA = FullKeyboardAccess.shared.override
            FullKeyboardAccess.shared.override = true
            defer {
              w.makeFirstResponder(nil)
              FullKeyboardAccess.shared.override = prevFKA
            }
            if let tab = E2EInput.keyEvent(.keyDown, key: .tab, modifiers: [], in: w),
               let shiftTab = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .shift, timestamp: 0,
                                               windowNumber: w.windowNumber, context: nil, characters: "\u{19}",
                                               charactersIgnoringModifiers: "\u{19}", isARepeat: false, keyCode: 48),
               let cmdSpace = E2EInput.keyEvent(.keyDown, key: .space, modifiers: .command, in: w),
               let repeatSpace = E2EInput.keyEvent(.keyDown, key: .space, modifiers: [], in: w, isRepeat: true),
               let space = E2EInput.keyEvent(.keyDown, key: .space, modifiers: [], in: w) {
              // Direct Appearance open: walk Tab from unfocused Appearance all the way to Default, then Spacious.
              w.makeFirstResponder(nil)
              var reachedDefault = false
              for _ in 0..<30 {
                E2EInput.dispatch(tab, via: .send)
                if w.firstResponder === defaultView { reachedDefault = true; break }
              }
              ctx.expect(reachedDefault, "Tab from unfocused Appearance reaches Default spacing card")
              E2EInput.dispatch(tab, via: .send)
              await ctx.sleep(0.1)
              ctx.expect(w.firstResponder === spaciousView, "Tab moves focus from Default card to Spacious card")
              E2EInput.dispatch(cmdSpace, via: .send)
              E2EInput.dispatch(repeatSpace, via: .send)
              await ctx.sleep(0.15)
              ctx.expect(app.sidebarSpacing == .default, "modified or repeat Space does not activate spacing card")
              E2EInput.dispatch(space, via: .send)
              await ctx.sleep(0.2)
              ctx.expect(app.sidebarSpacing == .spacious, "Space through the window activates Spacious spacing card")
              E2EInput.dispatch(shiftTab, via: .send)
              await ctx.sleep(0.1)
              ctx.expect(w.firstResponder === defaultView, "Shift-Tab moves focus back from Spacious card to Default card")
              E2EInput.dispatch(space, via: .send)
              await ctx.sleep(0.2)
              ctx.expect(app.sidebarSpacing == .default, "Space through the window activates Default spacing card")
              // Continuing Tab past the end of Appearance wraps back to Search, and Tab from Search re-enters Appearance.
              var returnedToSearch = false
              for _ in 0..<20 {
                E2EInput.dispatch(tab, via: .send)
                if let editor = w.firstResponder as? NSTextView, editor.isFieldEditor {
                  returnedToSearch = true
                  break
                }
              }
              ctx.expect(returnedToSearch, "Tab past end of Appearance wraps back to Settings search")
              E2EInput.dispatch(tab, via: .send)
              let reentered = (w.firstResponder as? NSView).map { $0.isDescendant(of: root) && !($0 is NSTextView) && $0 !== w.contentView } ?? false
              ctx.expect(reentered, "Tab from empty Settings search re-enters Appearance controls")
            }
          } else {
            ctx.expect(false, "could not find spacing card views by accessibility identifier")
          }
        }
      }
      env.modals.dismiss()
    }
  }

  /// The sidebar in each of its six layouts (left or right with the address on top or in the sidebar, then the top and
  /// bottom strips), each with no favorites, one row and two rows of them, with no pinned pages, pinned pages, and a
  /// pinned page selected, at both Sidebar spacing stops, in light and dark.
  /// Files: `layouts/<default|spacious>/<layout>/fav<0|1|2>-<nopins|pins|pinsel>/<scheme>.png`.
  static func runLayouts(_ ctx: E2EContext) async throws {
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
    let previousPlacement = app.sidebarPlacement
    let previousAddress = app.sidebarAddressSelected
    let start = app.currentWorkspace
    ctx.onCleanup {
      if app.focus.focusMode { app.setFocusMode(false) }
      app.sidebarPlacement = previousPlacement
      app.setBoolPreference(.addressBarInSidebar, previousAddress)
      app.sidebarSpacing = previousSpacing
      app.colorScheme = previousScheme
      app.layout.leftPanelWidth = previousWidth
      app.setLeftPanel(showing: previousShown, floating: previousFloating)
      w.setContentSize(previousSize)
      if let start { app.actions.goToWorkspace(start) }
    }

    try await PixelScreen.moveToTwoX(w, ctx)
    app.sidebarSpacing = .default
    w.setContentSize(contentSize)
    app.colorScheme = .dark
    await ctx.sleep(0.6)
    let content = try ctx.unwrap(w.contentView, "content view")
    let away = NSPoint(x: content.bounds.midX, y: content.bounds.midY)

    let work = app.actions.createWorkspace(title: "Work", icon: "briefcase.fill", goTo: false)
    ctx.onLateCleanup { await d.e2eDeleteWorkspace(id: work.id.uuidString) }
    await d.e2eSelectWorkspace(id: work.id.uuidString)
    try await ctx.waitUntil("Work current", timeout: 3) { app.currentWorkspace === work }

    let pin1 = try await makeTab(ctx, d, app, ws: work, name: "Inbox")
    let pin2 = try await makeTab(ctx, d, app, ws: work, name: "Linear")
    let spec = try await makeTab(ctx, d, app, ws: work, name: "Product spec")
    let review = try await makeTab(ctx, d, app, ws: work, name: "Design review")
    let sub = try await makeTab(ctx, d, app, ws: work, name: "Spacing notes", parent: review)
    let standup = try await makeTab(ctx, d, app, ws: work, name: "Weekly standup")
    let keep = Set([pin1, pin2, spec, review, sub, standup].map(\.id))
    for extra in work.tabs where !keep.contains(extra.id) { await d.e2eCloseTab(id: extra.id.uuidString) }
    await d.e2eSelectTab(id: spec.id.uuidString)
    _ = try? await ctx.readyBrowser(d, w, spec.id.uuidString, fixtureReady: false)

    // Six favorites fill two rows of three at this width; the first three are one row.
    // The profile's own favorites step aside for the run and come back after it, in their order.
    let scope = try ctx.unwrap(work.editableFavoriteScope, "Work's favorites set")
    let theirs = app.library.favorites(in: scope)
    for tab in theirs { app.library.removeFavorite(tab) }
    let favNames = ["Mail", "Docs", "Calendar", "Notes", "Music", "Chat"]
    let favs = try favNames.map { BrowserTab(url: try ctx.fixture("/tab", ["n": $0]), title: $0) }
    ctx.onCleanup {
      for fav in favs where fav.isFavorite { app.library.removeFavorite(fav) }
      for tab in theirs { app.library.insertFavorite(tab, in: scope) }
    }

    @MainActor func setFavorites(_ count: Int) {
      for fav in favs where fav.isFavorite { app.library.removeFavorite(fav) }
      for fav in favs.prefix(count) { app.library.insertFavorite(fav, in: scope) }
    }
    @MainActor func setPins(_ on: Bool) {
      for tab in [pin1, pin2] where tab.pinned != on { app.actions.togglePin(tab, notify: false) }
    }

    let layouts: [(String, SidebarPlacement, Bool)] = [
      ("left-top", .left, false), ("left-sidebar", .left, true),
      ("right-top", .right, false), ("right-sidebar", .right, true),
      ("top", .top, false), ("bottom", .bottom, false),
    ]
    for spacing in [SidebarSpacing.default, .spacious] {
      app.sidebarSpacing = spacing
      for (name, placement, addressInSidebar) in layouts {
        if app.focus.focusMode { app.setFocusMode(false) }
        app.sidebarPlacement = placement
        app.setBoolPreference(.addressBarInSidebar, addressInSidebar)
        app.setLeftPanel(showing: true, floating: false)
        if !placement.isHorizontal { app.layout.leftPanelWidth = sidebarWidth }
        await d.e2eSelectTab(id: spec.id.uuidString)
        await E2EInput.hover(to: away, in: w)
        await ctx.sleep(0.9)
        if !placement.isHorizontal {
          let ok = await ctx.poll(timeout: 4) { app.showsSidebarAddress == addressInSidebar }
          ctx.log("[\(name)] address in sidebar \(app.showsSidebarAddress) (wanted \(addressInSidebar), settled \(ok))")
        }
        let bounds = content.bounds
        let rect: NSRect
        switch placement {
        case .left: rect = NSRect(x: 0, y: 0, width: sidebarWidth + 16, height: bounds.height)
        case .right: rect = NSRect(x: bounds.width - sidebarWidth - 16, y: 0, width: sidebarWidth + 16, height: bounds.height)
        case .top, .bottom: rect = bounds
        }
        for favRows in 0...2 {
          setFavorites(favRows * 3)
          // Pinned pages off, on with another page selected, and on with the first pinned page selected.
          for (pins, label, selected) in [(false, "nopins", spec), (true, "pins", spec), (true, "pinsel", pin1)] {
            setPins(pins)
            await d.e2eSelectTab(id: selected.id.uuidString)
            await E2EInput.hover(to: away, in: w)
            await ctx.sleep(0.7)
            let state = "layouts/\(spacing.rawValue)/\(name)/fav\(favRows)-\(label)"
            logFrames(ctx, d, w, label: state, tabs: [("inbox", pin1), ("spec", spec)])
            if !placement.isHorizontal { await expectPreviewInPlace(ctx, app, state) }
            for scheme in schemes {
              app.colorScheme = scheme
              await ctx.sleep(0.6)
              shoot(ctx, w, state, scheme.rawValue, rect: rect)
            }
          }
        }
      }
    }
  }

  /// The preview a swipe slides in has the title and the Tidy and Clear line where the column has them: nothing jumps as
  /// one takes the other's place.
  static func expectPreviewInPlace(_ ctx: E2EContext, _ app: AppState, _ label: String) async {
    _ = await ctx.poll(timeout: 3) { app.workspaceRow.swipe.view?.previewsSettledForTesting == true && app.workspaceRow.swipe.view?.debugPlaces() != nil }
    let places = app.workspaceRow.swipe.view?.debugPlaces()
    ctx.expect(places != nil, "[\(label)] a parked preview")
    for place in places ?? [] {
      let apart = place.live.flatMap { live in place.preview.map { abs($0 - live) } }
      ctx.expect(apart.map { $0 < 0.51 } ?? false, "[\(label)] the preview's \(place.part) is where the column's is",
                 "preview \(String(describing: place.preview)), column \(String(describing: place.live))")
    }
  }

  /// A drawn title icon's ink, in points.
  static func inkSize(_ drawn: WorkspaceIconImage.Drawn?) -> CGSize? {
    drawn.flatMap { d in IconGlyph.inkPixels(d.image).map { CGSize(width: $0.width / d.scale, height: $0.height / d.scale) } }
  }

  /// Every kind of workspace icon in the title, and folders with an emoji and a symbol under it, at both spacings: the
  /// title's icon is `SidebarSpacing.titleIconHeight` tall (less only when it's too flat for its column), so the gaps above
  /// and below it don't depend on the workspace.
  static func runTitleIcons(_ ctx: E2EContext) async throws {
    if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
    let (d, w) = try await ctx.shell()
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    try workspaceRowOn(ctx, app)
    let previousScheme = app.colorScheme
    let previousSpacing = app.sidebarSpacing
    let previousSize = w.contentView?.bounds.size ?? contentSize
    let previousWidth = app.layout.leftPanelWidth
    let previousShown = app.layout.sidebarVisible
    let previousFloating = app.layout.leftPanelFloatingEnabled
    let previousAddress = app.sidebarAddressSelected
    let start = app.currentWorkspace
    let picture = FileManager.default.temporaryDirectory.appendingPathComponent("dew-title-icon-\(UUID().uuidString).png")
    ctx.onCleanup {
      app.sidebarSpacing = previousSpacing
      app.colorScheme = previousScheme
      app.setBoolPreference(.addressBarInSidebar, previousAddress)
      app.layout.leftPanelWidth = previousWidth
      app.setLeftPanel(showing: previousShown, floating: previousFloating)
      w.setContentSize(previousSize)
      if let start { app.actions.goToWorkspace(start) }
      try? FileManager.default.removeItem(at: picture)
    }
    try await PixelScreen.moveToTwoX(w, ctx)
    w.setContentSize(contentSize)
    app.colorScheme = .dark
    app.setBoolPreference(.addressBarInSidebar, true)
    app.setLeftPanel(showing: true, floating: false)
    app.layout.leftPanelWidth = sidebarWidth

    // Dew's own glyphs, as drawn: no workspace of a person's shows them.
    let scale: CGFloat = 2
    let tall = SidebarSpacing.titleIconHeight
    for glyph in SpecialWorkspaceGlyph.allCases {
      let ink = try ctx.unwrap(inkSize(WorkspaceIconImage.title(.symbolOrEmoji("star.fill"), glyph: glyph, loaded: nil,
                                                               appearance: w.effectiveAppearance, scale: scale)), "\(glyph.rawValue)'s ink")
      ctx.log("title icon glyph \(glyph.rawValue): \(ink.width) x \(ink.height)")
      ctx.expect(ink.height <= tall && (ink.height >= tall - 1 || ink.width >= 20), "\(glyph.rawValue) is a title icon's height", "\(ink)")
    }

    // A full-bleed picture, as a site's or a person's own icon is.
    let side = 64
    let bitmap = try ctx.unwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), "a bitmap")
    bitmap.setFillColor(CGColor(red: 1, green: 0.85, blue: 0.7, alpha: 1))  // color: a test picture
    bitmap.fill(CGRect(x: 0, y: 0, width: side, height: side))
    let png = try ctx.unwrap(bitmap.makeImage().flatMap { E2ECapture.pngData($0) }, "a picture")
    try png.write(to: picture)

    let kinds = [("picture", "star.fill"), ("emoji", "🥷"), ("emoji-round", "🍊"), ("letter", "C"), ("tall", "bolt.fill"),
                 ("page", "doc.fill"), ("wide", "laptopcomputer"), ("briefcase", "briefcase.fill")]
    var made: [(name: String, ws: Workspace)] = []
    for (name, icon) in kinds {
      let ws = app.actions.createWorkspace(title: "Work", icon: icon, goTo: false)
      if name == "picture" { ws.iconURL = picture }
      made.append((name, ws))
    }
    ctx.onLateCleanup { for (_, ws) in made { await d.e2eDeleteWorkspace(id: ws.id.uuidString) } }
    let favs = try ["Mail", "Docs", "Calendar"].map { BrowserTab(url: try ctx.fixture("/tab", ["n": $0]), title: $0) }
    let away = NSPoint(x: contentSize.width - 60, y: contentSize.height / 2)

    for (name, ws) in made {
      await d.e2eSelectWorkspace(id: ws.id.uuidString)
      try await ctx.waitUntil("\(name) current", timeout: 3) { app.currentWorkspace === ws }
      if name == made[0].name, let scope = ws.editableFavoriteScope {
        let theirs = app.library.favorites(in: scope)
        for tab in theirs { app.library.removeFavorite(tab) }
        for fav in favs { app.library.insertFavorite(fav, in: scope) }
        ctx.onCleanup {
          for fav in favs where fav.isFavorite { app.library.removeFavorite(fav) }
          for tab in theirs { app.library.insertFavorite(tab, in: scope) }
        }
      }
      let first = try await makeTab(ctx, d, app, ws: ws, name: "Inbox")
      let inFolder = try await makeTab(ctx, d, app, ws: ws, name: "Notes")
      let inOther = try await makeTab(ctx, d, app, ws: ws, name: "Drafts")
      let last = try await makeTab(ctx, d, app, ws: ws, name: "Linear")
      let keep = Set([first, inFolder, inOther, last].map(\.id))
      for extra in ws.tabs where !keep.contains(extra.id) { await d.e2eCloseTab(id: extra.id.uuidString) }
      app.actions.togglePin(first, notify: false)
      for (page, title, icon) in [(inFolder, "Fruit", "🍊"), (inOther, "Stars", "star.fill")] {
        guard let folder = app.actions.createFolder(in: ws, name: title, pinned: false) else { continue }
        app.actions.move([page], into: folder)
        app.actions.setIcon(icon, for: folder)
        folder.isCollapsed = true
      }
      await d.e2eSelectTab(id: last.id.uuidString)
      if name == "picture" {
        try await ctx.waitUntil("the picture loads", timeout: 5) { WorkspaceIconImage.loadedImage(ws.workspaceIcon) != nil }
      }
      let ink = try ctx.unwrap(inkSize(WorkspaceIconImage.title(ws.workspaceIcon, glyph: nil, loaded: WorkspaceIconImage.loadedImage(ws.workspaceIcon),
                                                               appearance: w.effectiveAppearance, scale: scale)), "\(name)'s ink")
      ctx.log("title icon \(name): \(ink.width) x \(ink.height)")
      ctx.expect(ink.height <= tall && (ink.height >= tall - 1 || ink.width >= 20), "\(name) is a title icon's height", "\(ink)")
      for spacing in SidebarSpacing.allCases {
        app.sidebarSpacing = spacing
        await E2EInput.hover(to: away, in: w)
        await ctx.sleep(0.8)
        shoot(ctx, w, "title-icons/\(spacing.rawValue)", name)
      }
    }
  }

  static func findView(accessibilityID id: String, in view: NSView) -> NSView? {
    if view.accessibilityIdentifier() == id { return view }
    for sub in view.subviews {
      if let hit = findView(accessibilityID: id, in: sub) { return hit }
    }
    return nil
  }
}
