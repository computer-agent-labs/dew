import AppKit
import DewCore
import SwiftUI

/// Dew's popovers over dense text, light and dark: Workspace Settings
/// (beside the sidebar's title), the sidebar's create menu (over the sidebar, from its corner "+") and the agents panel
/// (the menu-bar item's, shown here from the window: test launches have no menu-bar item); then the rest (the second
/// test). Each is captured with a block of black-on-white lines under it and round it, then closed. The captures are the
/// proof; nothing reads them. Runs on today's app and with our glass alike.
extension UISuites {
  func addPopoverGlassTests(_ s: E2ESuite) {
    s.test("popover glass: Workspace Settings, the create menu and the agents panel over dense text, light and dark; a click outside or Esc closes each",
           requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      defer { app.colorScheme = previousScheme }
      try workspaceRowOn(ctx, app)
      let tree = try await ctx.workspace(d, "Popover glass", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      ctx.onCleanup { ws.liveState.editingAttribute = nil }
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "content view")
      ctx.log("glass build: \(PopoverGlassProbe.build)")

      @MainActor func popoverWindow(_ id: String) -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame(id, in: $0) != nil }
      }
      @MainActor func shoot(_ popover: NSWindow, _ name: String) async { await PopoverGlassProbe.shoot(ctx, w, popover, name) }

      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        let look = scheme.rawValue

