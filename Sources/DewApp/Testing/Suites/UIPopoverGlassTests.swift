
#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import Observation

/// Dew's popovers over dense text, light and dark: Workspace
/// Settings (beside the sidebar's title), the sidebar's create menu (over the sidebar, from its corner "+") and the
/// agents panel (the menu-bar item's, shown here from the window: test launches have no menu-bar item); the
/// mini-window's ⌄ list (the second test); then the rest (the third). Each is captured with a block of black-on-white
/// lines under it and round it, then closed. The captures are the proof; nothing reads them.
extension UISuites {
  func addPopoverGlassTests(_ s: E2ESuite) {
    // A closed popover's windows show the next popover that opens (`DewPopover.spares`): in another window, at that
    // window's light or dark, with only the new popover's content, owned by it, listed for agents though the last one's
    // list wasn't (`DewMenuList`'s hidden mark), its search field with the keyboard as in a new window; and the first,
    // shown again while the second is up, gets windows of its own.
    s.test("popover reuse: a closed popover's windows show the next one, in another window, at its light or dark, with only its own content, owner, listing and keyboard",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let other = NSWindow(contentRect: NSRect(x: w.frame.minX + 80, y: w.frame.minY + 80, width: 420, height: 300),
                           styleMask: [.titled], backing: .buffered, defer: false)
      other.isReleasedWhenClosed = false
      other.appearance = NSAppearance(named: w.effectiveAppearance.isDark ? .aqua : .darkAqua)
      other.orderFront(nil)
      ctx.onCleanup { other.orderOut(nil) }
      let anchorA = NSView(frame: NSRect(x: 120, y: 120, width: 20, height: 20))
      let anchorB = NSView(frame: NSRect(x: 120, y: 120, width: 20, height: 20))
      w.contentView?.addSubview(anchorA)
      other.contentView?.addSubview(anchorB)
      ctx.onCleanup { anchorA.removeFromSuperview() }
      @MainActor func make(_ id: String, field: NSTextField? = nil) -> (DewPopover, NSView) {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 160, height: 60))
        ViewAnchors.tag(view, id)
        if let field {
          field.frame = NSRect(x: 10, y: 19, width: 140, height: 22)
          view.addSubview(field)
        }
        let controller = NSViewController()
        controller.view = view
        let popover = DewPopover()
        popover.contentViewController = controller
        popover.contentSize = view.frame.size
        popover.animates = false
        return (popover, view)
      }
      let (first, firstView) = make("reuse.first")
      first.show(relativeTo: anchorA.bounds, of: anchorA, side: .top)
      try await ctx.waitUntil("the first shows", timeout: 3) { first.window?.isVisible == true }
      let windowA = try ctx.unwrap(first.window, "its window")
      // As a list only the person answers marks its window (`DewMenuList.present`).
      windowA.identifier = DewMenuList.hiddenWindow
      ctx.expect(DewCommands.windowKind(windowA) == nil, "the first, hidden from agents")
      first.closeNow()
      try await ctx.waitUntil("the first closed", timeout: 3) { !windowA.isVisible && first.window == nil }

      let search = NSTextField(string: "")
      let (second, _) = make("reuse.second", field: search)
      second.show(relativeTo: anchorB.bounds, of: anchorB, side: .top)
      try await ctx.waitUntil("the second shows", timeout: 3) { second.window?.isVisible == true }
      let windowB = try ctx.unwrap(second.window, "its window")
      ctx.expect(windowB === windowA, "the closed popover's window, again")
      ctx.expect(windowB.parent === other, "a child of the other window")
      ctx.expectEqual(windowB.effectiveAppearance.isDark, other.effectiveAppearance.isDark, "the other window's light or dark")
      ctx.expect(E2EViewFrames.taggedView("reuse.second", in: windowB) != nil, "the second's content")
      ctx.expect(E2EViewFrames.taggedView("reuse.first", in: windowB) == nil && firstView.window == nil, "none of the first's")
      ctx.expect((windowB as? DewPopoverWindow)?.owner === second, "owned by the second")
      ctx.expectEqual(DewCommands.windowKind(windowB), "popover", "the second listed for agents")
      ctx.expect(windowB.isKeyWindow && search.currentEditor() != nil && windowB.firstResponder === search.currentEditor(),
                 "the second's search field has the keyboard: \(String(describing: windowB.firstResponder))")

