import AppKit
import SwiftUI

// Dew's own popovers. From macOS 26 AppKit draws a
// popover's frame and arrow as Apple's Liquid Glass, whatever its content draws. Dew's popovers show in a panel of our
// own instead (our glass is Dew's only glass): our glass in a bubble with a tip (`PopoverBubbleShape`, the folder
// peek's), the floating panels' faint shadow and the small glass's thin edge line, beside what it points at. Every
// popover in Dew is one of these, the mini-window's ⌄ list too.
//
// It floats over Dew's moving content, so its glass is live glass, never the clear "over the desktop" glass
// (`maxGlassOverDesktop`, reset inside); the content's own popover fill (`popoverFill`, the frame's frost) lies on it
// as it did on Apple's, and content without one gets that fill in the theme's background colour.

/// Where a `DewPopover` goes for a body of a given size, beside its anchor (all in screen points, y up).
public struct DewPopoverLayout: Equatable, Sendable {
  /// The bubble's tip: Apple's popover tip (`PopoverTipStyle.apple`).
  public static let tipStyle = PopoverTipStyle.apple

  /// The bubble, its tip included.
  public var frame: CGRect
  /// Where the bubble sits next to the anchor: the asked side, or the other one when only that one has room; with room on
  /// neither, the roomier one, moved onto the screen (it may then cover part of its anchor).
  public var placement: Edge
  /// The bubble's edge carrying the tip (the one facing the anchor).
  public var side: Edge
  public var tip: PopoverBubbleTip

  /// Next to `anchor` on `preferred` (its tip at the anchor's middle), slid along to stay on `screen`. Beside it (leading
  /// or trailing), `lowest` is the lowest its bottom may sit (a popover from a row at the bottom of another popover, level
  /// with that one's bottom): it slides up, its tip still at the anchor's middle and on its edge's flat part.
  public static func place(body: CGSize, anchor a: CGRect, screen s: CGRect, preferred: Edge, cornerRadius: CGFloat,
                           lowest: CGFloat? = nil) -> Self {
    let style = tipStyle
    let t = style.length, margin = PopoverBubbleMetrics.screenMargin
    func opposite(_ e: Edge) -> Edge {
      switch e {
      case .top: .bottom
      case .bottom: .top
      case .leading: .trailing
      case .trailing: .leading
      }
    }
    func fits(_ e: Edge) -> Bool {
      switch e {
      case .bottom: a.minY - t - body.height >= s.minY + margin
      case .top: a.maxY + t + body.height <= s.maxY - margin
      case .leading: a.minX - t - body.width >= s.minX + margin
      case .trailing: a.maxX + t + body.width <= s.maxX - margin
      }
    }
    func room(_ e: Edge) -> CGFloat {
      switch e {
      case .bottom: a.minY - s.minY
      case .top: s.maxY - a.maxY
      case .leading: a.minX - s.minX
      case .trailing: s.maxX - a.maxX
      }
    }
    func clamp(_ v: CGFloat, _ lo: CGFloat, _ hi: CGFloat) -> CGFloat { max(lo, min(v, hi)) }
    // The side asked for if it has room, else the other if that has; with room on neither, the roomier one, kept on screen
    // (macOS used to push such a window off the menu bar; ours keep their place exactly).
    let flipped = opposite(preferred)
    let placement = fits(preferred) ? preferred : fits(flipped) ? flipped : room(flipped) > room(preferred) ? flipped : preferred
    // A soft tip needs the edge's flat part on both sides of its point (a continuous corner is flat from 0.8 radii in);
    // off it, the nearer corner is the tip.
    let flat = cornerRadius * 0.8 + style.halfWidth
    let frame: CGRect, side: Edge, offset: CGFloat, along: CGFloat
    switch placement {
    case .bottom, .top:
      let x = clamp(a.midX - body.width / 2, s.minX + margin, s.maxX - margin - body.width)
      let natural = placement == .bottom ? a.minY - t - body.height : a.maxY
      let y = fits(placement) ? natural : clamp(natural, s.minY + margin, s.maxY - margin - body.height - t)
      frame = CGRect(x: x, y: y, width: body.width, height: body.height + t)
      side = placement == .bottom ? .top : .bottom
      offset = a.midX - x
      along = body.width
    case .leading, .trailing:
      // Raised to `lowest`, never so far that its tip leaves the flat part.
      let floor = lowest.map { min($0, a.midY - flat - 0.5) } ?? -.infinity
      let y = clamp(a.midY - body.height / 2, max(s.minY + margin, floor), s.maxY - margin - body.height)
      let natural = placement == .trailing ? a.maxX : a.minX - t - body.width
      let x = fits(placement) ? natural : clamp(natural, s.minX + margin, s.maxX - margin - body.width - t)
      frame = CGRect(x: x, y: y, width: body.width + t, height: body.height)
      side = placement == .trailing ? .leading : .trailing
      offset = y + body.height - a.midY
      along = body.height
    }
    let tip: PopoverBubbleTip = offset >= flat && offset <= along - flat ? .centered(offset) : .corner(atEnd: offset > along / 2)
    return .init(frame: frame, placement: placement, side: side, tip: tip)
  }
}

private struct DewPopoverCloseKey: EnvironmentKey {
  static let defaultValue: (@MainActor () -> Void)? = nil
}

