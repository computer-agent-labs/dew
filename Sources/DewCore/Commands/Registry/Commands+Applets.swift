import Foundation

extension Commands {
  /// Applets: pin the main page, unpin the open applet, add one from the picker.
  static var applets: [CommandDefinition] {
    [
      CommandDefinition(.pinPageAsApplet, row: { env in
        CommandRow(title: "Pin page", subtitle: "At the top of the sidebar", icon: .symbol("square.grid.3x2"),
                   disabled: !(env.context.primaryTabID.map(env.context.canPinAsApplet) ?? false), category: .pages,
                   keywords: "pinned page pin applet app dock favorite", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.primaryTab), inv.context.canPinAsApplet(tabID) else { return }
        inv.context.pinAsApplet(tabID)
      },

      CommandDefinition(.unpinApplet, row: { env in
        CommandRow(title: "Unpin page", subtitle: "Keep it as a page of this workspace", icon: .symbol("square.grid.3x2"),
                   disabled: !env.context.editsApplets || !(env.context.primaryTabID.map(env.context.isApplet) ?? false),
                   category: .pages, keywords: "pinned page unpin applet app dock remove", priority: .low)
      }) { inv in
        guard inv.context.editsApplets, let tabID = inv.tabID(.primaryTab), inv.context.isApplet(tabID) else { return }
        inv.context.unpinApplet(tabID)
      },

      CommandDefinition(.addApplet, row: { env in
        CommandRow(title: "Add pinned page…", subtitle: "Pin a page at the top of the sidebar", icon: .symbol("square.grid.3x2"),
                   disabled: !env.context.editsApplets || env.context.appletPlacesLeft == 0, category: .pages,
                   keywords: "pinned page pin applet app dock web apps", priority: .low)
      }) { inv in
        guard inv.context.editsApplets, inv.context.appletPlacesLeft > 0 else { return }
        inv.modals.present(.appletPicker)
      },
    ]
  }

  /// ⌥1–⌥6: opens the current workspace's applet at that place, like a click on its tile. No command-bar row (like
  /// ⌘1–⌘9 for workspaces).
  static var goToApplets: [CommandDefinition] {
    (0..<BrowserLibrary.maxApplets).map { index in
      CommandDefinition(.goToApplet(index)) { inv in
        let applets = inv.context.appletIDs
        guard index < applets.count else { return }
        inv.context.goToApplet(applets[index])
      }
    }
  }
}

public extension CommandEnvironment {
  /// The applet places (0-based) to badge while ⌥ is held: those ⌥ + their number opens once the
  /// badges show (`KeyboardModeState.appletBadgePlaces`). The hold is deliberate, so a page's text field doesn't stop
  /// them (chat applets keep theirs focused; a quick ⌥ + number there still types its character). Only places that
  /// hold an applet, with the sidebar showing their tiles. None in a native field (the command bar, a rename), behind a
  /// modal, in another window or while the website's shortcuts win; none for a place whose shortcut an earlier command
  /// takes (⌥5 / ⌥6 on a German layout: the last-accessed pages).
  func appletShortcutPlaces() -> Set<Int> {
    let count = min(context.appletIDs.count, BrowserLibrary.maxApplets)
    guard count > 0, appletShortcutsAllowed(focusSnapshot) else { return [] }
    let mapping = shortcuts.appMapping
    let pairs = mapping.pairs
    return Set((0..<count).filter { index in
      guard let shortcut = mapping[.goToApplet(index)]?.first,
            shortcut.modifiers == .option,
            shortcut.key.character == Character("\(index + 1)") else { return false }
      return pairs.first { $0.shortcut == shortcut }?.id == .goToApplet(index)
    })
  }

  /// ⌥ + a shown number can open an applet with the keyboard in `snapshot`'s state, a page's text field aside (the hold is
  /// deliberate): with the sidebar showing the tiles, not in another window, a mini-window, a native field (the command
  /// bar, a rename), behind a modal or a popup, or while the website's shortcuts win. Checked when the badges show and
  /// again at the key (`KeyEventPipeline` step 6b): a modal or a mini-window can come up while ⌥ is held, or the sidebar
  /// go.
  func appletShortcutsAllowed(_ snapshot: KeyboardFocusSnapshot) -> Bool {
    guard context.chrome.leftPanelShowing else { return false }
    var snapshot = snapshot
    if case .other = snapshot.window { return false }
    snapshot.editableFocused = false
    return strictMappingState(snapshot) == .app
      && shortcutMode(includePanelOverride: true, snapshot: snapshot) != .preferWebsite
  }
}
