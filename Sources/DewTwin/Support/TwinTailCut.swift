import AppKit

/// SwiftUI's tail cut of a one-line `Text` (`.lineLimit(1).truncationMode(.tail)`), for a label that shows the cut string
/// as it is. An NSTextField's own `.byTruncatingTail` keeps about 4 pt more of the words than SwiftUI at the same
/// width (macOS 26.6.2: "Pixel Home with a much l…" where today shows "Pixel Home with a much…"). SwiftUI shows
/// the longest start of the words, its trailing spaces dropped, whose width with "…" (in the same attributes) fits.
enum TwinTailCut {
  /// `string` as SwiftUI shows it in `width` points with `attributes` (font, kern): whole, or cut with "…".
  static func cut(_ string: String, attributes: [NSAttributedString.Key: Any], width: CGFloat) -> String {
    func fits(_ s: String) -> Bool { NSAttributedString(string: s, attributes: attributes).size().width <= width }
    if fits(string) { return string }
    let chars = Array(string)
    // The widths grow with the prefix, so the longest that fits is found by halving.
    var lo = 0, hi = chars.count - 1
    while lo < hi {
      let mid = (lo + hi + 1) / 2
      if fits(trimmed(chars, mid) + "…") { lo = mid } else { hi = mid - 1 }
    }
    return trimmed(chars, lo) + "…"
  }

  private static func trimmed(_ chars: [Character], _ count: Int) -> String {
    var end = count
    while end > 0, chars[end - 1].isWhitespace { end -= 1 }
    return String(chars[0..<end])
  }
}
