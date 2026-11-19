import AppKit
import DewCore

/// One line of text as SwiftUI's `Text` lays it out: a label's own height in that font (an NSTextField's intrinsic height).
/// Measured in both apps: 11 pt is 14 pt high in today's app and as a label, where the font's ascender − descender
/// (12.96, Core Text's the same) rounded up to the pixel gives 13, and half points 13 too; 12 pt 15, 13 pt 16. "Your new
/// setup" was 8 pt short over its lines.
@MainActor
enum TwinTextLine {
  private static var cache: [String: CGFloat] = [:]
  private static let probe = NSTextField(labelWithString: "Ag")

  static func height(_ font: NSFont) -> CGFloat {
    let key = "\(font.fontName) \(font.pointSize)"
    if let h = cache[key] { return h }
    probe.font = font
    let h = probe.intrinsicContentSize.height
    cache[key] = h
    return h
  }
}