      first.show(relativeTo: anchorA.bounds, of: anchorA, side: .top)
      try await ctx.waitUntil("the first shows again", timeout: 3) { first.window?.isVisible == true }
      ctx.expect(first.window !== windowB && first.window?.parent === w, "windows of its own, in its own window, while the second is up")
      ctx.expect(windowB.isVisible && windowB.parent === other, "the second still up where it was")
      first.closeNow()
      second.closeNow()
    }

    s.test("popover glass: Workspace Settings, the create menu and the agents panel over dense text, light and dark; a click outside or Esc closes each",
           timeout: 900, requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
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
      let looks = PopoverGlassLooks(ctx, app, d, home: ws)

      for style in PopoverGlassLook.selected() {
        let here = try await looks.apply(style) ?? ws
        let look = style.name

        // Workspace Settings, beside the title.
        here.liveState.editingAttribute = .settings
        try await ctx.waitUntil("\(look): Workspace Settings opens", timeout: 3) { popoverWindow("workspaceSettings.name") != nil }
        let settings = try ctx.unwrap(popoverWindow("workspaceSettings.name"), "Workspace Settings' window")
        ctx.expect(settings.effectiveAppearance.isDark == style.dark, "\(look): Workspace Settings is \(style.dark ? "dark" : "light")")
        await shoot(settings, "workspace-settings-\(look)")
        await E2EInput.click(at: NSPoint(x: content.bounds.maxX - 60, y: content.bounds.midY), in: w)
        try await ctx.waitUntil("\(look): a click outside closes Workspace Settings", timeout: 3) {
          popoverWindow("workspaceSettings.name") == nil && here.liveState.editingAttribute == nil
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

    // The mini-window's ⌄ list, from a link of another app's mini-window, over the page's lines.
    s.test("popover glass: the mini-window's ⌄ list over dense text, light and dark; Esc closes it",
           timeout: 900, requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, _) = try await ctx.shell()
      let (app, tab, mini) = try await ctx.externalMiniWindow(d, "/popup/links.html")
      let previousScheme = app.preferences.colorScheme
      defer { app.colorScheme = previousScheme }
      let list = try ctx.unwrap((mini.windowController as? MiniWindowController)?.workspaceList, "the link's ⌄ list")
      ctx.onCleanup { list.close() }
      try await ctx.waitUntil("the list is built", timeout: 5) { list.isPrepared }
      let id = "miniWindow.openIn.list.\(tab.id.uuidString)"
      try await ctx.waitUntil("⌄ in the header", timeout: 3) { E2EViewFrames.frame(id, in: mini) != nil }
      let chevron = try ctx.unwrap(E2EViewFrames.frame(id, in: mini), "⌄")
      let looks = PopoverGlassLooks(ctx, app, d, home: nil)
      for style in PopoverGlassLook.selected(incognito: false) {
        try await looks.apply(style)
        let look = style.name
        await E2EInput.click(at: NSPoint(x: chevron.midX, y: chevron.midY), in: mini)
        try await ctx.waitUntil("\(look): ⌄ opens the list", timeout: 3) { list.phase == .shown }
        let window = try ctx.unwrap(list.window, "the list's window")
        ctx.expect(window.effectiveAppearance.isDark == style.dark, "\(look): the list is \(style.dark ? "dark" : "light")")
        await PopoverGlassProbe.shoot(ctx, mini, window, "mini-window-list-\(look)")
        await E2EInput.press(.escape, in: window)
        try await ctx.waitUntil("\(look): Esc closes the list", timeout: 3) { list.phase == .hidden }
        await ctx.sleep(0.6)
      }
    }

    // The rest of Dew's popovers. Shown where they live: a folder's icon picker (its row's), the import's options (as
    // the `importoptions` scenario sets them up: an empty home, counts as after a scan) and the shortcut recorder (a
    // click on a command's keys in Settings › Shortcuts). The others are opened by a tap deep in a flow, so they're
    // shown with their own content and the popover call their site makes (`DewPopover`) from a stand-in spot over the
    // page: the shelves' icon picker (`FolderIconPicker`), the password generator (`PasswordGeneratorView`) and a
    // site's settings (`sitePreferencesPopover`, the top bar's).
    s.test("popover glass, the rest: icon pickers, import options, password generator, site settings, the shortcut recorder and a settings menu over dense text, light and dark",
           timeout: 900, requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let commands = try ctx.unwrap(app.commandSystem, "command system")
      let previousScheme = app.preferences.colorScheme
      defer { app.colorScheme = previousScheme }
      ctx.onCleanup {
        app.sidebar.iconPickerItemID = nil
        commands.env.keyboard.recording = nil
        commands.env.modals.dismiss()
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

      let looks = PopoverGlassLooks(ctx, app, d, home: ws)
      for style in PopoverGlassLook.selected(incognito: false) {
        try await looks.apply(style)
        let look = style.name

        // A folder's icon picker, beside its row.
        app.sidebar.iconPickerItemID = folder.id
        await PopoverGlassProbe.shoot(ctx, w, try await shown("\(look): the folder's icon picker"), "folder-icon-\(look)")
        app.sidebar.iconPickerItemID = nil
        try await gone("\(look): the folder's icon picker")

        // Three from a stand-in spot over the page, each with its own content.
        let stand = PopoverGlassStandIn()
        let spot = PopoverGlassProbe.standInSpot(state: stand, host: host, commands: commands, app: app)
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

    // The + menu reported in 0.0.156 (27 Nov): its glass cut upside down under its right-way-up outline and fill (two
    // outlines, a tip at the top). The glass worked out which way was up from its layers once, as the popover opened and
    // before its window had them, and kept it at that size; a check read only the content's cut, outside any window.
    // A fresh + menu, opened five times at its own size over the lines, light and dark: beside its bottom tip, outside the
    // bubble, the window composed with the popover shows just what it shows without it.
    s.test("popover glass: a fresh + menu's glass points its tip where its outline does, every time it opens",
           requires: [.shellDriver, .captures, .fixtures, .foreground]) { ctx in
      if !E2ECapture.isAvailable { try ctx.skip("window capture unavailable") }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let previousScheme = app.preferences.colorScheme
      let animations = app.preferences.enableAnimations
      defer { app.colorScheme = previousScheme }
      ctx.onCleanup { app.preferences.enableAnimations = animations }
      app.preferences.enableAnimations = false
      try workspaceRowOn(ctx, app)
      _ = try await ctx.workspace(d, "Popover tip", tree: [("a", [])])
      try await ctx.env.ensureForeground(w)
      // The capability: can this host compose our windows at all? Only that skips.
      if PopoverGlassProbe.composite([w], always: true, frames: true) == nil {
        try ctx.skip("this host can't compose the app's windows (CGWindowListCreateImageFromArray gave nothing)")
      }
      @MainActor func menuWindow() -> NSWindow? {
        NSApp.windows.first { $0 !== w && $0.isVisible && E2EViewFrames.frame("sidebar.createMenu", in: $0) != nil }
      }
      var firstSize: CGSize?
      var checked = 0
      for (round, scheme) in [ColorSchemeSetting.light, .light, .light, .dark, .dark].enumerated() {
        app.colorScheme = scheme
        await ctx.sleep(0.5)
        let plus = try await ctx.visibleControl("sidebar.create", in: w, "the sidebar's corner +")
        await E2EInput.hover(to: NSPoint(x: plus.midX, y: plus.midY), in: w)
        await E2EInput.click(at: NSPoint(x: plus.midX, y: plus.midY), in: w)
        try await ctx.waitUntil("open \(round + 1): the + menu opens", timeout: 3) { menuWindow() != nil }
        let menu = try ctx.unwrap(menuWindow(), "the + menu's window")
        let name = "fresh-create-menu-\(round + 1)-\(scheme.rawValue)"
        let geometry = try ctx.unwrap(PopoverGlassProbe.tipCheck(menu), "\(name): the bubble's geometry")
        ctx.expect(geometry.side == "bottom", "\(name): the + menu sits above its + with its tip at the bottom (\(geometry.side))")
        if let firstSize {
          ctx.expect(geometry.size == firstSize, "\(name): the same fixed size each time (\(geometry.size) vs \(firstSize))")
        } else {
          firstSize = geometry.size
        }
        if await PopoverGlassProbe.checkBesideTip(ctx, w, menu, name, geometry: geometry) == true { checked += 1 }
        await E2EInput.press(.escape, in: menu)
        try await ctx.waitUntil("open \(round + 1): Esc closes the + menu", timeout: 3) {
          menuWindow() == nil && !app.layout.showingSidebarCreateMenu
        }
      }
      ctx.expect(checked == 5, "all five opens were clear beside the tip (\(checked) of 5)")
    }
  }
}

/// A look the popover captures take, a theme in its light or dark. `DEW_E2E_POPOVER_LOOKS` picks
/// them, a comma list of names or `all`; by default `light,dark`, the Light and Dark themes, with the captures' names as
/// they always were. The others: System (the Mac's light or dark, set on the app), Magic over a fixed new page picture
/// (day 1's), Personal (a bold custom theme: Sunrise at full strength), Incognito (its own dark look, in a private
/// workspace of its own).
@MainActor
struct PopoverGlassLook {
  enum Theme { case light, dark, system, magic, personal, incognito }
  let name: String
  let theme: Theme
  let dark: Bool

  static let all: [PopoverGlassLook] = [
    .init(name: "light", theme: .light, dark: false), .init(name: "dark", theme: .dark, dark: true),
    .init(name: "system-light", theme: .system, dark: false), .init(name: "system-dark", theme: .system, dark: true),
    .init(name: "magic-light", theme: .magic, dark: false), .init(name: "magic-dark", theme: .magic, dark: true),
    .init(name: "personal-light", theme: .personal, dark: false), .init(name: "personal-dark", theme: .personal, dark: true),
    .init(name: "incognito", theme: .incognito, dark: true),
  ]

  /// The looks this run asks for, without Incognito where a test's popovers need its own workspace.
  static func selected(incognito: Bool = true) -> [PopoverGlassLook] {
    let raw = ProcessInfo.processInfo.environment["DEW_E2E_POPOVER_LOOKS"] ?? "light,dark"
    let names = raw == "all" ? all.map(\.name) : raw.split(separator: ",").map { String($0) }
    return names.compactMap { name in all.first { $0.name == name } }.filter { incognito || $0.theme != .incognito }
  }
}

/// Puts the app in each `PopoverGlassLook` in turn for one test, and everything back at its end: the theme, the custom
/// theme, the app's appearance, the new page's pinned day and the current workspace.
@MainActor
final class PopoverGlassLooks {
  private let ctx: E2EContext
  private let app: AppState
  private let d: any E2EShellDriving
  private let home: Workspace?
  private var privateWorkspace: Workspace?
  /// The app's appearance as the test found it: every look but System and Magic keeps it.
  private let baseAppearance: NSAppearance?

  init(_ ctx: E2EContext, _ app: AppState, _ d: any E2EShellDriving, home: Workspace?) {
    self.ctx = ctx
    self.app = app
    self.d = d
    self.home = home
    let (scheme, theme, appearance, pinned) = (app.preferences.colorScheme, app.preferences.customTheme, NSApp.appearance,
                                              NewPageLook.pinnedDate)
    baseAppearance = appearance
    // Held until the test's end (not weakly: the test's own reference is gone by then, and Incognito's workspace with it).
    ctx.onCleanup { [self] in
      if let home { app.actions.goToWorkspace(home) }
      if let made = privateWorkspace { await d.e2eDeleteWorkspace(id: made.id.uuidString) }
      NSApp.appearance = appearance
      NewPageLook.pinnedDate = pinned
      app.preferences.customTheme = theme
      app.preferences.colorScheme = scheme
      app.updatePalette()
    }
  }

  /// Puts the app in `look`; the workspace its popovers belong to (`home`, or Incognito's own).
  @discardableResult
  func apply(_ look: PopoverGlassLook) async throws -> Workspace? {
    if look.theme != .incognito, let home, app.currentWorkspace !== home { app.actions.goToWorkspace(home) }
    NSApp.appearance = look.theme == .system || look.theme == .magic ? NSAppearance(named: look.dark ? .darkAqua : .aqua) : baseAppearance
    NewPageLook.pinnedDate = look.theme == .magic ? Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 12)) : nil
    switch look.theme {
    case .light: app.colorScheme = .light
    case .dark: app.colorScheme = .dark
    case .system: app.colorScheme = .system
    case .magic: app.colorScheme = .magic
    case .personal:
      var theme = CustomTheme.default.taking(CustomTheme.gradientPresets[0])
      theme.intensity = 1
      theme.appearance = look.dark ? .dark : .light
      app.colorScheme = .custom
      app.customTheme = theme
    case .incognito:
      app.colorScheme = .magic
      if privateWorkspace == nil {
        let made = app.actions.createPrivateWorkspace()
        privateWorkspace = made
        _ = try ctx.unwrap(app.actions.createTab(in: made, url: try ctx.fixture("/tab"), switchToTab: true), "incognito page")
      }
      if let made = privateWorkspace { app.actions.goToWorkspace(made) }
      try await ctx.waitUntil("the incognito workspace is current", timeout: 3) { self.app.showsIncognito }
    }
    await ctx.sleep(0.8)
    return look.theme == .incognito ? privateWorkspace : home
  }
}

/// A popover's bubble as placed, for the check beside its tip (`PopoverGlassProbe.tipCheck`), in its window's top-down
/// points: the tip's side, the bubble's size, a spot inside the tip and one in the body's middle (the popover shows there),
/// and the strips outside the bubble either side of the tip (nothing of it shows there).
struct PopoverTipCheck {
  let side: String
  let size: CGSize
  let inTip: CGRect
  let middle: CGRect
  let strips: [CGRect]
}

/// The stand-in spot's popover: which one shows.
@MainActor @Observable
final class PopoverGlassStandIn {
  enum Kind: String, CaseIterable { case shelfIcon = "shelf-icon", passwordGenerator = "password-generator", siteSettings = "site-settings" }
  var kind: Kind?
}


/// What the build shows popovers with; the agents panel's popover as `AgentStatusItem` makes it, and the stand-in spot.
@MainActor
enum PopoverGlassProbe {
  static let build = "our glass, DewPopover"

  /// Our own `windows` (front to back) composed as on screen (`CGWindowListCreateImageFromArray`), with
  /// `DEW_E2E_POPOVER_COMPOSITE=1` only, unless a check asks (`always`). `frames`: the image is the windows' frames,
  /// without their framing (shadows), at their best resolution.
  static func composite(_ windows: [NSWindow], always: Bool = false, frames: Bool = false, on rect: CGRect? = nil) -> CGImage? {
    guard always || ProcessInfo.processInfo.environment["DEW_E2E_POPOVER_COMPOSITE"] == "1",
          let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImageFromArray") else { return nil }
    typealias Fn = @convention(c) (CGRect, CFArray, UInt32) -> Unmanaged<CGImage>?
    let fn = unsafeBitCast(sym, to: Fn.self)
    var values = windows.map { UnsafeRawPointer(bitPattern: UInt($0.windowNumber)) }
    guard let array = CFArrayCreate(nil, &values, values.count, nil) else { return nil }
    // kCGWindowImageBestResolution, plus kCGWindowImageBoundsIgnoreFraming when the frames are asked for.
    // `rect` (screen points, Cocoa's bottom-left origin) as CoreGraphics' top-left global rectangle.
    let grid = rect.map { r in
      CGRect(x: r.minX, y: (NSScreen.screens.first?.frame.maxY ?? r.maxY) - r.maxY, width: r.width, height: r.height)
    } ?? .null
    return fn(grid, array, (1 << 3) | (frames ? 1 << 0 : 0))?.takeRetainedValue()
  }

  /// Beside the popover's tip, outside its bubble (`PopoverTipCheck.strips`), the window composed with the popover shows
  /// just what the window shows alone: the popover draws nothing there (its shadow is another window, left out). Inside
  /// its tip and in its body's middle the popover shows (the composite holds it). Bold stripes are laid under it first,
  /// so a glass there (its blur) or a colour shows; over white lines a light popover changed too few pixels to tell. Attaches both pictures when it fails. nil only where the check can't apply: no
  /// composite of the window alone on this host, or a build whose popover has no bubble to read; false: it failed (a
  /// missing or unreadable sample on a host that composes fails too); true: clear beside the tip.
  static func checkBesideTip(_ ctx: E2EContext, _ w: NSWindow, _ popover: NSWindow, _ name: String,
                             geometry: PopoverTipCheck? = nil) async -> Bool? {
    guard let content = w.contentView, let geometry = geometry ?? tipCheck(popover) else { return nil }
    let under = PopoverGlassStripes(frame: content.convert(w.convertFromScreen(popover.frame.insetBy(dx: -30, dy: -30)), from: nil)
      .intersection(content.bounds))
    content.addSubview(under, positioned: .above, relativeTo: nil)
    defer { under.removeFromSuperview() }
    await ctx.sleep(0.4)
    // Both pictures on one grid, the popover's and its window's frames together: where the popover hangs past its
    // window (the mini-window's list) the window alone shows nothing there, and nor may the popover beside its tip.
    let union = popover.frame.union(w.frame)
    guard let alone = composite([w], always: true, frames: true, on: union) else { return nil }
    func fail(_ why: String) -> Bool {
      ctx.expect(false, "\(name): \(why)")
      return false
    }
    guard let both = composite([popover, w], always: true, frames: true, on: union) else {
      return fail("no composite of the popover with its window")
    }
    guard alone.width == both.width, alone.height == both.height else {
      return fail("the two pictures differ in size (\(alone.width)×\(alone.height), \(both.width)×\(both.height))")
    }
    let scale = CGFloat(both.width) / union.width
    /// The share of `spot` (the popover's top-down points) that changes with the popover there; nil: unreadable.
    func changed(_ spot: CGRect) -> Double? {
      let inPixels = CGRect(x: (popover.frame.minX - union.minX + spot.minX) * scale,
                            y: (union.maxY - popover.frame.maxY + spot.minY) * scale,
                            width: spot.width * scale, height: spot.height * scale).integral
      guard let a = alone.cropping(to: inPixels), let b = both.cropping(to: inPixels) else { return nil }
      return changedShare(a, b)
    }
    if geometry.strips.isEmpty { return fail("no strips beside the tip to read") }
    // The popover is in the composite: its tip and its body change what's under them.
    guard let tip = changed(geometry.inTip), let middle = changed(geometry.middle) else {
      return fail("the tip or the body's middle couldn't be read")
    }
    ctx.log("\(name): \(geometry.side) tip; inside the tip \(String(format: "%.0f", tip * 100)) % changed, the body's middle \(String(format: "%.0f", middle * 100)) %")
    var clear = tip >= 0.5 && middle >= 0.5
    if !clear { ctx.expect(false, "\(name): the composite shows the popover in its tip and body (tip \(tip), middle \(middle))") }
    for (i, strip) in geometry.strips.enumerated() {
      guard let share = changed(strip) else { return fail("strip \(i) \(NSStringFromRect(strip)) couldn't be read") }
      ctx.log("\(name): strip \(i) \(NSStringFromRect(strip)) beside the tip: \(String(format: "%.1f", share * 100)) % of its pixels changed")
      if share > 0.02 {
        clear = false
        ctx.expect(false, "\(name): beside the tip, outside the bubble, the popover draws nothing (strip \(i): \(String(format: "%.1f", share * 100)) % changed; a glass the other way up covers it)")
      }
    }
    if !clear {
      if let png = E2ECapture.pngData(both) { _ = ctx.attach(png, name: "popover-\(name)-tip-both.png") }
      if let png = E2ECapture.pngData(alone) { _ = ctx.attach(png, name: "popover-\(name)-tip-alone.png") }
    }
    return clear
  }

  /// The share of pixels that differ by more than 12 levels in a channel between two pictures of one size; nil when
  /// they can't be read or differ in size.
  static func changedShare(_ a: CGImage, _ b: CGImage) -> Double? {
    let w = a.width, h = a.height
    guard w > 0, h > 0, b.width == w, b.height == h, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    func pixels(_ image: CGImage) -> [UInt8]? {
      var bytes = [UInt8](repeating: 0, count: w * h * 4)
      let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
        guard let context = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return true
      }
      return drawn ? bytes : nil
    }
    guard let pa = pixels(a), let pb = pixels(b) else { return nil }
    var changed = 0
    for i in stride(from: 0, to: pa.count, by: 4) where (0..<3).contains(where: { abs(Int(pa[i + $0]) - Int(pb[i + $0])) > 12 }) {
      changed += 1
    }
    return Double(changed) / Double(w * h)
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
    // Every Dew popover's content sits on a fill (its own `popoverFill`, else `dewPopover`'s frost): a window capture,
    // which leaves the glass's backdrop out, is filled all over its middle (alpha 166 light, 217 dark). The AppKit app's
    // settings menu and folder icon picker had none, and showed bare glass (alpha 0 between their rows).
    if let shot = ctx.capture(popover, "popover-\(name)"), let alpha = minimumAlpha(inMiddleOf: shot) {
      ctx.expect(alpha >= 100, "\(name): the content is on a fill (least alpha in its middle \(alpha))")
    } else {
      ctx.log("\(name): no capture of the popover, so its fill wasn't checked")
    }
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
    // Every popover: nothing of it beside its tip, outside its bubble (its glass the way its outline points).
    if await checkBesideTip(ctx, w, popover, name) == nil { ctx.log("\(name): beside the tip not checked (no composite or no strips)") }
  }

  /// The least alpha in the middle half of `image` each way, nil when it can't be read.
  static func minimumAlpha(inMiddleOf image: CGImage) -> Int? {
    let w = image.width, h = image.height
    guard w > 3, h > 3, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    var least = 255
    for y in (h / 4)..<(3 * h / 4) {
      for x in (w / 4)..<(3 * w / 4) { least = min(least, Int(data[(y * w + x) * 4 + 3])) }
    }
    return least
  }

  /// The popover window showing over `w` (AppKit's or ours: both have "Popover" in their class's name).
  static func anyPopover(over w: NSWindow) -> NSWindow? {
    NSApp.windows.first { $0 !== w && $0.isVisible && String(describing: type(of: $0)).contains("Popover") }
  }

}

