import AppKit

/// The room a label's cell (`NSTextField(labelWithString:)`) adds around its text across, in total. Older macOS pads the
/// text 2 pt either side (an intrinsic width 4 pt over the text's, the text drawn 2 pt in); macOS 27 pads it none (the
/// intrinsic width is the text's, drawn at the label's edge). So it's measured once, at first use: a label of "x"'s
/// intrinsic width less the text's own (`NSString.size(withAttributes:)`), snapped to one of the two (4 from a 2 pt gap
/// up, else 0: the intrinsic width's rounding up to a whole point alone gives under 1). Labels placed by their text's box
/// widen and shift by it (`width`, half each side).
@MainActor
enum TwinLabelPadding {
  static let width: CGFloat = {
    let font = NSFont.systemFont(ofSize: 13)
    let label = NSTextField(labelWithString: "x")
    label.font = font
    let text = ("x" as NSString).size(withAttributes: [.font: font]).width
    return label.intrinsicContentSize.width - text >= 2 ? 4 : 0
  }()

  /// The padding on each side.
  static var half: CGFloat { width / 2 }
}
