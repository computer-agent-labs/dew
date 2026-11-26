import AppKit
import SwiftUI

// SwiftUI's `.opensMenu()` marks over `DewBackgroundMenus` (DewBackgroundMenus.swift): kept apart so the AppKit twin
// shares the menu guard without SwiftUI.

private struct MenuControlProbe: NSViewRepresentable {
  let items: [DewMenuItem]?
  let itemsProvider: (@MainActor () -> [DewMenuItem])?
  var onProbeView: (@MainActor (NSView) -> Void)? = nil
  func makeNSView(context: Context) -> MenuControlProbeView {
    let view = MenuControlProbeView()
    onProbeView?(view)
    return view
  }
  func updateNSView(_ view: MenuControlProbeView, context: Context) {
    view.items = items
    view.itemsProvider = itemsProvider
    onProbeView?(view)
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

  fileprivate func opensMenu(_ items: @escaping @MainActor () -> [DewMenuItem],
                             onProbeView: @escaping @MainActor (NSView) -> Void) -> some View {
    background(MenuControlProbe(items: nil, itemsProvider: items, onProbeView: onProbeView).allowsHitTesting(false))
  }
}

/// A SwiftUI button that builds and pops up a fresh native `NSMenu` from `items()` on every click, and exposes the same
/// lazy closure to `DewBackgroundMenus` via `.opensMenu(_:)`. Unlike SwiftUI's `Menu`, it performs zero work while
/// closed and never serves cached items on subsequent opens.
public struct DewLazyMenuButton<Label: View>: View {
  @MainActor
  private final class AnchorBox { weak var view: NSView? }

  private let items: @MainActor () -> [DewMenuItem]
  private let label: () -> Label
  @State private var anchor = AnchorBox()

  public init(items: @escaping @MainActor () -> [DewMenuItem], @ViewBuilder label: @escaping () -> Label) {
    self.items = items
    self.label = label
  }

  public var body: some View {
    Button {
      guard let view = anchor.view, view.window != nil else { return }
      let y = view.isFlipped ? view.bounds.maxY + 2 : view.bounds.minY - 2
      DewMenuItem.nsMenu(items()).popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: view)
    } label: {
      label()
    }
    .opensMenu(items) { anchor.view = $0 }
  }
}
