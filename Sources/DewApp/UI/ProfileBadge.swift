import AppKit
import DewCore

/// A profile's badge: its initial (rounded semibold, 55 % of the badge) on its color in a 16 pt circle. The profile
/// picker's (`WorkspaceSettings.ProfileButton`) and a header list button's (`HeaderWordButton.profile`), drawn the same
/// way: the circle a layer, the letter a label over it, each faded on its own (`fade`).
@MainActor
final class ProfileBadge {
  static let side: CGFloat = 16
  private let circle = StillLayer()
  private let letter = Label(labelWithString: "")
  // color: words on the profile's own color
  private var letterColor: NSColor = .white

  init() {
    circle.cornerRadius = Self.side / 2
    letter.font = NSFont(descriptor: DewType.font(Self.side * 0.55, weight: .semibold).fontDescriptor.withDesign(.rounded)!, size: Self.side * 0.55)
    letter.alignment = .center
  }

  /// The circle into `layer` and the letter into `view`, in that order (the letter over the circle).
  func add(to view: NSView, layer: CALayer?) {
    layer?.addSublayer(circle)
    view.addSubview(letter)
  }

  var isHidden: Bool {
    get { circle.isHidden }
    set {
      circle.isHidden = newValue
      letter.isHidden = newValue
    }
  }

  func show(_ profile: BrowserProfile, appearance: NSAppearance) {
    let color = WorkspaceSettings.ProfileButton.color(profile.color)
    circle.backgroundColor = color.cgColor(in: appearance)
    letter.stringValue = profile.initial
    letterColor = NSColor.white.readable(on: color)  // color: words on the profile's own color
    letter.textColor = letterColor
  }

  /// At `x`, centered on `midY`.
  func place(x: CGFloat, midY: CGFloat) {
    circle.frame = CGRect(x: x, y: midY - Self.side / 2, width: Self.side, height: Self.side)
    let s = letter.intrinsicContentSize
    letter.frame = CGRect(x: circle.frame.midX - s.width / 2, y: circle.frame.midY - s.height / 2, width: s.width, height: s.height)
  }

  /// The circle and its letter each at `opacity` (a `.basic` button's label fades its pieces on their own).
  func fade(_ opacity: Float) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    circle.opacity = opacity
    CATransaction.commit()
    letter.textColor = letterColor
    letter.alphaValue = CGFloat(opacity)
  }
}
