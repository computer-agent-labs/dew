#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ApplicationServices
import DewCore

/// Pixel captures of the modals area's surfaces no other pixel suite captures:
/// toasts, page pop-ups, page questions and prompt cards, the mini-window and its first-link tip, the find bar,
/// Peek, Quick Search, Shelves' sheets, the ⌘T bar's dev states, What's new, and the command modals pixel-modals
/// doesn't present (custom search engine, default ad blocker and password manager, extension prompts, profiles,
/// sign-in, the other spinners), plus History with pages picked. Light and dark each, on the mock engine with the
/// stand-in desktop under the glass, in background mode. The captures are the result (`pixel/gaps/<surface>/<look>`,
/// and each other window the state shows as `…-window<N>`, left to right), diffed against the reference captures
/// pixel by pixel. Run by name only: `scripts/run-e2e.sh pixel-gaps --mock`.
final class PixelGapsSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-gaps", explicitOnly: true) { s in
      s.summary = "Pixel parity: the modals area's surfaces no other pixel suite captures (toasts, pop-ups, prompts, mini-window, Peek, Quick Search, Shelves, command modals), light and dark."
      let needs: Set<E2ERequirement> = [.shellDriver, .captures]

      // In three parts (about 10 s a shot: the settled capture, the other windows and the accessibility dump).
      let parts = 3
      for part in 0..<parts {
        s.test("gaps: scenarios \(part + 1) of \(parts)", timeout: 900, requires: needs) { ctx in
          let g = try await PixelGaps(ctx)
          let names = PixelGaps.scenarios.enumerated().filter { $0.offset * parts / PixelGaps.scenarios.count == part }.map(\.element)
          for name in names {
            for look in PixelKit.looks { await g.scenario(name, look) }
          }
          g.finish()
        }
      }

      s.test("gaps: modals", timeout: 600, requires: needs) { ctx in
        let g = try await PixelGaps(ctx)
        let env = try ctx.unwrap(g.app.commandSystem?.env, "command environment")
        let modals: [(String, Modal)] = [
          ("edit-custom-search-engine", .editCustomSearchEngine),
          ("default-ad-blocker", .chooseDefaultAdBlocker(source: .app)),
          ("default-password-manager", .chooseDefaultPasswordManager(source: .app)),
          ("install-extension", .installExtensionPrompt(extensionName: "Dark Reader", icon: .symbol("puzzlepiece.extension.fill"), isTest: false)),
          ("profiles", .profileView),
          ("sign-in", .signIn),
          ("spinner-migration", .spinner(.migration)),
          ("spinner-resetting", .spinner(.resetting)),
          ("spinner-locked-pages", .spinner(.migratingPinnedPages)),
          ("clear-tabs", .clearTabs),
          // Its 22 pt title is 218.5 pt wide: one line in a 220 pt column (the AppKit card measured 216).
          ("preferences-changed", .sensitiveOperation(AlertCatalog.preferencesChangedQuestion(env: env))),
          ("preferences-changed-alert", .modalAlert(AlertCatalog.preferencesChanged(env: env, laterReturnsTo: nil), large: false)),
        ]
        for look in PixelKit.looks {
          for (name, modal) in modals { await g.modal(modal, name, look) }
        }
        g.finish()
      }

      s.test("gaps: history picked", timeout: 300, requires: needs.union([.commandDriver])) { ctx in
        let g = try await PixelGaps(ctx)
        if let c = E2EDrivers.commands { await c.e2eSeedHistory(count: 40) }
        for look in PixelKit.looks {
          g.app.colorScheme = look.scheme
          NSApp.appearance = NSAppearance(named: look.scheme == .dark ? .darkAqua : .aqua)
          let bar = try LazySearchClimbBar(ctx: ctx, window: g.w)
          bar.system.env.run(.lazySearchHistory)
          try await bar.open()
          await ctx.sleep(0.6)
          let urls = (bar.model?.flatOptions ?? []).compactMap { option -> URL? in
            if case .historyVisit(let url) = option.action { return url }
            return nil
          }
          for url in urls.prefix(2) { bar.model?.toggleHistoryPick(url) }
          bar.model?.highlightedIndex = 2
          await ctx.sleep(0.6)
          await g.shoot("history-picked/\(look.name)")
          bar.system.env.modals.dismiss()
          await ctx.sleep(0.5)
        }
        NSApp.appearance = nil
        g.finish()
      }
    }]
  }
}

