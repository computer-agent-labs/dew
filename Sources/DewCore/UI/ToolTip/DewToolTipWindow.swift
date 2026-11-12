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

    deinit {
      for observer in parentObservers { NotificationCenter.default.removeObserver(observer) }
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
      guard isPresented, let parent = anchor.window, layer == .standalone || NSApp.isActive,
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
      guard let layout = DewToolTipLayout.place(body: measure.fittingSize, anchor: anchorOnScreen,
                                                lane: DewToolTipLaneView.lane(around: anchor), screen: screen, side: side) else {
        close(animated: false)
        return
      }
      if let shown, shown.rows == rows, shown.layout == layout, shown.dark == (scheme == .dark), window != nil { return }
      // One bubble at a time: another up whose control the pointer is on keeps it, and this one doesn't show.
      if window == nil, !DewToolTipCenter.shared.mayPresent(session) {
        Task { @MainActor in DewToolTipCenter.shared.dismiss(session) }
        return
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
        parent.addChildWindow(window, ordered: .above)
        self.window = window
        self.hosting = hosting
        session.closeNow = { [weak self] in self?.close(animated: false) }
        session.presented = true
        observe(parent)
      }
      window.displayIfNeeded()
      if isNew, animates {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.12
          window.animator().alphaValue = 1
        }
      }
    }

    func close(animated: Bool) {
      for observer in parentObservers { NotificationCenter.default.removeObserver(observer) }
      parentObservers = []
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