public extension EnvironmentValues {
  /// Inside a `dewPopover`: closes it (nil elsewhere) (SwiftUI's `dismiss` there belongs to what showed it, not to the popover).
  var dewPopoverClose: (@MainActor () -> Void)? {
    get { self[DewPopoverCloseKey.self] }
    set { self[DewPopoverCloseKey.self] = newValue }
  }
}


/// A popover's SwiftUI content (`DewPopover.contentViewController`) whose size is its content's (`sizingOptions`
/// `.preferredContentSize`). `NSHostingController` works its `preferredContentSize` out when it's read and tells no one
/// it changed (no KVO, no setter), so the popover kept the size it last read: picked up when the presenting view drew
/// again, which could come before its content had changed (a new workspace's icon picker, its settings' height, the
/// picker cut at the top and bottom until a hover redrew the title). This one tells its popover after each of its
/// layout passes, where SwiftUI has the new size, and the popover places itself again if it changed.
public final class DewPopoverHostingController<Content: View>: NSHostingController<Content>, DewPopoverSizedContent {
  public var contentLaidOut: (@MainActor () -> Void)?

  public override init(rootView: Content) {
    super.init(rootView: rootView)
    sizingOptions = .preferredContentSize
  }

  @available(*, unavailable)
  @MainActor required dynamic init?(coder: NSCoder) { fatalError() }

  public override func viewDidLayout() {
    super.viewDidLayout()
    contentLaidOut?()
  }
}

/// Content that says when its size may have changed (`DewPopoverHostingController`).
@MainActor
public protocol DewPopoverSizedContent: AnyObject {
  var contentLaidOut: (@MainActor () -> Void)? { get set }
}

/// Dew's own popover: what `NSPopover` does for Dew, in our glass (above). The same calls as `NSPopover` (behaviour,
/// animation, delegate, content, show, close), so a caller only changes the type; its delegate hears
/// `popoverWillShow`, `popoverDidShow`, `popoverWillClose` and `popoverDidClose` as `NSPopover`'s would.
///
/// Like AppKit's: `.transient` closes on a click anywhere outside it (in Dew or another app), on Esc and when Dew goes to
/// the background; `.semitransient` on a click elsewhere in Dew and on Esc; `.applicationDefined` only when told. The
/// click that closes it still goes on to what's under it, except a click on what it points at (its button): that one
/// only closes it, so a second click on the button closes it and a third opens it again, as in Dew 0.0.102
/// (`anchorClickOnlyCloses`). Its window
/// takes the keyboard when it shows, as `PanelKeyboard` allows (with Dew behind another app it would take the Mac's),
/// VoiceOver reads it as a popover, and it goes with the window it was shown from.
@MainActor
public final class DewPopover: NSObject {
  /// The bubble's corners: the folder peek's (concentric with the sidebar's pills, 6 pt in).
  public static let cornerRadius: CGFloat = Metrics.tabRowCornerRadius + 6
  /// Around the bubble in its shadow's window: as far as the page rows' shadow reaches (`EmbossedEdges`).
  static var margin: CGFloat { EmbossedEdges.shadowMaskReach }

  public var behavior: NSPopover.Behavior = .applicationDefined { didSet { if isShown, !closing { watch() } } }
  public var animates = true
  /// A left click on what it points at only closes it. Off for an anchor that is more than its button (a workspace's whole
  /// title, a row, the top bar, a page's text): that click closes it and goes on (`dewPopover`'s
  /// `anchorClickPassesThrough`); a button there keeps it from opening it again itself (`closedAt`).
  public var anchorClickOnlyCloses = true
  public weak var delegate: NSPopoverDelegate?
  public var contentViewController: NSViewController? {
    didSet {
      guard oldValue !== contentViewController else { return }
      sizeObservation = nil
      (oldValue as? DewPopoverSizedContent)?.contentLaidOut = nil
      if isShown, !closing { install() }
    }
  }
  /// Beside its anchor, how far below the anchor's bottom its own bottom may sit at most (nil: centred on the anchor).
  public var lowestBelowAnchor: CGFloat? { didSet { if isShown, oldValue != lowestBelowAnchor { place() } } }
  /// Its content's size; zero takes the content's own (its preferred size, else what fits it).
  public var contentSize: NSSize = .zero { didSet { if isShown { place() } } }
  /// Its window's look; nil takes the look of the view it points at.
  public var appearance: NSAppearance? {
    didSet {
      guard let window else { return }
      window.appearance = appearance ?? positioningView?.effectiveAppearance
      shadow?.appearance = window.appearance
    }
  }
  /// From `show` until it has closed (through its closing animation).
  public private(set) var isShown = false

  /// Its window while it shows.
  public var window: NSWindow? { isShown ? panel : nil }
  /// What it points at, in the view it was shown from (`NSPopover`'s): set again when that view's layout moves it.
  public var positioningRect = NSRect.zero { didSet { if positioningRect != oldValue { reposition() } } }

  private var panel: DewPopoverWindow?
  /// The bubble's shadow, in a window of its own under the panel that takes no clicks: a click next to the bubble goes
  /// to what's under it, as with AppKit's popover, whose shadow is the window server's.
  private var shadow: DewBubbleShadowWindow?
  private var frameView: DewPopoverFrameView?
  private weak var positioningView: NSView?
  private var preferredSide = Edge.bottom
  private var closing = false
  /// Bumped by each close, so an older close's animation ending doesn't end a later showing.
  private var closeCount = 0
  private var monitors: [Any] = []
  private var observers: [NSObjectProtocol] = []
  /// Its parent window closing closes it.
  private var parentObserver: NSObjectProtocol?
  private var sizeObservation: NSKeyValueObservation?
  /// Where it was last placed while showing: placing it again the same (its content laid out again for a hover, say)
  /// does nothing while its window is still there (`place()`).
  private var placed: DewPopoverLayout?
  /// How many times it placed itself (`DewPopoverTests`).
  private(set) var placements = 0

