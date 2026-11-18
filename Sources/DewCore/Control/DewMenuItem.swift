import AppKit

/// A menu item's role (SwiftUI's `ButtonRole` for the ones Dew's menus use; DewMenuItem+SwiftUI.swift maps it).
public enum DewMenuRole: Sendable {
  case destructive, cancel
}

/// One item of a `.button`-style SwiftUI `Menu` that `dew ui` lists and picks from without opening it
/// (`DewBackgroundMenus`). SwiftUI builds such a menu's items only as it opens, so the menu is drawn from these
/// (`DewMenuContent`, DewMenuItem+SwiftUI.swift) and the same list goes to `.opensMenu(_:)`: what `dew` lists is
/// what the menu shows.
public struct DewMenuItem {
  public enum Kind {
    case action(@MainActor () -> Void)
    case submenu([DewMenuItem])
    case divider
    /// A titled group: its items are listed in the menu's own, as AppKit draws them.
    case section([DewMenuItem])
  }

  public var title: String
  public var systemImage: String?
  public var image: NSImage?
  public var checked = false
  public var enabled = true
  public var role: DewMenuRole?
  public var kind: Kind

  public static func button(_ title: String, systemImage: String? = nil, image: NSImage? = nil, checked: Bool = false,
                            enabled: Bool = true, role: DewMenuRole? = nil, action: @escaping @MainActor () -> Void) -> DewMenuItem {
    DewMenuItem(title: title, systemImage: systemImage, image: image, checked: checked, enabled: enabled, role: role,
                kind: .action(action))
  }

  public static func menu(_ title: String, systemImage: String? = nil, enabled: Bool = true, _ items: [DewMenuItem]) -> DewMenuItem {
    DewMenuItem(title: title, systemImage: systemImage, enabled: enabled, kind: .submenu(items))
  }

  public static func section(_ title: String, _ items: [DewMenuItem]) -> DewMenuItem {
    DewMenuItem(title: title, kind: .section(items))
  }

  public static var divider: DewMenuItem { DewMenuItem(title: "", kind: .divider) }
}
