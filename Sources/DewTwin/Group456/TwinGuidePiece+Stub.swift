import AppKit
import DewCore

// What the import modal (TwinImport.swift) takes from the permission guide's strip until the strip comes
// (TwinPermissionGuideView.swift), at its plainest: the column's piece, the text helpers, a note, the action button, and
// the step dots and the arrow as empty views.

/// A piece of a column: its height at a width, and how much of the width it takes.
@MainActor
protocol TwinGuidePiece: NSView {
  func height(width: CGFloat) -> CGFloat
  func width(in available: CGFloat) -> CGFloat
}

extension TwinGuidePiece {
  func width(in available: CGFloat) -> CGFloat { available }
}

@MainActor
enum TwinPermissionGuideContent {
  static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

  /// Markdown's **bold**.
  static func markdown(_ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor,
                       alignment: NSTextAlignment = .natural) -> NSAttributedString {
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    let out = NSMutableAttributedString()
    for (k, part) in text.components(separatedBy: "**").enumerated() where !part.isEmpty {
      out.append(NSAttributedString(string: part, attributes: [.font: NSFont.systemFont(ofSize: size, weight: k % 2 == 1 ? .bold : weight),
                                                                 .foregroundColor: color, .paragraphStyle: paragraph]))
    }
    return out
  }

  /// A wrapping label's height at `width`.
  static func height(_ label: NSTextField, width: CGFloat) -> CGFloat {
    ceil(label.sizeThatFits(NSSize(width: max(0, width) + 4, height: .greatestFiniteMagnitude)).height)
  }

  /// A wrapping label's width on one line.
  static func naturalWidth(_ label: NSTextField) -> CGFloat {
    ceil(label.attributedStringValue.size().width)
  }

  static func wrapping(_ attributed: NSAttributedString) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: "")
    label.attributedStringValue = attributed
    label.isSelectable = false
    label.drawsBackground = false
    return label
  }
}

/// A flipped plain view.
final class TwinGuideFlipped: NSView {
  override var isFlipped: Bool { true }
}

/// Wrapping small print.
@MainActor
final class TwinGuideNote: NSView, TwinGuidePiece {
  private let label: NSTextField

  init(_ text: NSAttributedString) {
    label = TwinPermissionGuideContent.wrapping(text)
    super.init(frame: .zero)
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  func height(width: CGFloat) -> CGFloat { TwinPermissionGuideContent.height(label, width: width) }

  override func layout() {
    super.layout()
    label.frame = CGRect(x: -2, y: 0, width: bounds.width + 4, height: bounds.height)
  }
}

/// A button with its title, at its label's size; ⏎ / ⎋ press it (`perform`).
@MainActor
final class TwinGuideActionButton: NSView {
  private let label = NSTextField(labelWithString: "")
  private let action: () -> Void

  init(title: String, role: ActionButtonRole?, symbol: String? = nil, palette: Palette?, action: @escaping () -> Void) {
    self.action = action
    super.init(frame: .zero)
    label.stringValue = title
    label.font = .systemFont(ofSize: 13, weight: .semibold)
    label.alignment = .center
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  var naturalSize: CGSize {
    let s = label.intrinsicContentSize
    return CGSize(width: ceil(s.width - 4) + 30, height: ceil(s.height) + 24)
  }

  override func layout() {
    super.layout()
    let s = label.intrinsicContentSize
    label.frame = CGRect(x: 0, y: (bounds.height - s.height) / 2, width: bounds.width, height: s.height)
  }

  override func mouseUp(with event: NSEvent) { perform() }

  func perform() { action() }
}

/// The step's dots (empty for now).
final class TwinStepDots: NSView {
  init(index: Int, count: Int, accent: NSColor) { super.init(frame: .zero) }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}

/// The nudging arrow (empty for now).
final class TwinNudgingArrow: NSView {
  init(accent: NSColor, reduceMotion: Bool, pointsDown: Bool = false) { super.init(frame: .zero) }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}
