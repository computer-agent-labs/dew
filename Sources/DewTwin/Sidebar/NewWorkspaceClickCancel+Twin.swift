import AppKit
import DewCore

/// The click outside a new workspace's settings that cancels it (`TwinWorkspaceSettings.closedByClickOutside`) does
/// nothing else, wherever it lands (Sidebar/Rows/NewWorkspaceClickCancel.swift's, under today's name: `main.swift`'s
/// `DewApplication.sendEvent` calls `drops`). Its press, and the drags and release after it, are dropped before any window
/// or page gets them. A click that only closes the settings goes through.
///
/// A transient popover closes on a press outside it and AppKit still delivers that press, so the title views' `closedAt`
/// guard stops a press on the title or ⋯ from opening the settings again. AppKit closes it only once the press is
/// dispatched (its event monitor runs in `NSApplication.sendEvent`), so a press in the workspace's own browser window
/// gets here first: the workspace is cancelled here, before AppKit's close, and the press is dropped. A press in another
/// window still cancels it (AppKit's close, `TwinWorkspaceSettingsPresenter.popoverWillClose`) but goes through there.
///
/// Not a press on the settings' own toggle (the row's ⋯, the column's title and ⋯, marked with `markToggle`): that one
/// goes through, AppKit's close cancels the workspace, and the title view's `closedAt` keeps its release from opening the
/// previous workspace's settings.
@MainActor
enum NewWorkspaceClickCancel {
  private static let presses: [NSEvent.EventType: (drag: NSEvent.EventType, up: NSEvent.EventType)] = [
    .leftMouseDown: (.leftMouseDragged, .leftMouseUp), .rightMouseDown: (.rightMouseDragged, .rightMouseUp),
    .otherMouseDown: (.otherMouseDragged, .otherMouseUp),
  ]
  /// A dropped press's drags and release: dropped too, up to the release.
  private static var dropping: (drag: NSEvent.EventType, up: NSEvent.EventType)?

  /// True: the event goes no further.
  static func drops(_ event: NSEvent) -> Bool {
    guard let press = presses[event.type] else {
      guard let dropping, event.type == dropping.drag || event.type == dropping.up else { return false }
      if event.type == dropping.up { self.dropping = nil }
      return true
    }
    dropping = nil
    guard cancelsHere(event) else { return false }
    dropping = press
    return true
  }

  /// A press in a browser window while its new workspace's settings are open and would cancel it: cancelled now.
  private static func cancelsHere(_ event: NSEvent) -> Bool {
    guard !onSettingsToggle(event), let app = (event.window?.windowController as? MainWindowController)?.app,
          app.layout.showingLeftPanelPopover,
          let workspace = app.currentWorkspace, TwinWorkspaceSettings.cancelsOnClickOutside(workspace) else { return false }
    return TwinWorkspaceSettings.closedByClickOutside(workspace, app: app)
  }

  // MARK: The settings' own toggle

  private static let toggles = NSHashTable<NSView>.weakObjects()

  /// The press is on a toggle shown in its window (today's `SettingsToggleArea`, there only while its control is: a
  /// hidden ⋯ isn't one).
  private static func onSettingsToggle(_ event: NSEvent) -> Bool {
    toggles.allObjects.contains {
      $0.window === event.window && !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: nil).contains(event.locationInWindow)
    }
  }

  /// Where a press toggles the workspace's settings (the row's ⋯, the column's title and ⋯): today's
  /// `SettingsToggleArea`, laid behind them. Held weakly; a view out of a window never matches.
  static func markToggle(_ view: NSView) { toggles.add(view) }
}
