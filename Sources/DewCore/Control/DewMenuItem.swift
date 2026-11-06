import AppKit
import SwiftUI

/// One item of a `.button`-style SwiftUI `Menu` that `dew ui` lists and picks from without opening it
/// (`DewBackgroundMenus`). SwiftUI builds such a menu's items only as it opens, so the menu is drawn from these
/// (`DewMenuContent`) and the same list goes to `.opensMenu(_:)`: what `dew` lists is what the menu shows.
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
  public var role: ButtonRole?
  public var kind: Kind

  public static func button(_ title: String, systemImage: String? = nil, image: NSImage? = nil, checked: Bool = false,
                            enabled: Bool = true, role: ButtonRole? = nil, action: @escaping @MainActor () -> Void) -> DewMenuItem {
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

/// A menu's items from `DewMenuItem`s: `Menu { DewMenuContent(items) } label: { … }.opensMenu(items)`.
public struct DewMenuContent: View {
  let items: [DewMenuItem]

  public init(_ items: [DewMenuItem]) { self.items = items }

  public var body: some View {
    ForEach(items.indices, id: \.self) { index in row(items[index]) }
  }

  @ViewBuilder
  private func row(_ item: DewMenuItem) -> some View {
    switch item.kind {
    case .action(let action):
      Button(role: item.role, action: action) { label(item) }.disabled(!item.enabled)
    case .submenu(let children):
      Menu { DewMenuContent(children) } label: { label(item) }.disabled(!item.enabled)
    case .divider:
      Divider()
    case .section(let children):
      Section(item.title) { DewMenuContent(children) }
    }
  }

  @ViewBuilder
  private func label(_ item: DewMenuItem) -> some View {
    if item.checked {
      Label(item.title, systemImage: "checkmark")
    } else if let image = item.image {
      Image(nsImage: image)
      Text(item.title)
    } else if let symbol = item.systemImage {
      Label(item.title, systemImage: symbol)
    } else {
      Text(item.title)
    }
  }
}
