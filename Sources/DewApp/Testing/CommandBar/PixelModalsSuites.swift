#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Pixel sweep, area "modals": the command bar (⌘T), Lazy Search, ⌘K, ⌘Y, ⌘,
/// opening, Shelves and the other command modals and sheets, each state captured light and dark, so two runs can be
/// diffed exactly, capture by capture.
///
/// Run by name only (`pixel-modals`, or one test: `pixel-modals/modals-bar`). Every state is reached the same way each
/// run: `CommandEnvironment.run` / `env.modals.present`, the bar's own model, `LazySearchRow.forceHover`, and in-window
/// key events for ⇧ held. The modals open over a fixed empty workspace ("Pixel"), so no web content and no fixture
/// address (the fixture server's port changes per run) shows behind them; a second workspace ("Pixel Two") holds pages
/// at fixed addresses for the open-page rows, and history is the driver's synthetic one. The field's caret is hidden in
/// every capture (it blinks on its own clock). Captures are named `pixel/modals/<surface>/<state>/<look>`; the slugged
/// file names are listed in each test's `pixel-manifest.tsv` (slug → name) for the tool that collects them.
final class PixelModalsSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("pixel-modals", explicitOnly: true) { s in
      s.summary = "Pixel sweep, modals: the command bar, Lazy Search, ⌘K, ⌘Y, ⌘, opening, Shelves and the command modals, light and dark."
      let ui: Set<E2ERequirement> = [.shellDriver, .commandDriver, .captures, .realEngine]

      s.test("modals-bar", timeout: 900, requires: ui) { ctx in
        let p = try await PixelModals(ctx)
        try await p.eachLook { try await p.bar() }
      }
      s.test("modals-lazysearch", timeout: 900, requires: ui) { ctx in
        let p = try await PixelModals(ctx)
        try await p.eachLook { try await p.lazySearch() }
      }
      s.test("modals-agent-logos", timeout: 300, requires: ui) { ctx in
        let p = try await PixelModals(ctx)
        try await p.eachLook { try await p.agentLogos() }
      }
      s.test("modals-cmdk-history-settings-shelves", timeout: 900, requires: ui) { ctx in
        let p = try await PixelModals(ctx)
        try await p.eachLook { try await p.commandLineHistorySettingsShelves() }
      }
      s.test("modals-dialogs", timeout: 900, requires: ui) { ctx in
        let p = try await PixelModals(ctx)
        try await p.eachLook { try await p.dialogs() }
      }
      s.test("modals-components", timeout: 600, requires: ui) { ctx in
        let p = try await PixelModals(ctx)
        try await p.components()
      }
      s.test("modals-sheets", timeout: 900, requires: ui) { ctx in
        let p = try await PixelModals(ctx)
        try await p.eachLook { try await p.sheets() }
      }
      s.test("modals-lists", timeout: 900, requires: ui) { ctx in
        let p = try await PixelModals(ctx)
        try await p.lists()
      }
    }]
  }
}

@MainActor
final class PixelModals {
  let ctx: E2EContext
  let window: NSWindow
  let shell: any E2EShellDriving
  let bar: LazySearchClimbBar
  var env: CommandEnvironment { bar.system.env }
  /// The look being captured ("light", "dark").
  private(set) var look = "light"
  /// Organize's sheet, captured among the sheets in a build with Dew Agent.
  static var organizeSheets: (@MainActor (PixelModals) async throws -> Void)?
  private var manifest: [(file: String, name: String)] = []
  /// The fixed pages of "Pixel Two" (unloaded: never shown), by name.
  private(set) var pages: [String: UUID] = [:]
  private(set) var mainWorkspace: UUID?
  /// The plain page behind the modals (`fixtures`), by id.
  private var blankPage: String?
  private(set) var otherWorkspace: UUID?
  /// The window's content rect every capture is taken at (`shot` puts the window back if it moved since, from the frame
  /// for that content worked out then: a run's first test saw the title bar settle after the frame was set).
  private var targetContent: NSRect?

  static let contentSize = NSSize(width: 1200, height: 760)

  init(_ ctx: E2EContext) async throws {
    self.ctx = ctx
    let (d, w, _) = try await ctx.commandTrackShell()
    shell = d
    window = w
    bar = try LazySearchClimbBar(ctx: ctx, window: w)
    let appearance = NSApp.appearance
    let agents = bar.system.env.lazySearchAgents
    let copySeen = bar.system.env.copySeen
    ctx.onCleanup { [self] in
      env.modals.dismiss()
      LazySearchRow.forceHover = false
      env.lazySearchAgents = agents
      env.copySeen = copySeen
      NSApp.appearance = appearance
      attachManifest()
    }
    // One fixed content rect inside the screen's visible part, so every run captures at one size (a test Mac's 1280x800
    // screen has no room for 760 pt under the menu bar, and a window clamped to it came out 698 or 696 pt). The part
    // is `PixelScreen.area`, not the live visible frame, which grows as the test Mac's Dock settles during a run. In
    // a 2x run (`DEW_E2E_PIXEL_2X=1`) the window goes on the run's Retina screen.
    let retina = await PixelScreen.twoX(ctx)
    if let screen = retina ?? w.screen ?? NSScreen.main {
      let visible = PixelScreen.area(screen)
      let size = NSSize(width: min(Self.contentSize.width, visible.width - 40), height: min(Self.contentSize.height, visible.height - 40))
      let content = NSRect(x: visible.minX + 20, y: visible.maxY - 20 - size.height, width: size.width, height: size.height)
      let frame = w.frameRect(forContentRect: content)
      targetContent = content
      // Set until it holds: in a run's first test the app's window was 2 pt shorter after one set (624 vs 626 pt).
      for _ in 0..<5 where w.frame != frame {
        w.setFrame(frame, display: true)
        await ctx.sleep(0.5)
      }
      if w.frame != frame { ctx.log("window frame \(w.frame) not \(frame)") }
    }
    ctx.log("window content \(Int(w.contentLayoutRect.width))x\(Int(w.contentLayoutRect.height)), backing \(w.backingScaleFactor)x")
    try await fixtures()
  }

