import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of MainWindowController (MainWindowController.swift): the window's root view and its host. Kept apart
// so the AppKit twin shares the controller and gives its own root (Sources/DewTwin).

extension MainWindowController {
  /// The window's content: the whole shell (`RootView`) in its root host.
  static func makeRootView(app: AppState) -> NSView {
    let root = RootView()
      .environment(app)
      .environment(app.palette)
      .environment(app.library)
      .sidebarAnimationPolicy(app)
    LaunchMarks.mark("root.rootValueMade")
    let hosting = RootHostingView(rootView: root)
    LaunchMarks.mark("root.hostingMade")
    hosting.sizingOptions = []
    return hosting
  }

  /// The toast stack's own layer, beside the root in the window's frame view, made here, outside any SwiftUI update
  /// (`ToastLayer`); nil with `DEW_TOASTS_IN_ROOT=1`.
  static func makeToastLayer(above root: NSView, app: AppState) -> ToastHostingView? {
    ToastLayer.install(above: root, app: app)
  }

  /// The command modals' own layer with the inactive window's dim, beside the root in the window's frame view, under the
  /// toasts' layer, made here, outside any SwiftUI update (`CommandLayer`); nil with `DEW_COMMAND_LAYER_IN_ROOT=1`.
  static func makeCommandLayer(above root: NSView, app: AppState) -> NSView? {
    CommandLayer.install(above: root, app: app)
  }

  /// Peek, the pages' questions and pop-ups in their own layer, beside the root in the window's frame view, under the
  /// command layer, made here, outside any SwiftUI update (`ModalLayer.install`); nil with `DEW_PEEK_IN_ROOT=1`.
  static func makeModalLayer(above root: NSView, app: AppState) -> NSView? {
    ModalLayer.install(above: root, app: app)
  }

  /// Runs `body` with the shell's animations off (a live resize follows the window's edge instead of a spring).
  func withoutShellAnimation(_ body: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, body)
  }
}

/// The window's root SwiftUI host; counts its layout passes for the perf harness (`SidebarCellCounters`).
final class RootHostingView<Content: View>: NSHostingView<Content> {

  #if DEW_MAX_GLASS
  /// The max glass twin's `opaquecontent` measuring switch: the root says it covers the window, so AppKit paints no window
  /// background behind it (`MaxGlassWallpaperView.contentOpaque`).
  override var isOpaque: Bool { MaxGlassWallpaperView.contentOpaque || super.isOpaque }
  #endif

  override func layout() {
    let launchFirst = LaunchMarks.isOn && !LaunchMarks.rootDone
    if launchFirst { LaunchMarks.mark("root.firstLayoutStart") }
    let t0 = CACurrentMediaTime()
    super.layout()
    let ms = (CACurrentMediaTime() - t0) * 1000
    SidebarCellCounters.rootLayouts += 1
    SidebarCellCounters.rootLayoutMs += ms
    SwitchCost.add("layout.root", ms: ms)
    #if DEW_MAX_GLASS
    MaxGlassCloseTrace.layout(ms: ms)
    #endif
    if launchFirst { LaunchMarks.rootLaidOut() }
    if ShellPerfCounters.enabled { ShellPerfCounters.touch() }
    let main = window as? MainWindow
    main?.noteRootLayoutToFirstFrame(size: bounds.size, ms: ms)
    main?.noteShellLayout()
  }

  /// While the shell moves, the answer SwiftUI last gave: AppKit asks on every frame (rebuilding the window's drag regions,
  /// for each view in the title-bar strip) and SwiftUI answers by walking the whole focus tree, 10-27 ms a sidebar or
  /// focus-mode toggle on a real profile (shell-perf profile, 2026-11-10). The answer is kept only within a motion
  /// and until the next key press, click or first-responder change (`MainWindow.focusEpoch`), which can change what takes
  /// the keyboard; at rest it asks SwiftUI every time, as before.
  override var acceptsFirstResponder: Bool {
    let main = window as? MainWindow
    if let main, main.isShellMoving, let last = lastAcceptsFirstResponder, last.epoch == main.focusEpoch {
      return last.answer
    }
    let answer = super.acceptsFirstResponder
    lastAcceptsFirstResponder = (answer, main?.focusEpoch ?? 0)
    return answer
  }

  private var lastAcceptsFirstResponder: (answer: Bool, epoch: Int)?
}
