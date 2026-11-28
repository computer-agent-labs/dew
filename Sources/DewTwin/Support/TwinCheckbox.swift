import AppKit

/// A checkbox with its title where SwiftUI's `Toggle(…).toggleStyle(.checkbox)` puts it: AppKit's checkbox draws the title
/// a point further from the box than today's toggle does (parity check, 27 Nov: "Remember for this site" started 1 px
/// right of today's at 1x and 2 px at 2x, the box in the same place). Still one `NSButton`: VoiceOver reads its title,
/// the whole title takes the click and Space toggles it, as today's. Use it for every titled checkbox in the twin.
final class TwinCheckbox: NSButton {
  /// SwiftUI's gap between the box and the title, less AppKit's.
  static let titleShift: CGFloat = -1

  override class var cellClass: AnyClass? {
    get { TwinCheckboxCell.self }
    set { super.cellClass = newValue }
  }

  convenience init(title: String, target: AnyObject? = nil, action: Selector? = nil) {
    self.init(frame: .zero)
    setButtonType(.switch)
    self.title = title
    self.target = target
    self.action = action
  }
}

final class TwinCheckboxCell: NSButtonCell {
  private var titled: Bool { !title.isEmpty }

  override func drawTitle(_ title: NSAttributedString, withFrame frame: NSRect, in controlView: NSView) -> NSRect {
    super.drawTitle(title, withFrame: frame.offsetBy(dx: TwinCheckbox.titleShift, dy: 0), in: controlView)
  }

  override var cellSize: NSSize {
    let size = super.cellSize
    return titled ? NSSize(width: size.width + TwinCheckbox.titleShift, height: size.height) : size
  }
}
