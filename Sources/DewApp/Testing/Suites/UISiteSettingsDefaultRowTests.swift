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
  }
}
