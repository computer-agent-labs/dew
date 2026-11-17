import AppKit
import DewCore

// Moved word for word out of ShellChrome.swift (a SwiftUI file), so the AppKit twin's divider
// (`TwinSidebarDivider`) writes the live width the same way and the twin compiles UISidebarResizePerFrameTests.

/// The sidebar divider's live width, written at most once per display frame: the
/// root reads it (`ShellGeometry`), so each write lays out the whole shell, and a mouse or trackpad sends drag events
/// faster than the display draws. The first event of each frame is written at once, so a moving pointer adds no wait;
/// later ones in the same frame wait, and the next event replaces them. A width still waiting a whole frame later (the
/// pointer stopped) is written then. So the sidebar's edge, the divider and the page card still follow the pointer on
/// every frame that is drawn, rubber band included, and the release writes its own width
/// (`SidebarResizeDivider`). `DEW_RESIZE_WRITE_EVERY_EVENT=1` (`AppState.resizeWritesEveryEvent`): every event, as before.
@MainActor
final class SidebarLiveResizeWriter: NSObject {
  /// Drag events and writes of the live width since launch (perf harness: writes ≤ frames drawn).
  static var events = 0
  static var writes = 0
  /// Writes made as their event came in (the first of a frame), not at a display frame.
  static var writesAtOnce = 0
  /// Frames with nothing to write before the display link stops (a still pointer; the next event starts it again).
  private static let idleFramesBeforeStop = 4

  private weak var app: AppState?
  private var pending: CGFloat?
  /// `pending` was already waiting at the last display frame: no event came since, so the next frame writes it.
  private var pendingSawFrame = false
  /// The width was written in the current display frame: later events wait for the next one.
  private var wroteThisFrame = false
  private var idleFrames = 0
  private var link: CADisplayLink?

  func moved(to width: CGFloat, app: AppState) {
    Self.events &+= 1
    self.app = app
    guard !AppState.resizeWritesEveryEvent, let view = app.window?.contentView else {
      write(width)
      return
    }
    idleFrames = 0
    if link == nil {
      // On the display's frames, in every run loop mode (the button is held: AppKit may be tracking the mouse).
      let link = view.displayLink(target: self, selector: #selector(tick(_:)))
      link.add(to: .main, forMode: .common)
      self.link = link
    }
    if wroteThisFrame {
      pending = width
      pendingSawFrame = false
    } else {
      pending = nil
      pendingSawFrame = false
      // An unchanged width (a vertical-only move) isn't written, and leaves this frame's write to the next event.
      wroteThisFrame = write(width)
      if wroteThisFrame { Self.writesAtOnce &+= 1 }
    }
  }

  /// The drag ended (or the divider went): nothing more is written, and the display link stops.
  func ended() {
    pending = nil
    pendingSawFrame = false
    wroteThisFrame = false
    idleFrames = 0
    link?.invalidate()
    link = nil
  }

  /// A new display frame: its first event is written at once. A width that waited through a whole frame with no event
  /// after it (the pointer stopped) is this frame's write.
  @objc private func tick(_ link: CADisplayLink) {
    if let width = pending, pendingSawFrame {
      pending = nil
      pendingSawFrame = false
      wroteThisFrame = write(width)
      return
    }
    wroteThisFrame = false
    if pending != nil {
      pendingSawFrame = true
      return
    }
    idleFrames += 1
    if idleFrames >= Self.idleFramesBeforeStop {
      link.invalidate()
      self.link = nil
      idleFrames = 0
    }
  }

  /// Whether it wrote.
  @discardableResult private func write(_ width: CGFloat) -> Bool {
    // Observation notifies on every set, even of an unchanged width (a still pointer's events): those are left out,
    // except in the every-event arm, which writes as before.
    guard let app, AppState.resizeWritesEveryEvent || app.sidebar.liveResizeWidth != width else { return false }
    Self.writes &+= 1
    app.sidebar.liveResizeWidth = width
    return true
  }
}