/// Bold diagonal stripes in three colours under a popover, for the check beside its tip: a glass's blur or a colour
/// over them changes almost every pixel, and nothing over them changes none. Takes no clicks.
final class PopoverGlassStripes: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func draw(_ dirtyRect: NSRect) {
    let colours: [NSColor] = [NSColor(srgbRed: 0.85, green: 0.15, blue: 0.2, alpha: 1),
                              NSColor(srgbRed: 0.1, green: 0.3, blue: 0.85, alpha: 1),
                              NSColor(srgbRed: 0.95, green: 0.8, blue: 0.1, alpha: 1)]
    let band: CGFloat = 5
    var x = -bounds.height, i = 0
    while x < bounds.maxX {
      let path = NSBezierPath()
      path.move(to: NSPoint(x: x, y: 0))
      path.line(to: NSPoint(x: x + band, y: 0))
      path.line(to: NSPoint(x: x + band + bounds.height, y: bounds.height))
      path.line(to: NSPoint(x: x + bounds.height, y: bounds.height))
      path.close()
      colours[i % colours.count].setFill()
      path.fill()
      x += band
      i += 1
    }
  }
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

#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// The agents panel's popover (when the build has one), and the stand-in spot's three popovers with their own
// contents, each in Dew's own popover (`DewPopover`) as its site shows it.

