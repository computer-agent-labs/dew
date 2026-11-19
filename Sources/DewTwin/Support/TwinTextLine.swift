import AppKit
import DewCore

/// One line of text as SwiftUI's `Text` lays it out: the font's line (ascender, descender, leading) up to the next whole
/// device pixel of the screen (1 pt on a 1x screen, ½ pt at 2x). At 1x, rounded to half points, an 11 pt line was
/// 13.5 pt here and 14 in today's app, and "Your new setup" came out 9 pt short.
@MainActor
enum TwinTextLine {
  static func height(_ font: NSFont, scale: CGFloat? = nil) -> CGFloat {
    let s = scale ?? NSScreen.main?.backingScaleFactor ?? 2
    return ceil((font.ascender - font.descender + font.leading) * s) / s
  }
}
