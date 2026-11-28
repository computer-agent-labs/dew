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
  /// A second line under the title (Dew's own list, `TwinDewMenuList`): why a row is off, a project's folder. Native
  /// menus leave it out.
  public var subtitle: String? = nil
  public var systemImage: String?
  public var image: NSImage?
  public var checked = false
  public var enabled = true
  public var role: DewMenuRole?
  public var kind: Kind
  /// What the row stands for, apart from its words (a model's or a project's id): an open list whose rows keep their
  /// words but stand for other things is made again. Native menus leave it out.
  public var identity: String? = nil

  public static func button(_ title: String, subtitle: String? = nil, systemImage: String? = nil, image: NSImage? = nil, checked: Bool = false,
                            enabled: Bool = true, role: DewMenuRole? = nil, identity: String? = nil,
                            action: @escaping @MainActor () -> Void) -> DewMenuItem {
    DewMenuItem(title: title, subtitle: subtitle, systemImage: systemImage, image: image, checked: checked, enabled: enabled, role: role,
                kind: .action(action), identity: identity)
  }

  /// What an open list of `items` shows and does: each row's identity, words, mark and state, its children's too; an
  /// open list is made again only when this changes (`TwinT3MenuLabel`).
  public static func signature(_ items: [DewMenuItem]) -> String {
    items.map { item in
      var out = "\(item.identity ?? "")|\(item.title)|\(item.subtitle ?? "")|\(item.checked)|\(item.enabled)"
      switch item.kind {
      case .submenu(let children), .section(let children): out += "[" + signature(children) + "]"
      case .divider: out += "-"
      case .action: break
      }
      return out
    }.joined(separator: ";")
  }

  public static func menu(_ title: String, systemImage: String? = nil, enabled: Bool = true, _ items: [DewMenuItem]) -> DewMenuItem {
    DewMenuItem(title: title, systemImage: systemImage, enabled: enabled, kind: .submenu(items))
  }

  public static func section(_ title: String, _ items: [DewMenuItem]) -> DewMenuItem {
    DewMenuItem(title: title, kind: .section(items))
  }

  public static var divider: DewMenuItem { DewMenuItem(title: "", kind: .divider) }

  /// Builds a native `NSMenu` from `DewMenuItem`s (matching `DewMenuContent` and AppKit's `TwinMenus`), used by
  /// on-demand menu buttons so items are constructed fresh on every click with zero work while closed.
  @MainActor
  public static func nsMenu(_ items: [DewMenuItem]) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    append(items, to: menu)
    return menu
  }

  @MainActor
  private static func append(_ items: [DewMenuItem], to menu: NSMenu) {
    for item in items {
      switch item.kind {
      case .divider:
        menu.addItem(.separator())
      case .section(let children):
        if !item.title.isEmpty { menu.addItem(NSMenuItem.sectionHeader(title: item.title)) }
        append(children, to: menu)
      case .submenu(let children):
        let entry = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
        entry.image = item.image ?? item.systemImage.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        entry.isEnabled = item.enabled
        entry.submenu = nsMenu(children)
        menu.addItem(entry)
      case .action(let perform):
        let target = DewMenuItemActionTarget(perform)
        let entry = NSMenuItem(title: item.title, action: #selector(DewMenuItemActionTarget.run), keyEquivalent: "")
        entry.target = target
        entry.representedObject = target
        entry.image = item.image ?? item.systemImage.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        entry.state = item.checked ? .on : .off
        entry.isEnabled = item.enabled
        if item.role == .destructive {
          entry.attributedTitle = NSAttributedString(string: item.title, attributes: [.foregroundColor: NSColor.systemRed])
        }
        menu.addItem(entry)
      }
    }
  }
}

@MainActor
private final class DewMenuItemActionTarget: NSObject {
  let perform: @MainActor () -> Void
  init(_ perform: @escaping @MainActor () -> Void) { self.perform = perform }
  @objc func run() { perform() }
}