extension PopoverGlassProbe {
  /// The agents panel's popover as `AgentStatusItem` makes it; set by the agents' tests' provider
  /// (`UIAgentSuiteParts`), nil in a build without agents.
  static var agentsPopover: (@MainActor () -> DewPopover)?

  /// The stand-in spot over the page: shows `state.kind`'s popover with its own content and the call its site makes.
  static func standInSpot(state: PopoverGlassStandIn, host: String, commands: CommandSystem, app: AppState) -> NSView {
    PopoverGlassStandInSpot(state: state, host: host, commands: commands, app: app)
  }

  /// The popover's bubble as placed, for the check beside its tip (`DewPopoverFrameView.tipCheck`); nil when the window
  /// isn't one of our popovers or has no bubble.
  static func tipCheck(_ popover: NSWindow) -> PopoverTipCheck? {
    guard let g = (popover.contentView as? DewPopoverFrameView)?.tipCheck() else { return nil }
    let side = switch g.side { case .top: "top"; case .bottom: "bottom"; case .leading: "leading"; case .trailing: "trailing" }
    return PopoverTipCheck(side: side, size: g.size, inTip: g.inTip, middle: g.middle, strips: g.strips)
  }
}

/// A spot that shows one of three popovers: the shelves' icon picker below it, the password generator beside it, a
/// site's settings below it. A popover closed from outside clears `state.kind`.
@MainActor
final class PopoverGlassStandInSpot: NSView, NSPopoverDelegate {
  private let state: PopoverGlassStandIn
  private let host: String
  private let commands: CommandSystem
  private let app: AppState
  private var popover: DewPopover?
  private var shownKind: PopoverGlassStandIn.Kind?
  private var observation: StateObservation?

