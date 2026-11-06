import AppKit
import SwiftUI

/// `dew ui click` and `dew ui key` with Dew in the background, and native menus: an open menu has the keyboard
/// (WindowServer's StealKeyFocus) whichever app is in front, Dew active or
/// not, and keeps it until someone picks or dismisses. So a click on a control that opens one answers with the menu's
/// items instead (`items(at:in:)`, picked with `dew ui pick`), or is refused before anything is sent when they can't be
/// read, and a menu that opens anyway is closed once it's up and the command fails.
@MainActor
public enum DewBackgroundMenus {
  /// What the refusal exits with (`DewCommands.exitStatuses`): a menu that can't be read, or one that was closed.
  public static let exitCode: Int32 = 17

  /// Whether a click at `point` (window coordinates) opens a menu: the window's hit test lands in a pop-up or pull-down
  /// button (a `Picker`, a `.borderlessButton` `Menu`), a combo box or anything in one, or on a control marked
  /// `.opensMenu()` (a `.button`-style `Menu`, which SwiftUI draws itself: its hit test is SwiftUI's own container).
  public static func opensMenu(at point: NSPoint, in window: NSWindow) -> Bool {
    let root = window.contentView.flatMap { $0.superview ?? $0 }
    return opensMenu(root?.hitTest(point)) || markers.contains { marker in
      guard let view = marker.view, view.window === window, !view.isHiddenOrHasHiddenAncestor else { return false }
      return visibleFrame(of: view).contains(point)
    }
  }

  /// Whether a click on `view` (a window's hit test) opens a menu: a pop-up or pull-down button, a combo box, or
  /// anything inside one.
  public static func opensMenu(_ view: NSView?) -> Bool {
    var view = view
    while let current = view {
      if current is NSPopUpButton || current is NSComboBox { return true }
      view = current.superview
    }
    return false
  }

  /// The items of the menu a click at `point` (window coordinates) opens, read without opening it: a pop-up button's, or
  /// the list a control marked `.opensMenu(_:)` was given, when it's what the click reaches. Nil when there's none, or it
  /// can't be listed (a combo box, a control marked `.opensMenu()` alone, a SwiftUI menu that came back empty, a marked
  /// control something is over), which a click with Dew in the background refuses.
  public static func items(at point: NSPoint, in window: NSWindow) -> [DewMenuEntry]? {
    let found = readItems(at: point, in: window)
    return found?.isEmpty == false ? found : nil
  }

  static func readItems(at point: NSPoint, in window: NSWindow) -> [DewMenuEntry]? {
    let root = window.contentView.flatMap { $0.superview ?? $0 }
    let hit = root?.hitTest(point)
    var view = hit
    while let current = view {
      if let popUp = current as? NSPopUpButton { return DewMenuEntry.entries(of: popUp) }
      if current is NSComboBox { return nil }
      view = current.superview
    }
    return markOnTop(at: point, in: window, hit: hit)?.items.map { DewMenuEntry.entries($0) }
  }

  /// The marked control at `point` when it's what a click there reaches. SwiftUI draws it inside its hosting view, so
  /// the window's hit test lands in that hosting view (on the view itself or a container of SwiftUI's), never on the
  /// mark: it counts only when the hit is in the mark's own hosting view and isn't another AppKit control. A layer over
  /// it in a hosting view of its own (Dew's modals, `CommandModalHostingView`) takes the hit, so a control under Settings
  /// isn't listed. Something SwiftUI draws over it in the same hosting view can't be told apart.
  static func markOnTop(at point: NSPoint, in window: NSWindow, hit: NSView?) -> MenuControlProbeView? {
    guard let hit, !(hit is NSControl), let hitHost = hostingView(holding: hit) else { return nil }
    return markers.lazy.compactMap { $0.view as? MenuControlProbeView }.first { probe in
      probe.window === window && !probe.isHiddenOrHasHiddenAncestor && visibleFrame(of: probe).contains(point)
        && probe.superview.flatMap(hostingView(holding:)) === hitHost
    }
  }

