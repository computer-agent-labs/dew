import AppKit

/// Who holds a window unmovable while the pointer is over their controls in its title-bar strip (the top bar's, the
/// sidebar strip's): there the window server would drag the window from a press instead of the control taking it. Each
/// holder lets go of its own hold, and the window is movable again only once none holds it: one bar's exit can't free
/// the window under the other's controls (the pointer going up from the title row into the strip, whose exit and entry
/// come in either order). The system zoom button's hover makes it movable on its own (`TrafficLights`), as before.
@MainActor
enum WindowMoveHold {
  private static var holders: [ObjectIdentifier: Set<ObjectIdentifier>] = [:]

  static func hold(_ window: NSWindow, by owner: AnyObject) {
    holders[ObjectIdentifier(window), default: []].insert(ObjectIdentifier(owner))
    if window.isMovable { window.isMovable = false }
  }

  static func release(_ window: NSWindow, by owner: AnyObject) {
    let key = ObjectIdentifier(window)
    holders[key]?.remove(ObjectIdentifier(owner))
    guard holders[key]?.isEmpty ?? true else { return }
    holders[key] = nil
    if !window.isMovable { window.isMovable = true }
  }
}