  public override init() { super.init() }

  /// Whether it took the keyboard as it showed (`PanelKeyboard`): false while it shows without it.
  public private(set) var tookKeyboard = false

  /// `NSPopover`'s: `edge` is an edge of `rect` in `view`'s own coordinates (`minY` is the top in a flipped view).
  /// `personAsked`: the person asked for it from another app (`PanelKeyboard`, rule 4: the menu-bar icon's).
  public func show(relativeTo rect: NSRect, of view: NSView, preferredEdge edge: NSRectEdge, personAsked: Bool = false) {
    let side: Edge = switch edge {
    case .minX: .leading
    case .maxX: .trailing
    case .minY: view.isFlipped ? .top : .bottom
    case .maxY: view.isFlipped ? .bottom : .top
    @unknown default: .bottom
    }
    show(relativeTo: rect, of: view, side: side, personAsked: personAsked)
  }

  /// Shows it on `side` of `rect` (in `view`), as on screen: `.bottom` hangs it below, `.trailing` puts it to the right.
  /// It takes the keyboard only as `PanelKeyboard` says: shown by an agent while Dew is behind, it doesn't show at all
  /// (its delegate hears it close, so a binding goes back), and the agent's command fails.
  public func show(relativeTo rect: NSRect, of view: NSView, side: Edge, personAsked: Bool = false) {
    guard let parent = view.window, contentViewController != nil else { return }
    if closing { finishClose() }
    if isShown {
      positioningView = view
      positioningRect = rect
      preferredSide = side
      place()
      return
    }
    let keyboard = PanelKeyboard.decide(opener: parent, personAsked: personAsked)
    if keyboard == .refuse {
      PanelKeyboard.refuse("a popover")
      refused()
      return
    }
    positioningView = view
    positioningRect = rect
    preferredSide = side
    isShown = true
    tookKeyboard = keyboard == .take
    delegate?.popoverWillShow?(note(NSPopover.willShowNotification))
    let panel = self.panel ?? makePanel()
    let shadow = self.shadow ?? DewBubbleShadowWindow()
    self.shadow = shadow
    panel.appearance = appearance ?? view.effectiveAppearance
    shadow.appearance = panel.appearance
    install()
    place()
    let fades = animates && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    for window in [shadow, panel] as [NSWindow] {
      window.alphaValue = fades ? 0 : 1
      window.level = parent.level
      parent.addChildPanel(window, ordered: .above)
    }
    panel.order(.above, relativeTo: shadow.windowNumber)
    panel.fading = false
    // Key: PanelKeyboard decided. Without the keyboard it's already ordered in, as its parent's child.
    if keyboard == .take { panel.makeKeyAndOrderFront(nil) }
    watch()
    parentObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent,
                                                            queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { self?.closeNow() }
    }
    NSAccessibility.post(element: panel, notification: .created)
    guard fades else {
      delegate?.popoverDidShow?(note(NSPopover.didShowNotification))
      return
    }
    let count = closeCount
    NSAnimationContext.runAnimationGroup({ context in
      context.duration = Motion.duration(0.12)
      panel.animator().alphaValue = 1
      shadow.animator().alphaValue = 1
    }, completionHandler: { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.isShown, !self.closing, self.closeCount == count else { return }
        self.delegate?.popoverDidShow?(self.note(NSPopover.didShowNotification))
      }
    })
  }

  /// Not shown (`PanelKeyboard`'s refusal): its delegate hears it close on the next turn, outside the SwiftUI update that
  /// may have shown it, unless it was shown since. Held until then: an owner that keeps a popover only once it's shown
  /// (the translator's) has let it go by then, and its binding would stay "open".
  private func refused() {
    let count = closeCount
    DispatchQueue.main.async { [self] in
      MainActor.assumeIsolated {
        guard !self.isShown, self.closeCount == count else { return }
        self.delegate?.popoverWillClose?(self.note(NSPopover.willCloseNotification))
        self.delegate?.popoverDidClose?(self.note(NSPopover.didCloseNotification))
      }
    }
  }

  /// `NSPopover`'s `performClose`: no delegate here can refuse, so the same as `close`.
  public func performClose(_ sender: Any?) { close() }

  /// Closes it (animated unless `animates` is off). Closing already: ends now if `animates` was turned off.
  public func close() {
    guard isShown else { return }
    if closing {
      if !animates { finishClose() }
      return
    }
    closing = true
    closeCount &+= 1
    unwatch()
    delegate?.popoverWillClose?(note(NSPopover.willCloseNotification))
    guard closing else { return }   // the delegate showed it again
    // Gone for the person from here, through its fade: no new click on it, the keyboard to its window (past a popover
    // fading out too). Not `ignoresMouseEvents`: set at all, it stops clicks on its clear parts going through for good.
    if let panel {
      panel.fading = true
      var parent = panel.parent
      while let fadingToo = parent as? DewPopoverWindow, fadingToo.fading { parent = fadingToo.parent }
      // Key: it had the keyboard, so its parent keeps it in Dew.
      if panel.isKeyWindow, let parent, parent.isVisible { parent.makeKey() }
    }
    guard let panel, animates, panel.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      finishClose()
      return
    }
    let count = closeCount, shadow = self.shadow
    // Holds itself until it's out, even if its owner lets it go now.
    NSAnimationContext.runAnimationGroup({ context in
      context.duration = Motion.duration(0.1)
      panel.animator().alphaValue = 0
      shadow?.animator().alphaValue = 0
    }, completionHandler: {
      MainActor.assumeIsolated {
        guard self.closing, self.closeCount == count else { return }
        self.finishClose()
      }
    })
  }

  /// Closes it at once, with no animation.
  public func closeNow() {
    let animated = animates
    animates = false
    close()
    animates = animated
  }

  /// Places it again (the view it points at moved, or its content's size changed).
  public func reposition() { if isShown, !closing { place() } }

  private func finishClose() {
    guard closing else { return }
    closing = false
    isShown = false
    tookKeyboard = false
    if let parentObserver { NotificationCenter.default.removeObserver(parentObserver) }
    parentObserver = nil
    if let panel {
      let parent = panel.parent
      // Key: it had the keyboard, so its parent keeps it in Dew.
      if panel.isKeyWindow, let parent, parent.isVisible { parent.makeKey() }
      for window in [panel, shadow].compactMap({ $0 }) as [NSWindow] {
        parent?.removeChildWindow(window)
        window.orderOut(nil)
      }
      // Its content leaves the window, as it leaves AppKit's popover's (SwiftUI's `onDisappear`).
      frameView?.setContent(nil)
    }
    sizeObservation = nil
    (contentViewController as? DewPopoverSizedContent)?.contentLaidOut = nil
    placed = nil
    delegate?.popoverDidClose?(note(NSPopover.didCloseNotification))
  }

  private func note(_ name: Notification.Name) -> Notification { Notification(name: name, object: self) }

  // MARK: The window

  private func makePanel() -> DewPopoverWindow {
    let panel = DewPopoverWindow()
    let frameView = DewPopoverFrameView(margin: 0)
    panel.contentView = frameView
    panel.onCancel = { [weak self] in
      guard let self, self.behavior != .applicationDefined else { return }
      self.close()
    }
    self.panel = panel
    self.frameView = frameView
    return panel
  }

  private func install() {
    guard let frameView, let controller = contentViewController else { return }
    frameView.setContent(controller.view)
    // A size set on the controller (AppKit's setter posts KVO); SwiftUI content tells its own (`DewPopoverSizedContent`).
    sizeObservation = controller.observe(\.preferredContentSize, options: [.new]) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.reposition() }
    }
    (controller as? DewPopoverSizedContent)?.contentLaidOut = { [weak self] in self?.reposition() }
  }

  /// The content's size: `contentSize` when set, else its controller's preferred size, else what fits it.
  private func bodySize() -> NSSize {
    if contentSize.width > 0, contentSize.height > 0 { return contentSize }
    guard let controller = contentViewController else { return .zero }
    let preferred = controller.preferredContentSize
    if preferred.width > 0, preferred.height > 0 { return preferred }
    let fitting = controller.view.fittingSize
    if fitting.width > 0, fitting.height > 0 { return fitting }
    return controller.view.frame.size
  }

  private func place() {
    guard let panel, let frameView, let view = positioningView, let parent = view.window else { return }
    let anchor = parent.convertToScreen(view.convert(positioningRect, to: nil))
    let screen = (parent.screen ?? NSScreen.main)?.visibleFrame ?? anchor.insetBy(dx: -2000, dy: -2000)
    let body = bodySize()
    let layout = DewPopoverLayout.place(body: body, anchor: anchor, screen: screen, preferred: preferredSide,
                                        cornerRadius: Self.cornerRadius, lowest: lowestBelowAnchor.map { anchor.minY - $0 })
    // The window's view at the window's size, whatever AppKit did: resized from inside its own layout pass (its content
    // laid out at a new size, `DewPopoverSizedContent`), its view took the change twice, 60 → 260 pt for a 60 → 160 pt
    // window, and the bubble's glass and rim, drawn from its top, ended above the content. AppKit logs that resize as
    // layout recursion ("It's not legal to call -layoutSubtreeIfNeeded on a view which is already being laid out", once)
    // and says it may break; the double take is that. Placing it on the next run-loop turn has neither, but draws a
    // frame at the old size (the picker cut off): the fallback if a later macOS stops allowing this. The second take can
    // land after this placement, so it's checked on every call, before the early return: the content's next layout pass
    // brings it here.
    func fitView() {
      let windowSize = panel.contentRect(forFrameRect: panel.frame).size
      if frameView.frame != CGRect(origin: .zero, size: windowSize) { frameView.frame = CGRect(origin: .zero, size: windowSize) }
    }
    fitView()
    // The window where the layout puts it, within AppKit's rounding: it puts a window on whole points (190.75 pt wide →
    // 191, also on 2x screens), so the frames are never equal. Not the frame it had after the last placement: a shrink's
    // setFrame displays at once, and in that pass AppKit resizes the window from its view's constraints (60 → 100 pt),
    // so that frame was already wrong and the next pass returned early. Moved by something else (a screen change) or
    // resized that way, it's placed again.
    let frame = panel.frame, target = layout.frame
    let there = abs(frame.minX - target.minX) < 1 && abs(frame.minY - target.minY) < 1
      && abs(frame.maxX - target.maxX) < 1 && abs(frame.maxY - target.maxY) < 1
    guard layout != placed || !there else { return }
    placed = layout
    placements += 1
    frameView.apply(layout, body: body, cornerRadius: Self.cornerRadius)
    if panel.frame != layout.frame { panel.setFrame(layout.frame, display: true) }
    fitView()
    let shape = PopoverBubbleShape(side: layout.side, tip: layout.tip, cornerRadius: Self.cornerRadius, style: DewPopoverLayout.tipStyle)
    shadow?.show(shape, bubble: layout.frame, margin: Self.margin)
  }

  // MARK: What closes it

  private func watch() {
    unwatch()
    guard behavior != .applicationDefined else { return }
    let downs: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
    // Pointer action: none — a click outside a popover closes it
    if let local = NSEvent.addLocalMonitorForEvents(matching: downs, handler: { [weak self] event in
      let onAnchor = MainActor.assumeIsolated { self?.mouseDown(event) ?? false }
      return onAnchor ? nil : event
    }) { monitors.append(local) }
    guard behavior == .transient else { return }
    // Pointer action: none — a click in another app closes a transient popover
    if let global = NSEvent.addGlobalMonitorForEvents(matching: downs, handler: { [weak self] _ in
      MainActor.assumeIsolated { self?.close() }
    }) { monitors.append(global) }
    observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                                            queue: nil) { [weak self] _ in
      MainActor.assumeIsolated { self?.close() }
    })
  }

  private func unwatch() {
    for monitor in monitors { NSEvent.removeMonitor(monitor) }
    monitors = []
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    observers = []
  }

  /// A press in Dew: outside the bubble (its shadow's room counts as outside) and outside any window it put up itself
  /// (a popover from inside it, a child of its window) closes it. True: the press was a left click on what it points at,
  /// which only closes it (dropped, with its drags and release): it went on to the button, whose action opened it again
  /// (Dew 0.0.103 to now: a second click on the translator left it open). Opening still (its fade), it closes the same.
  @discardableResult
  func mouseDown(_ event: NSEvent) -> Bool {
    guard isShown, !closing, let panel else { return false }
    var window = event.window
    while let w = window, w !== panel { window = w.parent }
    if window == nil {
      let onAnchor = anchorClickOnlyCloses && isOnAnchor(event)
      close()
      if onAnchor { Self.dropRelease() }
      return onAnchor
    }
    if event.window === panel, frameView?.bubbleContains(event.locationInWindow) == false { close() }
    return false
  }

  /// A left press (not a control-click, the context menu's) on the visible part of `positioningRect`, in its view's window.
  private func isOnAnchor(_ event: NSEvent) -> Bool {
    guard event.type == .leftMouseDown, !event.modifierFlags.contains(.control), let view = positioningView,
          let window = view.window, event.window === window
    else { return false }
    let rect = positioningRect.intersection(view.visibleRect)
    return !rect.isEmpty && view.convert(rect, to: nil).contains(event.locationInWindow)
  }

  /// The dropped press's drags and release go nowhere either (a release alone could still reach the button). Ends at that
  /// release, or at the next press should the release never come here.
  private static func dropRelease() {
    @MainActor final class Monitor { var token: Any? }
    let monitor = Monitor()
    let type = (drag: NSEvent.EventType.leftMouseDragged, up: NSEvent.EventType.leftMouseUp)
    // Pointer action: none — the closing click's drags and release go nowhere
    monitor.token = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) { event in
      let kind = event.type
      if kind == type.drag { return nil }
      MainActor.assumeIsolated {
        if let token = monitor.token { NSEvent.removeMonitor(token) }
        monitor.token = nil
      }
      return kind == type.up ? nil : event
    }
  }
}

