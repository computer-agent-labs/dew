import AppKit
import SwiftUI

/// `dew ui click` and `dew ui key` with Dew in the background, and native menus: an open menu has the keyboard
/// (WindowServer's StealKeyFocus) whichever app is in front, Dew active or
/// not, and keeps it until someone picks or dismisses. So a click on a control that opens one is refused before anything
/// is sent, and a menu that opens anyway is closed once it's up and the command fails.
@MainActor
public enum DewBackgroundMenus {
  /// What the refusal exits with (`DewCommands.exitStatuses`).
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

/// Behind a control marked `.opensMenu()`: says where it is, takes no clicks.
final class MenuControlProbeView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    DewBackgroundMenus.mark(self, window != nil)
  }
}

private struct MenuControlProbe: NSViewRepresentable {
  func makeNSView(context: Context) -> MenuControlProbeView { MenuControlProbeView() }
  func updateNSView(_ view: MenuControlProbeView, context: Context) {}
}

extension View {
  /// Marks a control that opens a native menu when clicked and that SwiftUI draws itself (a `.button`-style `Menu`), so
  /// `dew ui click` refuses it with Dew in the background (`DewBackgroundMenus`). Pop-up buttons need no mark.
  public func opensMenu() -> some View {
    background(MenuControlProbe().allowsHitTesting(false))
  }
}
