// The AppKit twin's port of the small-glass pieces in DewCore's DesignSystem/Surfaces.swift and
// MaxGlass/MaxGlassView.swift: `NSWindow.addChildPanel` (word for word), `MaxGlassRimView`, the AppKit side of
// `MaxGlassRimOverlay`, and `MaxGlassContactRimView`, of `MaxGlassContactRimOverlay`. Both files import SwiftUI, so the twin leaves them out (scripts/twin-sources.py). A change there
// is ported here by hand.
import AppKit

public extension NSWindow {
  /// `addChildWindow`, then, in the max glass twin, tells the child's glass at once that it has an owner
  /// (`MaxGlassKeyLook.ownerDidChange`), so its first frame already has its owner's key look. Today's app: just
  /// `addChildWindow`.
  func addChildPanel(_ child: NSWindow, ordered place: NSWindow.OrderingMode) {
    addChildWindow(child, ordered: place)
    #if DEW_MAX_GLASS
    NotificationCenter.default.post(name: MaxGlassKeyLook.ownerDidChange, object: child)
    #endif
  }
}

#if DEW_MAX_GLASS
/// Apple's thin edge line on a small glass (`MaxGlassRim`: the tooltips, a page's hover card, a folder peek), over the
/// glass's fill so the fill can't wash it out: the twin's `MaxGlassRimOverlay`. A view the glass's size, laid over it
/// (above the glass view, so the fill view's alpha never dims it), that strokes `shape` two device pixels wide and keeps
/// the inner half, one device pixel on the shape's edge at any scale. Static: drawn again only when its size, look,
/// scale or the backdrop (⌃⌥⌘G) changes. None over Apple's glass, which draws its own, nor in the other arms.
@MainActor
public final class MaxGlassRimView: NSView {
  /// The glass's outline in this view's bounds (top-left, as the twin's flipped views draw it). nil: no line.
  public var shape: ((CGRect) -> CGPath)? { didSet { needsLayout = true } }

  private let line = CAShapeLayer()
  private let clip = CAShapeLayer()
  /// Whether the rim shows, read from the observable backdrop only in init and on a backdrop change, never in
  /// `layout()` (port rule 1).
  private var drawn = MaxGlassRim.drawn(mode: MaxGlass.mode, backdrop: MaxGlassBackdrop.shared.backdrop)

  public override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    let still: [String: CAAction] = ["path": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(), "hidden": NSNull(),
                                     "bounds": NSNull(), "position": NSNull()]
    line.actions = still
    clip.actions = still
    line.fillColor = nil
    line.mask = clip
    layer?.addSublayer(line)
    // A selector observer: the notification centre drops it when the view goes.
    NotificationCenter.default.addObserver(self, selector: #selector(backdropChanged), name: MaxGlassBackdrop.didChange,
                                           object: nil)
  }

  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError() }

  public override var isFlipped: Bool { true }
  public override func hitTest(_ point: NSPoint) -> NSView? { nil }
  public override func isAccessibilityElement() -> Bool { false }

  @objc private func backdropChanged() {
    drawn = MaxGlassRim.drawn(mode: MaxGlass.mode, backdrop: MaxGlassBackdrop.shared.backdrop)
    needsLayout = true
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  public override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    guard drawn, let shape, bounds.width > 0, bounds.height > 0 else {
      line.isHidden = true
      return
    }
    line.isHidden = false
    let path = shape(bounds)
    line.frame = bounds
    clip.frame = bounds
    line.path = path
    clip.path = path
    line.lineWidth = MaxGlassRim.lineWidth(displayScale: window?.backingScaleFactor ?? 2)
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let (white, alpha) = MaxGlassRim.colour(dark: dark)
    line.strokeColor = CGColor(gray: white, alpha: alpha)
  }
}
#endif