  // MARK: Fixtures

  /// "Pixel Two" with four pages at fixed addresses (never selected, so never loaded), then "Pixel", empty, current.
  /// Both go when the test ends. History: the driver's synthetic visits (fixed titles and hosts).
  private func fixtures() async throws {
    let d = shell
    let other = await d.e2eCreateWorkspace(title: "Pixel Two")
    ctx.onLateCleanup { await d.e2eDeleteWorkspace(id: other) }
    let names = ["notes", "roadmap", "recipes", "weather"]
    let urls = names.map { URL(string: "https://example.com/pixel/\($0)")! }
    let ids = await d.e2eCreateTabs(urls: urls, parents: names.map { _ in nil }, workspaceID: other)
    for (name, id) in zip(names, ids) { pages[name] = UUID(uuidString: id) }
    let main = await d.e2eCreateWorkspace(title: "Pixel")
    ctx.onLateCleanup { await d.e2eDeleteWorkspace(id: main) }
    await d.e2eSelectWorkspace(id: main)
    try await ctx.waitUntil("Pixel current", timeout: 5) { d.e2eCurrentWorkspaceID() == main }
    // A fresh workspace may carry a seed page, or open the bar for its first page.
    for tab in d.e2eWorkspaces().first(where: { $0.id == main })?.tabs ?? [] { await d.e2eCloseTab(id: tab.id) }
    env.modals.dismiss()
    // `DEW_PIXEL_THEME=<light|dark|system|magic|custom>` draws the run in that theme (Magic, the default, unless set):
    // System shows the fixed levels in both looks; Personal (`custom`) is Sunrise's two colors, or the preset
    // `DEW_PIXEL_PRESET=<name>` names (Sage, a light green), following the Mac's look. Put back when the test ends.
    if let name = ProcessInfo.processInfo.environment["DEW_PIXEL_THEME"], let scheme = ColorSchemeSetting(rawValue: name),
       let app = (NSApp.delegate as? AppDelegate)?.appState {
      let saved = app.colorScheme, savedTheme = app.preferences.customTheme
      if scheme == .custom {
        let named = ProcessInfo.processInfo.environment["DEW_PIXEL_PRESET"]
        let preset = CustomTheme.presetPages.joined().first { $0.name == named } ?? CustomTheme.gradientPresets[0]
        var theme = CustomTheme.default.taking(preset)
        theme.appearance = .auto
        app.preferences.customTheme = theme
      }
      app.colorScheme = scheme
      app.updatePalette()
      ctx.onCleanup {
        app.preferences.customTheme = savedTheme
        app.colorScheme = saved
        app.updatePalette()
      }
    }
    // One plain white page behind every modal, drawn by the engine: the empty workspace's warm glow is the shell's own,
    // and its 1-2 levels' difference over most of the window (the backdrop's rows in a sweep) drowned the modals'.
    // `DEW_PIXEL_PAGE=<hex>` paints it that color instead, so Magic takes its frame from it (the modals on a theme's
    // own background, not only Brand zero).
    let pageColor = ProcessInfo.processInfo.environment["DEW_PIXEL_PAGE"].flatMap { RGBA(hex: $0) }?.hex.lowercased() ?? "fff"
    let blank = URL(string: "data:text/html,%3Ctitle%3EPixel%3C/title%3E%3Cbody%20style=%22margin:0;background:%23\(pageColor)%22%3E%3C/body%3E")!
    let page = await d.e2eCreateTab(url: blank, workspaceID: main, parentID: nil, select: true)
    _ = try await ctx.readyBrowser(d, window, page, fixtureReady: false)
    blankPage = page
    env.modals.dismiss()
    mainWorkspace = UUID(uuidString: main)
    otherWorkspace = UUID(uuidString: other)
    if let c = E2EDrivers.commands { await c.e2eSeedHistory(count: 40) }
    await ctx.sleep(0.3)
  }

  // MARK: Looks and captures

