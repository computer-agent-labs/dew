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

  /// Test copies only, until every part of Dew follows it (someone dragging it and seeing only part of the app grow
  /// would read it as broken): the real app's id has no Text size row, `dew settings` and Dew Agent refuse it, and Dew
  /// draws at Default whatever was saved. Off for the last migration PR.
  public static var isOffered: Bool { !DevLaunch.isProductionIdentity }

  /// The size Dew draws at: the saved one where the setting is offered, Default elsewhere.
  public static func effective(_ saved: TextSize) -> TextSize { isOffered ? saved : .default }
}

/// Dew's own text at the chosen `TextSize`: `size(13)` is 13 at Default and 17 at Largest. Each scaled size is a whole
/// point (design rule T1), never under 11, the ladder's smallest (or the size asked for, when that is already smaller);
/// at Default every size is the one asked for, half points included, so nothing moves for anyone who never chose.
///
/// The whole app follows it, as macOS's own Text size does in Finder and Mail: text by `font`/`track`, rows that hold a
/// line of text by `height` (they grow by as much as the body line does), icons beside text by `icon` (half as much).
/// Fixed: the top bar's height, keycaps, stoplights, strokes, radii, web pages (their own zoom) and the first-launch
/// intro.
///
/// A label set with `track` follows a change live: its font is made again at the new size and its views lay out again.
/// Views that measure or draw text themselves `observe` the change and redo it, in the same frame.
@MainActor
public enum DewType {
  /// The system font's designs Dew uses (design rule T5).
  public enum Design: Sendable {
    case `default`, monospaced, monospacedDigit, rounded
  }

  /// The chosen size's scale (`TextSize.scale`). Set through `apply`.
  public private(set) static var scale: CGFloat = 1

  /// Posted after the size changed, every tracked label took it and every observer ran.
  public static let didChange = Notification.Name("DewType.didChange")

  /// `base` at the chosen size.
  public static func size(_ base: CGFloat) -> CGFloat {
    guard scale != 1 else { return base }
    return max(min(11, base), (base * scale).rounded())
  }

  /// The system font (in `design`) at `size(base)`.
  public static func font(_ base: CGFloat, weight: NSFont.Weight = .regular, design: Design = .default) -> NSFont {
    let points = size(base)
    switch design {
    case .default: return .systemFont(ofSize: points, weight: weight)
    case .monospaced: return .monospacedSystemFont(ofSize: points, weight: weight)
    case .monospacedDigit: return .monospacedDigitSystemFont(ofSize: points, weight: weight)
    case .rounded:
      let system = NSFont.systemFont(ofSize: points, weight: weight)
      guard let rounded = system.fontDescriptor.withDesign(.rounded) else { return system }
      return NSFont(descriptor: rounded, size: points) ?? system
    }
  }

  /// A row's height that holds `lines` lines of body text: `base` plus each line's growth, the whole points the body
  /// line (13 pt) grows by at this size. Never less than `base`: Smaller keeps today's rows and hit targets.
  public static func height(_ base: CGFloat, lines: Int = 1) -> CGFloat {
    guard scale > 1 else { return base }
    return base + CGFloat(max(1, lines)) * lineGain
  }

  /// An icon beside text (an SF Symbol's point size, a favicon's side) at the chosen size: half the text's growth, in
  /// whole points, never smaller than `base` (15 → 17 at Largest).
  public static func icon(_ base: CGFloat) -> CGFloat {
    guard scale > 1 else { return base }
    return max(base, (base * (1 + (scale - 1) / 2)).rounded())
  }

  /// `control`'s font at `size(base)` now, and again each time the size changes.
  public static func track(_ control: NSControl, _ base: CGFloat, weight: NSFont.Weight = .regular, design: Design = .default) {
    // Labels of closed pages drop out now and then (a new label at a freed one's address replaces its entry anyway).
    if tracked.count >= pruneAt {
      tracked = tracked.filter { $0.value.control != nil }
      observers = observers.filter { $0.value.owner != nil }
      pruneAt = max(512, (tracked.count + observers.count) * 2)
    }
    tracked[ObjectIdentifier(control)] = Tracked(control: control, base: base, weight: weight, design: design)
    control.font = font(base, weight: weight, design: design)
  }

  /// `redo` runs each time the size changes, while `owner` lives: for a view that measures or draws its own text
  /// (attributed strings, `draw(at:)`, CATextLayers, cached widths). It runs after every tracked label took the new
  /// size, in the same frame. One per owner: observing again replaces it.
  public static func observe(_ owner: AnyObject, _ redo: @escaping @MainActor () -> Void) {
    observers[ObjectIdentifier(owner)] = Observer(owner: owner, redo: redo)
  }

  /// The new size: every tracked label takes it and its views lay out again, observers redo theirs, then `didChange`.
  public static func apply(_ size: TextSize) {
    guard size.scale != scale else { return }
    scale = size.scale
    lineGain = Self.measuredLineGain()
    // In one frame, nothing animating (the cards' layers would ease to their new heights).
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }
    var gone: [ObjectIdentifier] = []
    for (key, entry) in tracked {
      guard let control = entry.control else { gone.append(key); continue }
      control.font = font(entry.base, weight: entry.weight, design: entry.design)
      control.invalidateIntrinsicContentSize()
      var view: NSView? = control
      while let v = view {
        v.needsLayout = true
        view = v.superview
      }
    }
    for key in gone { tracked[key] = nil }
    var left: [ObjectIdentifier] = []
    for (key, entry) in observers {
      guard entry.owner != nil else { left.append(key); continue }
      entry.redo()
    }
    for key in left { observers[key] = nil }
    NotificationCenter.default.post(name: didChange, object: nil)
  }

  /// Whole points the 13 pt body line grows by at this size (0 at Default and Smaller).
  private static func measuredLineGain() -> CGFloat {
    func line(_ points: CGFloat) -> CGFloat {
      let f = NSFont.systemFont(ofSize: points)
      return ceil(f.ascender - f.descender + f.leading)
    }
    return max(0, line(size(13)) - line(13))
  }

  private struct Tracked {
    weak var control: NSControl?
    var base: CGFloat
    var weight: NSFont.Weight
    var design: Design
  }

  private struct Observer {
    weak var owner: AnyObject?
    var redo: @MainActor () -> Void
  }

  private static var tracked: [ObjectIdentifier: Tracked] = [:]
  private static var observers: [ObjectIdentifier: Observer] = [:]
  private static var pruneAt = 512
  private static var lineGain: CGFloat = 0
}
