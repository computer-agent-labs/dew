import Foundation

/// What a page row's pill shows and whether it's embossed like an applet
/// tile, worked out in one place.
/// - In the current workspace: the active page (and the drag placeholder) in the section's tint, a hovered page in the
///   hover fill (two thirds of the tint), the other page in a pane (the main page unless an applet is shown over it, or
///   the side page) in grey.
/// - In another workspace's list: a hovered page in the tint, its active page in grey.
/// - Embossed: the active page, and in the current workspace a hovered page (lifted under the pointer)
///   and the other page on screen: the main page, or the side page while the split screen shows it (with the split
///   screen closed it keeps its grey, flat). Never the drag placeholder.
/// - The Agents hub: only the page with the keyboard is lit, the chat or the side page; the other pane's page is plain,
///   neither grey nor embossed.
///   With the split screen closed, the chat.
public struct TabRowPill: Equatable, Sendable {
  public enum Fill: Equatable, Sendable {
    case none, tint, hover, grey
  }

  public var fill: Fill
  public var isEmbossed: Bool
}

extension TabRowPill {
  /// `inCurrentWorkspace`, `appletOpen` and `sideShown` are evaluated lazily so ordinary inactive, unhovered rows don't
  /// depend on workspace-switch, applet or split-screen state.
  public init(isActive: Bool, isPrimary: Bool, isSecondary: Bool, inCurrentWorkspace: @autoclosure () -> Bool,
              appletOpen: @autoclosure () -> Bool, sideShown: @autoclosure () -> Bool, hovered: Bool,
              isDragPlaceholder: Bool, agentsHub: @autoclosure () -> Bool = false) {
    if !isActive && !isPrimary && !isSecondary && !hovered && !isDragPlaceholder {
      fill = .none
      isEmbossed = false
      return
    }
    let inCurrent = inCurrentWorkspace()
    let applet = isPrimary && appletOpen()
    let inPane = (isPrimary && !applet) || isSecondary
    var isActive = isActive
    if inCurrent && inPane && agentsHub() {
      // With the split screen closed only the chat is on screen: its row is the lit one, whichever pane last had the
      // keyboard (⌘→ leaves it on the side pane).
      if !sideShown() { isActive = isPrimary && !applet }
      if !isActive && !hovered && !isDragPlaceholder {
        fill = .none
        isEmbossed = false
        return
      }
    }
    if inCurrent {
      if isActive || isDragPlaceholder || hovered {
        fill = !isActive && hovered ? .hover : .tint
      } else {
        fill = inPane ? .grey : .none
      }
    } else {
      fill = hovered ? .tint : isActive ? .grey : .none
    }
    isEmbossed = !isDragPlaceholder
      && (isActive || inCurrent && (hovered || (isPrimary && !applet) || (isSecondary && sideShown())))
  }

  /// `tab`'s pill. An applet open over the current workspace's main page: `appletOpen`, the window's own (more windows),
  /// else read from the tab's library.
  @MainActor
  public init(tab: BrowserTab, currentWorkspace: @autoclosure () -> Workspace?, appletOpen: @autoclosure () -> Bool? = nil,
              sideShown: @autoclosure () -> Bool, hovered: Bool, isDragPlaceholder: Bool) {
    self.init(tab: tab, inCurrentWorkspace: tab.workspace === currentWorkspace(), appletOpen: appletOpen(),
              sideShown: sideShown(), hovered: hovered, isDragPlaceholder: isDragPlaceholder)
  }

  /// `tab`'s pill, its workspace being the window's current one or not (`inCurrent`).
  /// Checks `tab.isPrimary`/`tab.isSecondary` first so inactive rows never observe `focusedOn`, `activeApplet` or `sideShown`.
  @MainActor
  public init(tab: BrowserTab, inCurrentWorkspace inCurrent: @autoclosure () -> Bool,
              appletOpen: @autoclosure () -> Bool? = nil, sideShown: @autoclosure () -> Bool,
              hovered: Bool, isDragPlaceholder: Bool) {
    let primary = tab.isPrimary
    let secondary = tab.isSecondary
    if !primary && !secondary {
      self.init(isActive: false, isPrimary: false, isSecondary: false, inCurrentWorkspace: inCurrent(),
                appletOpen: false, sideShown: sideShown(), hovered: hovered, isDragPlaceholder: isDragPlaceholder)
      return
    }
    let current = inCurrent()
    let applet = primary && current && (appletOpen() ?? (tab.workspace?.library?.activeApplet != nil))
    let active: Bool
    if tab.workspace?.liveState.focusedOn == .secondary {
      // A main page with a side page attached is one row for both (`Workspace.attachedSide`): active while either is,
      // so the side page in front keeps the row's pill as it is, never the other pane's grey.
      active = secondary || primary && !tab.displayInSideView && tab.workspace?.isAgents == false
        && tab.workspace?.secondaryTab.map { $0.attachedToID == tab.id && !$0.liveState.pendingDeletion } == true
    } else {
      active = !applet && primary
    }
    self.init(isActive: active, isPrimary: primary, isSecondary: secondary, inCurrentWorkspace: current,
              appletOpen: applet, sideShown: sideShown(), hovered: hovered, isDragPlaceholder: isDragPlaceholder,
              agentsHub: tab.workspace?.isAgents == true)
  }
}