/// A `DewPopover`'s window: borderless and see-through (the bubble draws its own glass and shadow); it takes the
/// keyboard without making Dew's window give up being the main one, and Esc asks it to close.
final class DewPopoverWindow: NSPanel {
  var onCancel: (() -> Void)?

  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    isOpaque = false
    backgroundColor = .clear
    hasShadow = false
    isReleasedWhenClosed = false
    hidesOnDeactivate = false
    animationBehavior = .none
    collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .transient]
    setAccessibilityRole(.popover)
  }

  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }
  /// Where it's placed, exactly: macOS keeps a window below the menu bar, and a bubble near the screen's top (Workspace
  /// Settings beside the sidebar's title) moved off its tip.
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  override func cancelOperation(_ sender: Any?) { onCancel?() }

  /// Closing (its fade, `DewPopover.close`): it takes no new click.
  var fading = false { didSet { if !fading { pressing = false } } }
  /// A press on it is under way (its release still to come).
  private var pressing = false

  // Pointer action: none — closing (its fade), it takes no new click; a press begun before still gets its release
  override func sendEvent(_ event: NSEvent) {
    switch event.type {
    case .leftMouseDown, .rightMouseDown, .otherMouseDown:
      if fading { return }
      pressing = true
    case .leftMouseUp, .rightMouseUp, .otherMouseUp:
      if fading, !pressing { return }
      pressing = false
    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      if fading, !pressing { return }
    case .scrollWheel, .mouseMoved:
      if fading { return }
    default: break
    }
    super.sendEvent(event)
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
      onCancel?()
    } else {
      super.keyDown(with: event)
    }
  }
}

