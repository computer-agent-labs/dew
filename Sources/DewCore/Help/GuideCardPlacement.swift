import AppKit

/// Where the card goes: below the control, else above it, to its right or left, each 14 pt off it (off whatever in
/// `avoid` it's inside), inside the screen and clear of `avoid`; the first that fits. With nothing to point at, under the window's top, centred.
public enum GuideCardPlacement {
  public static let gap: CGFloat = 14

  public static func place(size: NSSize, near target: NSRect?, in window: NSRect, screen: NSRect, avoid: [NSRect]) -> NSRect {
    guard let control = target else {
      return NSRect(x: window.midX - size.width / 2, y: window.maxY - 90 - size.height, width: size.width, height: size.height)
    }
    // A control inside something the card must not cover (Lazy Search's field in its panel): the card goes around that.
    let box = avoid.filter { $0.intersects(control) }.reduce(control) { $0.union($1) }
    func clampX(_ x: CGFloat) -> CGFloat { min(max(x, screen.minX + 8), screen.maxX - size.width - 8) }
    func clampY(_ y: CGFloat) -> CGFloat { min(max(y, screen.minY + 8), screen.maxY - size.height - 8) }
    let candidates = [
      NSRect(x: clampX(box.midX - size.width / 2), y: box.minY - gap - size.height, width: size.width, height: size.height),
      NSRect(x: clampX(box.midX - size.width / 2), y: box.maxY + gap, width: size.width, height: size.height),
      NSRect(x: box.maxX + gap, y: clampY(box.midY - size.height / 2), width: size.width, height: size.height),
      NSRect(x: box.minX - gap - size.width, y: clampY(box.midY - size.height / 2), width: size.width, height: size.height),
    ]
    for frame in candidates where screen.contains(frame) && !avoid.contains(where: { $0.intersects(frame) }) { return frame }
    for frame in candidates where screen.contains(frame) && !frame.intersects(control) { return frame }
    return candidates[0]
  }
}