        // Workspace Settings, beside the title.
        ws.liveState.editingAttribute = .settings
        try await ctx.waitUntil("\(look): Workspace Settings opens", timeout: 3) { popoverWindow("workspaceSettings.name") != nil }
        let settings = try ctx.unwrap(popoverWindow("workspaceSettings.name"), "Workspace Settings' window")
        ctx.expect(settings.effectiveAppearance.isDark == (scheme == .dark), "\(look): Workspace Settings is \(look)")
        await shoot(settings, "workspace-settings-\(look)")
        await E2EInput.click(at: NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY), in: w)
        try await ctx.waitUntil("\(look): a click outside closes Workspace Settings", timeout: 3) {
          popoverWindow("workspaceSettings.name") == nil && ws.liveState.editingAttribute == nil
        }

        // The create menu, from the corner "+".
        let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
        await E2EInput.hover(to: NSPoint(x: plus.midX, y: plus.midY), in: w)
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("\(look): the create menu opens", timeout: 3) { popoverWindow("sidebar.createMenu") != nil }
        let menu = try ctx.unwrap(popoverWindow("sidebar.createMenu"), "the create menu's window")
        await shoot(menu, "create-menu-\(look)")
        await E2EInput.press(.escape, in: menu)
        try await ctx.waitUntil("\(look): Esc closes the create menu", timeout: 3) {
          popoverWindow("sidebar.createMenu") == nil && !app.layout.showingSidebarCreateMenu
        }

        // The agents panel, below a spot at the window's top right (as below the menu-bar item), in a build with agents.
        guard let makeAgents = PopoverGlassProbe.agentsPopover else { continue }
        let spot = DewPassthroughView(frame: NSRect(x: content.bounds.maxX - 360, y: content.bounds.maxY - 60, width: 24, height: 20))
        content.addSubview(spot)
        let agents = makeAgents()
        ctx.onCleanup {
          agents.close()
          spot.removeFromSuperview()
        }
        agents.show(relativeTo: spot.bounds, of: spot, preferredEdge: .minY)
        try await ctx.waitUntil("\(look): the agents panel opens", timeout: 3) { popoverWindow("agents.panel") != nil }
        let panel = try ctx.unwrap(popoverWindow("agents.panel"), "the agents panel's window")
        await shoot(panel, "agents-panel-\(look)")
        await E2EInput.click(at: NSPoint(x: content.bounds.midX - 200, y: content.bounds.midY), in: w)
        try await ctx.waitUntil("\(look): a click outside closes the agents panel", timeout: 3) {
          popoverWindow("agents.panel") == nil && !agents.isShown
        }
        spot.removeFromSuperview()
      }
    }

    // A popover fades out for 75 ms before its window goes (`DewPopover.close`). From the start of that fade it's gone for
    // the person: a click on it (here on the create menu's New Workspace row) does nothing, and the keyboard is back with
    // the window (before, the fading menu was still key and still took the click: the row ran and made a workspace).
    s.test("popover glass: while one fades out it takes no click and the keyboard is its window's again",
           requires: [.shellDriver, .fixtures, .foreground]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try workspaceRowOn(ctx, app)
      _ = try await ctx.workspace(d, "Fade", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      await ctx.sleep(0.4)
      let before = Set(app.library.workspaces.map(\.id))
      ctx.onCleanup {
        for made in app.library.workspaces where !before.contains(made.id) { app.actions.deleteWorkspace(made, undoable: false) }
      }
      let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
      let plusAt = NSPoint(x: plus.midX, y: plus.midY)
      await E2EInput.hover(to: plusAt, in: w)
      await E2EInput.click(at: plusAt, in: w)
      try await ctx.waitUntil("the menu opens", timeout: 3) { windowShowing("sidebar.createMenu") != nil }
      await ctx.sleep(0.4)
      let menu = try ctx.unwrap(windowShowing("sidebar.createMenu")?.0, "the menu's window")
      let row = try ctx.unwrap(E2EViewFrames.frame("sidebar.createMenu.workspace", in: menu), "New Workspace")
      ctx.expect(menu.isKeyWindow, "the open menu has the keyboard")

      // Esc (what it does), then at once, inside the fade: where the keyboard is, and a click on New Workspace.
      menu.cancelOperation(nil)
      let fading = menu.isVisible && menu.alphaValue < 1
      let keys = (menu: menu.isKeyWindow, window: w.isKeyWindow)
      let at = NSPoint(x: row.midX, y: row.midY)
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let e = E2EInput.mouseEvent(type, at: at, in: menu, pressure: type == .leftMouseDown ? 1 : 0) { E2EInput.dispatch(e) }
        if type == .leftMouseDown { await ctx.sleep(0.01) }
      }
      let stillUp = menu.isVisible
      ctx.log("closing: fading \(fading) (alpha \(menu.alphaValue)), menu key \(keys.menu), window key \(keys.window); still up after the click \(stillUp)")
      ctx.expect(fading, "Esc starts its fade")
      ctx.expect(!keys.menu && keys.window, "from the start of its fade the keyboard is the window's",
                 "menu key \(keys.menu), window key \(keys.window)")
      ctx.expect(await ctx.poll(timeout: 2) { windowShowing("sidebar.createMenu") == nil && !app.layout.showingSidebarCreateMenu },
                 "then it's gone")
      await ctx.sleep(0.8)
      ctx.expect(Set(app.library.workspaces.map(\.id)) == before, "the click on the fading menu ran nothing (no new workspace)")
    }

    // The rest of Dew's popovers. Shown where they live: a folder's icon picker (its row's), the import's options (as
    // the `importoptions` scenario sets them up: an empty home, counts as after a scan) and the shortcut recorder (a
    // click on a command's keys in Settings › Shortcuts). The others are opened by a tap deep in a flow, so they're
    // shown with their own content and the popover call their site makes (`DewPopover`) from a stand-in spot over the
    // page: the shelves' icon picker (`FolderIconPicker`), the password generator (`PasswordGeneratorView`) and a
    // site's settings (`sitePreferencesPopover`, the top bar's).
    s.test("popover glass, the rest: icon pickers, import options, password generator, site settings, the shortcut recorder and a settings menu over dense text, light and dark",
           requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let importer = try ctx.unwrap(commands.importer, "importer")
      let previousScheme = app.preferences.colorScheme
      let originalLocator = importer.locator
      let home = FileManager.default.temporaryDirectory.appendingPathComponent("dew-popover-glass-\(UUID().uuidString)")
      try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
      defer { app.colorScheme = previousScheme }
      ctx.onCleanup {
        app.sidebar.iconPickerItemID = nil
        commands.env.keyboard.recording = nil
        importer.dismiss()
        importer.locator = originalLocator
        commands.env.modals.dismiss()
        try? FileManager.default.removeItem(at: home)
      }
      // Two kinds of tweak, so Settings › Tweaks' kind menu has choices.
      let library = app.library
      let page = try library.addTweak(TweakRecipe(name: "Popover glass", emoji: "🪟", kind: .page, scope: TweakWhere(site: "example.com"),
                                                  steps: [.object(["hide": .object(["role": .string("region"), "name": .string("Ads")])])])).get()
      let command = try library.addTweak(TweakRecipe(name: "Popover glass, open", emoji: "🪟", kind: .command,
                                                     steps: [LiveValue.object(["open": .string("https://mail.example")])])).get()
      ctx.onCleanup {
        library.removeTweak(id: page.id)
        library.removeTweak(id: command.id)
      }
      let tree = try await ctx.workspace(d, "Popover glass 2", tree: [("a", [])])
      let ws = try ctx.unwrap(UUID(uuidString: tree.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      let folder = try ctx.unwrap(app.actions.createFolder(in: ws, name: "Pictures"), "a folder")
      try await ctx.env.ensureForeground(w)
      let content = try ctx.unwrap(w.contentView, "content view")
      let host = ws.activeTab?.url?.host() ?? "example.com"
      ctx.log("glass build: \(PopoverGlassProbe.build)")

      @MainActor func popover() -> NSWindow? { PopoverGlassProbe.anyPopover(over: w) }
      @MainActor func shown(_ what: String) async throws -> NSWindow {
        try await ctx.waitUntil("\(what) opens", timeout: 5) { popover() != nil }
        await ctx.sleep(0.5)
        return try ctx.unwrap(popover(), "\(what)'s window")
      }
      @MainActor func gone(_ what: String) async throws {
        try await ctx.waitUntil("\(what) closes", timeout: 5) { popover() == nil }
        await ctx.sleep(0.3)
      }

      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.8)
        let look = scheme.rawValue

        // A folder's icon picker, beside its row.
        app.sidebar.iconPickerItemID = folder.id
        await PopoverGlassProbe.shoot(ctx, w, try await shown("\(look): the folder's icon picker"), "folder-icon-\(look)")
        app.sidebar.iconPickerItemID = nil
        try await gone("\(look): the folder's icon picker")

        // Three from a stand-in spot over the page, each with its own content.
        let stand = PopoverGlassStandIn()
        let spot = NSHostingView(rootView: PopoverGlassStandInView(state: stand, host: host, commands: commands)
          .environment(app).environment(app.palette))
        spot.frame = NSRect(x: content.bounds.midX + 40, y: content.bounds.midY + 140, width: 24, height: 24)
        content.addSubview(spot)
        ctx.onCleanup {
          stand.kind = nil
          spot.removeFromSuperview()
        }
        for kind in PopoverGlassStandIn.Kind.allCases {
          stand.kind = kind
          await PopoverGlassProbe.shoot(ctx, w, try await shown("\(look): \(kind.rawValue)"), "\(kind.rawValue)-\(look)")
          stand.kind = nil
          try await gone("\(look): \(kind.rawValue)")
        }
        spot.removeFromSuperview()

        // The import's options, in the import window (the `importoptions` scenario's set-up).
        importer.locator = BrowserImportLocator(homeDirectory: home)
        importer.presentImport(browser: .safari)
        let flow = try ctx.unwrap(importer.currentFlow, "import flow")
        try await ctx.waitUntil("\(look): counted", timeout: 10) { !flow.scanning }
        let counts: [ImportDataType: Int] = [.bookmarks: 71, .history: 6_144, .cookies: 113, .passwords: 42, .session: 0, .extensions: 5]
        flow.kinds = ImportBrowser.safari.supportedTypes.map { type in
          var kind = ImportKindOption(type: type, browser: .safari)
          kind.count = counts[type]
          return kind
        }
        flow.selectedTypes = Set(ImportBrowser.safari.supportedTypes).subtracting([.session])
        flow.showOptions = true
        await PopoverGlassProbe.shoot(ctx, w, try await shown("\(look): the import's options"), "import-options-\(look)")
        flow.showOptions = false
        try await gone("\(look): the import's options")
        importer.dismiss()
        importer.locator = originalLocator
        try await ctx.waitUntil("\(look): the import closed", timeout: 5) { commands.env.modals.modal == nil }

        // The shortcut recorder: a click on a command's keys in Settings › Shortcuts.
        commands.env.modals.present(.accountPreferences(.shortcuts))
        try await ctx.waitUntil("\(look): commands' rows in Shortcuts", timeout: 5) {
          !UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: w).isEmpty
        }
        let row = try ctx.unwrap(UIAnchors.ids(prefix: "preferences.shortcuts.row.", in: w).sorted().first?
          .dropFirst("preferences.shortcuts.row.".count), "a command's row")
        let keys = try await ctx.visibleControl("preferences.shortcuts.keys.\(row).0", in: w, "\(row)'s keys")
        await E2EInput.click(at: NSPoint(x: keys.midX, y: keys.midY), in: w)
        await PopoverGlassProbe.shoot(ctx, w, try await shown("\(look): the shortcut recorder"), "shortcut-recorder-\(look)")
        commands.env.keyboard.recording = nil
        try await gone("\(look): the shortcut recorder")
        commands.env.modals.dismiss()
        try await ctx.waitUntil("\(look): Settings closed", timeout: 5) { commands.env.modals.modal == nil }

        // A settings menu: Settings › Tweaks' kind menu (a page tweak and a command make it a menu).
        commands.env.modals.present(.accountPreferences(.tweaks))
        let kinds = try await ctx.visibleControl("preferences.menu.tweaks.kind", in: w, "the tweaks' kind menu")
        await E2EInput.click(at: NSPoint(x: kinds.midX, y: kinds.midY), in: w)
        await PopoverGlassProbe.shoot(ctx, w, try await shown("\(look): the tweaks' kind menu"), "settings-menu-\(look)")
        // A click on the page below (AppKit's menu popover there doesn't take Esc); it may close Settings too.
        await E2EInput.click(at: NSPoint(x: w.frame.width / 2, y: 20), in: w)
        try await gone("\(look): the tweaks' kind menu")
        if commands.env.modals.modal != nil { commands.env.modals.dismiss() }
        try await ctx.waitUntil("\(look): Settings closed again", timeout: 5) { commands.env.modals.modal == nil }
      }
    }
  }
}

