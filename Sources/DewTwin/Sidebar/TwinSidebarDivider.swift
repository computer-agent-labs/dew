import AppKit
import DewCore

/// The docked sidebar's resize divider (ShellChrome.swift's `SidebarResizeDivider`, in AppKit): an 8 pt hit area on the
/// sidebar's trailing edge; 50 ms of hover shows a 3 pt capsule, secondary at 50 % (the accent while dragged), at 70 %
/// (easing in over 0.2 s, out over 0.1 s); dragging resizes the sidebar live (rubber-banded past its widest), letting go
/// keeps the width on a 0.5-damped interactive spring; a double click shows or hides the sidebar (fastSnap). The
/// frame-resize pointer over it (none in hidden-desktop tests).
@MainActor
final class TwinSidebarDivider: NSView {
  private let app: AppState
  private let bar = TwinStillLayer()
  private var showBar = false
  private var dragStart: (width: CGFloat, x: CGFloat)?
  /// The live width's writer (today's `SidebarResizeDivider.liveWidth`): at most one write a display frame, each
  /// frame's first event at once; made on the first drag.
  private var liveWidth: SidebarLiveResizeWriter?
  private var hoverWork: DispatchWorkItem?
  private var tracking: NSTrackingArea?
  private static let hiddenDesktopTest = ProcessInfo.processInfo.arguments.contains("--e2e-background")

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    E2EViewFramesTwin.tag(self, "sidebar.resizeDivider")   // today's .e2eFrame("sidebar.resizeDivider")
    bar.opacity = 0
    bar.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull(), "cornerRadius": NSNull()]
    layer?.addSublayer(bar)
    // The accent, kept: `place` runs in the window's layout and reads only stored state.
    accent = app.palette.accent
    accentWatch = TwinObservation(value: { [weak self] in self?.app.palette.accent ?? .clear }, changed: { [weak self] _ in
      guard let self else { return }
      self.accent = self.app.palette.accent
      self.paint()
    })
  }

  private var accent = NSColor.clear
  private var accentWatch: TwinObservation?

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// At the sidebar's trailing edge `x`, from `top` down `height`.
  func place(x: CGFloat, top: CGFloat, height: CGFloat) {
    frame = CGRect(x: x - 4, y: top, width: 8, height: max(0, height))
    bar.frame = CGRect(x: 2.5, y: 0, width: 3, height: bounds.height)
    bar.cornerRadius = 1.5
    paint()
  }

  private func paint() {
    let color = dragStart != nil ? accent : NSColor.secondaryLabelColor.opacity(0.5)
    bar.backgroundColor = color.cgColor(in: effectiveAppearance)
  }

  private func setBar(_ shown: Bool, animation: Animation?) {
    showBar = shown
    TwinLayerMotion.set(bar, "opacity", to: showBar || dragStart != nil ? 0.7 : 0, animation: AnimationPolicy.app(animation))
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: sidebar-resize
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: sidebar-resize
  override func mouseEntered(with event: NSEvent) {
    hoverWork?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.setBar(true, animation: .easeIn(duration: 0.2)) }
    hoverWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
  }

  // Pointer action: sidebar-resize
  override func mouseExited(with event: NSEvent) {
    hoverWork?.cancel()
    setBar(false, animation: .easeIn(duration: 0.1))
  }

  override func resetCursorRects() {
    super.resetCursorRects()
    guard !Self.hiddenDesktopTest else { return }
    addCursorRect(bounds, cursor: .frameResize(position: .right, directions: .all))
  }

  // Pointer action: sidebar-resize
  override func mouseDown(with event: NSEvent) {
    // Pointer action: sidebar-resize
    if event.clickCount == 2 {
      withAppAnimation(.fastSnap) { app.layout.showLeftPanel.toggle() }
      return
    }
    dragStart = (app.layout.savedLeftPanelWidth, event.locationInWindow.x)
    paint()
    setBar(showBar, animation: nil)
  }

  // Pointer action: sidebar-resize
  override func mouseDragged(with event: NSEvent) {
    guard let start = dragStart else { return }
    // The root lays out the whole shell for each write: at most one a display frame, each frame's first event.
    let writer = liveWidth ?? SidebarLiveResizeWriter()
    if liveWidth == nil { liveWidth = writer }
    writer.moved(to: LayoutState.rubberBandedWidth(start.width + event.locationInWindow.x - start.x), app: app)
  }

  // Pointer action: sidebar-resize
  override func mouseUp(with event: NSEvent) {
    guard let start = dragStart else { return }
    dragStart = nil
    // A width still waiting for its frame is dropped: the release's width is written now, whatever came before.
    liveWidth?.ended()
    paint()
    setBar(showBar, animation: nil)
    let width = min(Metrics.sidebarMaxWidth, start.width + event.locationInWindow.x - start.x)
    // Both in the spring's transaction: the twin's shell takes one curve per turn (`TwinObservation`), and the live width
    // let go of is where the spring starts, as in today's.
    withAppAnimation(.interactiveSpring(dampingFraction: 0.5)) {
      app.sidebar.liveResizeWidth = nil
      app.layout.leftPanelWidth = width
    }
  }

  /// Gone mid-drag (the sidebar hidden by a key): its display link stops with it (today's `.onDisappear`).
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { liveWidth?.ended() }
  }
}
