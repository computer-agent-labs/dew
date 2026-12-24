import AppKit
import QuartzCore

/// Secrets on screen (a recovery code, the field it's typed in) kept out of other apps' captures, and only them.
///
/// Each secret view is marked when it's made (`hide(_:)`): its layer carries Core Animation's capture mask, so the window
/// server leaves that layer and everything in it (a field's editor and caret too) out of every capture another app takes:
/// a window screenshot (⇧⌘4 Space, `screencapture -l`), a picked window, the whole screen and a screen recording, through
/// CoreGraphics and ScreenCaptureKit alike. The window server composites the mask with the layer itself, so it's in the
/// same frame as the view wherever it moves (a slide, a resize, a scroll), with nothing to track, and costs nothing while
/// no secret is made. The rest of the window stays in captures; where a secret was, they show what's behind it.
///
/// Where the mask isn't honored (`masksLayers` false: before macOS 26.6), the whole window is kept out instead
/// (`NSWindow.sharingType` `.none`) while a view in it that shows a secret is on screen there: such a view is a holder, and
/// says whether it wants its window hidden (`update(_:wants:)`) whenever that or its place changes: in or out of a window,
/// hidden or shown (itself or by an ancestor), removed. The window has the sharing it had before the first holder again
/// once none does. With the mask, `update` does nothing.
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

  /// An automated run (E2E, UI scenarios, perf) keeps its secrets in captures, for its own screenshots, unless a test that
  /// checks this turns it on.
  public static var inAutomatedRuns = false

  /// Core Animation's per-layer capture mask (`CALayer`'s `disableUpdateMask`, not in the public headers). On macOS 26 its
  /// bit 2 keeps the layer out of ScreenCaptureKit's captures and recordings and CoreGraphics' window and screen images
  /// alike. Only that bit: the bits' meanings change between releases (macOS 15 reads them differently), so no more of
  /// them than needed.
  static let maskKey = "disableUpdateMask"
  static let captureMask: UInt32 = 0b100

  /// This macOS honors the mask. macOS 15 has the setter and keeps the value, but captures leave a masked layer out in
  /// some setups and show it in others, so the mask is used only from macOS 26.6, the earliest seen to leave a masked
  /// layer out of every capture path (26.6, 26.7, 27.2); earlier systems keep the whole window out. Tests set it to
  /// exercise the fallback.
  public static var masksLayers: Bool = ProcessInfo.processInfo.isOperatingSystemAtLeast(
    OperatingSystemVersion(majorVersion: 26, minorVersion: 6, patchVersion: 0))
    && CALayer.instancesRespond(to: NSSelectorFromString("setDisableUpdateMask:"))

  private static var records: [ObjectIdentifier: Record] = [:]
  /// The window each holder keeps out of captures now.
  private static var held: [ObjectIdentifier: ObjectIdentifier] = [:]

  /// Marks `view` as a secret: with `on`, its layer (made now if it has none) leaves it out of other apps' captures from
  /// its first frame on screen; off, it's captured as any view. Call it as the view is made, before it's in a window, so
  /// no frame of it is ever captured. Without the mask (`masksLayers` false) it marks nothing: the holder's `update` keeps
  /// the window out instead.
  public static func hide(_ view: NSView, _ on: Bool = true) {
    guard masksLayers else { return }
    view.wantsLayer = true
    guard let layer = view.layer else { return }
    let mask = on ? captureMask : 0
    if (layer.value(forKey: maskKey) as? NSNumber)?.uint32Value != mask { layer.setValue(NSNumber(value: mask), forKey: maskKey) }
  }

  /// Whether `view`'s layer is left out of captures (`hide`).
  public static func isHidden(_ view: NSView) -> Bool {
    guard let mask = (view.layer?.value(forKey: maskKey) as? NSNumber)?.uint32Value else { return false }
    return mask & captureMask == captureMask
  }

  /// Without the mask: `holder` wants its window out of captures (`wants`), or not. It's kept out only while `holder` is in
  /// it and on screen there (not hidden, nor any ancestor of it); call again when either changes. With the mask, a holder
  /// keeps no window out (its secrets are masked), and one that held a window before lets it go.
  public static func update(_ holder: NSView, wants: Bool) {
    let id = ObjectIdentifier(holder)
    let target = !masksLayers && wants && !holder.isHiddenOrHasHiddenAncestor ? holder.window : nil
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
