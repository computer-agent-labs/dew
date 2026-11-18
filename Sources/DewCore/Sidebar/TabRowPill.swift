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
public struct TabRowPill: Equatable, Sendable {
  public enum Fill: Equatable, Sendable {
    case none, tint, hover, grey
  }

  public var fill: Fill
  public var isEmbossed: Bool
}

extension TabRowPill {
  /// `sideShown` (the split screen shows the side page) is only read for the side page, so other rows don't depend on
  /// the split screen's state.
  public init(isActive: Bool, isPrimary: Bool, isSecondary: Bool, inCurrentWorkspace: Bool, appletOpen: Bool,
              sideShown: @autoclosure () -> Bool, hovered: Bool, isDragPlaceholder: Bool) {
    let inPane = (isPrimary && !appletOpen) || isSecondary
    if inCurrentWorkspace {
      if isActive || isDragPlaceholder || hovered {
        fill = !isActive && hovered ? .hover : .tint
      } else {
        fill = inPane ? .grey : .none
      }
    } else {
      fill = hovered ? .tint : isActive ? .grey : .none
    }
    isEmbossed = !isDragPlaceholder
      && (isActive || inCurrentWorkspace && (hovered || (isPrimary && !appletOpen) || (isSecondary && sideShown())))
  }

  /// `tab`'s pill. An applet open over the current workspace's main page: `appletOpen`, the window's own (more windows),
  /// else read from the tab's library.
  @MainActor
  public init(tab: BrowserTab, currentWorkspace: Workspace?, appletOpen: Bool? = nil, sideShown: @autoclosure () -> Bool,
              hovered: Bool, isDragPlaceholder: Bool) {
    self.init(tab: tab, inCurrentWorkspace: tab.workspace === currentWorkspace, appletOpen: appletOpen,
              sideShown: sideShown(), hovered: hovered, isDragPlaceholder: isDragPlaceholder)
  }

  /// `tab`'s pill, its workspace being the window's current one or not (`inCurrent`).
  @MainActor
  public init(tab: BrowserTab, inCurrentWorkspace inCurrent: Bool, appletOpen: Bool? = nil,
              sideShown: @autoclosure () -> Bool, hovered: Bool, isDragPlaceholder: Bool) {
    let applet = inCurrent && (appletOpen ?? (tab.workspace?.library?.activeApplet != nil))
    self.init(isActive: tab.isActiveInTabList(appletOpen: applet), isPrimary: tab.isPrimary, isSecondary: tab.isSecondary,
              inCurrentWorkspace: inCurrent, appletOpen: applet,
              sideShown: sideShown(), hovered: hovered, isDragPlaceholder: isDragPlaceholder)
  }
}
