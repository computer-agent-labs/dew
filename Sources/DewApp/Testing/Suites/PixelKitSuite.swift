#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pixel sweep, area "kit": extensions, passwords and autofill,
/// downloads, favorites and the shared kit (popovers, tooltips, key caps, buttons, Settings controls, glass edges, the
/// palette in every theme), each state captured as `pixel/kit/<surface>/<state>/<appearance>[-<theme>]` so two runs can
/// be compared pixel for pixel. The states come from the app's own dev scenarios (`UIScenarios`) or the same model
/// calls, on the mock engine with the stand-in desktop under the glass. The captures are the result: nothing here reads
/// them, and a missing control only logs. Run: `scripts/run-e2e.sh pixel-kit --mock` (explicit only: `all` leaves it
/// out).
final class PixelKitSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-kit", explicitOnly: true) { s in
      s.summary = "Pixel sweep captures of the kit area (extensions, passwords, downloads, applets, popovers, tooltips, key caps, themes)."
      let needs: Set<E2ERequirement> = [.shellDriver, .captures, .foreground]

      s.test("kit extensions", timeout: 600, requires: needs) { ctx in
        let k = try await PixelKit(ctx)
        for look in PixelKit.looks {
          await k.scenario("extensions", "extensions/manager/installed", look, reset: false)
          // A section's keys show while the pointer is over it (`hoveredSection`).
          await k.hovered("extension.section.global", "extensions/manager/section-keys/\(look.name)")
          if let installed = UIScenarios.Scenario(rawValue: "extensions") { await installed.reset(app: k.app); await ctx.sleep(0.4) }
          await k.scenario("extneedsyoutoast", "extensions/title-row/needs-ok", look)
          await k.scenario("extneedsyou", "extensions/manager/needs-ok", look)
          await k.scenario("extneedsyouprompt", "extensions/prompt/needs-you", look)
          await k.scenario("extasksformore", "extensions/prompt/asks-for-more", look)
          await k.scenario("extasksremoval", "extensions/prompt/asks-removal", look)
          await k.scenario("extlaunch", "extensions/launcher/first-row", look)
          await k.scenario("wsextensions", "extensions/workspace-settings/rest", look)
          await k.scenario("extghost", "extensions/ghost/new", look)
        }
        for name in ["extghostback", "extghostfloat", "extghostinstall", "extghostswitch"] {
          await k.scenario(name, "extensions/ghost/\(name.dropFirst("extghost".count))", .light)
        }
        k.finish()
      }

      s.test("kit passwords and autofill", timeout: 600, requires: needs) { ctx in
        let k = try await PixelKit(ctx)
        let env = try ctx.unwrap(k.app.commandSystem?.env, "command environment")
        let passwords = try ctx.unwrap(k.app.passwords, "passwords")
        let autofill = try ctx.unwrap(passwords.autofill, "autofill")
        if let extensions = k.app.commandSystem?.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
          extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
        }
        for address in autofill.controller.allAddresses() { autofill.delete(address) }
        @MainActor func settings(_ section: AutofillSection, _ path: String) async {
          for look in PixelKit.looks {
            env.autofillSection = section
            await k.modal(.accountPreferences(.passwordManager), path, look, settle: 1.2)
          }
        }
        await settings(.passwords, "passwords/list/empty")
        _ = await passwords.importRows([
          .init(host: "github.com", username: "jane@example.com", password: "correct-horse-1"),
          .init(host: "apple.com", username: "jane.appleseed", password: "battery-staple-2"),
          .init(host: "news.ycombinator.com", username: "jane", password: "hunter22-3"),
          .init(host: "example.org", username: "j.appleseed@example.org", password: "tr0ub4dor-4"),
        ])
        await ctx.sleep(0.5)
        await settings(.passwords, "passwords/list/full")
        await settings(.addresses, "autofill/addresses/empty")
        _ = autofill.save(SavedAddress(label: "Home", fullName: "Jane Appleseed", street: "12 Main St\nApt 4", city: "Springfield",
                                       region: "IL", postcode: "62704", country: "US", phone: "+1 217 555 0100", email: "jane@example.com"))
        _ = autofill.save(SavedAddress(label: "Work", fullName: "Jane Appleseed", company: "Example Inc.", street: "1 Infinite Loop",
                                       city: "Cupertino", region: "CA", postcode: "95014", country: "US"))
        await ctx.sleep(0.3)
        await settings(.addresses, "autofill/addresses/list")
        await settings(.cards, "autofill/cards/empty")
        _ = autofill.save(SavedCard(number: "4242424242424242", nickname: "Everyday", expMonth: 4, expYear: 2028),
                          secret: CardSecret(number: "4242424242424242", nameOnCard: "Jane Appleseed"))
        await ctx.sleep(0.3)
        await settings(.cards, "autofill/cards/list")
        env.autofillSection = .passwords
        for look in PixelKit.looks {
          await k.modal(.savePassword(host: "github.com", username: "jane@example.com", password: "correct-horse-1", editing: false),
                        "passwords/save-modal/rest", look)
          await k.modal(.viewCredentials(host: "", username: nil, action: .copy), "passwords/search-modal/full", look)
          await k.modal(.importView(.passwords), "passwords/import/rest", look)
          await k.modal(.viewCardCredentials(action: .copy), "autofill/card-search-modal/rest", look)
          await k.modal(.addNewCreditCard, "autofill/add-card/rest", look)
        }
        ctx.onCleanup {
          for address in autofill.controller.allAddresses() { autofill.delete(address) }
        }
        k.finish()
      }

      s.test("kit downloads", timeout: 300, requires: needs) { ctx in
        let k = try await PixelKit(ctx)
        let mock = try ctx.unwrap(k.app.engine.underlying as? MockBrowserEngine, "the mock engine (run with --mock)")
        for look in PixelKit.looks {
          k.app.colorScheme = look.scheme
          await k.before("downloads/list/base/\(look.name)")
        }
        k.app.rightPanel.sideViewType = .downloadManager
        k.app.rightPanel.showing = true
        ctx.onCleanup {
          k.app.rightPanel.showing = false
          k.app.rightPanel.sideViewType = .home
        }
        await ctx.sleep(0.8)
        await k.both("downloads/list/empty")
        let slow = mock.simulateDownload(filename: "Quarterly report.pdf", totalBytes: 5_000_000, duration: .seconds(3600))
        ctx.onCleanup { slow.cancel() }
        await ctx.sleep(1.0)
        await k.both("downloads/list/progress")
        _ = mock.simulateDownload(filename: "Holiday photos.zip", totalBytes: 1_200_000, duration: .milliseconds(200))
        await ctx.sleep(1.2)
        await k.both("downloads/list/done")
        k.app.toasts.clearAll()
        await k.scenario("flaggeddownload", "downloads/list/flagged", .light, reset: false)
        await k.both("downloads/list/flagged-both")
        k.finish()
      }

      s.test("kit applets", timeout: 600, requires: needs) { ctx in
        let k = try await PixelKit(ctx)
        for (name, path) in [("appletsempty", "empty"), ("appletsone", "one"), ("appletstwo", "two"), ("appletsthree", "three"),
                             ("appletsfour", "four"), ("appletsfive", "five"), ("applets", "six"), ("appletsfournarrow", "four-narrow"),
                             ("appletopen", "open"), ("appletnumbers", "numbers"), ("appletdrop", "drop"), ("appletdropone", "drop-one"),
                             ("appletdropthree", "drop-three"), ("appletdropempty", "drop-empty"), ("appletsownprofile", "own-profile"),
                             ("appletsprivate", "private"), ("appletsprivateopen", "private-open"), ("appletsprivateempty", "private-empty")] {
          await k.scenario(name, "applets/grid/\(path)", .light)
        }
        await k.scenario("appletsfour", "applets/grid/four", .dark)
        await k.scenario("appletopen", "applets/grid/open", .dark)
        for look in PixelKit.looks {
          await k.scenario("appletpicker", "applets/picker/open", look)
          await k.scenario("appletpickertyped", "applets/picker/typed", look)
        }
        k.finish()
      }

      s.test("kit key caps, Settings controls and themes", timeout: 600, requires: needs) { ctx in
        let k = try await PixelKit(ctx)
        for look in PixelKit.looks {
          await k.scenario("keycapsprefs", "keycaps/settings-shortcuts/window", look)
          await k.scenario("keycapscheatsheet", "keycaps/cheat-sheet/window", look)
          await k.scenario("keycapscommands", "keycaps/command-bar/window", look)
          await k.modal(.accountPreferences(.appearance), "controls/settings-look/rest", look, settle: 0.9, scrolledToEnd: true)
          await k.modal(.accountPreferences(.general), "controls/settings-general/rest", look)
          await k.scenario("main", "palette/window/rest", look, theme: "magic")
          await k.scenario("sidehome", "palette/side-home/rest", look, theme: "magic")
        }
        // Themes that set their own scheme (Custom with light or dark, the solid frame, an incognito workspace).
        await k.scenario("themegradient", "palette/window/rest", nil, file: "light-custom")
        await k.scenario("themegradientdark", "palette/window/rest", nil, file: "dark-custom")
        await k.scenario("themesolid", "palette/window/rest", nil, file: "light-solid")
        await k.scenario("themesoliddark", "palette/window/rest", nil, file: "dark-solid")
        await k.scenario("themepicker", "palette/theme-picker/open", nil, file: "light-custom")
        await k.scenario("themepickerdark", "palette/theme-picker/open", nil, file: "dark-custom")
        await k.scenario("privatews", "palette/window/rest", .light, file: "light-private")
        await k.scenario("privatewsdark", "palette/window/rest", nil, file: "dark-private")
        k.finish()
      }

      s.test("kit popovers and tooltips", timeout: 300, requires: needs.union([.fixtures])) { ctx in
        let k = try await PixelKit(ctx)
        let commands = try ctx.unwrap(k.app.commandSystem, "command system")
        let content = try ctx.unwrap(k.w.contentView, "content view")
        let host = k.app.currentWorkspace?.activeTab?.url?.host() ?? "example.com"
        let stand = PopoverGlassStandIn()
        let spot = PopoverGlassProbe.standInSpot(state: stand, host: host, commands: commands, app: k.app)
        spot.frame = NSRect(x: content.bounds.midX + 40, y: content.bounds.midY + 140, width: 24, height: 24)
        content.addSubview(spot)
        ctx.onCleanup {
          stand.kind = nil
          spot.removeFromSuperview()
        }
        for look in PixelKit.looks {
          k.app.colorScheme = look.scheme
          await ctx.sleep(0.8)
          await k.before("popover/base/\(look.name)")
          for kind in PopoverGlassStandIn.Kind.allCases {
            stand.kind = kind
            try? await ctx.waitUntil("\(look.name): \(kind.rawValue) opens", timeout: 5) { !PixelKit.overlays(except: k.w).isEmpty }
            await ctx.sleep(0.8)
            await k.shoot("popover/\(kind.rawValue)/open/\(look.name)")
            stand.kind = nil
            try? await ctx.waitUntil("\(look.name): \(kind.rawValue) closes", timeout: 5) { PixelKit.overlays(except: k.w).isEmpty }
            await ctx.sleep(0.4)
          }
        }
        // The popover's fade in and out, as numbers: a window's own capture leaves the window's alpha out, so the curve
        // is read instead (`PixelKit.fadeCurve`).
        k.app.colorScheme = .light
        await ctx.sleep(0.6)
        stand.kind = .siteSettings
        await k.fadeCurve("popover/site-settings/fade-in")
        await ctx.sleep(0.5)
        stand.kind = nil
        await k.fadeCurve("popover/site-settings/fade-out")
        try? await ctx.waitUntil("the fade's popover closes", timeout: 5) { PixelKit.overlays(except: k.w).isEmpty }
        spot.removeFromSuperview()
        k.finish()
      }

      // The top bar's "…" list (Your buttons folded in a narrow window): a DewPopover of rows with their glyphs and a
      // divider over Customize Buttons; open, light and dark, and its fade in (the window every 30 ms from the click).
      s.test("kit overflow list", timeout: 300, requires: needs) { ctx in
        let k = try await PixelKit(ctx)
        let savedLayout = k.app.preferences.buttonLayout
        let frame = k.w.frame
        ctx.onCleanup {
          k.app.preferences.buttonLayout = savedLayout
          k.w.setFrame(frame, display: true)
        }
        var layout = ButtonLayout.standard
        for id: CommandID in [.pinMainPage, .renameMainPage, .moveMainPage] {
          layout.add(id, to: .topBar)
          layout.add(id, to: .titleBar)
        }
        k.app.preferences.buttonLayout = layout
        @MainActor func shown(_ id: String) -> Bool { E2EViewFrames.frame(id, in: k.w) != nil }
        // Narrower until the bar folds buttons into "…" (at 760 pt the bar's buttons still fit).
        for width: CGFloat in [760, 640, 560] {
          k.w.setFrame(NSRect(x: frame.minX, y: frame.maxY - frame.height, width: width, height: frame.height), display: true)
          await ctx.sleep(0.8)
          if shown("topbar.overflow.topBar") || shown("topbar.overflow.titleBar") { break }
        }
        // The window narrows on its own: the width it stopped at says whether two captures are of the same window.
        ctx.log("overflow list: window \(Int(k.w.frame.width)) pt wide")
        let place = shown("topbar.overflow.topBar") ? "topBar" : "titleBar"
        guard let dots = E2EViewFrames.frame("topbar.overflow.\(place)", in: k.w) else {
          ctx.log("no \"…\" in a window down to 560 pt")
          k.finish()
          return
        }
        for look in PixelKit.looks {
          k.app.colorScheme = look.scheme
          await ctx.sleep(0.6)
          await k.before("overflow/list/open/\(look.name)-before")
          // The curve read from before the click (the sampler runs beside it), so its clock starts at the press.
          let curve = look.name == "light" ? Task { @MainActor in await k.fadeCurve("overflow/list/fade-in") } : nil
          await E2EInput.click(at: NSPoint(x: dots.midX, y: dots.midY), in: k.w)
          await curve?.value
          try? await ctx.waitUntil("\(look.name): the list opens", timeout: 3) { !PixelKit.overlays(except: k.w).isEmpty }
          await ctx.sleep(0.8)
          await k.shoot("overflow/list/open/\(look.name)")
          if let list = PixelKit.overlays(except: k.w).first { E2EInput.pressNow(.escape, in: list) }
          try? await ctx.waitUntil("\(look.name): the list closes", timeout: 3) { PixelKit.overlays(except: k.w).isEmpty }
          await ctx.sleep(0.4)
        }
        k.finish()
      }

      s.test("kit tooltips", timeout: 300, requires: needs) { ctx in
        let k = try await PixelKit(ctx)
        // A tooltip: the top bar's sidebar button under the pointer (posted to the window), its bubble after the wait, on
        // glass and on the solid frame. At the window's top left: Notification Center's banners cover its top right.
        @MainActor func tip() -> NSWindow? { k.w.childWindows?.first { $0 is ToolTipWindow && $0.isVisible && $0.alphaValue > 0.9 } }
        for look in PixelKit.looks {
          for solid in [false, true] {
            k.app.forcesSolidFrame = solid
            k.app.colorScheme = look.scheme
            await ctx.sleep(0.8)
            await E2EInput.hover(to: NSPoint(x: k.w.frame.width * 0.6, y: k.w.frame.height * 0.5), in: k.w)
            try? await ctx.waitUntil("\(look.name): no tooltip before", timeout: 3) { tip() == nil }
            await k.before("tooltip/sidebar-toggle/shown/\(look.name)\(solid ? "-solid" : "")-before")
            guard let control = E2EViewFrames.frame("topbar.sidebarToggle", in: k.w) else {
              ctx.log("\(look.name): no sidebar button")
              continue
            }
            await E2EInput.hover(to: NSPoint(x: control.midX, y: control.midY), in: k.w)
            try? await ctx.waitUntil("\(look.name): the sidebar button's tooltip", timeout: 4) { tip() != nil }
            await ctx.sleep(0.4)
            await k.shoot("tooltip/sidebar-toggle/shown/\(look.name)\(solid ? "-solid" : "")")
          }
        }
        k.app.forcesSolidFrame = false
        await E2EInput.hover(to: NSPoint(x: k.w.frame.width * 0.6, y: k.w.frame.height * 0.5), in: k.w)
        k.finish()
      }
    }]
  }
}

