#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Website settings › Default: camera and microphone offer Ask and Never only (Chrome has no "allow" default for them),
/// an Allow an older build stored shows as the Ask it acts as, and Reset stays off for Waypoints' "Other links open in",
/// which lives on that row but isn't a website setting, and never changes it.
extension UISuites {
  func addSiteSettingsDefaultRowTests(_ s: E2ESuite) {
    s.test("website settings: the Default row offers Ask and Never for camera and microphone and its Reset leaves Other links open in",
           timeout: 90, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "commands")
      let row = app.library.defaultPagePreference
      let saved = (camera: row.camera, microphone: row.microphone, openIn: row.openInWorkspace, scheme: app.preferences.colorScheme)
      ctx.onCleanup {
        row.camera = saved.camera
        row.microphone = saved.microphone
        row.openInWorkspace = saved.openIn
        app.enginePreferences.applyDefaultContentSettings()
        app.colorScheme = saved.scheme
      }
      app.colorScheme = .light
      // As an older build left it: Allow for camera and microphone on the default row, and links from other apps
      // opening in a workspace of the person's (Waypoints' "Other links open in").
      let workspace = try ctx.unwrap(app.currentWorkspace, "a workspace")
      row.camera = .always
      row.microphone = .always
      row.openInWorkspace = .workspace(workspaceId: workspace.id.uuidString)

      let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
      sheet.isReleasedWhenClosed = false
      sheet.appearance = NSAppearance(named: .aqua)
      ctx.env.registerOwnWindow(sheet)
      ctx.onCleanup { sheet.orderOut(nil) }
      @MainActor func show() throws -> SitePreferencesView {
        let editor = try ctx.unwrap(commands.sitePreferenceEditor(host: nil, privateProfile: nil), "the default row's editor")
        let root = NSView(frame: NSRect(origin: .zero, size: sheet.frame.size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let view = SitePreferencesView(editor: editor, env: commands.env, app: app)
        view.frame = CGRect(x: 0, y: 0, width: 420, height: min(sheet.frame.height, view.height(width: 420)))
        root.addSubview(view)
        sheet.contentView = root
        // Placed once: later rebuilds keep it where `moveToTwoX` put it (the host's 2x screen in a 2x run).
        if !sheet.isVisible {
          sheet.setFrameOrigin(NSPoint(x: w.frame.minX + 20, y: w.frame.minY + 20))
          sheet.orderFront(nil)
        }
        root.layoutSubtreeIfNeeded()
        return view
      }
      @MainActor func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
      @MainActor func picker(_ label: String, in view: NSView) -> LazyPopUp? {
        views(view).compactMap { $0 as? LazyPopUp }.first { $0.accessibilityLabel() == label }
      }
      @MainActor func resetEnabled(in view: NSView) -> Bool? {
        view.layoutSubtreeIfNeeded()
        return (views(view).first { $0 is StandardButton && $0.accessibilityLabel() == "Reset" } as? StandardButton)?.isEnabled
      }

      var view = try show()
      try await PixelScreen.moveToTwoX(sheet, ctx)
      await ctx.sleep(0.5)
      for kind in ["Camera", "Microphone"] {
        let popup = try ctx.unwrap(picker(kind, in: view), "the \(kind) picker")
        let titles = popup.choices.map(\.title)
        ctx.log("\(kind): \(titles) selected \(popup.selectedIndex.map { titles[$0] } ?? "none")")
        ctx.expectEqual(titles, ["Ask me first", "Never"], "\(kind) offers Ask and Never only")
        ctx.expectEqual(popup.selectedIndex.map { titles[$0] }, "Ask me first", "\(kind)'s stored Allow shows as Ask")
      }
      let location = try ctx.unwrap(picker("Location", in: view), "the Location picker")
      ctx.expectEqual(location.choices.map(\.title), ["Allow", "Ask me first", "Never"], "Location keeps Allow")
      let resetOff = resetEnabled(in: view)
      ctx.log("Reset enabled: \(resetOff.map { "\($0)" } ?? "not found")")
      ctx.expect(resetOff == false, "nothing in Website settings to reset: Reset is off")
      ctx.capture(sheet, "default-row-camera-ask-never-light")

      // A website setting changed: Reset turns on, and pressing it leaves Other links open in.
      let editor = try ctx.unwrap(commands.sitePreferenceEditor(host: nil, privateProfile: nil), "the default row's editor")
      editor.setPermission(.notifications, .deny)
      view = try show()
      ctx.expect(resetEnabled(in: view) == true, "a changed setting turns Reset on")
      ctx.capture(sheet, "default-row-reset-on-light")
      editor.reset()
      ctx.expectEqual(app.library.defaultPagePreference.notifications, .ask, "Reset puts Notifications back")
      ctx.expectEqual(app.library.defaultPagePreference.openInWorkspace, .workspace(workspaceId: workspace.id.uuidString),
                      "Reset leaves Other links open in")
      view = try show()
      ctx.expect(resetEnabled(in: view) == false, "and Reset is off again")
      ctx.capture(sheet, "default-row-after-reset-light")
    }

    s.test("website settings: Engine on the Default row is where pages open, a site's Engine beside User agent, and Advanced has no protected video switch",
           timeout: 90, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "commands")
      let env = commands.env
      let routing = app.runtime.webKitRouting
      guard app.engine.routing != nil else { try ctx.skip("this run's engine makes no WebKit pages") }
      let saved = (choice: routing.defaultChoice, scheme: app.preferences.colorScheme)
      ctx.onCleanup {
        routing.setDefaultChoice(saved.choice)
        if let row = app.library.pagePreference(for: URL(string: "https://example.com")) { app.library.removePagePreference(row) }
        app.colorScheme = saved.scheme
      }
      app.colorScheme = .light
      routing.setDefaultChoice(.chromiumWithProtectedVideoInWebKit)

      let sheet = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 640), styleMask: [.borderless], backing: .buffered, defer: false)
      sheet.isReleasedWhenClosed = false
      sheet.appearance = NSAppearance(named: .aqua)
      ctx.env.registerOwnWindow(sheet)
      ctx.onCleanup { sheet.orderOut(nil) }
      @MainActor func show(_ host: String?) throws -> SitePreferencesView {
        let editor = try ctx.unwrap(commands.sitePreferenceEditor(host: host, privateProfile: nil), "the editor")
        let root = NSView(frame: NSRect(origin: .zero, size: sheet.frame.size))
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let view = SitePreferencesView(editor: editor, env: commands.env, app: app)
        view.frame = CGRect(x: 0, y: 0, width: 420, height: min(sheet.frame.height, view.height(width: 420)))
        root.addSubview(view)
        sheet.contentView = root
        if !sheet.isVisible {
          sheet.setFrameOrigin(NSPoint(x: w.frame.minX + 20, y: w.frame.minY + 20))
          sheet.orderFront(nil)
        }
        root.layoutSubtreeIfNeeded()
        return view
      }
      @MainActor func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
      @MainActor func engine(in view: NSView) -> LazyPopUp? {
        views(view).compactMap { $0 as? LazyPopUp }.first { $0.accessibilityLabel() == "Engine" }
      }