/// The window's view: the bubble's shadow and glass, the content cut to the bubble, and the thin edge line over it.
final class DewPopoverFrameView: NSView {
  private let margin: CGFloat
  private let chrome = NSHostingView(rootView: DewPopoverChrome())
  /// The bubble's rect: the content in it, cut to the bubble's shape.
  private let clip = NSView()
  private let rim = DewPopoverRimView(rootView: DewPopoverChrome(part: .rim))
  private let mask = CAShapeLayer()
  private var content: NSView?
  private var placed: DewPopoverLayout?
  private var body = CGSize.zero
  private var bubblePath: CGPath?

  init(margin: CGFloat) {
    self.margin = margin
    super.init(frame: .zero)
    chrome.sizingOptions = []
    rim.sizingOptions = []
    for view in [chrome, rim] as [NSView] {
      view.autoresizingMask = [.width, .height]
      view.frame = bounds
    }
    clip.wantsLayer = true
    clip.layer?.mask = mask
    addSubview(chrome)
    addSubview(clip)
    addSubview(rim)
  }

  @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

  func setContent(_ view: NSView?) {
    guard view !== content else { return }
    content?.removeFromSuperview()
    content = view
    guard let view else { return }
    view.autoresizingMask = []
    clip.addSubview(view)
    needsLayout = true
  }

