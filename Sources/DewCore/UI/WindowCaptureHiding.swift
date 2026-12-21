import AppKit

/// Windows kept out of other apps' screen captures (`NSWindow.sharingType` `.none`) while a view in them shows something
/// secret: a recovery code, or the field it's typed in. Such a view is a holder, and says whether it wants its window
/// hidden (`update(_:wants:)`) whenever that or its place changes: in or out of a window, hidden or shown (itself or by an
/// ancestor), removed. A window is out of captures while at least one holder in it wants it and is on screen in it, and
/// has the sharing it had before the first holder again once none does. macOS's window screenshot (⇧⌘4 Space, ⇧⌘5's
/// window mode) can't take a window out of captures: it takes what's behind it.
///
/// One record per window, whatever its holders, so the window comes back as soon as the last one goes: a holder kept in
/// a hidden card (a side page's card hides with its page in it) no longer keeps it out, and a second holder can't save
/// the first one's `.none` as the window's own sharing and put it back after both are gone.
@MainActor
public enum WindowCaptureHiding {
  private final class Record {
    weak var window: NSWindow?
    let sharing: NSWindow.SharingType
    var holders: [ObjectIdentifier: WeakView] = [:]
    init(window: NSWindow) {
      self.window = window
      sharing = window.sharingType
    }
  }

  private struct WeakView { weak var view: NSView? }

  /// An automated run (E2E, UI scenarios, perf) keeps its windows in captures, for its own screenshots, unless a test that
  /// checks this turns it on.
  public static var inAutomatedRuns = false

  private static var records: [ObjectIdentifier: Record] = [:]
  /// The window each holder keeps out of captures now.
  private static var held: [ObjectIdentifier: ObjectIdentifier] = [:]

  /// `holder` wants its window out of captures (`wants`), or not. It's kept out only while `holder` is in it and on
  /// screen there (not hidden, nor any ancestor of it); call again when either changes.
  public static func update(_ holder: NSView, wants: Bool) {
    let id = ObjectIdentifier(holder)
    let target = wants && !holder.isHiddenOrHasHiddenAncestor ? holder.window : nil
    let targetID = target.map(ObjectIdentifier.init)
    if let current = held[id], current != targetID { release(id, from: current) }
    guard let target, let targetID else { return }
    // A record whose window is gone (closed and freed with a holder still in it) is stale, even under a new window at the
    // same address: putting its sharing back would reach no window and leave the new one out of captures.
    let record: Record
    if let existing = records[targetID], existing.window === target {
      record = existing
    } else {
      record = Record(window: target)
      records[targetID] = record
    }
    record.holders[id] = WeakView(view: holder)
    held[id] = targetID
    record.holders = record.holders.filter { $0.value.view != nil }
    if target.sharingType != .none { target.sharingType = .none }
  }

  private static func release(_ holder: ObjectIdentifier, from windowID: ObjectIdentifier) {
    held[holder] = nil
    guard let record = records[windowID] else { return }
    record.holders[holder] = nil
    record.holders = record.holders.filter { $0.value.view != nil }
    guard record.holders.isEmpty else { return }
    records[windowID] = nil
    record.window?.sharingType = record.sharing
  }
}
