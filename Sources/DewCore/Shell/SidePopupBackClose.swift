import Foundation

/// A docked extension popup going after its ‹ Back (`ExtensionsSystem.closePopup(returnToManager:)`, both apps): the
/// popup's own slot shows the Extensions list over the popup, which stays in the window at opacity 0 with its page, and
/// the page closes only after a commit of the window already holds that list; then the panel's kind becomes Extensions.
///
/// Why: when a page's view leaves its window, Chromium commits the window's Core Animation on the spot, on the main
/// thread, with whatever the window holds at that instant. Taken out mid-update (before the list was in), the page left
/// a committed frame with the popup's header over an empty card, on screen whenever the window's own commit with the
/// list came late.
///
/// This decides when; the caller closes the page and changes the kind. Each step happens once.
@MainActor
public final class SidePopupBackClose {
  public enum Step: Equatable {
    /// Not yet: the list isn't in a commit yet (or it's over).
    case wait
    /// Close the page now, then make the panel's kind Extensions.
    case closeAndShowManager
  }

  /// Not yet closed or let go.
  public private(set) var isPending = true
  /// The list has joined the popup's slot: the window's next commit holds it.
  public private(set) var listJoined = false

  public init() {}

  /// The list is in the popup's slot (in this update, before the window's commit).
  public func noteListJoined() {
    guard isPending else { return }
    listJoined = true
  }

  /// Right after a commit of the window: what to do now.
  public func committed() -> Step {
    guard isPending, listJoined else { return .wait }
    isPending = false
    return .closeAndShowManager
  }

  /// The cap: close all the same, list or not.
  public func capReached() -> Step {
    guard isPending else { return .wait }
    isPending = false
    return .closeAndShowManager
  }

  /// Ended another way (another popup docked, the extension gone): true when the page is still to close.
  public func cancel() -> Bool {
    guard isPending else { return false }
    isPending = false
    return true
  }
}