  func apply(_ layout: DewPopoverLayout, body: CGSize, cornerRadius: CGFloat) {
    guard layout != placed || body != self.body else { return }
    placed = layout
    self.body = body
    let shape = PopoverBubbleShape(side: layout.side, tip: layout.tip, cornerRadius: cornerRadius, style: DewPopoverLayout.tipStyle)
    let size = layout.frame.size
    chrome.rootView = DewPopoverChrome(shape: shape, size: size, margin: margin)
    rim.rootView = DewPopoverChrome(shape: shape, size: size, margin: margin, part: .rim)
    // The shape is drawn top-down; this view's layers aren't flipped.
    var flip = CGAffineTransform(translationX: 0, y: size.height).scaledBy(x: 1, y: -1)
    bubblePath = shape.path(in: CGRect(origin: .zero, size: size)).cgPath.copy(using: &flip)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard let layout = placed else { return }
    let size = layout.frame.size
    let t = DewPopoverLayout.tipStyle.length
    // Its glass and rim fill it: not left to autoresizing, which a resize in a layout pass applied twice.
    for view in [chrome, rim] as [NSView] where view.frame != bounds { view.frame = bounds }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    clip.frame = CGRect(x: margin, y: margin, width: size.width, height: size.height)
    mask.frame = clip.bounds
    mask.path = bubblePath
    CATransaction.commit()
    // The body is the bubble without its tip; the content's fill reaches into the tip (`popoverFill`'s bleed).
    let origin: CGPoint = switch layout.side {
    case .top, .trailing: .zero
    case .bottom: CGPoint(x: 0, y: t)
    case .leading: CGPoint(x: t, y: 0)
    }
    content?.frame = CGRect(origin: origin, size: body)
  }

  /// Whether `point` (in the window) is on the bubble.
  func bubbleContains(_ point: NSPoint) -> Bool {
    guard let bubblePath else { return false }
    let p = clip.convert(point, from: nil)
    return bubblePath.contains(p)
  }

  /// Clicks in the shadow's room go nowhere (and close it, `DewPopover.mouseDown`).
  override func hitTest(_ point: NSPoint) -> NSView? {
    guard let superview else { return nil }
    return bubbleContains(superview.convert(point, to: nil)) ? super.hitTest(point) : nil
  }
}

/// The bubble's own drawing: our glass under the content; over it the thin edge line and the page rows' emboss light
/// (`EmbossedEdges`: along the top and down the right side of the body); or its shadow, in its own window.
///
/// The shadow is the page rows' own (`EmbossedEdges`: blurred 1.5 pt, 1.25 pt down, 0.75 pt right), as the workspace
/// drop-down's (18 Nov: shadows aren't equal all round, they go towards the bottom; no contact line or
/// lift round raised glass), outside the bubble only (a shadow under the glass would show through it and grey it).
struct DewPopoverChrome: View {
  enum Part { case glass, rim, shadow }
  var shape = PopoverBubbleShape(side: .top, tip: .centered(0), cornerRadius: 0)
  var size = CGSize.zero
  var margin: CGFloat = 0
  var part = Part.glass
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    let dark = colorScheme == .dark
    Group {
      switch part {
      case .glass: Color.clear.liquidGlass(in: shape).environment(\.maxGlassContrastEdgeOver, true)
      case .rim:
        Color.clear.maxGlassRim(shape)
          .overlay {
            // The emboss light on the bubble's body, as on the page rows; none where the tip joins it (a line across the
            // tip's base, or a corner arc inside a corner tail's glass).
            Canvas { context, size in
              EmbossedEdges.drawLight(in: context, rect: PopoverTipArea.body(of: shape, in: CGRect(origin: .zero, size: size)),
                                      cornerRadius: shape.cornerRadius, dark: dark)
            }
              .mask {
                Rectangle().overlay {
                  PopoverTipArea(bubble: shape).fill(Color.black)
                    .overlay { PopoverTipArea(bubble: shape).stroke(Color.black, lineWidth: 3) }
                    .blendMode(.destinationOut)
                }
              }
          }
          .overlay {
            // Increase Contrast's edge (`MaxGlassRecipe.contrast`) over the content, on our own glass only: the glass's own
            // edge would lie under the content's fill here (the fill is the content's `popoverFill`, not the glass's) and
            // all but vanish, so the glass layer leaves it to this one (`maxGlassContrastEdgeOver`).
            if MaxGlassRim.drawn(mode: MaxGlass.mode, backdrop: MaxGlassBackdrop.shared.backdrop),
               let contrast = MaxGlassRecipe.contrast(increase: MaxGlassDisplay.shared.increaseContrast, dark: dark,
                                                      reduceTransparency: MaxGlassDisplay.shared.reduceTransparency) {
              shape.stroke(Color(white: contrast.edgeWhite, opacity: contrast.edgeAlpha), lineWidth: contrast.edgeWidth * 2)
                .clipShape(shape)
            }
          }
      case .shadow:
        shape.fill(Color.black.opacity(EmbossedEdges.shadowOpacity(dark: dark)))
          .blur(radius: EmbossedEdges.shadowBlur)
          .offset(x: EmbossedEdges.shadowOffset.width, y: EmbossedEdges.shadowOffset.height)
          .maskedOutside(reach: margin) { shape.fill(Color.black) }
      }
    }
    .frame(width: size.width, height: size.height)
    .padding(margin)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    // The bubble's sides are the screen's left and right (`PopoverBubbleShape`), whatever the language's direction.
    .environment(\.layoutDirection, .leftToRight)
    .environment(\.maxGlassOverDesktop, false)
    .environment(\.maxGlassWallpaperWindow, false)
    .accessibilityHidden(true)
  }
}

