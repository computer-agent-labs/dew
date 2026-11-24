import AppKit
import SwiftUI

/// Invisible view over the control that owns its tooltip's window.
struct DewToolTipAnchor: NSViewRepresentable {
  let isPresented: Bool
  let rows: [DewToolTip]
  let palette: Palette?
  let animates: Bool
  let side: DewToolTipSide
  let lines: Int
  let layer: DewToolTipLayer
  let session: DewToolTipSession
  /// `DewToolTipSession.retries`: a change runs `updateNSView` again.
  let retries: Int

  func makeNSView(context: Context) -> DewPassthroughView { DewPassthroughView() }

  func updateNSView(_ view: DewPassthroughView, context: Context) {
    context.coordinator.update(anchor: view, isPresented: isPresented, rows: rows, palette: palette, animates: animates, side: side,
                               lines: lines, layer: layer, session: session)
  }

  static func dismantleNSView(_ view: DewPassthroughView, coordinator: Coordinator) {
    // Gone with the pointer (`anchorsOnHover`): the bubble fades as on any exit. Gone with its window: at once.
    coordinator.close(animated: coordinator.animates && view.window?.isVisible == true)
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor
  final class Coordinator {
    private var window: DewToolTipWindow?
    private var hosting: NSHostingView<AnyView>?
    /// Sizes the bubble before it is placed.
    private lazy var measure = NSHostingView(rootView: AnyView(EmptyView()))
    private var shown: (rows: [DewToolTip], layout: DewToolTipLayout, dark: Bool)?
    private weak var session: DewToolTipSession?
    private weak var anchor: NSView?
    /// The last update's.
    private(set) var animates = false
    /// Places the shown bubble again (the window moved).
    private var place: (() -> Void)?
    /// Read once more in `deinit` (nonisolated), which only removes them.
    nonisolated(unsafe) private var parentObservers: [NSObjectProtocol] = []
    /// While the bubble is up: whether the pointer is still on the control (`watchPointer`).
    nonisolated(unsafe) private var pointerWatch: Timer?

    deinit {
      for observer in parentObservers { NotificationCenter.default.removeObserver(observer) }
      pointerWatch?.invalidate()
    }

    func update(anchor: NSView, isPresented: Bool, rows: [DewToolTip], palette: Palette?, animates: Bool, side: DewToolTipSide,
                lines: Int, layer: DewToolTipLayer, session: DewToolTipSession) {
      self.session = session
      self.anchor = anchor
      self.animates = animates
      // Each time: a text's anchor is made anew on every hover (`anchorsOnHover`), its session is not.
      session.leftPointer = { [weak self] moved in
        guard let self, var window = self.anchor?.window else { return false }
        // The control's window, or one it rides on (a popover's, a child window's).
        while ObjectIdentifier(window) != moved, let parent = window.parent { window = parent }
        return ObjectIdentifier(window) == moved && !self.pointerIsOverAnchor
      }
      session.pointerIsOver = { [weak self] in self?.pointerIsOnAnchor ?? false }
      // Not while another app is in front (a control that tracks the pointer in the background would start one).
      guard isPresented, let parent = anchor.window, layer == .standalone || PanelKeyboard.appIsActive,
            DewToolTipCenter.shared.gate(parent, layer) else {
        close(animated: animates)
        return
      }
      let anchorOnScreen = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
      let screens = NSScreen.screens.map { (frame: $0.frame, visible: $0.visibleFrame) }
      guard let screen = DewToolTipLayout.screen(for: anchorOnScreen, screens: screens,
                                                 fallback: (parent.screen ?? NSScreen.main)?.visibleFrame) else { return }
      // The bubble takes the frame's colour, so its text follows the frame's scheme, not the control's (the top bar
      // turns light under a light page while a dark frame stays dark). With no palette (the permission guide's
      // panel), the panel's own appearance.
      let scheme: ColorScheme = palette?.resolvedColorScheme
        ?? (parent.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light)
      measure.rootView = AnyView(DewToolTipBody(rows: rows, lines: lines).environment(palette))
      // No room on either side of the control: no tooltip, rather than one over it.
      let anchorInWindow = anchor.convert(anchor.bounds, to: nil)
      let mirrored = DewToolTipCenter.shared.mirroredSides(parent, NSPoint(x: anchorInWindow.midX, y: anchorInWindow.midY))
      let placedSide: DewToolTipSide = !mirrored ? side : side == .trailing ? .leading : side == .leading ? .trailing : side
      guard let layout = DewToolTipLayout.place(body: measure.fittingSize, anchor: anchorOnScreen,
                                                lane: DewToolTipLaneView.lane(around: anchor), screen: screen, side: placedSide) else {
        close(animated: false)
        return
      }
      if let shown, shown.rows == rows, shown.layout == layout, shown.dark == (scheme == .dark), window != nil { return }
      // Not unless the pointer is on the control, with nothing over it: SwiftUI's hover can still say it is after the
      // pointer left (a list row's New Page or Tidy, a control that moved or was hidden under a still pointer), or see it
      // through what covers the control (a mini-window, a panel laid over the list). One bubble at a time: another up
      // whose control the pointer is on keeps it, and this one doesn't show.
      // The pointer already past the control (moving fast along a row of buttons) is a leave: the next control's tooltip
      // still shows at once.
      if window == nil {
        let found = pointerFound(slack: 2, hitTest: false)
        if found != .onControl || !DewToolTipCenter.shared.mayPresent(session) {
          Task { @MainActor in DewToolTipCenter.shared.pointerChecked(found == .left ? .left : .lost, session) }
          return
        }
      }
      shown = (rows, layout, scheme == .dark)
      place = { [weak self, weak anchor, weak session] in
        guard let self, let anchor, let session, self.window != nil else { return }
        self.update(anchor: anchor, isPresented: true, rows: rows, palette: palette, animates: self.animates, side: side, lines: lines,
                    layer: layer, session: session)
      }

      let isNew = window == nil
      let window = self.window ?? DewToolTipWindow()
      let hosting = self.hosting ?? NSHostingView(rootView: AnyView(EmptyView()))
      hosting.rootView = AnyView(DewToolTipBubble(rows: rows, lines: lines).environment(palette).environment(\.colorScheme, scheme))
      window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
      window.show(layout, rows: rows)
      if isNew {
        hosting.sizingOptions = []
        window.contentView = hosting
        window.level = parent.level
        window.alphaValue = animates ? 0 : 1
        // The one before is still fading: gone at once, so two bubbles never show together.
        DewToolTipCenter.shared.flushFading()
        parent.addChildPanel(window, ordered: .above)
        self.window = window
        self.hosting = hosting
        session.closeNow = { [weak self] in self?.close(animated: false) }
        session.presented = true
        DewToolTipCenter.shared.lastRefusal = ""
        observe(parent)
        watchPointer()
      }
      window.displayIfNeeded()
      if isNew, animates {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = Motion.duration(0.12)
          window.animator().alphaValue = 1
        }
      }
    }

    func close(animated: Bool) {
      for observer in parentObservers { NotificationCenter.default.removeObserver(observer) }
      parentObservers = []
      pointerWatch?.invalidate()
      pointerWatch = nil
      place = nil
      shown = nil
      hosting = nil
      guard let window else { return }
      self.window = nil
      session?.presented = false
      window.parent?.removeChildWindow(window)
      if animated {
        DewToolTipCenter.shared.fadeOut(window)
      } else {
        window.orderOut(nil)
      }
    }

    /// While the bubble is up, five times a second: the pointer is still on the control (give or take a hover area's
    /// reach past it), else the bubble goes. A missed exit kept a bubble up beside a control the pointer had left.
    /// The first check comes right after the bubble shows, outside SwiftUI's update (its hit test asks the hosting
    /// view, which mustn't be asked from inside its own update): one covered then goes before it's seen.
    private func watchPointer() {
      pointerWatch?.invalidate()
      pointerWatch = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.checkPointer(slack: 8) }
      }
      DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.checkPointer(slack: 2) } }
    }

    /// The pointer gone off the control before its hover's exit came (a quick move along a row of buttons) is a leave:
    /// the next button's tooltip still shows at once (`DewToolTipTiming.warmWindow`). Covered, hidden or gone, the next
    /// one waits.
    private func checkPointer(slack: CGFloat) {
      guard window != nil, let session else { return }
      DewToolTipCenter.shared.pointerChecked(pointerFound(slack: slack, hitTest: true), session)
    }

    private func pointerFound(slack: CGFloat, hitTest: Bool) -> DewToolTipPointer {
      let onControl = pointerIsOnControl(slack: slack, hitTest: hitTest)
      guard !onControl, let anchor, let window = anchor.window, window.isVisible, !anchor.isHiddenOrHasHiddenAncestor else {
        return DewToolTipPointer.found(onControl: onControl, control: nil, pointer: .zero, slack: slack)
      }
      return DewToolTipPointer.found(onControl: false, control: anchor.convert(anchor.bounds, to: nil),
                                     pointer: window.mouseLocationOutsideOfEventStream, slack: slack)
    }

    /// The pointer is on the control, within `slack` points, and nothing is over the control there: no other window
    /// (a mini-window over the sidebar), nothing else of this window's (a panel laid over the list), and the control isn't
    /// hidden. In hidden-desktop test runs the pointer is the tests' (`mouseLocationOutsideOfEventStream`), and other
    /// windows aren't asked (theirs are on another desktop); the window's own hit test is, as on a real screen.
    private func pointerIsOnControl(slack: CGFloat, hitTest: Bool) -> Bool {
      func refuse(_ why: @autoclosure () -> String) -> Bool {
        DewToolTipCenter.shared.lastRefusal = why()
        return false
      }
      guard let anchor, let window = anchor.window, window.isVisible, !anchor.isHiddenOrHasHiddenAncestor else {
        return refuse("no visible anchor")
      }
      let point = window.mouseLocationOutsideOfEventStream
      let rect = anchor.convert(anchor.bounds, to: nil)
      guard rect.insetBy(dx: -slack, dy: -slack).contains(point) else { return refuse("pointer \(point) off the control \(rect)") }
      let top = NSWindow.windowNumber(at: window.convertPoint(toScreen: point), belowWindowWithWindowNumber: 0)
      if !DewToolTipCenter.hiddenDesktopTest, !window.ignoresMouseEvents, top != window.windowNumber {
        let over = NSApp.windows.first { $0.windowNumber == top }.map { "\(type(of: $0))" } ?? "another app's"
        return refuse("window \(top) (\(over)) over the control's \(window.windowNumber)")
      }
      // A panel floating over it in the same hosting view (the floating sidebar over the top bar).
      if session?.underPanel == true, DewToolTipCenter.shared.coveredByPanel(window, point) { return refuse("under the floating sidebar") }
      guard hitTest else { return true }
      // What the window hits there is the control's own hosting view (or a view of its own inside it): not a list cell's
      // control under a panel laid over the list.
      guard let content = window.contentView, let host = Self.hostingView(around: anchor),
            let hit = (content.superview ?? content).hitTest(point) else { return true }   // from the frame view, as a click goes
      return hit === host || hit.isDescendant(of: host) ? true : refuse("hit \(type(of: hit)), the control's host \(type(of: host))")
    }

    /// The SwiftUI hosting view `view` is in (an `NSHostingView` or a subclass of one, such as the sidebar column's).
    /// Not the box SwiftUI puts round the anchor itself (`AppKitPlatformViewHost`, whose class family says hosting
    /// view too): with that one, every hit on the control counted as something over it.
    private static func hostingView(around view: NSView) -> NSView? {
      var current = view.superview
      while let candidate = current {
        if NSStringFromClass(type(of: candidate)).contains("PlatformViewHost") {
          current = candidate.superview
          continue
        }
        var cls: AnyClass? = type(of: candidate)
        while let c = cls {
          if NSStringFromClass(c).contains("HostingView") { return candidate }
          cls = class_getSuperclass(c)
        }
        current = candidate.superview
      }
      return nil
    }

    /// The pointer is on the control itself, nothing over it there (which of two bubbles stays, `mayPresent`): no
    /// slack, or two neighbours (a title and its row's lock) would both claim it.
    private var pointerIsOnAnchor: Bool {
      guard let anchor, let window = anchor.window, window.isVisible, !anchor.isHiddenOrHasHiddenAncestor else { return false }
      let point = NSEvent.mouseLocation
      guard window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).contains(point) else { return false }
      return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == window.windowNumber
    }

    /// The pointer is over the control, give or take the few points a hover area can reach past it.
    private var pointerIsOverAnchor: Bool {
      guard let anchor, let window = anchor.window else { return false }
      return window.convertToScreen(anchor.convert(anchor.bounds, to: nil)).insetBy(dx: -8, dy: -8).contains(NSEvent.mouseLocation)
    }

    private func observe(_ parent: NSWindow) {
      let center = NotificationCenter.default
      // A shown tooltip keeps its window alive: a mini-window closed by the hovered button (pip.exit, Done) stayed
      // behind as an empty window in Mission Control, and still claimed its page when it was popped out again.
      parentObservers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: nil) { [weak self] _ in
        MainActor.assumeIsolated { self?.close(animated: false) }
      })
      // The window moved, changed size or screen. Still under the pointer (a mini-window settling as it opens), the
      // control keeps its tooltip, by it; gone from under it with no hover change, the tooltip goes.
      for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.didChangeScreenNotification] {
        parentObservers.append(center.addObserver(forName: name, object: parent, queue: nil) { [weak self] _ in
          MainActor.assumeIsolated {
            guard let self else { return }
            if self.pointerIsOverAnchor {
              self.place?()
            } else if let session = self.session {
              DewToolTipCenter.shared.dismiss(session)
            }
          }
        })
      }
    }
  }
}