/// The stand-in spot's popover: which one shows.
@MainActor @Observable
final class PopoverGlassStandIn {
  enum Kind: String, CaseIterable { case shelfIcon = "shelf-icon", passwordGenerator = "password-generator", siteSettings = "site-settings" }
  var kind: Kind?
}

/// A spot that shows one of three popovers with their own content and the call their sites make (`.dewPopover` there).
struct PopoverGlassStandInView: View {
  let state: PopoverGlassStandIn
  let host: String
  let commands: CommandSystem
  @Environment(Palette.self) private var palette

  var body: some View {
    Color.clear
      .dewPopover(isPresented: shows(.shelfIcon), arrowEdge: .bottom) { FolderIconPicker(selected: nil) { _ in } }
      .background {
        Color.clear.dewPopover(isPresented: shows(.passwordGenerator), arrowEdge: .trailing) {
          PasswordGeneratorView(showing: shows(.passwordGenerator), password: .constant(""))
        }
      }
      .overlay {
        Color.clear.dewPopover(isPresented: shows(.siteSettings), arrowEdge: .bottom) {
          commands.sitePreferencesPopover(host: host).environment(palette)
        }
      }
  }

  private func shows(_ kind: PopoverGlassStandIn.Kind) -> Binding<Bool> {
    Binding(get: { state.kind == kind }, set: { if !$0, state.kind == kind { state.kind = nil } })
  }
}

