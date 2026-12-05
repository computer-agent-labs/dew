import AppKit

/// Settings › Appearance › Text "Text size" (`dew settings text-size`): how big Dew's own text is, this Mac's only (not
/// synced: a laptop and a big screen want different sizes). Web pages keep their own ⌘+ zoom. Five stops by the body
/// size (13 pt today): Default is today's sizes bit for bit. macOS gives other apps no way to read its own Text size
/// slider (Accessibility › Display), so this is Dew's own; a named choice, so a later "same as the Mac" fits beside them.
public enum TextSize: String, Sendable, CaseIterable, Codable {
  case smaller, `default`, large, larger, largest

  /// What the slider names it.
  public var title: String {
    switch self {
    case .smaller: return "Smaller"
    case .default: return "Default"
    case .large: return "Large"
    case .larger: return "Larger"
    case .largest: return "Largest"
    }
  }

  /// Body text (13 pt at Default) at this size.
  public var bodySize: CGFloat {
    switch self {
    case .smaller: return 12
    case .default: return 13
    case .large: return 14
    case .larger: return 15
    case .largest: return 17
    }
  }

  /// Every size Dew draws is multiplied by this (`DewType.size`).
  public var scale: CGFloat { bodySize / 13 }
}

/// Dew's own text at the chosen `TextSize`: `size(13)` is 13 at Default and 17 at Largest. Each scaled size is a whole
/// point (design rule T1), never under 11, the ladder's smallest (or the size asked for, when that is already smaller);
/// at Default every size is the one asked for, half points included, so nothing moves for anyone who never chose. Only
/// text scales: fixed heights (page rows, the top bar, Settings' list), line weights, keycaps and icons keep their sizes.
///
/// A label set with `track` follows a change live: its font is made again at the new size and its views lay out again,
/// so an open Settings window is its own preview while the slider moves.
@MainActor
public enum DewType {
  /// The chosen size's scale (`TextSize.scale`). Set through `apply`.
  public private(set) static var scale: CGFloat = 1

  /// Posted after the size changed and every tracked label took it: hand-drawn text (CATextLayers, attributed strings)
  /// draws itself again.
  public static let didChange = Notification.Name("DewType.didChange")

  /// `base` at the chosen size.
  public static func size(_ base: CGFloat) -> CGFloat {
    guard scale != 1 else { return base }
    return max(min(11, base), (base * scale).rounded())
  }

  /// The system font at `size(base)`.
  public static func font(_ base: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
    .systemFont(ofSize: size(base), weight: weight)
  }

  /// `control`'s font at `size(base)` now, and again each time the size changes.
  public static func track(_ control: NSControl, _ base: CGFloat, weight: NSFont.Weight = .regular) {
    // Labels of closed pages drop out now and then (a new label at a freed one's address replaces its entry anyway).
    if tracked.count >= pruneAt {
      tracked = tracked.filter { $0.value.control != nil }
      pruneAt = max(512, tracked.count * 2)
    }
    tracked[ObjectIdentifier(control)] = Tracked(control: control, base: base, weight: weight)
    control.font = font(base, weight: weight)
  }

  /// The new size: every tracked label takes it and its views lay out again, then `didChange`.
  public static func apply(_ size: TextSize) {
    guard size.scale != scale else { return }
    scale = size.scale
    // In one frame, nothing animating (the cards' layers would ease to their new heights).
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    var gone: [ObjectIdentifier] = []
    for (key, entry) in tracked {
      guard let control = entry.control else { gone.append(key); continue }
      control.font = font(entry.base, weight: entry.weight)
      control.invalidateIntrinsicContentSize()
      var view: NSView? = control
      while let v = view {
        v.needsLayout = true
        view = v.superview
      }
    }
    for key in gone { tracked[key] = nil }
    NotificationCenter.default.post(name: didChange, object: nil)
  }

  private struct Tracked {
    weak var control: NSControl?
    var base: CGFloat
    var weight: NSFont.Weight
  }

  private static var tracked: [ObjectIdentifier: Tracked] = [:]
  private static var pruneAt = 512
}