/// One appearance a state is captured in.
struct PixelKitLook: CustomStringConvertible {
  let name: String
  let scheme: ColorSchemeSetting
  static let light = PixelKitLook(name: "light", scheme: .light)
  static let dark = PixelKitLook(name: "dark", scheme: .dark)
  var description: String { name }
}

/// The kit sweep's helpers: the shell, the stand-in desktop, a scenario or modal per state, and its captures.
@MainActor
final class PixelKit {
  static let looks: [PixelKitLook] = [.light, .dark]
  let ctx: E2EContext
  let app: AppState
  let w: NSWindow
  private let schemeBefore: ColorSchemeSetting
  private var shots = 0

  init(_ ctx: E2EContext) async throws {
    if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
    self.ctx = ctx
    let (_, w) = try await ctx.shell()
    self.w = w
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    self.app = app
    schemeBefore = app.preferences.colorScheme
    DemoContent.seed(app: app, extraTabs: 0)
    UIScenarios.giveKnownExtensionsTheirIcons(app)
    app.showsStandInDesktop = true
    app.toasts.clearAll()
    // The sweep's one window size (1200×760 content, here no taller than the screen leaves: a 1280×800 screen
    // with its menu bar and Dock leaves 698), at the same place on screen in every run, set whole so the window doesn't
    // constrain it its own way (the app's first window came out 2 pt shorter).
    let frameBefore = w.frame
    _ = await PixelScreen.twoX(ctx)
    let visible = PixelScreen.area(of: w, fallback: NSRect(x: 0, y: 0, width: 1280, height: 760))
    // 680: under what the app's first window leaves on a test Mac (its visible height read 696 there).
    let height = min(680, visible.height)
    w.setFrame(NSRect(x: visible.minX + 20, y: visible.maxY - height, width: 1200, height: height), display: true)
    ctx.log("pixel/kit window \(NSStringFromRect(w.frame)) on visible \(NSStringFromRect(visible))")
    try await ctx.env.ensureForeground(w)
    let before = schemeBefore
    ctx.onLateCleanup {
      app.showsStandInDesktop = false
      app.colorScheme = before
      w.setFrame(frameBefore, display: true)
      NSApp.appearance = nil
    }
    await ctx.sleep(0.8)
  }

