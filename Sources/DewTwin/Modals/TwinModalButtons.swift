import AppKit
import DewCore

/// A modal action button's face under its words (2026-11-28): the selected page row's raised key
/// (`TwinTabRow`'s pill) on the role's own fill (accent main, grey cancel, raspberry delete), corners 8: the emboss
/// (its shadow falling under the face, its thin light along the top and right) and the key's bottom (`TwinKeyEdge`: the
/// side under the face, and the foot pressed in along its bottom, in dark too, as the page rows since 93f13b214).
/// Pressed, it goes flat (no emboss, no key's bottom), as a pressed row does.
@MainActor
final class TwinModalKeyFace: NSView {
  private let face = TwinStillShapeLayer()
  private let emboss = TwinEmboss()
  private let keyEdge = TwinKeyEdge()
  var pressed = false { didSet { if pressed != oldValue { needsLayout = true } } }
  /// The role's fill as the button shows it now (hovered or pressed included).
  var fill = NSColor.clear { didSet { if fill != oldValue { needsLayout = true } } }
  /// A grey face (`isNeutral`): in light the emboss's light goes to full white (design rule G14), as Lazy Search's row.
  var neutral = false { didSet { if neutral != oldValue { needsLayout = true } } }

  /// Its face is the window's grey, not a colour: Cancel, and the surprise delete until hovered turns it red
  /// (`ModalKeyButtonBody.isNeutral`).
  static func isNeutral(_ role: ActionButtonRole, hovered: Bool) -> Bool {
    role == .cancelAction || (role == .surpriseDanger && !hovered)
  }

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.zPosition = -1
    face.actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull()]
    // Under the face: the emboss's shadow, then the key's side; over it: the foot, then the emboss's light.
    for sub in [emboss.shadow, keyEdge.side, face, keyEdge.foot, emboss.light] as [CALayer] { layer?.addSublayer(sub) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  /// Unclipped: the shadow and the key's bottom reach past the button (AppKit turns a view's clipping back on when it's
  /// added, so the override holds it off; `TwinReports`' row does the same).
  override var clipsToBounds: Bool { get { false } set {} }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func accessibilityChildren() -> [Any]? { [] }
  override func isAccessibilityElement() -> Bool { false }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsLayout = true
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }

  override func layout() {
    super.layout()
    layer?.masksToBounds = false
    let appearance = effectiveAppearance
    let dark = ColorMath.isDark(appearance)
    let scale = window?.backingScaleFactor ?? layer?.contentsScale ?? 2
    let radius = min(8, bounds.height / 2)
    face.frame = bounds
    face.path = TwinShapes.continuous(bounds, radius: radius)
    face.fillColor = fill.cgColor(in: appearance)
    keyEdge.update(rect: bounds, cornerRadius: radius, dark: dark, isOn: !pressed, scale: scale, darkFoot: true)
    emboss.update(rect: bounds, cornerRadius: radius, dark: dark, isOn: !pressed, scale: scale, peak: neutral && !dark ? 1 : nil)
  }
}

/// Where a modal's action buttons sit (after Arc's dialogs): one row against the right edge, 8 pt
/// apart, cancels then the rest then the primaries, the main last, so the main is rightmost. With three or more, the
/// extra choices go to the left edge. A skinny card widens (up to `widestCard`) to hold its row.
enum TwinModalButtonRow {
  /// The widest a skinny card grows to hold its row, or its title on one line.
  static let widestCard: CGFloat = 460

  private static func isPrimary(_ role: ActionButtonRole) -> Bool { [.mainAction, .mildDanger, .touchIdAction].contains(role) }
  private static func isCancel(_ role: ActionButtonRole) -> Bool { [.cancelAction, .surpriseDanger].contains(role) }

  /// The width a row of buttons this wide needs (8 pt apart).
  static func rowWidth(_ widths: [CGFloat]) -> CGFloat { widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * 8 }

  /// Each button's frame, in the buttons' own order, for a row in `x ..< x + inner` at `y`; nil when the row doesn't fit
  /// (the caller stacks them then).
  static func frames(widths: [CGFloat], roles: [ActionButtonRole], x: CGFloat, inner: CGFloat, y: CGFloat, height: CGFloat) -> [CGRect]? {
    guard !widths.isEmpty, widths.count == roles.count, rowWidth(widths) <= inner + 0.5 else { return nil }
    let indices = Array(widths.indices)
    let cancels = indices.filter { isCancel(roles[$0]) }
    // The main action last, so it's rightmost beside a danger (Cancel as the main, Save anyway).
    let primaries = indices.filter { isPrimary(roles[$0]) && roles[$0] != .mainAction } + indices.filter { roles[$0] == .mainAction }
    let others = indices.filter { !isCancel(roles[$0]) && !isPrimary(roles[$0]) }
    let split = widths.count >= 3 && !others.isEmpty && !primaries.isEmpty
    let left = split ? others : []
    let right = split ? cancels + primaries : cancels + others + primaries
    var frames = [CGRect](repeating: .zero, count: widths.count)
    var lx = x
    for i in left {
      frames[i] = CGRect(x: lx, y: y, width: widths[i], height: height)
      lx += widths[i] + 8
    }
    var rx = x + inner
    for i in right.reversed() {
      rx -= widths[i]
      frames[i] = CGRect(x: rx, y: y, width: widths[i], height: height)
      rx -= 8
    }
    return frames
  }
}
