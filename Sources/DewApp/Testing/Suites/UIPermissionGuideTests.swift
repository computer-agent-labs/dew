import AppKit
import ApplicationServices
import DewCore

/// request (2026-11-02): when Dew needs a switch in System Settings (camera, microphone, screen recording, Full
/// Disk Access, a browser's data), the permission guide (`PermissionGuide`) opens the pane, sits beside System Settings'
/// window saying what to do there, sees the grant by itself and goes on with what asked.
extension UISuites {
  func addPermissionGuideTests(_ s: E2ESuite) {
    s.test("permission guide: a site's camera and microphone turned off in macOS → each pane in turn, the request goes on once they're on") { ctx in
      let guide = PermissionGuide.shared
      let opened = guide.opened.count
      ctx.onCleanup {
        SystemPermission.statusOverride = [:]
        guide.cancel()
      }
      SystemPermission.statusOverride = [.camera: .denied, .microphone: .denied]
      var result: Bool?
      guide.siteNeeds([.camera, .microphone], site: URL(string: "https://www.meet.example/room"), done: { result = $0 })

      try await ctx.step("the Camera pane opens, the guide says who asks") {
        try await ctx.waitUntil("the guide is up for the camera", timeout: 2) { guide.request?.permission == .camera }
        ctx.expect(guide.opened.dropFirst(opened).last?.absoluteString.contains("Privacy_Camera") == true, "System Settings › Camera",
                   "\(guide.opened.dropFirst(opened))")
        ctx.expectEqual(guide.phase, .waiting, "waiting for the switch")
        ctx.expect(guide.request?.step?.index == 1 && guide.request?.step?.count == 2, "1 of 2")
      }

      try await ctx.step("the camera goes on: the check, then the Microphone pane") {
        SystemPermission.statusOverride[.camera] = .granted
        try await ctx.waitUntil("seen", timeout: 2) { guide.phase == .granted }
        try await ctx.waitUntil("the guide moves on to the microphone", timeout: 3) { guide.request?.permission == .microphone }
        ctx.expect(guide.opened.last?.absoluteString.contains("Privacy_Microphone") == true, "System Settings › Microphone")
        ctx.expect(result == nil, "the request still waits")
        ctx.expect(guide.request?.step?.index == 2 && guide.request?.step?.count == 2, "2 of 2")
      }

      try await ctx.step("the microphone goes on: the request goes on") {
        SystemPermission.statusOverride[.microphone] = .granted
        try await ctx.waitUntil("the request goes on", timeout: 3) { result != nil }
        ctx.expectEqual(result, true, "with both on")
        ctx.expect(!guide.isActive, "the guide is gone")
      }

      try await ctx.step("closing the guide lets the request go on without it") {
        SystemPermission.statusOverride = [.camera: .denied]
        result = nil
        guide.siteNeeds([.camera], site: URL(string: "https://meet.example"), done: { result = $0 })
        try await ctx.waitUntil("the guide is up", timeout: 2) { guide.request?.permission == .camera }
        guide.cancel()
        ctx.expectEqual(result, false, "told it wasn't turned on")
        ctx.expect(!guide.isActive, "the guide is gone")
      }
    }

    s.test("permission guide: a site's camera prompt says when macOS has Dew's camera off", requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      ctx.onCleanup {
        SystemPermission.statusOverride = [:]
        while app.modals.current != nil { app.modals.dismiss() }
      }
      @MainActor func note() -> NSRect? { E2EViewFrames.frame("modal.mediaCapture.macOSNote", in: w) }
      SystemPermission.statusOverride = [.camera: .denied, .microphone: .granted]
      let off = MockMediaCaptureRequest(origin: URL(string: "https://meet.example"), kinds: [.camera, .microphone],
                                        site: URL(string: "https://meet.example"))
      app.modals.present(.mediaCapture(off, tabTitle: "Meet", isPrivate: false))
      try await ctx.waitUntil("the prompt says macOS has the camera off", timeout: 3) { note() != nil }
      await ctx.sleep(0.4)
      ctx.capture(w, "camera prompt - macOS has it off")
      app.modals.dismiss()
      SystemPermission.statusOverride = [.camera: .granted, .microphone: .granted]
      let on = MockMediaCaptureRequest(origin: URL(string: "https://meet.example"), kinds: [.camera], site: URL(string: "https://meet.example"))
      app.modals.present(.mediaCapture(on, tabTitle: "Meet", isPrivate: false))
      await ctx.sleep(0.6)
      ctx.expect(note() == nil, "nothing said when macOS allows it")
      app.modals.dismiss()
      // Asked only about the microphone, the camera allowed by the site already but off in macOS: said too (an Allow
      // takes the user to the camera's switch).
      let mixed = MockMediaCaptureRequest(origin: URL(string: "https://meet.example"), kinds: [.microphone],
                                          site: URL(string: "https://meet.example"))
      mixed.macOSTurnedOff = [.camera]
      app.modals.present(.mediaCapture(mixed, tabTitle: "Meet", isPrivate: false))
      try await ctx.waitUntil("the camera's macOS note on a microphone prompt", timeout: 3) { note() != nil }
    }

    s.test("permission guide: screen sharing without Screen Recording keeps the site for after Quit & Reopen") { ctx in
      let guide = PermissionGuide.shared
      @MainActor func hasBack(_ window: NSWindow) -> Bool { E2EViewFrames.frame("permissionGuide.backFrame", in: window) != nil }
      ctx.onCleanup {
        SystemPermission.statusOverride = [:]
        PermissionResume.clear(in: guide.defaults)
        guide.cancel()
      }
      SystemPermission.statusOverride = [.screenRecording: .denied]
      guide.siteNeeds([.screenVideo], site: URL(string: "https://www.meet.example/room"), done: { _ in })
      try await ctx.waitUntil("the guide is up", timeout: 2) { guide.request?.permission == .screenRecording }
      ctx.expect(guide.opened.last?.absoluteString.contains("Privacy_ScreenCapture") == true, "System Settings › Screen Recording")
      // macOS's own "Quit & Reopen" quits Dew without asking: the site is kept from the start.
      let kept = try ctx.unwrap(PermissionResume.load(from: guide.defaults), "kept for the relaunch")
      ctx.expectEqual(kept.site, "meet.example", "the site")
      SystemPermission.statusOverride[.screenRecording] = .granted
      try await ctx.waitUntil("turned on: Quit & Reopen", timeout: 2) { guide.phase == .needsRelaunch }
      ctx.expect(guide.isActive, "stays up until the user reopens or says later")
      try await ctx.waitUntil("no ‹ beside Later", timeout: 2) { guide.window.map { !hasBack($0) } == true }
      guide.cancel()
      ctx.expect(PermissionResume.load(from: guide.defaults) == nil, "Later drops what was kept")
    }

    s.test("permission guide: Full Disk Access on while macOS offers its own reopen: Later, and Dew waits for the alert") { ctx in
      let guide = PermissionGuide.shared
      let alertCheck = guide.alertIsUp
      ctx.onCleanup {
        guide.alertIsUp = alertCheck
        guide.cancel()
      }
      var alertUp = false, on = false, granted = 0
      guide.alertIsUp = { alertUp }
      @MainActor func present() {
        on = false
        var request = PermissionGuide.Request(permission: .fullDiskAccess, onGranted: { granted += 1 }, isGranted: { on })
        request.returnsToDew = false
        guide.present(request)
      }
      // No alert: the check, then on as for the rest.
      present()
      on = true
      try await ctx.waitUntil("the check", timeout: 2) { guide.phase == .granted }
      try await ctx.waitUntil("goes on without an alert", timeout: 4) { granted == 1 && !guide.isActive }
      ctx.expect(!guide.asksForLater, "never said Later without the alert")
      // macOS's alert up: the strip says Later and stays until it's gone.
      present()
      alertUp = true
      on = true
      try await ctx.waitUntil("says to click Later", timeout: 2) { guide.phase == .granted && guide.asksForLater }
      await ctx.sleep(3)
      ctx.expect(guide.isActive && granted == 1, "waits while the alert is up")
      alertUp = false
      try await ctx.waitUntil("goes on once the alert is gone", timeout: 2) { granted == 2 && !guide.isActive }
    }

    s.test("permission guide: the strip docks inside System Settings along its bottom, from just over the sidebar") { ctx in
      let screen = try ctx.unwrap(NSScreen.main?.visibleFrame, "screen")
      let settings = NSRect(x: screen.minX + 100, y: screen.minY + 150, width: 715, height: 560)
      let width = PermissionGuide.stripWidth(in: settings)
      let strip = PermissionGuide.placement(for: CGSize(width: width, height: 110), in: settings)
      ctx.expect(settings.contains(strip), "inside the window", "\(strip) in \(settings)")
      ctx.expectEqual(strip.minY - settings.minY, PermissionGuide.stripInset, "along its bottom edge")
      ctx.expectEqual(settings.maxX - strip.maxX, PermissionGuide.stripInset, "to its right edge")
      ctx.expect(strip.minX < settings.minX + PermissionGuide.settingsSidebarWidth
                   && strip.minX > settings.minX + PermissionGuide.settingsSidebarWidth - 60,
                 "from just over the sidebar's edge (its ‹ under it)", "\(strip)")
      let alone = PermissionGuide.placement(for: CGSize(width: PermissionGuide.standaloneWidth, height: 110), in: nil)
      ctx.expect(screen.insetBy(dx: -1, dy: -1).contains(alone), "no window: on its own, on screen", "\(alone)")
    }

    s.test("permission guide: docks on the real System Settings, follows it, and sees the grant",
           requires: [.foreground]) { ctx in
      let guide = PermissionGuide.shared
      let recorder = guide.openSettings
      ctx.onCleanup {
        SystemPermission.statusOverride = [:]
        guide.cancel()
        guide.openSettings = recorder
        SystemSettingsWindow.app?.terminate()
      }
      // This test only: the real System Settings (the host's, never a person's Mac in background runs).
      guide.openSettings = { NSWorkspace.shared.open($0) }

      /// The ‹ shows only while guiding in System Settings: "Not now" and "Later" do the same elsewhere.
      @MainActor func hasBack() -> Bool { guide.window.map { E2EViewFrames.frame("permissionGuide.backFrame", in: $0) != nil } == true }
      @MainActor func settingsFrame() throws -> NSRect { try ctx.unwrap(SystemSettingsWindow.frame(), "System Settings' window") }
      /// The strip from its own window, with where it sits. With `--e2e-capture-settings` also System Settings' window and
      /// the strip together, by window id (only those two windows): capturing another app's window makes macOS 26 ask to
      /// "bypass the system private window picker" until that's allowed, so only on request.
      let capturesSettings = ProcessInfo.processInfo.arguments.contains("--e2e-capture-settings")
      @MainActor func overSettings() -> Data? {
        guard let settingsID = SystemSettingsWindow.windowID(), let window = guide.window,
              let image = E2ECapture.windowsImage([CGWindowID(window.windowNumber), settingsID]) else { return nil }
        return E2ECapture.pngData(image)
      }
      @MainActor func dockedCapture(_ name: String) async throws {
        let panel = try ctx.unwrap(guide.window, "the guide's window")
        ctx.expect(panel.frame.width > 300 && panel.frame.height > 40, "the strip has its size", "\(panel.frame)")
        if let settings = SystemSettingsWindow.frame() {
          ctx.expect(abs(panel.frame.minY - settings.minY - PermissionGuide.stripInset) < 1
                       && abs(settings.maxX - panel.frame.maxX - PermissionGuide.stripInset) < 1,
                     "docked on the window's bottom edge", "\(panel.frame) on \(settings)")
        }
        ctx.log("\(name): System Settings \(try settingsFrame()), guide \(panel.frame)")
        ctx.capture(panel, name)
        guard capturesSettings else { return }
        if let png = overSettings() {
          ctx.attach(png, name: E2EContext.slug(name + " - over Settings") + ".png")
        } else {
          ctx.log("\(name): no capture over Settings (Screen Recording: \(CGPreflightScreenCaptureAccess()))")
        }
      }
      /// The strip alone (not docked: no System Settings frame to check it against).
      @MainActor func dockedCaptureAlone(_ name: String) async throws {
        let panel = try ctx.unwrap(guide.window, "the guide's window")
        ctx.expect(panel.frame.width > 300 && panel.frame.height > 40, "the strip has its size", "\(panel.frame)")
        ctx.capture(panel, name)
      }

      try await ctx.step("Full Disk Access: Settings opens on the pane, the strip docks in it with Dew to drag") {
        // From System Settings closed, so it opens (and Dew says so) as it would for most people.
        if let running = SystemSettingsWindow.app {
          running.terminate()
          try await ctx.waitUntil("System Settings quit first", timeout: 8) { SystemSettingsWindow.app == nil }
        }
        guide.present(PermissionGuide.Request(permission: .fullDiskAccess, isGranted: { false }))
        // While System Settings opens, Dew says so (a toast) and the strip waits: it first shows docked, with the window.
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        var saidOpening = false, shownUndocked = false
        try await ctx.waitUntil("System Settings is up and in front, the strip docked on it", timeout: 20) {
          if app.toasts.visibleToasts.contains(where: { $0.id == PermissionGuide.openingToastID }) { saidOpening = true }
          if guide.window?.isVisible == true && !guide.isDocked { shownUndocked = true }
          return SystemSettingsWindow.frame() != nil && guide.isDocked && guide.window?.isVisible == true
            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SystemSettingsWindow.bundleID
        }
        ctx.expect(saidOpening, "Dew said System Settings was opening")
        ctx.expect(!shownUndocked, "the strip never showed before System Settings' window")
        ctx.expect(!app.toasts.visibleToasts.contains(where: { $0.id == PermissionGuide.openingToastID }), "the toast went with the strip")
        await ctx.sleep(2.5)   // the pane loads; the window settles
        let settings = try settingsFrame()
        let panel = try ctx.unwrap(guide.window?.frame, "guide frame")
        ctx.expect(settings.contains(panel), "inside the window", "\(panel) vs \(settings)")
        try await dockedCapture("guide on System Settings - Full Disk Access")
      }

      try await ctx.step("the guide follows System Settings' window as it moves") {
        guard AXIsProcessTrusted(), let pid = SystemSettingsWindow.app?.processIdentifier else {
          ctx.log("no Accessibility for this build: moving System Settings isn't checked")
          return
        }
        let before = try settingsFrame()
        let guideBefore = try ctx.unwrap(guide.window?.frame, "guide frame")
        let app = AXUIElementCreateApplication(pid)
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        let window = try ctx.unwrap((windows as? [AXUIElement])?.first, "System Settings' AX window")
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        var point = CGPoint(x: before.minX - 80, y: primaryHeight - before.maxY + 40)
        let value = try ctx.unwrap(AXValueCreate(.cgPoint, &point), "position")
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
        try await ctx.waitUntil("moved", timeout: 3) { (SystemSettingsWindow.frame()?.minX ?? before.minX) != before.minX }
        var last = ""
        defer { ctx.log("follow: settings \(before) → …, guide \(guideBefore) → \(last)") }
        try await ctx.waitUntil("the guide followed", timeout: 3) {
          guard let settings = SystemSettingsWindow.frame(), let panel = guide.window?.frame else { return false }
          last = "settings \(settings) guide \(panel) visible \(guide.window?.isVisible == true) docked \(guide.isDocked) "
            + "front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")"
          // Where it was in it: moved with it (or placed anew if the window reached the screen's edge).
          let kept = abs((panel.minX - settings.minX) - (guideBefore.minX - before.minX)) < 2
            && abs((panel.maxY - settings.maxY) - (guideBefore.maxY - before.maxY)) < 2
          return kept || abs(panel.minX - PermissionGuide.placement(for: panel.size, in: settings).minX) < 2
        }
        try await dockedCapture("guide followed System Settings")
      }

      try await ctx.step("Full Disk Access on with macOS's reopen alert up: Later, and Dew back once it's gone") {
        let alertCheck = guide.alertIsUp
        defer { guide.alertIsUp = alertCheck }
        // A stand-in for macOS's alert (only a real switch brings the real one).
        var alertUp = true, on = false, granted = false
        guide.alertIsUp = { alertUp }
        guide.present(PermissionGuide.Request(permission: .fullDiskAccess, onGranted: { granted = true }, isGranted: { on }))
        try await ctx.waitUntil("docked", timeout: 10) {
          guide.isDocked && guide.window?.isVisible == true
            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SystemSettingsWindow.bundleID
        }
        on = true
        try await ctx.waitUntil("says to click Later", timeout: 3) { guide.phase == .granted && guide.asksForLater }
        await ctx.sleep(1.4)   // the check's burst
        try await dockedCapture("guide - Full Disk Access on, click Later")
        ctx.expect(guide.isActive && !granted && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SystemSettingsWindow.bundleID,
                   "System Settings stays in front while the alert is up")
        alertUp = false
        try await ctx.waitUntil("back in Dew once the alert is gone", timeout: 3) { granted && NSApp.isActive && !guide.isActive }
      }

      try await ctx.step("Camera: the pane switches, the guide points at Dew's switch, and the grant brings Dew back") {
        SystemPermission.statusOverride = [.camera: .denied]
        var granted = false
        guide.present(PermissionGuide.Request(permission: .camera,
                                              onGranted: { granted = true }))
        try await ctx.waitUntil("docked", timeout: 10) {
          guide.isDocked && guide.window?.isVisible == true
            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SystemSettingsWindow.bundleID
        }
        await ctx.sleep(2.5)
        try await dockedCapture("guide on System Settings - Camera")
        ctx.expect(hasBack(), "the ‹ while guiding in System Settings")
        // Back to Dew another way than ‹ (⌘Tab, the Dock): the strip stays up in Dew, saying the switch is still off.
        AppActivation.activate(ignoringOtherApps: true)
        try await ctx.waitUntil("still off, said in Dew", timeout: 4) {
          NSApp.isActive && guide.waitingInDew && guide.window?.isVisible == true && !guide.isDocked
        }
        try await ctx.waitUntil("no ‹ beside Not now", timeout: 2) { !hasBack() }
        try await dockedCaptureAlone("guide - still off, in Dew")
        guide.reopenSettings()
        try await ctx.waitUntil("docked again", timeout: 10) {
          guide.isDocked && !guide.waitingInDew
            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SystemSettingsWindow.bundleID
        }
        SystemPermission.statusOverride[.camera] = .granted
        try await ctx.waitUntil("the check", timeout: 2) { guide.phase == .granted }
        try await dockedCapture("guide - granted")
        try await ctx.waitUntil("back in Dew, the caller goes on", timeout: 4) { granted && NSApp.isActive }
        ctx.expect(!guide.isActive, "the guide is gone")
      }

      try await ctx.step("Screen Recording: drag Dew in, then Quit & Reopen") {
        SystemPermission.statusOverride = [.screenRecording: .denied]
        guide.present(PermissionGuide.Request(permission: .screenRecording))
        try await ctx.waitUntil("docked", timeout: 10) { guide.isDocked && guide.window?.isVisible == true }
        await ctx.sleep(2.5)
        try await dockedCapture("guide on System Settings - Screen Recording")
        // Back in Dew before macOS shows Dew the switch (its own "Later"): the reopen is offered there too.
        AppActivation.activate(ignoringOtherApps: true)
        try await ctx.waitUntil("not on yet, said in Dew with the reopen", timeout: 4) {
          guide.waitingInDew && guide.window.map { E2EViewFrames.frame("permissionGuide.relaunchFallbackFrame", in: $0) != nil } == true
        }
        try await dockedCaptureAlone("guide - Screen Recording not on yet, in Dew")
        guide.reopenSettings()
        try await ctx.waitUntil("docked again", timeout: 10) { guide.isDocked && !guide.waitingInDew }
        SystemPermission.statusOverride[.screenRecording] = .granted
        try await ctx.waitUntil("Quit & Reopen", timeout: 2) { guide.phase == .needsRelaunch }
        await ctx.sleep(0.4)
        try await dockedCapture("guide - Quit and Reopen")
        ctx.expect(!hasBack(), "no ‹ beside Later")
        guide.cancel()
        PermissionResume.clear(in: guide.defaults)
      }
    }
  }
}