  func finish() { ctx.log("pixel/kit: \(shots) captures") }

  /// The windows over the main one a state shows: popovers (ours or AppKit's) and tooltip bubbles, left to right.
  static func overlays(except w: NSWindow) -> [NSWindow] {
    NSApp.windows.filter { $0 !== w && $0.isVisible && ($0 is ToolTipWindow || String(describing: type(of: $0)).contains("Popover")) }
      .sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
  }

  /// `window`'s own pixels at `path` + ".png" under the test's artifacts (folders made as the path says).
  func save(_ window: NSWindow, _ path: String) {
    guard let image = E2ESettledCapture.image(window, name: path).image, let png = E2ECapture.pngData(image) else {
      ctx.log("\(path): no image")
      return
    }
    let folder = ctx.artifactDirectory.appendingPathComponent((path as NSString).deletingLastPathComponent, isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    ctx.attach(png, name: path + ".png")
    shots += 1
    ctx.log("\(path): \(image.width)×\(image.height)")
  }

  /// The main window just before a state at `pixel-aux/kit/<name>` (outside `pixel/`, so the diff leaves it out): the
  /// sweep crops each capture to what its state changed in either run, beside the whole window's count.
  func before(_ name: String) async {
    await ctx.sleep(0.5)
    save(w, "pixel-aux/kit/" + name)
  }

  /// A popover's fade as numbers, at `pixel-aux/kit/<name>.txt`: every ~5 ms for 300 ms, the time and the opacity it
  /// shows with (its window's alpha times its content layer's presented opacity).
  func fadeCurve(_ name: String) async {
    let start = CACurrentMediaTime()
    var lines: [String] = []
    var last: NSWindow?
    while CACurrentMediaTime() - start < 0.3 {
      let window = Self.overlays(except: w).first ?? last
      last = window
      let shown = window.map { $0.isVisible ? Double($0.alphaValue) * Double($0.contentView?.layer?.presentation()?.opacity ?? $0.contentView?.layer?.opacity ?? 1) : 0 } ?? 0
      lines.append(String(format: "%6.1f ms  %.3f", (CACurrentMediaTime() - start) * 1000, shown))
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
    let folder = ctx.artifactDirectory.appendingPathComponent(("pixel-aux/kit/" + name as NSString).deletingLastPathComponent, isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    ctx.attach(Data((lines.joined(separator: "\n") + "\n").utf8), name: "pixel-aux/kit/" + name + ".txt")
  }

  /// The main window at `pixel/kit/<name>`, and each popover or tooltip over it at `…-popover<i>`.
  func shoot(_ name: String) async {
    let path = "pixel/kit/" + name
    // States a pointer left from an earlier step could hover (an A/A run: a download row's ✕, the side home's
    // Extensions row and the shelf popover's emoji lit up in one of two runs): the pointer to an empty corner of the
    // page first; the settled capture waits out the fade.
    if ["downloads/list/flagged", "palette/side-home/rest", "popover/shelf-icon/open"].contains(where: { name.hasPrefix($0) }) {
      await E2EInput.hover(to: NSPoint(x: w.frame.width - 24, y: 24), in: w)
      await ctx.sleep(0.3)
    }
    save(w, path)
    for (i, overlay) in Self.overlays(except: w).enumerated() { save(overlay, "\(path)-popover\(i)") }
  }

  /// The pointer over the tagged view `frameID`, the main window captured at `pixel/kit/<state>`, then the pointer back to
  /// an empty corner.
  func hovered(_ frameID: String, _ state: String) async {
    guard let frame = E2EViewFrames.frame(frameID, in: w) else {
      ctx.expect(false, "\(state): no \(frameID) to hover")
      return
    }
    await E2EInput.hover(to: NSPoint(x: frame.midX, y: frame.midY), in: w)
    await ctx.sleep(0.6)
    save(w, "pixel/kit/" + state)
    await E2EInput.hover(to: NSPoint(x: w.frame.width - 24, y: 24), in: w)
    await ctx.sleep(0.3)
  }

  /// The main window in light and in dark, as it is now.
  func both(_ state: String) async {
    for look in Self.looks {
      app.colorScheme = look.scheme
      await ctx.sleep(0.7)
      await shoot("\(state)/\(look.name)")
    }
  }

  /// Runs the dev scenario `name` in `look` (set before and again after it, as some scenarios pick their own scheme; nil
  /// leaves the scenario's own), captures it at `<state>/<file or look[-theme]>`, then undoes it.
  func scenario(_ name: String, _ state: String, _ look: PixelKitLook?, theme: String? = nil, file: String? = nil,
                reset: Bool = true, settle: Double = 0.9) async {
    guard let scenario = UIScenarios.Named(name) else {
      ctx.log("\(state): no scenario \(name)")
      return
    }
    app.toasts.clearAll()
    if let look { app.colorScheme = look.scheme }
    let leaf = file ?? ((look?.name ?? "scenario") + (theme.map { "-\($0)" } ?? ""))
    await before("\(state)/\(leaf)-before")
    await scenario.perform(app: app, window: w)
    if let look {
      app.colorScheme = look.scheme
      NSApp.appearance = NSAppearance(named: look.scheme == .dark ? .darkAqua : .aqua)
    }
    await ctx.sleep(settle)
    // The toasts in the stack's order (oldest first; the front card is the last): two posted at once can land either way.
    ctx.log("toasts: \(app.toasts.visibleToasts.map(\.title))")
    await shoot("\(state)/\(leaf)")
    if reset {
      await scenario.reset(app: app)
      await ctx.sleep(0.4)
    }
    NSApp.appearance = nil
  }

  /// Settings' page scrolled to its end: every scroll view taller than 200 pt right of the sidebar moved down (the dev
  /// scenarios' `scrollDown`; their `scrollToBottom` needs one exactly a page high).
  func scrollLargestToEnd() {
    UIScenarios.scrollDown(in: w.contentView, by: 5000, rightOf: 300)
  }

  /// Presents `modal` in `look`, captures it at `<state>/<look>`, then closes it.
  func modal(_ modal: Modal, _ state: String, _ look: PixelKitLook, settle: Double = 0.9, scrolledToEnd: Bool = false) async {
    guard let env = app.commandSystem?.env else { return }
    app.toasts.clearAll()
    app.colorScheme = look.scheme
    await before("\(state)/\(look.name)-before")
    env.modals.present(modal)
    await ctx.sleep(settle)
    if scrolledToEnd {
      scrollLargestToEnd()
      await ctx.sleep(0.5)
    }
    await shoot("\(state)/\(look.name)")
    while env.modals.modal != nil { env.modals.dismiss() }
    await ctx.sleep(0.4)
  }
}
