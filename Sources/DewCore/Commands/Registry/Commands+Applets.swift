import Foundation

extension Commands {
  /// Applets: pin the main page, unpin the open applet, add one from the picker.
  static var applets: [CommandDefinition] {
    [
      CommandDefinition(.pinPageAsApplet, row: { env in
        CommandRow(title: "Pin page as applet", subtitle: "Above the pages of every workspace", icon: .symbol("square.grid.3x2"),
                   disabled: !(env.context.primaryTabID.map(env.context.canPinAsApplet) ?? false), category: .pages,
                   keywords: "applet app dock pin favorite", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.primaryTab), inv.context.canPinAsApplet(tabID) else { return }
        inv.context.pinAsApplet(tabID)
      },

      CommandDefinition(.unpinApplet, row: { env in
        CommandRow(title: "Unpin applet", subtitle: "Keep it as a page of this workspace", icon: .symbol("square.grid.3x2"),
                   disabled: !(env.context.primaryTabID.map(env.context.isApplet) ?? false), category: .pages,
                   keywords: "applet app dock unpin remove", priority: .low)
      }) { inv in
        guard let tabID = inv.tabID(.primaryTab), inv.context.isApplet(tabID) else { return }
        inv.context.unpinApplet(tabID)
      },

      CommandDefinition(.addApplet, row: { env in
        CommandRow(title: "Add applet…", subtitle: "Pin a web app above your pages", icon: .symbol("square.grid.3x2"),
                   disabled: !env.context.showsApplets || env.context.appletPlacesLeft == 0, category: .pages,
                   keywords: "applet app dock pin web apps", priority: .low)
      }) { inv in
        guard inv.context.showsApplets, inv.context.appletPlacesLeft > 0 else { return }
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
  /// The applet places (0-based) that ⌥ + their number would open with the keyboard as it is now, for the number badges
  /// shown while ⌥ is held (2026-10-01). None while typing, behind a modal or while the website's shortcuts win
  /// (the key would go to the page); none for a place whose shortcut an earlier command takes (⌥5 / ⌥6 on a German
  /// layout: the last-accessed pages).
  func appletShortcutPlaces() -> Set<Int> {
    let snapshot = focusSnapshot
    guard strictMappingState(snapshot) == .app,
          shortcutMode(ignoreTextField: keyboard.inInsertMode, includePanelOverride: true, snapshot: snapshot) != .preferWebsite else { return [] }
    let mapping = shortcuts.appMapping
    let pairs = mapping.pairs
    return Set((0..<BrowserLibrary.maxApplets).filter { index in
      guard let shortcut = mapping[.goToApplet(index)]?.first else { return false }
      return pairs.first { $0.shortcut == shortcut }?.id == .goToApplet(index)
    })
  }
}