@MainActor
final class PixelGaps {
  /// The dev scenarios (UIScenarios) of the modals area that no pixel suite captures. Each is run light and dark (the
  /// look set before and after it, as PixelKit does), from a reset app.
  static let scenarios = [
    "toast", "toasts", "toastshover", "toastkeys", "savefailed",
    "popup", "find", "miniwindow", "minilinktip", "peek", "wshud", "sitesettings",
    "quitdownloads", "downloads", "confirm", "renamemodal", "listmodal", "lockedurl",
    "commandbar", "commandtyped", "commandpalette", "editurl", "commandlocked", "commandlockedside",
    "promptcam", "promptcammic", "promptscreen", "promptnotescreen", "promptnotecammic", "promptnotemiconly",
    "promptlocation", "promptnotifications", "promptclipboard", "promptcamoldengine",
    "extsyncadded", "extsyncaddedone", "extuninstalled", "extuninstalledsynced",
    "shelvesempty", "shelves", "shelfpicker", "shelfopenconfirm", "shelfopenedfolder", "shelfrename", "shelfrenameedit",
    "newshelfedit", "shelvesstarlist", "quickempty", "quickemptylive", "whatsnew", "updateuptodate", "cheatsheet",
  ]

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
    UIScenarios.giveKnownSitesFixedIcons(app)
    app.showsStandInDesktop = true
    app.toasts.clearAll()
    // The kit sweep's window: 1200 wide, no taller than 680, at one place (on the Retina screen in a 2x run).
    let frameBefore = w.frame
    _ = await PixelScreen.twoX(ctx)
    let visible = PixelScreen.area(of: w, fallback: NSRect(x: 0, y: 0, width: 1280, height: 760))
    let height = min(680, visible.height)
    w.setFrame(NSRect(x: visible.minX + 20, y: visible.maxY - height, width: 1200, height: height), display: true)
    ctx.log("pixel/gaps window \(NSStringFromRect(w.frame)) at \(w.backingScaleFactor)x")
    let before = schemeBefore
    ctx.onLateCleanup {
      app.showsStandInDesktop = false
      app.colorScheme = before
      w.setFrame(frameBefore, display: true)
      NSApp.appearance = nil
    }
    await ctx.sleep(0.3)
  }

  func finish() { ctx.log("pixel/gaps: \(shots) captures") }

  /// Every other visible window of ours a state shows (panels, pop-ups, mini-windows, popovers, tooltips), left to right.
  func others() -> [NSWindow] {
    NSApp.windows.filter { $0 !== w && $0.isVisible && $0.frame.width >= 8 && $0.frame.height >= 8 && $0.alphaValue > 0 }
      .sorted { ($0.frame.minX, $0.frame.minY, $0.frame.width) < ($1.frame.minX, $1.frame.minY, $1.frame.width) }
  }

  func shoot(_ name: String) async {
    await E2EInput.hover(to: NSPoint(x: w.frame.width - 24, y: 24), in: w)
    await ctx.sleep(0.12)
    let path = "pixel/gaps/" + name
    if ctx.capture(w, path) != nil { shots += 1 }
    ctx.attach(Data(PixelAX.dump().utf8), name: E2EContext.slug(path) + ".ax.txt", allowedWhenPrivate: true)
    for (i, other) in others().enumerated() {
      ctx.log("\(path): window\(i) \(type(of: other)) \(NSStringFromRect(other.frame)) level \(other.level.rawValue)")
      if ctx.capture(other, "\(path)-window\(i)") != nil { shots += 1 }
    }
  }

  /// Runs the dev scenario `name` in `look` and captures it at `<name>/<look>`, then undoes it.
  func scenario(_ name: String, _ look: PixelKitLook) async {
    guard let scenario = UIScenarios.Named(name) else {
      ctx.log("no scenario \(name)")
      return
    }
    app.toasts.clearAll()
    app.colorScheme = look.scheme
    NSApp.appearance = NSAppearance(named: look.scheme == .dark ? .darkAqua : .aqua)
    await ctx.sleep(0.1)
    await scenario.perform(app: app, window: w)
    UIScenarios.nameIncognitoWorkspaces(app)
    app.colorScheme = look.scheme
    NSApp.appearance = NSAppearance(named: look.scheme == .dark ? .darkAqua : .aqua)
    await ctx.sleep(0.25)
    // The toasts in the stack's order (oldest first; the front card is the last): two posted at once can land either way.
    ctx.log("toasts: \(app.toasts.visibleToasts.map(\.title))")
    // A typed scenario's capture is of its text in Lazy Search and the rows it finds: a scenario whose text never reached
    // the field fails rather than passing with the bar on its placeholder.
    if let text = UIScenarios.typedText[name] {
      let model = app.commandSystem?.currentLazySearchModel
      ctx.expect(model?.searchText == text, "\(name)/\(look.name): Lazy Search's field has \"\(text)\"",
                 model.map { "it has \"\($0.searchText)\"" } ?? "no Lazy Search open")
      ctx.expect(model?.flatOptions.isEmpty == false, "\(name)/\(look.name): Lazy Search shows rows for it", "\(model?.flatOptions.count ?? 0) rows")
    }
    await shoot("\(name)/\(look.name)")
    await scenario.reset(app: app)
    while let env = app.commandSystem?.env, env.modals.modal != nil { env.modals.dismiss() }
    app.toasts.clearAll()
    NSApp.appearance = nil
    await ctx.sleep(0.15)
  }

  /// Presents `modal` in `look`, captures it at `<name>/<look>`, then closes it.
  func modal(_ modal: Modal, _ name: String, _ look: PixelKitLook) async {
    guard let env = app.commandSystem?.env else { return }
    app.toasts.clearAll()
    app.colorScheme = look.scheme
    NSApp.appearance = NSAppearance(named: look.scheme == .dark ? .darkAqua : .aqua)
    env.modals.present(modal)
    await ctx.sleep(0.25)
    // The toasts in the stack's order (oldest first; the front card is the last): two posted at once can land either way.
    ctx.log("toasts: \(app.toasts.visibleToasts.map(\.title))")
    await shoot("\(name)/\(look.name)")
    while env.modals.modal != nil { env.modals.dismiss() }
    NSApp.appearance = nil
    await ctx.sleep(0.15)
  }
}

