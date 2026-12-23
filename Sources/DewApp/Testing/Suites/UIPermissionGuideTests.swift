#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// `y`: the strip's bottom; `right`: how far its right edge is in from the window's.
private struct Row { let label: String; let settings: NSRect; let y: CGFloat; let right: CGFloat }

/// When Dew needs a switch in System Settings (camera, microphone, screen recording, Full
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

      try await ctx.step("the page that asked closes: the guide goes too, and the next switch never comes up") {
        SystemPermission.statusOverride = [.camera: .denied, .microphone: .denied]
        result = nil
        let withdraw = guide.siteNeeds([.camera, .microphone], site: URL(string: "https://meet.example"), done: { result = $0 })
        try await ctx.waitUntil("the guide is up", timeout: 2) { guide.request?.permission == .camera }
        withdraw()
        ctx.expect(!guide.isActive, "the guide is gone")
        SystemPermission.statusOverride[.camera] = .granted
        _ = await ctx.poll(timeout: 1) { guide.isActive || result != nil }
        ctx.expect(!guide.isActive, "no Microphone pane after it")
        ctx.expect(result == nil, "nothing answered for a request that's gone")
      }
    }

    s.test("permission guide: a site's camera prompt says when macOS has Dew's camera off", requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      ctx.onCleanup {
        SystemPermission.statusOverride = [:]
        while app.cards.top != nil { app.cards.topList.dismiss() }
      }
      @MainActor func note() -> NSRect? { E2EViewFrames.frame("modal.mediaCapture.macOSNote", in: w) }
      SystemPermission.statusOverride = [.camera: .denied, .microphone: .granted]
      let off = MockMediaCaptureRequest(origin: URL(string: "https://meet.example"), kinds: [.camera, .microphone],
                                        site: URL(string: "https://meet.example"))
      app.modals.present(.mediaCapture(off, tabTitle: "Meet", isPrivate: false))
      try await ctx.waitUntil("the prompt says macOS has the camera off", timeout: 3) { note() != nil }
      try await self.windowAtRest(ctx, "the prompt settled", in: w)
      ctx.capture(w, "camera prompt - macOS has it off")
      app.cards.topList.dismiss()
      try await ctx.waitUntil("the prompt gone", timeout: 3) { note() == nil }
      SystemPermission.statusOverride = [.camera: .granted, .microphone: .granted]
      let on = MockMediaCaptureRequest(origin: URL(string: "https://meet.example"), kinds: [.camera], site: URL(string: "https://meet.example"))
      app.modals.present(.mediaCapture(on, tabTitle: "Meet", isPrivate: false))
      _ = await ctx.poll(timeout: 0.6) { note() != nil }
      ctx.expect(note() == nil, "nothing said when macOS allows it")
      app.cards.topList.dismiss()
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
      // Seen by the half-second check while another app is in front, not System Settings: the strip says so there at
      // once, not only once something else places it (the wait for System Settings would, 2.5 s after the guide came up).
      try await ctx.waitUntil("Quit & Reopen shows wherever the user is", timeout: 1) { guide.window?.isVisible == true }
      ctx.expect(guide.isActive, "stays up until the user reopens or says later")
      try await ctx.waitUntil("no ‹ beside Later", timeout: 2) { guide.window.map { !hasBack($0) } == true }
      guide.cancel()
      ctx.expect(PermissionResume.load(from: guide.defaults) == nil, "Later drops what was kept")
    }

    s.test("permission guide: Full Disk Access on while macOS offers its own reopen: Later, and Dew waits for the alert") { ctx in
      let guide = PermissionGuide.shared
      let alertCheck = guide.alertIsUp, frontCheck = guide.settingsIsFront
      ctx.onCleanup {
        guide.alertIsUp = alertCheck
        guide.settingsIsFront = frontCheck
        guide.cancel()
      }
      var alertUp = false, settingsFront = true, on = false, granted = 0
      guide.alertIsUp = { alertUp }
      guide.settingsIsFront = { settingsFront }
      @MainActor func present() {
        on = false
        var request = PermissionGuide.Request(permission: .fullDiskAccess, onGranted: { granted += 1 }, isGranted: { on })
        request.returnsToDew = false
        guide.present(request)
      }
      try await ctx.step("no alert: the check, then on as for the rest") {
        present()
        on = true
        try await ctx.waitUntil("the check", timeout: 2) { guide.phase == .granted }
        try await ctx.waitUntil("goes on without an alert", timeout: 4) { granted == 1 && !guide.isActive }
        ctx.expect(!guide.asksForLater, "never said Later without the alert")
      }
      try await ctx.step("macOS's alert up: the strip says Later and stays until it's gone") {
        present()
        alertUp = true
        on = true
        try await ctx.waitUntil("says to click Later", timeout: 2) { guide.phase == .granted && guide.asksForLater }
        _ = await ctx.poll(timeout: 3) { !guide.isActive || granted != 1 }
        ctx.expect(guide.isActive && granted == 1, "waits while the alert is up")
        alertUp = false
        try await ctx.waitUntil("goes on once the alert is gone", timeout: 2) { granted == 2 && !guide.isActive }
      }
      try await ctx.step("the alert a moment after the grant (within the wait): still Later, then on") {
        present()
        alertUp = false
        on = true
        try await ctx.waitUntil("the check", timeout: 2) { guide.phase == .granted }
        _ = await ctx.poll(timeout: PermissionGuide.alertWait - 1) { !guide.isActive || guide.asksForLater }
        ctx.expect(guide.isActive && !guide.asksForLater, "still waiting for an alert")
        alertUp = true
        try await ctx.waitUntil("says to click Later", timeout: 1) { guide.asksForLater }
        alertUp = false
        try await ctx.waitUntil("goes on once it's gone", timeout: 2) { granted == 3 && !guide.isActive }
      }
      try await ctx.step("seen with Dew in front, the alert behind it: no Later, on as for the rest") {
        present()
        settingsFront = false
        alertUp = true
        on = true
        try await ctx.waitUntil("the check", timeout: 2) { guide.phase == .granted }
        try await ctx.waitUntil("goes on without waiting for the alert", timeout: 2.5) { granted == 4 && !guide.isActive }
        ctx.expect(!guide.asksForLater, "never said Later over Dew")
      }
      try await ctx.step("the user leaves System Settings while the alert is up: on there, without Dew pulled forward") {
        settingsFront = true
        present()
        alertUp = true
        on = true
        try await ctx.waitUntil("says to click Later", timeout: 2) { guide.asksForLater }
        settingsFront = false
        try await ctx.waitUntil("goes on", timeout: 1) { granted == 5 && !guide.isActive }
      }
      try await ctx.step("the password prompt, then the alert a moment after it: Later throughout, on once both are gone") {
        settingsFront = true
        present()
        alertUp = true
        on = true
        try await ctx.waitUntil("says to click Later", timeout: 2) { guide.asksForLater }
        // The prompt fades out; the alert comes a moment later.
        alertUp = false
        _ = await ctx.poll(timeout: 0.25) { !guide.isActive || granted != 5 }
        ctx.expect(guide.isActive && granted == 5, "still waits between the two")
        alertUp = true
        _ = await ctx.poll(timeout: 0.6) { !guide.isActive || granted != 5 }
        ctx.expect(guide.isActive && guide.asksForLater && granted == 5, "says Later over the alert")
        alertUp = false
        try await ctx.waitUntil("goes on once the alert is gone", timeout: 2) { granted == 6 && !guide.isActive }
      }
    }

    s.test("permission guide: macOS's reopen alert is told from System Settings' window list") { ctx in
      let settings: pid_t = 501, own: pid_t = 502, helper: pid_t = 503, utility: pid_t = 504, app: pid_t = 505
      let policies: [pid_t: NSApplication.ActivationPolicy] = [settings: .regular, own: .regular, helper: .prohibited,
                                                               utility: .accessory, app: .regular]
      let modal = Int(CGWindowLevelForKey(.modalPanelWindow)), floating = Int(CGWindowLevelForKey(.floatingWindow))
      func window(_ pid: pid_t, _ id: Int, layer: Int, _ rect: CGRect, alpha: Double = 1) -> [String: Any] {
        [kCGWindowOwnerPID as String: pid, kCGWindowNumber as String: CGWindowID(id), kCGWindowLayer as String: layer,
         kCGWindowBounds as String: rect.dictionaryRepresentation, kCGWindowAlpha as String: alpha]
      }
      let main = window(settings, 1, layer: 0, CGRect(x: 200, y: 100, width: 715, height: 560))
      let over = CGRect(x: 400, y: 250, width: 260, height: 200)
      func up(_ extra: [String: Any]...) -> Bool {
        SystemSettingsWindow.alertIsUp(in: [main] + extra, settingsPID: settings, ownPID: own) { policies[$0] }
      }
      ctx.expect(!up(), "System Settings alone")
      ctx.expect(up(window(settings, 2, layer: 0, over)), "a sheet of System Settings' own")
      ctx.expect(up(window(settings, 2, layer: modal, over)), "a modal panel of System Settings' own")
      ctx.expect(up(window(helper, 2, layer: modal, over)), "an alert of a helper without a Dock icon")
      ctx.expect(!up(window(utility, 2, layer: floating, over)), "not a menu bar utility's floating widget")
      ctx.expect(!up(window(utility, 2, layer: 0, over)), "not a menu bar utility's window")
      ctx.expect(!up(window(app, 2, layer: modal, over)), "not another app's own panel")
      ctx.expect(!up(window(own, 2, layer: modal, over)), "not Dew's strip")
      ctx.expect(!up(window(helper, 2, layer: modal, CGRect(x: 1200, y: 100, width: 260, height: 200))), "not one beside the window")
      ctx.expect(!up(window(helper, 2, layer: modal, over, alpha: 0)), "not an invisible one")
      ctx.expect(!up(window(helper, 2, layer: modal, CGRect(x: 400, y: 250, width: 40, height: 20))), "not a tooltip-sized one")
      ctx.expect(!SystemSettingsWindow.alertIsUp(in: [window(helper, 2, layer: modal, over)], settingsPID: settings, ownPID: own) { policies[$0] },
                 "nothing without System Settings' window")
    }

    s.test("permission guide: the strip docks below System Settings, as low as the screen allows when it's short of room") { ctx in
      // A 1440 × 900 screen whose Dock takes the bottom 70 pt and the menu bar the top 25.
      let visible = NSRect(x: 0, y: 70, width: 1440, height: 805)
      let size = CGSize(width: PermissionGuide.stripWidth(in: NSRect(x: 0, y: 0, width: 715, height: 560)), height: 110)
      let gap = PermissionGuide.stripGap, inset = PermissionGuide.stripInset
      let lowest = visible.minY + inset   // as low as the strip goes: the inset above the Dock
      let rows = [
        Row(label: "room below", settings: NSRect(x: 100, y: 300, width: 715, height: 560), y: 300 - gap - 110, right: 0),
        Row(label: "just room", settings: NSRect(x: 100, y: lowest + 110 + gap, width: 715, height: 560), y: lowest, right: 0),
        // The gap closes first.
        Row(label: "a few points short", settings: NSRect(x: 100, y: lowest + 110 + gap - 5, width: 715, height: 560), y: lowest, right: 0),
        Row(label: "over the window by a point", settings: NSRect(x: 100, y: lowest + 110 - 1, width: 715, height: 560), y: lowest, right: 1),
        Row(label: "over it by more than the inset", settings: NSRect(x: 100, y: 150, width: 715, height: 560), y: lowest, right: inset),
        Row(label: "on the Dock's edge", settings: NSRect(x: 100, y: 70, width: 715, height: 620), y: lowest, right: inset),
        Row(label: "zoomed to the screen's height", settings: NSRect(x: 100, y: 70, width: 715, height: 805), y: lowest, right: inset),
        Row(label: "partly behind the Dock", settings: NSRect(x: 100, y: 20, width: 715, height: 560), y: lowest, right: inset),
      ]
      for row in rows {
        let strip = PermissionGuide.placement(for: size, in: row.settings, visible: visible)
        ctx.expect(visible.contains(strip), "\(row.label): on the screen, off the Dock", "\(strip) in \(visible)")
        ctx.expectEqual(strip.minY, row.y, "\(row.label): as low as it can go, at most a gap under the window")
        ctx.expectEqual(row.settings.maxX - strip.maxX, row.right, "\(row.label): its right edge")
        // Never more over the window than it was inside along its bottom.
        ctx.expect(strip.minY <= max(row.settings.minY, visible.minY) + inset, "\(row.label): never over more than inside", "\(strip)")
        // Its ‹ under the sidebar's edge, its arrow and line under the pane's list.
        ctx.expect(strip.minX < row.settings.minX + PermissionGuide.settingsSidebarWidth
                     && strip.minX > row.settings.minX + PermissionGuide.settingsSidebarWidth - 60,
                   "\(row.label): from just over the sidebar's edge", "\(strip)")
      }
      // Zoomed: exactly where it went inside before.
      let zoomed = NSRect(x: 100, y: 70, width: 715, height: 805)
      ctx.expectEqual(PermissionGuide.placement(for: size, in: zoomed, visible: visible),
                      NSRect(x: zoomed.maxX - inset - size.width, y: zoomed.minY + inset, width: size.width, height: size.height),
                      "zoomed: where the inside placement had it")
      // A laptop screen with the Dock and an external one to its right without it: the screen with most of the window.
      let laptop = (frame: NSRect(x: 0, y: 0, width: 1440, height: 900), visible: visible)
      let external = (frame: NSRect(x: 1440, y: 0, width: 1920, height: 1080), visible: NSRect(x: 1440, y: 0, width: 1920, height: 1055))
      for (label, minX, expected) in [("mostly on the laptop's", 1000.0, laptop.visible), ("mostly on the external", 1300.0, external.visible),
                                      ("wholly on the external", 2000.0, external.visible)] {
        // 150 pt up: room below on the external screen, none above the laptop's Dock.
        let window = NSRect(x: minX, y: 150, width: 715, height: 560)
        let screenVisible = PermissionGuide.visibleFrame(around: window, screens: [laptop, external])
        ctx.expectEqual(screenVisible, expected, "two screens, a window \(label): that screen's visible part")
        let strip = PermissionGuide.placement(for: size, in: window, visible: screenVisible)
        ctx.expectEqual(strip.minY, expected == external.visible ? 150 - gap - 110 : lowest,
                        "two screens, a window \(label): placed for that screen")
      }
      // Pushed past the screen's right edge: the strip stays on the screen.
      let pushed = PermissionGuide.placement(for: size, in: NSRect(x: 1100, y: 300, width: 715, height: 560), visible: visible)
      ctx.expectEqual(pushed.maxX, visible.maxX, "a window past the screen's edge: the strip kept on it")
      // No window: the screen with the pointer (not the main one, on a Mac with two). Read on both sides of the call, in
      // case another run on the Mac moves the pointer between screens meanwhile.
      func pointerScreen() -> NSRect? {
        (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame
      }
      let before = pointerScreen()
      let alone = PermissionGuide.placement(for: CGSize(width: PermissionGuide.standaloneWidth, height: 110), in: nil)
      let screens = [before, pointerScreen()].compactMap { $0 }
      ctx.expect(!screens.isEmpty, "a screen")
      ctx.expect(screens.contains { $0.insetBy(dx: -1, dy: -1).contains(alone) }, "no window: on its own, on the pointer's screen",
                 "\(alone) in \(screens)")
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
      // This test only: the real System Settings (the host's, never the user's Mac in background runs).
      guide.openSettings = { NSWorkspace.shared.open($0) }

      /// The ‹ shows only while guiding in System Settings: "Not now" and "Later" do the same elsewhere.
      @MainActor func hasBack() -> Bool { guide.window.map { E2EViewFrames.frame("permissionGuide.backFrame", in: $0) != nil } == true }
      @MainActor func settingsFrame() throws -> NSRect { try ctx.unwrap(SystemSettingsWindow.frame(), "System Settings' window") }
      /// The pane loaded: System Settings' window and the strip docked to it hold still for half a second.
      @MainActor func settingsSettled(_ what: String) async throws {
        try await ctx.waitUntilSteady("\(what): the pane loaded, the window settled", timeout: 5, interval: 0.1, consecutiveReads: 6) {
          SystemSettingsWindow.frame().flatMap { settings in guide.window.map { [settings, $0.frame] } }
        }
      }
      /// The strip from its own window, with where it sits. With `--e2e-capture-settings` also System Settings' window and
      /// the strip together, by window id (only those two windows): capturing another app's window makes macOS 26 ask to
      /// "bypass the system private window picker" until that's allowed, so only on request, and only when the run also
      /// turns screen captures on (`E2ECapture.screenCaptureOptIn`).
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
          let placed = PermissionGuide.placement(for: panel.frame.size, in: settings)
          ctx.expect(abs(panel.frame.minX - placed.minX) < 1 && abs(panel.frame.minY - placed.minY) < 1,
                     "docked to the window (below it, or inside when the screen has no room)", "\(panel.frame) on \(settings)")
        }
        ctx.log("\(name): System Settings \(try settingsFrame()), guide \(panel.frame)")
        ctx.capture(panel, name)
        guard capturesSettings else { return }
        if let png = overSettings() {
          ctx.attach(png, name: E2EContext.slug(name + " - over Settings") + ".png")
        } else {
          ctx.log("\(name): no capture over Settings (\(E2ECapture.screenCaptureSkipReason ?? "no picture from the window server"))")
        }
      }
      /// The strip alone (not docked: no System Settings frame to check it against).
      @MainActor func dockedCaptureAlone(_ name: String) async throws {
        let panel = try ctx.unwrap(guide.window, "the guide's window")
        ctx.expect(panel.frame.width > 300 && panel.frame.height > 40, "the strip has its size", "\(panel.frame)")
        ctx.capture(panel, name)
      }

      try await ctx.step("Full Disk Access: Settings opens on the pane, the strip docks to it with Dew to drag") {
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
        try await settingsSettled("Full Disk Access")
        let settings = try settingsFrame()
        let panel = try ctx.unwrap(guide.window?.frame, "guide frame")
        let lowest = PermissionGuide.visibleFrame(around: settings).minY + PermissionGuide.stripInset
        ctx.expect(abs(panel.minY - max(settings.minY - PermissionGuide.stripGap - panel.height, lowest)) < 1,
                   "below the window, or as low as the screen allows", "\(panel) vs \(settings)")
        try await dockedCapture("guide on System Settings - Full Disk Access")
      }

      try await ctx.step("the guide follows System Settings' window as it moves: below it, inside at the screen's bottom") {
        guard AXIsProcessTrusted(), let pid = SystemSettingsWindow.app?.processIdentifier else {
          ctx.log("no Accessibility for this build: moving System Settings isn't checked")
          return
        }
        let before = try settingsFrame()
        let app = AXUIElementCreateApplication(pid)
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
        let window = try ctx.unwrap((windows as? [AXUIElement])?.first, "System Settings' AX window")
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        let visible = PermissionGuide.visibleFrame(around: before)
        /// Moves System Settings' window to `x`, its bottom at `bottom`, and waits for the strip to follow to its place
        /// there. Fixed spots, not "where it was, nudged": the window doesn't drift
        /// from run to run (it once crept to the screen's bottom on the E2E host, 40 pt a run).
        @MainActor func move(x: CGFloat, bottom: CGFloat, _ what: String) async throws -> NSRect {
          let y = bottom + before.height
          var point = CGPoint(x: x, y: primaryHeight - y)
          let value = try ctx.unwrap(AXValueCreate(.cgPoint, &point), "position")
          var last = ""
          defer { ctx.log("\(what): \(last)") }
          try await ctx.waitUntil("moved, the guide followed: \(what)", timeout: 6) {
            guard let settings = SystemSettingsWindow.frame(), let panel = guide.window?.frame else { return false }
            last = "settings \(settings) guide \(panel) visible \(guide.window?.isVisible == true) docked \(guide.isDocked) "
              + "front \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "-")"
            // Set again until it's there: a move while the pane still loads can be lost.
            guard abs(settings.minX - x) < 2, abs(settings.minY - bottom) < 2 else {
              AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
              return false
            }
            let placed = PermissionGuide.placement(for: panel.size, in: settings)
            return abs(panel.minX - placed.minX) < 2 && abs(panel.minY - placed.minY) < 2
          }
          // Capture timing: the window server shows the strip's move a frame or so later, so a capture in the same tick has it
          // where it was.
          await ctx.sleep(0.3)
          return try settingsFrame()
        }
        // The same spots every run, so captures from two builds compare.
        let x = visible.minX + 120
        // On the Dock's edge, a little short of room, then at the top, where the rest of the test goes on.
        let lowest = visible.minY + PermissionGuide.stripInset
        let low = try await move(x: x, bottom: visible.minY, "on the Dock's edge")
        let lowStrip = try ctx.unwrap(guide.window?.frame, "guide frame")
        ctx.expect(abs(lowStrip.minY - lowest) < 1 && low.contains(lowStrip), "on the Dock's edge: where it went inside",
                   "\(lowStrip) in \(low)")
        ctx.log("on the Dock's edge: \(lowStrip.maxY - low.minY) pt over the window")
        try await dockedCapture("guide over System Settings - on the Dock's edge")
        let short = try await move(x: x, bottom: visible.minY + 60, "a little short of room")
        let shortStrip = try ctx.unwrap(guide.window?.frame, "guide frame")
        ctx.expect(abs(shortStrip.minY - lowest) < 1 && abs(shortStrip.maxY - short.minY - (lowStrip.maxY - low.minY - 60)) < 1,
                   "a little short of room: as low as it goes, over the window only by what it's short", "\(shortStrip) under \(short)")
        ctx.log("a little short of room: \(shortStrip.maxY - short.minY) pt over the window")
        try await dockedCapture("guide over System Settings - a little short of room")
        let high = try await move(x: x, bottom: visible.maxY - before.height, "at the screen's top")
        let strip = try ctx.unwrap(guide.window?.frame, "guide frame")
        if high.minY - PermissionGuide.stripGap - strip.height >= lowest {
          ctx.expect(abs(high.minY - PermissionGuide.stripGap - strip.maxY) < 1 && abs(high.maxX - strip.maxX) < 1,
                     "room below: under the window, a gap below it, right edges lined up", "\(strip) under \(high)")
        } else {
          ctx.log("a screen too short for the strip under the window even at its top (\(visible)): nothing to check below")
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
        // Through the check's burst: System Settings stays in front, nothing granted.
        _ = await ctx.poll(timeout: 1.4) { granted || NSWorkspace.shared.frontmostApplication?.bundleIdentifier != SystemSettingsWindow.bundleID }
        try await dockedCapture("guide - Full Disk Access on, click Later")
        ctx.expect(guide.isActive && !granted && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SystemSettingsWindow.bundleID,
                   "System Settings stays in front while the alert is up")
        alertUp = false
        try await ctx.waitUntil("back in Dew once the alert is gone", timeout: 3) { granted && NSApp.isActive && !guide.isActive }
      }

      try await ctx.step("Full Disk Access first seen back in Dew (the Dock), the alert behind it: no Later over Dew") {
        let alertCheck = guide.alertIsUp
        defer { guide.alertIsUp = alertCheck }
        var on = false, granted = false, saidLater = false
        guide.alertIsUp = { true }
        guide.present(PermissionGuide.Request(permission: .fullDiskAccess, onGranted: { granted = true }, isGranted: { on }))
        try await ctx.waitUntil("docked", timeout: 10) {
          guide.isDocked && guide.window?.isVisible == true
            && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == SystemSettingsWindow.bundleID
        }
        AppActivation.activate(ignoringOtherApps: true)
        try await ctx.waitUntil("back in Dew, still waiting", timeout: 4) { NSApp.isActive && guide.waitingInDew }
        on = true
        try await ctx.waitUntil("the check, then on in Dew", timeout: 4) {
          if guide.asksForLater { saidLater = true }
          return granted && !guide.isActive
        }
        ctx.expect(!saidLater, "never said to click Later over Dew")
        ctx.expect(NSApp.isActive, "Dew stays in front")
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
        try await settingsSettled("Camera")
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
        try await settingsSettled("Screen Recording")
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
        try await self.windowAtRest(ctx, "the strip says Quit & Reopen", in: try ctx.unwrap(guide.window, "the guide's window"))
        try await dockedCapture("guide - Quit and Reopen")
        ctx.expect(!hasBack(), "no ‹ beside Later")
        guide.cancel()
        PermissionResume.clear(in: guide.defaults)
      }
    }
  }
}