  init(state: PopoverGlassStandIn, host: String, commands: CommandSystem, app: AppState) {
    self.state = state
    self.host = host
    self.commands = commands
    self.app = app
    super.init(frame: .zero)
    observation = StateObservation(value: { [weak state] in state?.kind }, changed: { [weak self] _ in self?.sync() })
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { close() } else { sync() }
  }

  private func sync() {
    let kind = state.kind
    guard kind != shownKind || (kind != nil && popover == nil) else { return }
    close()
    guard let kind, window != nil, let content = makeContent(kind) else { return }
    shownKind = kind
    let controller = NSViewController()
    controller.view = content
    let popover = DewPopover()
    popover.contentViewController = controller
    popover.contentSize = content.frame.size
    popover.behavior = .transient
    popover.animates = app.preferences.enableAnimations
    popover.delegate = self
    popover.appearance = NSAppearance(named: app.palette.resolvedColorScheme == .dark ? .darkAqua : .aqua)
    self.popover = popover
    // `arrowEdge: .bottom` for the icon picker and the site's settings, `.trailing` for the generator (a flipped spot's
    // bottom is its max Y).
    popover.show(relativeTo: bounds, of: self, preferredEdge: kind == .passwordGenerator ? .maxX : .maxY)
  }

  private func makeContent(_ kind: PopoverGlassStandIn.Kind) -> NSView? {
    let made: NSView
    switch kind {
    case .shelfIcon:
      // `FolderIconPicker(selected: nil) { _ in }`, as the shelves show it.
      let picker = IconPicker(app: app, sections: false, hasDefault: true, width: 270, selected: { nil }, onPick: { _ in })
      picker.frame = CGRect(x: 0, y: 0, width: 270, height: picker.popoverHeight)
      made = picker
    case .passwordGenerator:
      let generator = PasswordGeneratorView(app: app, accent: app.palette.accent) { [weak self] _ in self?.state.kind = nil }
      generator.frame = CGRect(origin: .zero, size: generator.fittingSize)
      made = generator
    case .siteSettings:
      guard let editor = commands.sitePreferenceEditor(host: host, privateProfile: nil) else { return nil }
      let view = SitePreferencesView(editor: editor, env: commands.env, app: app, showsWebsiteData: true)
      view.frame = CGRect(origin: .zero, size: CGSize(width: 350, height: view.height(width: 350)))
      made = view
    }
    // Each with the frame's frost behind it, as its site's popover gives it (`popoverFill` / the fallback fill).
    let filled = DewPopoverFallbackFill(made, app: app)
    filled.frame = made.frame
    return filled
  }

  private func close() {
    shownKind = nil
    guard let popover else { return }
    self.popover = nil
    popover.delegate = nil
    popover.closeNow()
  }

  func popoverDidClose(_ notification: Notification) {
    guard let closing = notification.object as? DewPopover, closing === popover else { return }
    popover = nil
    let kind = shownKind
    shownKind = nil
    // Closed by a click outside or Esc: the binding hears it.
    if let kind, state.kind == kind { state.kind = nil }
  }
}