/// The app's windows' accessibility trees as text, for diffing two runs state by state: one
/// line per element, indented by depth, with what an assistive app reads (role, subrole, title, description, value,
/// help, which is the tooltip, identifier, enabled) and its frame in whole points (`@x,y wxh`, kept at the end so a
/// reader can diff with and without it). Read in-process (`AXUIElementCreateApplication(getpid())`), as the axids
/// suite does: no Accessibility grant is needed for the app's own elements. Values are cut at 80 characters.
@MainActor
enum PixelAX {
  static func dump() -> String {
    func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
      var v: CFTypeRef?
      return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }
    func text(_ e: AXUIElement, _ name: String) -> String? {
      guard let v = attr(e, name) else { return nil }
      if let s = v as? String { return s.isEmpty ? nil : String(s.prefix(80)).replacingOccurrences(of: "\n", with: "⏎") }
      if let n = v as? NSNumber { return n.stringValue }
      return nil
    }
    func frame(_ e: AXUIElement) -> String {
      var point = CGPoint.zero, size = CGSize.zero
      if let p = attr(e, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID() { AXValueGetValue(p as! AXValue, .cgPoint, &point) }
      if let s = attr(e, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() { AXValueGetValue(s as! AXValue, .cgSize, &size) }
      // An element can report a non-finite frame (seen in a Settings window at 2x); Int() of it traps.
      func n(_ v: CGFloat) -> String { v.isFinite ? String(Int(v.rounded())) : "?" }
      return "@\(n(point.x)),\(n(point.y)) \(n(size.width))x\(n(size.height))"
    }
    var lines: [String] = []
    func visit(_ e: AXUIElement, _ depth: Int) {
      guard depth < 60, lines.count < 5000 else { return }
      var parts = [text(e, kAXRoleAttribute) ?? "?"]
      if let v = text(e, kAXSubroleAttribute) { parts.append("sub=\(v)") }
      for (key, name) in [("title", kAXTitleAttribute), ("desc", kAXDescriptionAttribute), ("value", kAXValueAttribute),
                          ("help", kAXHelpAttribute), ("id", kAXIdentifierAttribute)] {
        if let v = text(e, name) { parts.append("\(key)=\"\(v)\"") }
      }
      if let enabled = attr(e, kAXEnabledAttribute) as? Bool, !enabled { parts.append("disabled") }
      // What VoiceOver offers on it (a static text offers none).
      var actions: CFArray?
      if AXUIElementCopyActionNames(e, &actions) == .success, let names = actions as? [String], !names.isEmpty {
        parts.append("actions=" + names.sorted().joined(separator: ","))
      }
      lines.append(String(repeating: "  ", count: depth) + parts.joined(separator: " ") + "  " + frame(e))
      for child in (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] { visit(child, depth + 1) }
    }
    // The app's windows only: its menu bar holds the Apple menu's recent items, which change from run to run.
    let app = AXUIElementCreateApplication(getpid())
    for window in (attr(app, kAXWindowsAttribute) as? [AXUIElement]) ?? [] { visit(window, 0) }
    return lines.joined(separator: "\n") + "\n"
  }
}