/// What the build shows popovers with, and the agents panel's popover as `AgentStatusItem` makes it.
@MainActor
enum PopoverGlassProbe {
  static let build = "our glass, DewPopover"

  /// Our own `windows` (front to back) composed as on screen (`CGWindowListCreateImageFromArray`), with
  /// `DEW_E2E_POPOVER_COMPOSITE=1` only.
  static func composite(_ windows: [NSWindow]) -> CGImage? {
    guard ProcessInfo.processInfo.environment["DEW_E2E_POPOVER_COMPOSITE"] == "1",
          let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
    typealias Fn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    let fn = unsafeBitCast(sym, to: Fn.self)
    var values = windows.map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
    guard let array = CFArrayCreate(nil, &values, values.count, nil) else { return nil }
    return fn(.null, array, 1 << 3)?.takeRetainedValue()
  }

  /// Lines under the popover's window and 30 pt round it (its shadow's room), then the popover, its window and, when the
  /// run asks, the two composed; the lines taken away again.
  static func shoot(_ ctx: E2EContext, _ w: NSWindow, _ popover: NSWindow, _ name: String) async {
    guard let content = w.contentView else { return }
    let under = PopoverGlassText(frame: content.convert(w.convertFromScreen(popover.frame.insetBy(dx: -30, dy: -30)), from: nil)
      .intersection(content.bounds))
    content.addSubview(under, positioned: .above, relativeTo: nil)
    await ctx.sleep(0.6)
    ctx.log("\(name): popover \(type(of: popover)) frame \(NSStringFromRect(popover.frame)) opaque \(popover.isOpaque) key \(popover.isKeyWindow) role \(popover.accessibilityRole()?.rawValue ?? "-")")
    _ = ctx.capture(popover, "popover-\(name)")
    _ = ctx.capture(w, "popover-\(name)-window")
    // The popover over the window, as WindowServer composes the two (a capture of one window alone doesn't hold what's
    // behind it): only when the run asks (`DEW_E2E_POPOVER_COMPOSITE=1`). The composite leaves out our popover's shadow
    // window: it's captured on its own, to be laid in at its frame.
    let others = (w.childWindows ?? []).filter { $0 !== popover && $0.isVisible && $0.frame.intersects(popover.frame) }
    for other in others {
      ctx.log("\(name): beside it \(type(of: other)) #\(other.windowNumber) frame \(NSStringFromRect(other.frame)) alpha \(other.alphaValue) clickThrough \(other.ignoresMouseEvents)")
      _ = ctx.capture(other, "popover-\(name)-beside-\(other.windowNumber)")
    }
    if let both = composite([popover] + others + [w]), let png = E2ECapture.pngData(both) {
      _ = ctx.attach(png, name: "popover-\(name)-composite.png")
      ctx.log("\(name): composite \(both.width)×\(both.height), popover \(NSStringFromRect(popover.frame)), window \(NSStringFromRect(w.frame))")
    }
    under.removeFromSuperview()
  }

  /// The popover window showing over `w` (AppKit's or ours: both have "Popover" in their class's name).
  static func anyPopover(over w: NSWindow) -> NSWindow? {
    NSApp.windows.first { $0 !== w && $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
  }

  /// The agents panel's popover as `AgentStatusItem` makes it; set by the agents' tests' provider
  /// (`UIAgentSuiteParts`), nil in a build without agents.
  static var agentsPopover: (@MainActor () -> DewPopover)?
}

/// Black-on-white lines, a dense page under a popover; takes no clicks.
final class PopoverGlassText: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.white.setFill()
    bounds.fill()
    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.black]
    let line = String(repeating: "The quick brown fox jumps over the lazy dog 0123456789 · READ THIS IF YOU CAN · ", count: 4)
    var y = bounds.maxY - 17, i = 0
    while y > -17 {
      (line as NSString).draw(at: NSPoint(x: 4 - CGFloat(i % 3) * 9, y: y), withAttributes: attributes)
      y -= 17
      i += 1
    }
  }
}
