import AppKit
import QuartzCore

/// One rounded text field, made and drawn off screen once the launch is over, so the first one a person focuses shows
/// macOS's focus ring (its halo settling into a ring) as soon as today's does.
///
/// On macOS 26 a rounded field's bezel, focus ring (the wide light halo settling into a ring round the field) and insertion
/// point are drawn by AppKit's renderer for system-drawn controls, which loads with the first such control an app shows.
/// Today's app has it from SwiftUI at launch; the twin loaded it at the first focus, so that halo came about half a second
/// late (the Your buttons editor's search, PX-topbar). Here it loads at idle: after the main window's first layout, after the
/// launch's later steps have run (`LaunchAfterShow.launch`, the `after.*` marks), at the main run loop's next wait in its
/// default mode (not while a menu or a drag tracks), so no launch mark moves. Once per process; the window is never shown
/// (it stays out of the window list's visible windows and takes no keys from the person) and goes when it's done.
/// `DEW_CONTROL_WARMUP=0` turns it off.
@MainActor
enum TwinControlWarmUp {
  /// Asked for (the first root layout asks; later ones skip on this).
  private(set) static var scheduled = false
  /// Done, and how long it took (ms), for the launch marks' runs and tests.
  private(set) static var tookMs: Double?

  static let isOff = ProcessInfo.processInfo.environment["DEW_CONTROL_WARMUP"] == "0"

  /// From the main window's first layout: waits for the launch's later steps, then for the run loop's next idle.
  static func schedule() {
    guard !scheduled else { return }
    scheduled = true
    guard !isOff else { return }
    afterLaunch(tries: 0)
  }

  /// Half a second at a time until the launch's later steps have run (at most 10 s: then it goes anyway).
  private static func afterLaunch(tries: Int) {
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      MainActor.assumeIsolated {
        if LaunchAfterShow.launch == nil, tries < 20 { return afterLaunch(tries: tries + 1) }
        onIdle { warm() }
      }
    }
  }

  /// `body` once, the next time the main run loop is about to wait in its default mode, after every other observer there.
  private static func onIdle(_ body: @escaping @MainActor () -> Void) {
    var observer: CFRunLoopObserver?
    observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max) { _, _ in
      if let o = observer { CFRunLoopObserverInvalidate(o) }
      observer = nil
      MainActor.assumeIsolated { body() }
    }
    guard let observer else { return body() }
    CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .defaultMode)
  }

  /// A rounded field in a window that's never ordered in: drawn once, then let go.
  private static func warm() {
    let t0 = CACurrentMediaTime()
    let window = NSWindow(contentRect: NSRect(x: -20_000, y: -20_000, width: 220, height: 60), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isExcludedFromWindowsMenu = true
    window.animationBehavior = .none
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 220, height: 60))
    window.contentView = content
    let field = NSTextField(frame: NSRect(x: 20, y: 18, width: 180, height: 22))
    field.bezelStyle = .roundedBezel
    field.placeholderString = " "
    content.addSubview(field)
    // Drawn, not focused: a field focused here took the first focus's halo with it (with a focus in
    // the warm-up the editor's search showed its settled ring at once and no halo at all).
    content.layoutSubtreeIfNeeded()
    content.display()
    window.close()
    tookMs = (CACurrentMediaTime() - t0) * 1000
    // With `DEW_LAUNCH_MARKS=1`: when it ran (ms since the process started) and what it took, after every launch mark.
    LaunchMarks.mark("idle.twin.controlsWarmed")
    LaunchMarks.took("idle.twin.controlsWarm", ms: tookMs ?? 0)
  }
}