/// Never hit-testable.
public final class DewPassthroughView: NSView {
  public override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// The tooltip's own window: borderless, see-through, never key, clicks go through to what's under it. It casts no
/// window shadow: its bubble draws the emboss's (a window's shadow shows through a glass fill and greys it).
public final class DewToolTipWindow: NSPanel {
  /// Where it is, and what it says (read by the E2E tests).
  public private(set) var layout: DewToolTipLayout?
  public private(set) var rows: [DewToolTip] = []

  func show(_ layout: DewToolTipLayout, rows: [DewToolTip]) {
    self.layout = layout
    self.rows = rows
    setFrame(layout.window, display: false)
  }

  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    ignoresMouseEvents = true
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
  }

  public override var canBecomeKey: Bool { false }
  public override var canBecomeMain: Bool { false }
}

/// `dewToolTipLane`'s marker.
struct DewToolTipLaneMarker: NSViewRepresentable {
  func makeNSView(context: Context) -> DewToolTipLaneView { DewToolTipLaneView() }
  func updateNSView(_ view: DewToolTipLaneView, context: Context) {}
}

/// Marks a row's frame for the tooltips of the controls inside it. Found by looking through the window's markers, not
/// through the environment: a popover opened from a row would inherit the row's lane, in another window.
final class DewToolTipLaneView: NSView {
  private static let all = NSHashTable<DewToolTipLaneView>.weakObjects()

  override init(frame: NSRect) {
    super.init(frame: frame)
    Self.all.add(self)
  }

  required init?(coder: NSCoder) { nil }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// The smallest marked row in `anchor`'s window holding the anchor's centre, on screen.
  static func lane(around anchor: NSView) -> CGRect? {
    guard let window = anchor.window else { return nil }
    let centre = anchor.convert(CGPoint(x: anchor.bounds.midX, y: anchor.bounds.midY), to: nil)
    let rows = all.allObjects
      .filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor }
      .map { $0.convert($0.bounds, to: nil) }
      .filter { $0.contains(centre) }
    guard let row = rows.min(by: { $0.width * $0.height < $1.width * $1.height }) else { return nil }
    return window.convertToScreen(row)
  }
}
