import AppKit
import DewCore
import SwiftUI

/// The click outside a new workspace's settings that cancels it (`WorkspaceSettingsPopover.closedByClickOutside`) does
/// nothing else, wherever it lands: the previous workspace's page, the sidebar, the toolbar. Its press, and the drags
/// and release after it, are dropped before any window or page gets them (`DewApplication.sendEvent`). A click that
/// only closes the settings goes through.
///
/// A transient popover closes on a press outside it and AppKit still delivers that press, so the title views' `closedAt`
/// guard stops a press on the title or ⋯ from opening the settings again. AppKit closes it only once the press is
/// dispatched (its event monitor runs in `NSApplication.sendEvent`), so a press in the workspace's own browser window
/// gets here first: the workspace is cancelled here, before AppKit's close, and the press is dropped. A press in another
/// window still cancels it (AppKit's close, the popover binding's setter) but goes through there.
///
/// Not a press on the settings' own toggle (the row's ⋯, the column's title and ⋯, `SettingsToggleArea`): that one goes
/// through, AppKit's close cancels the workspace, and the title view's `closedAt` keeps its release from opening the
/// previous workspace's settings. Dropped there, the next click in the sidebar did nothing (E2E, 2026-11-15: the "+"
/// opened only on a second click; not so with the press let through).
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
          let workspace = app.currentWorkspace, WorkspaceSettingsPopover.cancelsOnClickOutside(workspace) else { return false }
    return WorkspaceSettingsPopover.closedByClickOutside(workspace, app: app)
  }

  // MARK: The settings' own toggle

  private static let toggles = NSHashTable<NSView>.weakObjects()

  private static func onSettingsToggle(_ event: NSEvent) -> Bool {
    toggles.allObjects.contains { $0.window === event.window && $0.convert($0.bounds, to: nil).contains(event.locationInWindow) }
  }

  /// Where a press toggles the workspace's settings (laid behind the row's ⋯, the column's title and ⋯).
  struct SettingsToggleArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { AreaView() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class AreaView: NSView {
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { NewWorkspaceClickCancel.toggles.add(self) } else { NewWorkspaceClickCancel.toggles.remove(self) }
      }
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
  }
}