      try await ctx.step("the Default row's Engine: three choices, picking WebKit stores both halves") {
        let view = try show(nil)
        try await PixelScreen.moveToTwoX(sheet, ctx)
        await ctx.sleep(0.5)
        let picker = try ctx.unwrap(engine(in: view), "the Default row's Engine")
        let titles = picker.choices.map(\.title)
        ctx.expectEqual(titles, ["Chromium", "Chromium, WebKit for protected video", "WebKit"], "its choices")
        ctx.expectEqual(picker.selectedIndex.map { titles[$0] }, "Chromium, WebKit for protected video", "the default")
        ctx.capture(sheet, "default-row-engine-light")
        picker.picked?(2)
        ctx.expectEqual(routing.defaultChoice, .webkit, "WebKit for everything")
        ctx.expectEqual(app.library.defaultPagePreference.engine, .webkit, "on the default row (synced)")
        ctx.expect(app.preferences.playProtectedVideoWithWebKit, "WebKit for protected video stays on")
      }

      try await ctx.step("a site's Engine beside User agent: Default, Chromium, WebKit; saved for the site") {
        let view = try show("example.com")
        await ctx.sleep(0.3)
        let picker = try ctx.unwrap(engine(in: view), "the site's Engine")
        let titles = picker.choices.map(\.title)
        ctx.expectEqual(titles, ["Default", "Chromium", "WebKit"], "its choices")
        ctx.expectEqual(picker.selectedIndex.map { titles[$0] }, "Default", "nothing saved yet")
        picker.picked?(1)
        ctx.expectEqual(app.library.pagePreference(for: URL(string: "https://example.com"))?.engine, .chromium, "saved for the site")
        ctx.capture(sheet, "site-engine-light")
      }

      try await ctx.step("with Chromium for every page, a site has no Engine row") {
        routing.setDefaultChoice(.chromium)
        ctx.expect(!app.preferences.playProtectedVideoWithWebKit && app.library.defaultPagePreference.engine == nil, "both halves off")
        let site = try show("example.com")
        ctx.expect(engine(in: site) == nil, "no Engine row on a site")
        let defaults = try show(nil)
        ctx.expect(engine(in: defaults) != nil, "the Default row keeps its own")
        sheet.orderOut(nil)
      }

      try await ctx.step("Advanced's Experimental group: no Play protected video with WebKit") {
        env.modals.present(.accountPreferences(.advanced))
        ctx.onCleanup { env.modals.dismiss() }
        await ctx.sleep(1)
        let content = try ctx.unwrap(w.contentView, "the window's content")
        @MainActor func label(_ text: String) -> NSTextField? {
          views(content).compactMap { $0 as? NSTextField }.first { $0.stringValue == text && !$0.isHiddenOrHasHiddenAncestor }
        }
        let profiles = try ctx.unwrap(label("Per-page profiles"), "Per-page profiles' row")
        profiles.scrollToVisible(profiles.bounds.insetBy(dx: 0, dy: -160))
        await ctx.sleep(0.5)
        ctx.expect(label("Play protected video with WebKit") == nil, "the switch is gone")
        ctx.capture(w, "advanced-experimental-light")
      }
    }
  }
}