#if DEW_MAX_GLASS
/// Apple's lift round a glass that sits on the frame (the open workspace row, the title's circle, the embossed cards and
/// the update arrow's circle): its soft drop shadow (`MaxGlassRim.liftAlpha`, blurred `liftBlur`, `liftOffset` down) and
/// its dark contact line (`MaxGlassRim.contactAlpha`: the outer half of a stroke two device pixels wide, one device pixel
/// just outside the shape at any scale), both cut to the outside, so nothing of either lies on the glass (a shadow under a
/// translucent fill shows through it). The twin's `MaxGlassContactRimOverlay` (DewCore's MaxGlassView.swift): a view
/// `reach` points bigger than the glass all round (`frame(around:)`), laid beside it in the same superview. Static: its
/// layers are set again only when its size, the glass's outline, the look, the scale or the backdrop (⌃⌥⌘G) changes.
/// None over Apple's glass, which draws its own, nor in the other arms.
@MainActor
public final class MaxGlassContactRimView: NSView {
  /// How far past the glass it reaches (`MaxGlassRim.liftReach`: the blur three times over, plus the offset).
  public static var reach: CGFloat { MaxGlassRim.liftReach }
  /// Its frame for a glass whose frame is `glass`, in the same superview.
  public static func frame(around glass: CGRect) -> CGRect { glass.insetBy(dx: -reach, dy: -reach) }

  /// The glass's outline for its rect (this view's bounds less `reach` all round; top-left). nil: nothing drawn.
  public var shape: ((CGRect) -> CGPath)? { didSet { needsLayout = true } }

  private let root = CALayer()
  /// The lift and the line together, cut by `clip` to what lies outside the glass.
  private let outside = CALayer()
  private let lift = CAShapeLayer()
  private let line = CAShapeLayer()
  private let clip = CAShapeLayer()
  /// Whether it shows, read from the observable backdrop only in init and on a backdrop change, never in `layout()`
  /// (port rule 1).
  private var drawn = MaxGlassRim.drawn(mode: MaxGlass.mode, backdrop: MaxGlassBackdrop.shared.backdrop)

  public override init(frame: NSRect) {
    super.init(frame: frame)
    layer = root   // layer-hosting: AppKit never draws into it or moves its sublayers
    wantsLayer = true
    root.isGeometryFlipped = true   // top-left, like the owners' paths: the lift falls down
    root.masksToBounds = false
    let still: [String: CAAction] = ["path": NSNull(), "shadowPath": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(),
                                     "shadowOpacity": NSNull(), "hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
    for l in [outside, lift, line, clip] { l.actions = still }
    // No fill: the lift is drawn from its shadow path alone.
    lift.fillColor = nil
    lift.shadowColor = NSColor.black.cgColor
    lift.shadowOffset = .zero
    line.fillColor = nil
    clip.fillRule = .evenOdd
    clip.fillColor = NSColor.black.cgColor
    outside.addSublayer(lift)
    outside.addSublayer(line)
    outside.mask = clip
    root.addSublayer(outside)
    // A selector observer: the notification centre drops it when the view goes.
    NotificationCenter.default.addObserver(self, selector: #selector(backdropChanged), name: MaxGlassBackdrop.didChange,
                                           object: nil)
  }

  @available(*, unavailable) public required init?(coder: NSCoder) { fatalError() }

  public override var isFlipped: Bool { true }
  public override func hitTest(_ point: NSPoint) -> NSView? { nil }
  public override func isAccessibilityElement() -> Bool { false }

  @objc private func backdropChanged() {
    drawn = MaxGlassRim.drawn(mode: MaxGlass.mode, backdrop: MaxGlassBackdrop.shared.backdrop)
    needsLayout = true
  }

  public override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  public override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  public override func layout() {
    super.layout()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    let glass = bounds.insetBy(dx: Self.reach, dy: Self.reach)
    guard drawn, let shape, glass.width > 0, glass.height > 0 else {
      outside.isHidden = true
      return
    }
    outside.isHidden = false
    let path = shape(glass)
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    for l in [outside, lift, line, clip] { l.frame = bounds }
    // The soft drop shadow: the shape filled black at `liftAlpha`, blurred and moved down (SwiftUI's fill, blur, offset).
    var down = CGAffineTransform(translationX: 0, y: MaxGlassRim.liftOffset)
    lift.shadowPath = path.copy(using: &down)
    lift.shadowOpacity = Float(MaxGlassRim.liftAlpha(dark: dark))
    lift.shadowRadius = MaxGlassRim.liftBlur
    // The contact line: its inner half falls on the glass and is cut off with the rest of the inside.
    line.path = path
    line.lineWidth = MaxGlassRim.lineWidth(displayScale: window?.backingScaleFactor ?? 2)
    line.strokeColor = CGColor(gray: 0, alpha: MaxGlassRim.contactAlpha(dark: dark))
    let cut = CGMutablePath()
    cut.addRect(bounds)
    cut.addPath(path)
    clip.path = cut
  }
}
#endif
