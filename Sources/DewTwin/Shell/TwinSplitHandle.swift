import AppKit
import DewCore

/// The split screen's handle between the cards (ShellChrome.swift's `SplitHandleView`, in AppKit and Core Animation): a
/// 4 × 40 pt pill on the frame's medium highlight, the accent while hovered or dragged (at 70 % while dragged), stretched
/// to 115 % tall then (99 % otherwise), on the interactive spring; an 80 pt tall hit area the gutter's width. Dragging
/// it sets the side page's width directly (no animation, rubber-banded past its limits); letting go under the minimum
/// closes the panel on a 0.5-damped interactive spring. A double click shows or hides the panel (fastSnap). The frame-
/// resize pointer over it (none in hidden-desktop tests, as today). A drag cut off (the window closing) ends there, its width saved.
@MainActor
final class TwinSplitHandle: NSView {
  private let app: AppState
  private let pill = TwinStillLayer()
  private var hovering = false
  private var dragStart: (width: CGFloat, x: CGFloat)?
  /// Whether this press has moved past `clickSlop`: from then on the panel follows the pointer, back inside it too.
  private var dragMoved = false
  /// How far a press may move and still be a click (a trackpad click can drift a point or two).
  private static let clickSlop: CGFloat = 3
  private var tracking: NSTrackingArea?
  private var observation: TwinObservation?
  /// The pill's two fills, read outside layout (`place` runs in the root's layout pass: port rule 1).
  private var fills: (accent: NSColor, rest: NSColor) = (.clear, .clear)
  /// `PointerStylePolicy.hiddenDesktopTest`: windows kept on their own desktop (background mode or `--dev-space`; main
  /// 6f78bded3) set no pointer style.
  private static let hiddenDesktopTest = TestLaunch.keepsOwnDesktop

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    pill.bounds = CGRect(x: 0, y: 0, width: 4, height: 40)
    // Today's `RoundedRectangle(cornerRadius: 5)` (its default style, continuous; at most half the 4 pt width): the
    // layer's own background in Core Animation's continuous corner of 2, SwiftUI's fill byte for byte at scale 0.99, 1
    // and 1.15 (the circular corner was 12 px up to 9 levels off at each end, typing-look captures).
    pill.cornerRadius = 2
    pill.cornerCurve = .continuous
    pill.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "transform": NSNull(), "opacity": NSNull()]
    layer?.addSublayer(pill)
    observation = TwinObservation(value: { [weak self] () -> TwinReads in
      var r = TwinReads()
      r.add(self?.app.palette.accent)
      r.add(self?.app.palette.background)
      return r
    }, changed: { [weak self] _ in
      self?.readFills()
      self?.update(animated: false)
    })
    readFills()
  }

  /// The accent and the frame's medium highlight, as dynamic colours (each resolves in the view's appearance).
  private func readFills() {
    fills = (app.palette.accent, app.palette.background.highlighted(.medium))
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Places the handle's hit area round `frame` (the pill's), as SplitHandleView's offset does.
  func place(handle frame: CGRect, gutterWidth: CGFloat, motion: Animation?) {
    // Its origin on a pixel, as SwiftUI places the offset view: a card of an odd height put the pill on a half point and
    // it was drawn half a pixel high, its ends up to 30 levels off (typing-look captures in a 664 pt window).
    let unsnapped = CGRect(x: frame.minX - (gutterWidth - 4) / 2, y: frame.minY - 20, width: gutterWidth, height: 80)
    let area = superview.map { TwinPixelSnap.snap(unsnapped, in: $0) } ?? unsnapped
    TwinLayerMotion.set(self, frame: area, animation: motion)
    pill.position = CGPoint(x: gutterWidth / 2, y: 40)
    // Moved out from under the pointer (the split closed, the window resized): no longer hovered, as SwiftUI's `onHover`
    // drops it when its view moves away. A tracking area only says so on the next mouse move, so the handle stayed in
    // its hover look at the window's edge (accent and 1.15 tall behind a Peek).
    if hovering, dragStart == nil, let window, !area.contains(superview?.convert(window.mouseLocationOutsideOfEventStream, from: nil) ?? .zero) {
      hovering = false
    }
    update(animated: false)
  }

  private func update(animated: Bool) {
    let active = hovering || dragStart != nil
    let appearance = effectiveAppearance
    let spring = animated ? AnimationPolicy.app(.interactiveSpring()) : nil
    TwinLayerMotion.replace(pill, "backgroundColor", to: (active ? fills.accent : fills.rest).cgColor(in: appearance),
                            animation: spring)
    TwinLayerMotion.replace(pill, "transform.scale.y", to: active ? 1.15 : 0.99, animation: spring)
    // The drag's own change isn't animated (only the hover is, `animationWrapper(_:value: hovering)`).
    TwinLayerMotion.set(pill, "opacity", to: dragStart != nil ? 0.7 : 1, animation: nil)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    update(animated: false)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    // Pointer action: split-resize
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
    addTrackingArea(area)
    tracking = area
  }

  // Pointer action: split-resize
  override func mouseEntered(with event: NSEvent) { hovering = true; update(animated: true) }
  // Pointer action: split-resize
  override func mouseExited(with event: NSEvent) { hovering = false; update(animated: true) }

  override func resetCursorRects() {
    super.resetCursorRects()
    guard !Self.hiddenDesktopTest else { return }
    addCursorRect(bounds, cursor: .frameResize(position: .left, directions: .all))
  }

  // Pointer action: split-resize
  override func mouseDown(with event: NSEvent) {
    // Pointer action: split-resize
    if event.clickCount == 2 {
      // Not in an animated transaction, as ⌘→ (`AppState.toggleSplitScreen`): the root's width animation moves it
      // (`TwinRootView.implicitMotion`).
      app.rightPanel.toggleShowing()
      app.refreshDisplayedTabs()
      return
    }
    dragStart = (app.rightPanel.showing ? app.rightPanel.width : 0, event.locationInWindow.x)
    update(animated: false)
  }

  // Pointer action: split-resize
  override func mouseDragged(with event: NSEvent) {
    guard let start = dragStart else { return }
    // A press, or a click that drifts a point or two, sets no width: it would save the width the window fitted the panel
    // to as the one chosen (`RightPanelState.fitToWindow` gives the chosen one back in a wider window).
    if !dragMoved {
      guard abs(event.locationInWindow.x - start.x) >= Self.clickSlop else { return }
      dragMoved = true
    }
    app.rightPanel.dividerDragging = true
    // The panel follows the pointer: no animation, and none of the root's implicit ones (a spring on every drag event
    // re-laid out the window and resized both pages on each of its frames, today's comment).
    TwinMotion.withoutAnimations {
      app.rightPanel.width = app.rightPanel.rubberBandedWidth(start.width - (event.locationInWindow.x - start.x))
    }
  }

  /// A drag cut off without its end (the handle leaves its window mid-drag, the window closing): it ends here, so the
  /// panel's width is saved (`RightPanelState` holds what a drag would save until it ends; SplitHandleView's onDisappear).
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    guard newWindow == nil, dragStart != nil else { return }
    dragStart = nil
    dragMoved = false
    app.rightPanel.dividerDragging = false
  }

  // Pointer action: split-resize
  override func mouseUp(with event: NSEvent) {
    guard dragStart != nil else { return }
    dragStart = nil
    dragMoved = false
    update(animated: false)
    app.rightPanel.dividerDragging = false
    withAppAnimation(.interactiveSpring(dampingFraction: 0.5)) {
      if app.rightPanel.width < Metrics.rightPanelMinWidth { app.rightPanel.showing = false }
    }
    app.refreshDisplayedTabs()
  }
}