/// The bubble's shadow window: borderless, see-through, under the bubble's own, and never takes a click (`DewPopover`).
final class DewBubbleShadowWindow: NSPanel {
  private let host = NSHostingView(rootView: DewPopoverChrome(part: .shadow))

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
    setAccessibilityElement(false)
    host.sizingOptions = []
    contentView = host
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
  /// Exactly round the bubble: macOS kept it below the menu bar, 20 pt off the bubble near the screen's top, and its cut
  /// no longer met the bubble (a shadow under the glass's top, a ghost of its outline below).
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

  /// Round `bubble` (screen points), `margin` out on every side.
  func show(_ shape: PopoverBubbleShape, bubble: CGRect, margin: CGFloat) {
    host.rootView = DewPopoverChrome(shape: shape, size: bubble.size, margin: margin, part: .shadow)
    let frame = bubble.insetBy(dx: -margin, dy: -margin)
    if self.frame != frame { setFrame(frame, display: true) }
  }
}

/// The edge line's view: never takes a click.
final class DewPopoverRimView: NSHostingView<DewPopoverChrome> {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// MARK: - SwiftUI

private struct DewPopoverFilledKey: PreferenceKey {
  static let defaultValue = false
  static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

extension View {
  /// Marks a popover's content as filling itself (`popoverFill`), so `dewPopoverFallbackFill` adds none.
  func dewPopoverFilled() -> some View { preference(key: DewPopoverFilledKey.self, value: true) }
}

/// The frame's frost in the theme's background colour (or the window colour without a theme) behind a popover's content
/// that has no `popoverFill` of its own, as every Dew popover on our glass has one.
private struct DewPopoverFallbackFill: ViewModifier {
  @Environment(Palette.self) private var palette: Palette?

  func body(content: Content) -> some View {
    content.backgroundPreferenceValue(DewPopoverFilledKey.self) { filled in
      if !filled { Color.clear.popoverFill(palette?.background ?? Color(nsColor: .windowBackgroundColor)) }
    }
  }
}

/// What shows the popover: an anchor view behind the presenting view, while it's asked for.
private struct DewPopoverPresenter<Content: View>: View {
  let isPresented: Binding<Bool>
  let arrowEdge: Edge
  let anchorClickPassesThrough: Bool
  var lowestBelowAnchor: CGFloat?
  let staysWhileDewIsBehind: Bool
  let content: () -> Content
  /// The presenting view's, handed on (a SwiftUI popover's content inherits it).
  @Environment(\.self) private var environment

  var body: some View {
    let close: @MainActor () -> Void = { [isPresented] in if isPresented.wrappedValue { isPresented.wrappedValue = false } }
    DewPopoverAnchor(isPresented: isPresented, arrowEdge: arrowEdge, anchorClickPassesThrough: anchorClickPassesThrough,
                     lowestBelowAnchor: lowestBelowAnchor, staysWhileDewIsBehind: staysWhileDewIsBehind, dark: environment.colorScheme == .dark,
                     content: AnyView(content()
                       .modifier(DewPopoverFallbackFill())
                       .environment(\.maxGlassOverDesktop, false)
                       .environment(\.maxGlassWallpaperWindow, false)
                       .environment(\.maxGlassParked, false)
                       .environment(\.dewPopoverClose, close)
                       .environment(\.self, environment)))
  }
}

private struct DewPopoverAnchor: NSViewRepresentable {
  let isPresented: Binding<Bool>
  let arrowEdge: Edge
  let anchorClickPassesThrough: Bool
  let lowestBelowAnchor: CGFloat?
  let staysWhileDewIsBehind: Bool
  let dark: Bool
  let content: AnyView

  func makeNSView(context: Context) -> DewPopoverAnchorView { DewPopoverAnchorView() }

