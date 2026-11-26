import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of TopBarChromeViews (TopBarChromeViews.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

/// Background of a top-bar segment:
/// dragging it moves the window, a double-click always zooms (ignores the system "double-click to minimize"
/// setting), a single click makes the window first responder (unfocuses the page), and a
/// right-click shows "Always show top bar". Also reports pointer hover over the whole segment.
struct TopBarWindowChrome: NSViewRepresentable {
  var onHover: @MainActor (Bool) -> Void
  var alwaysShowTopBar: Bool
  /// nil: no right-click menu (mini-window headers).
  var setAlwaysShowTopBar: (@MainActor (Bool) -> Void)?
  /// Its accessibility identifier: what a test or runner outside the app finds the strip by, to drag the window.
  var identifier = "topbar.dragStrip"
  /// The right-click menu's "Customize Buttons…" ("Your buttons": the bar's empty space and the sidebar's row too).
  var customizeButtons: (@MainActor () -> Void)?

  func makeNSView(context: Context) -> TopBarChromeNSView { TopBarChromeNSView() }

  func updateNSView(_ view: TopBarChromeNSView, context: Context) {
    if view.accessibilityIdentifier() != identifier { view.setAccessibilityIdentifier(identifier) }
    view.onHover = onHover
    view.alwaysShowTopBar = alwaysShowTopBar
    view.setAlwaysShowTopBar = setAlwaysShowTopBar
    view.customizeButtons = customizeButtons
  }
}

/// Click / long-press / hover surface laid over a back or forward button (an
/// `NSClickGestureRecognizer` + a 0.5 s `NSPressGestureRecognizer`): a click navigates, holding 0.5 s opens the
/// history menu (the release is then swallowed).
struct TopBarHistoryButtonSurface: NSViewRepresentable {
  var onHover: @MainActor (Bool) -> Void
  var onClick: @MainActor () -> Void
  var onLongPress: @MainActor (NSView, NSEvent) -> Void
  /// The pointing hand over it.
  var pointer = false
  /// The button is held down (true) or let go (its press animation).
  var onPress: (@MainActor (Bool) -> Void)?

  func makeNSView(context: Context) -> TopBarHistoryButtonNSView { TopBarHistoryButtonNSView() }

  func updateNSView(_ view: TopBarHistoryButtonNSView, context: Context) {
    view.onHover = onHover
    view.onClick = onClick
    view.onLongPress = onLongPress
    view.pointer = pointer
    view.onPress = onPress
  }

  static func dismantleNSView(_ view: TopBarHistoryButtonNSView, coordinator: ()) {
    view.cancelPress()
  }
}

/// A page's title as its handle (`PageAddressHandleNSView`): a click edits the link, a drag carries the page.
struct PageAddressHandle: NSViewRepresentable {
  /// Where a press is on the title (x, in the handle): a drag from there carries the page, from beside it the window.
  var pageSpan: ClosedRange<CGFloat>
  /// The title's hover (its tooltip and look), which the SwiftUI under it no longer sees.
  var onHover: @MainActor (Bool) -> Void
  var onClick: @MainActor () -> Void
  var onDrag: @MainActor () -> Bool
  /// Held down (true) or let go (the title's press look).
  var onPress: @MainActor (Bool) -> Void
  /// A first click into an inactive window is its (`PageAddressHandleNSView.acceptsFirstClick`).
  var acceptsFirstClick = false
  /// How far a press goes before it's a drag (`PageAddressHandleNSView.dragSlop`).
  var slop = PageAddressHandleNSView.slop

  func makeNSView(context: Context) -> PageAddressHandleNSView { PageAddressHandleNSView() }

  func updateNSView(_ view: PageAddressHandleNSView, context: Context) {
    view.pageSpan = pageSpan
    view.onHover = onHover
    view.onClick = onClick
    view.onDrag = onDrag
    view.onPress = onPress
    view.acceptsFirstClick = acceptsFirstClick
    view.dragSlop = slop
    view.pointer = true
    if view.accessibilityIdentifier() != "topbar.pageHandle" { view.setAccessibilityIdentifier("topbar.pageHandle") }
  }
}
