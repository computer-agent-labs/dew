import AppKit
import SwiftUI

// SwiftUI's `.opensMenu()` marks over `DewBackgroundMenus` (DewBackgroundMenus.swift): kept apart so the AppKit twin
// shares the menu guard without SwiftUI.

private struct MenuControlProbe: NSViewRepresentable {
  let items: [DewMenuItem]?
  let itemsProvider: (@MainActor () -> [DewMenuItem])?
  func makeNSView(context: Context) -> MenuControlProbeView { MenuControlProbeView() }
  func updateNSView(_ view: MenuControlProbeView, context: Context) {
    view.items = items
    view.itemsProvider = itemsProvider
  }
}

extension View {
  /// Marks a control that opens a native menu when clicked and that SwiftUI draws itself (a `.button`-style `Menu`), so
  /// `dew ui click` refuses it with Dew in the background (`DewBackgroundMenus`). Pop-up buttons need no mark. Prefer
  /// `.opensMenu(_:)`, which lets `dew` list and pick from it.
  public func opensMenu() -> some View {
    background(MenuControlProbe(items: nil, itemsProvider: nil).allowsHitTesting(false))
  }

  /// Marks a control that opens a menu drawn from `items` (`DewMenuContent`), so with Dew in the background `dew ui click`
  /// lists them and `dew ui pick` runs one without the menu opening.
  public func opensMenu(_ items: [DewMenuItem]) -> some View {
    background(MenuControlProbe(items: items, itemsProvider: nil).allowsHitTesting(false))
  }

  /// Lazy variant of `.opensMenu(_:)`: evaluates `items` only when `dew ui click` probes the control in the background,
  /// so closed menus never build icons or query live engine state during SwiftUI body updates.
  public func opensMenu(_ items: @escaping @MainActor () -> [DewMenuItem]) -> some View {
    background(MenuControlProbe(items: nil, itemsProvider: items).allowsHitTesting(false))
  }
}