  /// The nearest SwiftUI hosting view holding `view`, itself included (`NSHostingView` is generic, and subclassed).
  static func hostingView(holding view: NSView) -> NSView? {
    var current: NSView? = view
    while let candidate = current {
      var type: AnyClass? = Swift.type(of: candidate)
      while let cls = type {
        if String(describing: cls).hasPrefix("NSHostingView<") { return candidate }
        type = class_getSuperclass(cls)
      }
      current = candidate.superview
    }
    return nil
  }

  /// The part of `view` its scroll views show, in window coordinates.
  static func visibleFrame(of view: NSView) -> NSRect {
    var rect = view.convert(view.bounds, to: nil)
    var scroll = view.enclosingScrollView
    while let clip = scroll?.contentView {
      rect = rect.intersection(clip.convert(clip.bounds, to: nil))
      scroll = scroll?.enclosingScrollView
    }
    return rect
  }

  final class Weak { weak var view: NSView?; init(_ view: NSView) { self.view = view } }
  /// Controls marked `.opensMenu()` that are in a window now.
  static var markers: [Weak] = []

  static func mark(_ view: NSView, _ on: Bool) {
    markers.removeAll { $0.view == nil || $0.view === view }
    if on { markers.append(Weak(view)) }
  }

  /// Whether `menu` is the menu bar or one of its menus: a ⌘-key's item, which opens nothing.
  public static func isInMenuBar(_ menu: NSMenu, mainMenu: NSMenu?) -> Bool {
    guard let mainMenu else { return false }
    var menu: NSMenu? = menu
    while let current = menu {
      if current === mainMenu { return true }
      menu = current.supermenu
    }
    return false
  }

  /// Whether a menu that began tracking while `dew ui` acts is closed: not when the person pressed or released in Dew
  /// within `DewNativeLists.personWithin` (their own right-click on its window), as the page list guard decides. A
  /// button held down doesn't count: that's the whole Mac's mouse, maybe a drag in the app they're using, and leaving
  /// the menu open would keep their keyboard. Dew's own click is the current event, so that isn't looked at either.
  public static func closes(personInputAt: TimeInterval?, now: TimeInterval) -> Bool {
    DewNativeLists.closes(pressedMouseButtons: 0, personInputAt: personInputAt, currentEvent: nil, now: now)
  }

  /// The error: `closed`, a menu opened and was closed; otherwise nothing was sent.
  public static func refusal(closed: Bool) -> String {
    let what = closed ? "that opened a menu, which takes the person's keyboard from the app they're using while Dew is in the background, so Dew closed it"
                      : "that opens a menu, which would take the person's keyboard from the app they're using while Dew is in the background, so nothing was clicked"
    return "\(what): run what it leads to with dew run or dew press (dew commands lists them), or ask the person in your chat"
  }
}

/// Behind a control marked `.opensMenu()`: says where it is and what its menu has, takes no clicks.
final class MenuControlProbeView: NSView {
  /// The menu's items, when the mark has them (`.opensMenu(_:)`).
  var items: [DewMenuItem]?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    DewBackgroundMenus.mark(self, window != nil)
  }
}

private struct MenuControlProbe: NSViewRepresentable {
  let items: [DewMenuItem]?
  func makeNSView(context: Context) -> MenuControlProbeView { MenuControlProbeView() }
  func updateNSView(_ view: MenuControlProbeView, context: Context) { view.items = items }
}

extension View {
  /// Marks a control that opens a native menu when clicked and that SwiftUI draws itself (a `.button`-style `Menu`), so
  /// `dew ui click` refuses it with Dew in the background (`DewBackgroundMenus`). Pop-up buttons need no mark. Prefer
  /// `.opensMenu(_:)`, which lets `dew` list and pick from it.
  public func opensMenu() -> some View {
    background(MenuControlProbe(items: nil).allowsHitTesting(false))
  }

  /// Marks a control that opens a menu drawn from `items` (`DewMenuContent`), so with Dew in the background `dew ui click`
  /// lists them and `dew ui pick` runs one without the menu opening.
  public func opensMenu(_ items: [DewMenuItem]) -> some View {
    background(MenuControlProbe(items: items).allowsHitTesting(false))
  }
}