  func updateNSView(_ view: DewPopoverAnchorView, context: Context) {
    let coordinator = context.coordinator
    coordinator.isPresented = isPresented
    coordinator.arrowEdge = arrowEdge
    coordinator.anchorClickPassesThrough = anchorClickPassesThrough
    coordinator.lowestBelowAnchor = lowestBelowAnchor
    coordinator.staysWhileDewIsBehind = staysWhileDewIsBehind
    coordinator.dark = dark
    coordinator.content = content
    view.changed = { [weak coordinator, weak view] in
      guard let coordinator, let view else { return }
      coordinator.anchorChanged(view)
    }
    coordinator.update(anchor: view)
  }

  static func dismantleNSView(_ view: DewPopoverAnchorView, coordinator: Coordinator) {
    view.changed = nil
    coordinator.dismantle()
  }

  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor
  final class Coordinator: NSObject, NSPopoverDelegate {
    var isPresented: Binding<Bool>?
    var arrowEdge = Edge.bottom
    var anchorClickPassesThrough = false
    var lowestBelowAnchor: CGFloat?
    /// Stays open while another app is in front (`.semitransient`): a click elsewhere in Dew still closes it.
    var staysWhileDewIsBehind = false
    var dark = false
    var content = AnyView(EmptyView())
    private var popover: DewPopover?
    private var hosting: DewPopoverHostingController<AnyView>?

    func update(anchor: DewPopoverAnchorView) {
      let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      if let popover, let hosting {
        hosting.rootView = content
        if popover.appearance?.name != appearance?.name { popover.appearance = appearance }
        popover.anchorClickOnlyCloses = !anchorClickPassesThrough
        popover.lowestBelowAnchor = lowestBelowAnchor
        if popover.behavior != behavior { popover.behavior = behavior }
        popover.positioningRect = anchor.bounds
        popover.reposition()
        return
      }
      // Laid out before it's in a window: shown once it is (`DewPopoverAnchorView.changed`).
      guard anchor.window != nil else { return }
      let hosting = DewPopoverHostingController(rootView: content)
      let popover = DewPopover()
      popover.behavior = behavior
      popover.anchorClickOnlyCloses = !anchorClickPassesThrough
      popover.lowestBelowAnchor = lowestBelowAnchor
      popover.delegate = self
      popover.appearance = appearance
      popover.contentViewController = hosting
      self.popover = popover
      self.hosting = hosting
      popover.show(relativeTo: anchor.bounds, of: anchor, side: arrowEdge)
    }

    private var behavior: NSPopover.Behavior { staysWhileDewIsBehind ? .semitransient : .transient }

    /// The anchor got its window, or moved or changed size in it.
    func anchorChanged(_ anchor: DewPopoverAnchorView) {
      guard let popover else {
        update(anchor: anchor)
        return
      }
      // Moved without a new size: its bounds are the same, so place it again here.
      popover.positioningRect = anchor.bounds
      popover.reposition()
    }

    /// The presenting view went, or stopped asking for it: it closes without telling the binding (as SwiftUI's does).
    func dismantle() {
      popover?.delegate = nil
      popover?.close()
      popover = nil
      hosting = nil
    }

    func popoverWillClose(_ notification: Notification) {
      // Closed by a click outside, Esc or Dew going to the background: as with SwiftUI's, the binding hears it at once.
      if let isPresented, isPresented.wrappedValue { isPresented.wrappedValue = false }
    }
  }
}

/// The popover's anchor: no clicks; tells its coordinator when it gets a window or moves within it.
final class DewPopoverAnchorView: NSView {
  var changed: (@MainActor () -> Void)?
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { changed?() }
  }
  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    changed?()
  }
  override func setFrameOrigin(_ newOrigin: NSPoint) {
    super.setFrameOrigin(newOrigin)
    changed?()
  }
}

public extension View {
  /// A popover in Dew's own glass (`DewPopover`): Dew's `popover(isPresented:arrowEdge:)`. `arrowEdge`: the side of this
  /// view it comes out on. `lowestBelowAnchor`: beside this view, how far below its bottom the popover's bottom may sit at
  /// most (`DewPopover.lowestBelowAnchor`). `staysWhileDewIsBehind`: it doesn't close when another app comes in front
  /// (a system prompt it's waiting on).
  @ViewBuilder
  func dewPopover<Content: View>(isPresented: Binding<Bool>, arrowEdge: Edge, anchorClickPassesThrough: Bool = false,
                                 lowestBelowAnchor: CGFloat? = nil,
                                 staysWhileDewIsBehind: Bool = false,
                                 @ViewBuilder content: @escaping () -> Content) -> some View {
    background {
      if isPresented.wrappedValue {
        DewPopoverPresenter(isPresented: isPresented, arrowEdge: arrowEdge, anchorClickPassesThrough: anchorClickPassesThrough,
                            lowestBelowAnchor: lowestBelowAnchor, staysWhileDewIsBehind: staysWhileDewIsBehind, content: content)
      }
    }
  }

  /// For a popover's content shown by AppKit code (`DewPopover`'s own content controller): the frame's frost behind it
  /// unless it has a `popoverFill`, as `dewPopover` gives its content (`AgentStatusItem`'s panel).
  @ViewBuilder
  func dewPopoverFallbackFill() -> some View {
    modifier(DewPopoverFallbackFill())
  }
}