  /// Runs `body` light, then dark. Each look starts with the window and no modal (`backdrop/<test>`): what every modal
  /// of that test is drawn over, so a difference outside the card can be told from one in the shell itself.
  func eachLook(_ body: () async throws -> Void) async throws {
    for (name, look) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
      env.modals.dismiss()
      NSApp.appearance = NSAppearance(named: look)
      self.look = name
      // The pointer in the window's bottom-right corner, over the white page: where the run left it sat over the bar's
      // third row, and a list redrawn under it took that row's hover, or not, run to run: the stills then differed by
      // the band.
      if let content = window.contentView { await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 6, y: 6), in: window) }
      // The window and the modals redraw in the new look (0.4 s caught some light shots still dark; E2ESettledCapture
      // waits out any remaining frame change).
      await ctx.sleep(1.0)
      await shot("backdrop", ctx.test.replacingOccurrences(of: "modals-", with: ""), settle: 0)
      try await ctx.step("modals, \(name)") { try await body() }
    }
    env.modals.dismiss()
  }

  /// Captures the window as `pixel/modals/<surface>/<state>/<look>`.
  func shot(_ surface: String, _ state: String, settle: TimeInterval = 0.25) async {
    if settle > 0 { await ctx.sleep(settle) }
    logKey("shot \(surface)/\(state)")
    // The window settles a moment after a run's first test begins (its height 2 pt short then): put it back before the
    // capture, so every capture is taken at one size.
    if let targetContent {
      let targetFrame = window.frameRect(forContentRect: targetContent)
      if window.frame != targetFrame {
        ctx.log("window frame \(window.frame) put back to \(targetFrame) for \(surface)/\(state)")
        window.setFrame(targetFrame, display: true)
        await ctx.sleep(0.25)
      }
    }
    hideCaret()
    window.contentView?.superview?.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let name = "pixel/modals/\(surface)/\(state)/\(look)"
    if ctx.capture(window, name) != nil { manifest.append((E2EContext.slug(name) + ".png", name)) }
    ctx.attach(Data(PixelAX.dump().utf8), name: E2EContext.slug(name) + ".ax.txt", allowedWhenPrivate: true)
    ctx.log("shot \(name): modal \(E2EDrivers.commands?.e2ePresentedModalID ?? "none")")
    logField(name)
    logNamedLayers(name)
  }

  /// Layers named `pixel.*` (the list highlight), as they are at the capture: where, shown, how opaque, on what.
  private func logNamedLayers(_ name: String) {
    guard let root = window.contentView?.superview?.layer else { return }
    func walk(_ layer: CALayer) {
      if let n = layer.name, n.hasPrefix("pixel.") {
        let r = layer.convert(layer.bounds, to: root)
        ctx.log("layer \(n) at \(name): frame \(r) hidden \(layer.isHidden) opacity \(layer.opacity) z \(layer.zPosition) "
                + "sublayers \(layer.sublayers?.count ?? 0) super \(layer.superlayer.map { String(describing: type(of: $0)) } ?? "-") "
                + "super hidden \(layer.superlayer?.isHidden ?? false) super opacity \(layer.superlayer?.opacity ?? -1)")
      }
      layer.sublayers?.forEach(walk)
    }
    walk(root)
  }

  /// The focused field's place, as the app lays it out (window points, top-left origin), next to its capture: a text
  /// that sits a pixel off is then told apart as the field's frame or what it draws inside it.
  private func logField(_ name: String) {
    guard let editor = window.firstResponder as? NSTextView, let field = editor.delegate as? NSTextField else { return }
    let h = window.contentLayoutRect.height
    func top(_ r: NSRect) -> String { String(format: "x %.2f y %.2f w %.2f h %.2f", r.minX, h - r.maxY, r.width, r.height) }
    let fieldRect = field.convert(field.bounds, to: nil)
    let editorRect = editor.convert(editor.bounds, to: nil)
    let font = field.font.map { "\($0.fontName) \($0.pointSize)" } ?? "-"
    ctx.log("field \(name): field \(top(fieldRect)); editor \(top(editorRect)); inset \(editor.textContainerInset); "
            + "padding \(editor.textContainer?.lineFragmentPadding ?? -1); font \(font); bordered \(field.isBordered) bezeled \(field.isBezeled)")
  }

  /// The field's caret off (it blinks on its own clock, so two runs would catch it in different phases).
  private func hideCaret() {
    guard let editor = window.firstResponder as? NSTextView else { return }
    editor.insertionPointColor = .clear
    if #available(macOS 14.0, *) {
      func walk(_ view: NSView) {
        if let indicator = view as? NSTextInsertionIndicator { indicator.displayMode = .hidden }
        view.subviews.forEach(walk)
      }
      walk(editor)
    }
  }

  private func attachManifest() {
    let text = manifest.map { "\($0.file)\t\($0.name)" }.joined(separator: "\n") + "\n"
    ctx.attach(Data(text.utf8), name: "pixel-manifest.tsv", allowedWhenPrivate: true)
    ctx.log("pixel captures: \(manifest.count)")
  }

  func close() async {
    env.modals.dismiss()
    await ctx.sleep(0.15)
  }

  func present(_ modal: Modal) async {
    if env.modals.modal != nil { await close() }
    logKey("closed, before present")
    env.modals.present(modal)
  }

  /// Which window is key and what holds the keys: the window's active look (window buttons, sidebar material, the
  /// backdrop's blend over it) follows it, and a capture taken with another window key isn't the look in use.
  private func logKey(_ when: String) {
    let key = NSApp.keyWindow
    let responder = key?.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
    ctx.log("key \(when): \(key === window ? "main" : key.map { "\(type(of: $0)) '\($0.title)'" } ?? "none"), responder \(responder), active \(NSApp.isActive)")
  }

  /// Holds ⇧ (or ⌥) in the window while `body` runs.
  private func holding(_ flags: NSEvent.ModifierFlags, keyCode: UInt16, _ body: () async -> Void) async {
    if let e = E2EInput.flagsChanged(flags, keyCode: keyCode, in: window) { E2EInput.dispatch(e) }
    await body()
    if let e = E2EInput.flagsChanged([], keyCode: keyCode, in: window) { E2EInput.dispatch(e) }
    await ctx.sleep(0.2)
  }

  private func openBar(_ request: LazySearchRequest? = nil) async throws {
    if let request {
      await present(.lazySearch(request))
    } else if bar.model == nil {
      // The floating bar (Space's request; ⌘T's New Page shows its own search in the page).
      await present(.lazySearch(LazySearchRequest()))
    }
    try await bar.open()
  }

  private func highlight(_ where: (LazySearchOption) -> Bool) -> Bool {
    guard let model = bar.model, let i = model.flatOptions.firstIndex(where: `where`) else { return false }
    model.highlightedIndex = i
    return true
  }

  // MARK: A. The command bar (⌘T)

  func bar() async throws {
    NSPasteboard.general.clearContents()
    env.copySeen = (NSPasteboard.general.changeCount, Date(), true)
    try await openBar()
    await shot("newpage", "empty")
    try await bar.type("g"); await shot("newpage", "typing-1")
    try await bar.type("githu"); await shot("newpage", "typing-word")
    try await bar.type("example.org/pixel"); await shot("results", "goto-address")
    try await bar.type("weather tomorrow"); await shot("results", "search")
    try await bar.type("swift concurrency"); await shot("results", "history-visit")
    try await bar.type("roadmap"); await shot("results", "open-tab")
    try await bar.type("pixel tw"); await shot("results", "workspace")
    try await bar.type("pin"); await shot("results", "command")
    try await bar.type("youtube"); await shot("results", "mode-row-youtube")
    try await bar.type("agents"); await shot("results", "mode-row-agents")
    try await bar.type("dark mode"); await shot("results", "setting")
    try await bar.type("what does this page say about pricing"); await shot("results", "ask-dew")
    try await bar.type("summ"); await shot("results", "ai-command")
    try await bar.type("report"); await shot("results", "report")
    try await bar.type("help"); await shot("results", "help")
    try await bar.type("define ephemeral"); await shot("results", "question")
    try await bar.type("the"); await shot("results", "many")
    try await bar.type("zqxj vkq"); await shot("results", "none")
    try await bar.type("s")
    if let model = bar.model, model.flatOptions.count > 2 {
      model.highlightedIndex = 2
      await shot("row", "highlight-3")
    }
    try await bar.type("swift")
    if highlight({ $0.isRemovablePage }) {
      LazySearchRow.forceHover = true
      await shot("row", "hover-remove")
      LazySearchRow.forceHover = false
    }
    try await bar.type("")
    _ = bar.model?.handleTab(); await shot("results", "all-commands")
    await close()
    try await openBar(); try await bar.type("#"); await shot("results", "tags")
    await close()
    try await openBar(); try await bar.type("/ tid"); await shot("results", "slash")
    await close()
    try await openBar(); try await bar.type("yt"); _ = bar.model?.handleTab()
    try await bar.type("lofi beats"); await shot("results", "site-search")
    await close()
    // Paste and Go: an address just copied.
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString("https://www.example.com/pixel/pasted", forType: .string)
    env.copySeen = nil
    try await openBar(); await shot("paste-and-go", "rest")
    await close()
    env.copySeen = (NSPasteboard.general.changeCount, Date(), true)
    // The bar on a private page: the Incognito banner.
    try await openBar(LazySearchRequest(isPrivate: true)); await shot("incognito", "banner")
    try await bar.type("pixel"); await shot("incognito", "typed")
    await close()
    // ⌘L on a page: its address prefilled, Replace pinned.
    try await openBar(LazySearchRequest(text: "https://example.com/pixel/notes", modifiers: .here, tabID: pages["notes"],
                                        workspaceID: otherWorkspace))
    await shot("edit-address", "rest")
    await close()
  }

  // MARK: B. Lazy Search (Space over a page): chips, key caps, Ask, agents, an app's scope

  /// Agents' own marks on Lazy Search's agent rows and an agent's scope chip: Cursor, OpenCode and a T3 Code
  /// thread's session beside Claude Code, and an unsigned app named Cursor that borrows nothing.
  func agentLogos() async throws {
    let tab = pages["roadmap"]
    let agents = [
      LazySearchAgent(id: "l1", name: "Cursor", status: "working on a page", tabID: tab, isAsking: false, logo: "agent-cursor"),
      LazySearchAgent(id: "l2", name: "OpenCode", status: "asks: Which branch should I use?", tabID: tab, isAsking: true, allowsReply: true, logo: "agent-opencode"),
      // An app that calls itself Cursor, unsigned: no agent's mark (its key is the app's).
      LazySearchAgent(id: "l3", name: "Cursor", status: "active 2 minutes ago", tabID: nil, isAsking: false, isWorking: false),
      LazySearchAgent(id: "l4", name: "Claude Code", status: "working on a page", tabID: tab, isAsking: false, logo: "agent-claude"),
      // A thread started in T3 Code from the hub: its session's confirmed T3 thread.
      LazySearchAgent(id: "l5", name: "Add dark mode to Settings · T3 Code", status: "active 2 minutes ago", tabID: nil, isAsking: false,
                      isWorking: false, logo: "agent-t3code"),
    ]
    let before = env.lazySearchAgents
    env.lazySearchAgents = { agents }
    try await openBar(LazySearchRequest())
    bar.model?.enterMode(.filter(.agents)); await shot("agents", "logos-mode")
    if highlight({ $0.agentID == "l1" }) {
      _ = bar.model?.handleTab(); await ctx.sleep(0.4)
      await shot("agents", "logos-scope-cursor")
    }
    await close()
    env.lazySearchAgents = before
  }

  func lazySearch() async throws {
    try await openBar(LazySearchRequest())
    await shot("lazysearch", "empty")
    try await bar.type("roadmap"); await shot("lazysearch", "typed")
    await holding(.shift, keyCode: 56) { await shot("keycaps", "shift-held", settle: 0.5) }
    await holding(.option, keyCode: 58) { await shot("keycaps", "option-held", settle: 0.5) }
    await shot("keycaps", "rest", settle: 0.3)
    bar.model?.togglePin(.here); await shot("chips", "replace")
    bar.model?.togglePin(.here)
    await close()
    try await openBar(LazySearchRequest(modifiers: .side)); try await bar.type("roadmap"); await shot("chips", "split")
    await close()
    try await openBar(LazySearchRequest(modifiers: [.here, .side])); try await bar.type("roadmap"); await shot("chips", "replace-split")
    await close()
    try await openBar(LazySearchRequest())
    bar.model?.enterMode(.filter(.askDew)); await shot("ask", "mode")
    try await bar.type("is this worth reading"); await shot("ask", "typed")
    await close()
    // Agents as `AgentPresence` lists them (lsclimb's set): one asking on a page of another workspace, one at work.
    let tab = pages["roadmap"]
    let agents = [
      LazySearchAgent(id: "a1", name: "Claude Code", status: "asks: Which card should I pay with?", tabID: tab, isAsking: true, allowsReply: true, logo: "agent-claude"),
      LazySearchAgent(id: "a2", name: "Codex", status: "working on a page", tabID: tab, isAsking: false, logo: "agent-codex"),
      LazySearchAgent(id: "a3", name: "Hermes Agent", status: "active 4 minutes ago", tabID: nil, isAsking: false, isWorking: false, logo: "agent-hermes"),
      LazySearchAgent(id: "a5", name: "Grok Bot", status: "stopped", tabID: nil, isAsking: false, isWorking: false, isStopped: true),
    ]
    let before = env.lazySearchAgents
    env.lazySearchAgents = { agents }
    try await openBar(LazySearchRequest()); await shot("agents", "rows")
    try await bar.type("cla"); await shot("agents", "typed")
    bar.model?.enterMode(.filter(.agents)); await shot("agents", "mode")
    if highlight({ $0.agentID == "a1" }) {
      _ = bar.model?.handleTab(); await ctx.sleep(0.4)
      try await bar.type("the blue one"); await shot("agents", "scope-typed")
    }
    await close()
    env.lazySearchAgents = before
    // An app's scope: YouTube (a catalog app; its places come from the synthetic history when it has them).
    if let app = FavoriteCatalog.all.first(where: { $0.id == "youtube" }) ?? FavoriteCatalog.all.first {
      try await openBar(LazySearchRequest())
      try await bar.type(String(app.name.lowercased().prefix(3))); await shot("app-scope", "row")
      bar.model?.enterMode(.filter(.app(id: app.id, name: app.name))); await shot("app-scope", "scope")
      await close()
    }
  }

  // MARK: C, D, E, F. ⌘K, ⌘Y, ⌘, opening, Shelves

  func commandLineHistorySettingsShelves() async throws {
    env.run(.lazySearchCommands); try await bar.open(); await shot("cmdk", "empty")
    try await bar.type("tab"); await shot("cmdk", "typed")
    if let model = bar.model, model.flatOptions.count > 2 { model.highlightedIndex = 2; await shot("cmdk", "highlight-3") }
    await holding(.shift, keyCode: 56) { await shot("cmdk", "shift-held", settle: 0.5) }
    await close()
    env.run(.lazySearchHistory); try await bar.open(); await shot("history", "list")
    try await bar.type("github"); await shot("history", "typed")
    if highlight({ $0.isRemovablePage }) {
      LazySearchRow.forceHover = true
      await shot("history", "row-hover")
      LazySearchRow.forceHover = false
    }
    try await bar.type("zqxj vkq"); await shot("history", "none")
    await close()
    env.run(.accountPreferences); await shot("settings-open", "rest", settle: 1.2)
    await close()
    env.run(.showShelves); await shot("shelves", "rest", settle: 1.0)
    await close()
    await present(.shelfPicker(ShelfPickerRequest(url: URL(string: "https://example.com/pixel/recipes")!, title: "Recipes")))
    await shot("shelf-picker", "list", settle: 1.0)
    await close()
  }

  // MARK: G. Confirmations and dialogs

  func dialogs() async throws {
    let noop: @MainActor () -> Void = {}
    let buttons = [ModalButton(title: "Delete", style: .mildDanger, action: noop), ModalButton(title: "Cancel", style: .cancelAction, action: noop)]
    await present(.sensitiveOperation(SensitiveOperation(title: "Delete 3 pages?", message: "They go to **Recently closed** for 7 days.",
                                                         icon: .symbol("trash.fill"), buttons: buttons)))
    await shot("confirm", "sensitive")
    await present(.sensitiveOperation(SensitiveOperation(title: "Delete 3 pages?", message: "They go to **Recently closed** for 7 days.",
                                                         icon: .symbol("trash.fill"), buttons: buttons, large: true)))
    await shot("confirm", "sensitive-large")
    let alertButtons = [ModalButton(title: "Got it!", style: .mainAction, action: noop), ModalButton(title: "Later", style: .cancelAction, action: noop)]
    await present(.modalAlert(ModalContent(title: "Pages moved", icon: .symbol("arrow.right.circle.fill"),
                                           text: "Your 4 pages are in **Pixel Two** now.", buttons: alertButtons), large: false))
    await shot("alert", "modal-alert")
    await present(.modalAlert(ModalContent(title: "Pages moved", icon: .symbol("arrow.right.circle.fill"),
                                           text: "Your 4 pages are in **Pixel Two** now.", buttons: alertButtons), large: true))
    await shot("alert", "modal-alert-large")
    if let other = otherWorkspace {
      await present(.deleteWorkspace(.single(workspaceID: other))); await shot("confirm", "delete-workspace")
    }
    await present(.setSearchEngine(.duckDuckGo)); await shot("confirm", "set-search-engine")
    await present(.quitting); await shot("quitting", "rest")
    await present(.displayCapturePermissionPrompt(host: "example.com", share: ModalButton(title: "Share", style: .mainAction, action: noop),
                                                  deny: ModalButton(title: "Don't share", style: .cancelAction, action: noop)))
    await shot("confirm", "display-capture")
    await present(.clearTabs); await shot("confirm", "clear-tabs")
    await close()
  }

  /// The emboss's top light where it shows, in every kind of theme in one run: the favorites, the selected page among
  /// others, the sidebar's address field and Ask Dew's key (`components-<theme>/sidebar`), and a dialog's keys
  /// (`components-<theme>/alert`). System light and dark (the fixed levels), Magic on a green page (light) and on a navy
  /// one (dark), and Personal (Sunrise's two colors, and Sage's green at full strength) light and dark. The address goes in the sidebar, three favorites are
  /// added, and the theme is put back at the end.
  func components() async throws {
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let main = try ctx.unwrap(mainWorkspace, "Pixel")
    let wasInSidebar = app.preferences.addressBarInSidebar
    let savedScheme = app.colorScheme, savedTheme = app.preferences.customTheme
    app.setBoolPreference(.addressBarInSidebar, true)
    ctx.onCleanup {
      app.setBoolPreference(.addressBarInSidebar, wasInSidebar)
      app.preferences.customTheme = savedTheme
      app.colorScheme = savedScheme
      app.updatePalette()
    }
    var favorites: [BrowserTab] = []
    for name in ["mail", "docs", "calendar"] {
      let url = URL(string: "https://example.com/pixel/\(name)")!
      if let favorite = app.actions.addFavorite(url: url, title: name.capitalized, open: false) { favorites.append(favorite) }
    }
    ctx.onLateCleanup { for favorite in favorites { app.library.removeFavorite(favorite) } }
    // Two pages beside the selected one, never selected (never loaded).
    let others = ["notes", "roadmap"].map { URL(string: "https://example.com/pixel/\($0)")! }
    _ = await shell.e2eCreateTabs(urls: others, parents: others.map { _ in nil }, workspaceID: main.uuidString)
    var personal = CustomTheme.default.taking(CustomTheme.gradientPresets[0])
    personal.appearance = .auto
    // Sage at full strength, a strong light green: where white faces read as cream and white lights as a white line.
    var sage = CustomTheme.default.taking(CustomTheme.colorPresets.first { $0.name == "Sage" } ?? CustomTheme.colorPresets[3])
    sage.intensity = 1
    sage.appearance = .auto
    let noop: @MainActor () -> Void = {}
    let alertButtons = [ModalButton(title: "Got it!", style: .mainAction, action: noop), ModalButton(title: "Later", style: .cancelAction, action: noop)]
    let themes: [(name: String, scheme: ColorSchemeSetting, page: String, looks: [String])] = [
      ("system", .system, "fff", ["light", "dark"]), ("magic-green", .magic, "e8f5e9", ["light"]),
      ("magic-navy", .magic, "202536", ["dark"]), ("personal", .custom, "fff", ["light", "dark"]),
      ("personal-sage", .custom, "fff", ["light", "dark"]),
    ]
    for theme in themes {
      try await ctx.step("components, \(theme.name)") {
        if theme.scheme == .custom { app.preferences.customTheme = theme.name == "personal-sage" ? sage : personal }
        app.colorScheme = theme.scheme
        app.updatePalette()
        try await repaint(theme.page, in: main)
        for name in theme.looks {
          env.modals.dismiss()
          NSApp.appearance = NSAppearance(named: name == "dark" ? .darkAqua : .aqua)
          look = name
          if let content = window.contentView { await E2EInput.hover(to: NSPoint(x: content.bounds.maxX - 6, y: 6), in: window) }
          await ctx.sleep(1.5)
          await shot("components-\(theme.name)", "sidebar")
          await present(.modalAlert(ModalContent(title: "Pages moved", icon: .symbol("arrow.right.circle.fill"),
                                                 text: "Your 4 pages are in **Pixel Two** now.", buttons: alertButtons), large: false))
          await shot("components-\(theme.name)", "alert")
          await close()
          // Settings on its panel: the page list's search card wears the panel's light.
          env.run(.accountPreferences)
          await shot("components-\(theme.name)", "settings", settle: 1.2)
          await close()
        }
      }
    }
  }

  /// The plain page behind the modals in `hex` instead (Magic takes its frame from it): a new one, selected and loaded,
  /// in place of the last, so the rows stay the same.
  private func repaint(_ hex: String, in workspace: UUID) async throws {
    let url = URL(string: "data:text/html,%3Ctitle%3EPixel%3C/title%3E%3Cbody%20style=%22margin:0;background:%23\(hex)%22%3E%3C/body%3E")!
    let page = await shell.e2eCreateTab(url: url, workspaceID: workspace.uuidString, parentID: nil, select: true)
    _ = try await ctx.readyBrowser(shell, window, page, fixtureReady: false)
    if let old = blankPage { await shell.e2eCloseTab(id: old) }
    blankPage = page
    env.modals.dismiss()
    await ctx.sleep(0.8)
  }

  // MARK: I. The list modals beside Lazy Search

  /// Every list modal (the field and its choices: Search credentials and cards, Help, the search engine and a custom one,
  /// the color scheme, notifications, Free pages, Move page, the page's profile, the pinned address, the shelf picker,
  /// the default password manager and ad blocker, the active extensions) and Rename page (at rest and typed), with the
  /// credentials list empty, full, highlighted, typed without a match and opened on a site, and the cards list at rest
  /// and typed without a match; and Lazy Search at rest, typed and typed without a match next to them. Logins are saved
  /// only for the full list and deleted again after.
  func lists() async throws {
    let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
    let passwords = try ctx.unwrap(app.passwords, "passwords")
    let logins: [PasswordCSV.Row] = [
      .init(host: "github.com", username: "jane@example.com", password: "correct-horse-1"),
      .init(host: "apple.com", username: "jane.appleseed", password: "battery-staple-2"),
      .init(host: "news.ycombinator.com", username: "jane", password: "hunter22-3"),
      .init(host: "example.org", username: "j.appleseed@example.org", password: "tr0ub4dor-4"),
    ]
    let saved = Set(passwords.controller.allCredentials().map { "\($0.host) \($0.username)" })
    ctx.onCleanup {
      for login in logins where !saved.contains("\(login.host) \(login.username)") {
        try? passwords.controller.store.delete(host: login.host, username: login.username)
      }
      passwords.controller.storeDidChange()
    }
    if let extensions = app.commandSystem?.extensions, extensions.currentPasswordManager != ExtensionDefaults.builtIn {
      extensions.model.setDefaultPasswordManager(ExtensionDefaults.builtIn)
    }
    let notes = pages["notes"]
    try await eachLook {
      try await openBar(LazySearchRequest()); await shot("lists-lazysearch", "rest")
      try await bar.type("roadmap"); await shot("lists-lazysearch", "typed")
      try await bar.type("zqxj vkq"); await shot("lists-lazysearch", "none")
      await close()
      if passwords.controller.allCredentials().isEmpty {
        await present(.viewCredentials(host: "", username: nil, action: .copy)); await shot("lists-credentials", "empty")
        await typeInList("zq"); await shot("lists-credentials", "empty-typed")
        await close()
      } else {
        ctx.log("credentials: \(passwords.controller.allCredentials().count) saved before the run, no empty capture")
      }
      _ = await passwords.importRows(logins)
      passwords.controller.storeDidChange()
      await ctx.sleep(0.5)
      await present(.viewCredentials(host: "", username: nil, action: .copy)); await shot("lists-credentials", "full")
      await keyDown(.downArrow); await shot("lists-credentials", "second-highlighted")
      await typeInList("zqxj"); await shot("lists-credentials", "no-match")
      await present(.viewCredentials(host: "github.com", username: nil, action: .fillPrimary)); await shot("lists-credentials", "on-site")
      await present(.viewCardCredentials(action: .copy)); await shot("lists-cards", "rest")
      await typeInList("zqxj"); await shot("lists-cards", "no-match")
      let rest: [(String, Modal)] = [
        ("lists-help", .help),
        ("lists-search-engine", .changeSearchEngine),
        ("lists-custom-search-engine", .editCustomSearchEngine),
        ("lists-color-scheme", .changePreferredColorScheme),
        ("lists-notifications", .changeNotificationSetting),
        ("lists-free-pages", .clearTabs),
        ("lists-password-manager", .chooseDefaultPasswordManager(source: .app)),
        ("lists-ad-blocker", .chooseDefaultAdBlocker(source: .app)),
        ("lists-extensions", .extensionLauncher),
        ("lists-shelf-picker", .shelfPicker(ShelfPickerRequest(url: URL(string: "https://example.com/pixel/recipes")!, title: "Recipes"))),
      ]
      for (surface, modal) in rest {
        await present(modal)
        await shot(surface, "rest")
      }
      if let notes {
        await present(.workspaceMoveView(.tab(notes))); await shot("lists-move-page", "rest")
        await present(.pageProfileView(.tab(notes))); await shot("lists-page-profile", "rest")
        await present(.renameTab(tabID: notes)); await shot("lists-rename-page", "rest")
        await typeInList("Trip plans"); await shot("lists-rename-page", "typed")
        await present(.editPinnedUrl(tabID: notes)); await shot("lists-pinned-address", "rest")
      }
      await close()
      for login in logins where !saved.contains("\(login.host) \(login.username)") {
        try? passwords.controller.store.delete(host: login.host, username: login.username)
      }
      passwords.controller.storeDidChange()
    }
  }

  /// Replaces what's typed in the focused list modal's field with `text`.
  private func typeInList(_ text: String) async {
    guard let editor = window.firstResponder as? NSTextView else { return ctx.log("type \(text): no field editor") }
    editor.selectAll(nil)
    editor.insertText(text, replacementRange: editor.selectedRange())
    await ctx.sleep(0.3)
  }

  /// A key pressed in the window (↓ to move a list's highlight).
  private func keyDown(_ key: E2EInput.Key) async {
    if let e = E2EInput.keyEvent(.keyDown, key: key, modifiers: [], in: window) { E2EInput.dispatch(e) }
    if let e = E2EInput.keyEvent(.keyUp, key: key, modifiers: [], in: window) { E2EInput.dispatch(e) }
    await ctx.sleep(0.2)
  }

  // MARK: H. Other command modals and sheets

  func sheets() async throws {
    let notes = pages["notes"].map(ModalTarget.tab)
    if let id = pages["notes"] {
      await present(.renameTab(tabID: id)); await shot("rename-tab", "rest")
      await present(.editPinnedUrl(tabID: id)); await shot("edit-locked-url", "rest")
    }
    if let notes {
      await present(.workspaceMoveView(notes)); await shot("workspace-move", "rest")
    }
    if let other = otherWorkspace {
      await present(.moveLinkRules(workspaceID: other)); await shot("move-link-rules", "rest")
    }
    let rest: [(String, String, Modal)] = [
      ("change-search-engine", "rest", .changeSearchEngine),
      ("change-color-scheme", "rest", .changePreferredColorScheme),
      ("change-notification-setting", "rest", .changeNotificationSetting),
      ("help", "rest", .help),
      ("spinner", "syncing", .spinner(.syncing)),
      ("extension-launcher", "rest", .extensionLauncher),
      ("auto-sync-preferences", "rest", .autoSyncPreferences),
      ("website-settings", "rest", .preferencesList()),
      ("applet-picker", "rest", .favoritePicker),
      ("archived-workspaces", "empty", .archivedWorkspaces),
      ("report", "problem", .report(ReportRequest(kind: .problem))),
      ("report", "idea", .report(ReportRequest(kind: .idea))),
      ("reports", "list", .reports(code: nil)),
      ("stub", "ask-for-name", .askForName),
      ("workspace-overview", "rest", .workspaceOverview),
    ]
    for (surface, state, modal) in rest {
      await present(modal)
      await shot(surface, state, settle: 1.0)
    }
    await close()
    try await Self.organizeSheets?(self)
    // The recent pages switcher (⌃⇥ held): the card shows while Control stays down.
    if let e = E2EInput.flagsChanged(.control, keyCode: 59, in: window) { E2EInput.dispatch(e) }
    if let e = E2EInput.keyEvent(.keyDown, key: .tab, modifiers: .control, in: window) { E2EInput.dispatch(e) }
    if let e = E2EInput.keyEvent(.keyUp, key: .tab, modifiers: .control, in: window) { E2EInput.dispatch(e) }
    await shot("recent-pages", "held", settle: 0.6)
    if let e = E2EInput.keyEvent(.keyDown, key: .escape, modifiers: .control, in: window) { E2EInput.dispatch(e) }
    if let e = E2EInput.keyEvent(.keyUp, key: .escape, modifiers: .control, in: window) { E2EInput.dispatch(e) }
    if let e = E2EInput.flagsChanged([], keyCode: 59, in: window) { E2EInput.dispatch(e) }
    env.recentPages.cancel()
    await ctx.sleep(0.3)
  }
}
