import AppKit
import DewCore

/// A modal action button's face under its words: the selected page row's raised key (`TabRow`'s pill) on the role's
/// own fill (accent main, grey cancel, raspberry delete), corners 8: the emboss (its shadow falling under the face, its
/// thin light along the top and right) and the key's bottom (`KeyEdge`: the side under the face, and the foot pressed
/// in along its bottom, in dark too, as the page rows). Pressed, it goes flat (no emboss, no key's bottom), as a
/// pressed row does.
@MainActor
final class ModalKeyFace: NSView {
  private let face = StillShapeLayer()
  private let emboss = Emboss()
  private let keyEdge = KeyEdge()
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
  /// added, so the override holds it off; `Reports`' row does the same).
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
    face.path = Shapes.continuous(bounds, radius: radius)
    face.fillColor = fill.cgColor(in: appearance)
    keyEdge.update(rect: bounds, cornerRadius: radius, dark: dark, isOn: !pressed, scale: scale, darkFoot: true)
    emboss.update(rect: bounds, cornerRadius: radius, dark: dark, isOn: !pressed, scale: scale, peak: neutral && !dark ? 1 : nil)
  }
}

/// Where a modal's action buttons sit: one row against the right edge, never a stack (design rule K3). Cancel leads, then, a
/// `cancelGap` apart, the actions coupled `actionGap` apart: the other ways, then the primaries, the main last, so the
/// main is rightmost (Cancel | All workspaces  Only <workspace>). The buttons take one width, the widest's; a row that
/// doesn't fit at one width keeps each button's own. A skinny card widens (up to `widestRowCard`) to hold its row.
enum ModalButtonRow {
  /// The widest a skinny card grows to hold its title on one line.
  static let widestCard: CGFloat = 460
  /// The widest a skinny card grows to hold its row of buttons at one width.
  static let widestRowCard: CGFloat = 540
  /// Between two actions (coupled), and between Cancel and the actions.
  static let actionGap: CGFloat = 6
  static let cancelGap: CGFloat = 20

  private static func isPrimary(_ role: ActionButtonRole) -> Bool { [.mainAction, .mildDanger, .touchIdAction].contains(role) }
  private static func isCancel(_ role: ActionButtonRole) -> Bool { [.cancelAction, .surpriseDanger].contains(role) }

  /// The buttons' order left to right, as indices: the cancels, then the other ways, then the primaries (main last).
  /// `cancels`: which buttons are Cancel (the one Esc answers), where a quiet way wears Cancel's look without being
  /// one (the passkey card's Other Ways goes with the actions); nil: every cancel-styled button.
  private static func order(_ roles: [ActionButtonRole], _ cancels: [Bool]?) -> (cancels: [Int], actions: [Int]) {
    let indices = Array(roles.indices)
    let lead = indices.filter { i in cancels.map { i < $0.count && $0[i] } ?? isCancel(roles[i]) }
    // The main action last, so it's rightmost beside a danger (Cancel as the main, Save anyway).
    let primaries = indices.filter { isPrimary(roles[$0]) && roles[$0] != .mainAction } + indices.filter { roles[$0] == .mainAction }
    let others = indices.filter { !lead.contains($0) && !isPrimary(roles[$0]) }
    return (lead, others + primaries.filter { !lead.contains($0) })
  }

  /// The gaps a row of these roles takes.
  private static func gaps(_ roles: [ActionButtonRole], _ cancels: [Bool]?) -> CGFloat {
    let (cancels, actions) = order(roles, cancels)
    let within = CGFloat(max(0, cancels.count - 1) + max(0, actions.count - 1)) * actionGap
    return within + (cancels.isEmpty || actions.isEmpty ? 0 : cancelGap)
  }

  /// The width a row of buttons this wide needs, at one width (the widest's).
  static func rowWidth(_ widths: [CGFloat], roles: [ActionButtonRole], cancels: [Bool]? = nil) -> CGFloat {
    guard widths.count == roles.count else { return widths.reduce(0, +) + CGFloat(max(0, widths.count - 1)) * actionGap }
    return (widths.max() ?? 0) * CGFloat(widths.count) + gaps(roles, cancels)
  }

  /// Each button's frame, in the buttons' own order, for a row in `x ..< x + inner` at `y`, against its right edge; nil
  /// when the row doesn't fit even at each button's own width (the caller stacks them then).
  static func frames(widths: [CGFloat], roles: [ActionButtonRole], cancels: [Bool]? = nil, x: CGFloat, inner: CGFloat, y: CGFloat,
                     height: CGFloat) -> [CGRect]? {
    guard !widths.isEmpty, widths.count == roles.count else { return nil }
    let one = widths.max() ?? 0
    let shown: [CGFloat]
    if rowWidth(widths, roles: roles, cancels: cancels) <= inner + 0.5 {
      shown = widths.map { _ in one }
    } else if widths.reduce(0, +) + gaps(roles, cancels) <= inner + 0.5 {
      shown = widths
    } else {
      return nil
    }
    let (lead, actions) = order(roles, cancels)
    var frames = [CGRect](repeating: .zero, count: widths.count)
    var rx = x + inner
    for i in actions.reversed() {
      rx -= shown[i]
      frames[i] = CGRect(x: rx, y: y, width: shown[i], height: height)
      rx -= actionGap
    }
    if !actions.isEmpty { rx += actionGap - cancelGap }
    for i in lead.reversed() {
      rx -= shown[i]
      frames[i] = CGRect(x: rx, y: y, width: shown[i], height: height)
      rx -= actionGap
    }
    return frames
  }
}
