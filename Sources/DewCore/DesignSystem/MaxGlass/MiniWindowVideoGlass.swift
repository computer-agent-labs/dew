import AppKit

/// A mini-window over a video playing in another of Dew's windows lies on the desktop picture while the video plays
/// (`MaxGlassWallpaperView` under its glass, the window opaque, its glass clear), as the main window always does: its live
/// backdrop would otherwise be sampled and blurred again by WindowServer at every video frame (VID-4, M4 Pro at 120 Hz, a
/// 600×600 mini-window over a 1080p video: 101.6 ms/s of WindowServer GPU, 0.207 W, against Chrome's 24.6 ms/s). Live
/// glass again once the video stops or the windows stop overlapping, after `exitDelay` (a seek or a stall reports a
/// stop for a moment); at once for full screen and the switch off.
///
/// What it can't show meanwhile, as the main window: what lies behind the mini-window (the video window, other apps);
/// the picture is the desktop's. `DEW_NO_MINI_VIDEO_WALLPAPER_GLASS=1` keeps live glass (the A/B), and so do every
/// backdrop but the desktop picture's, Reduce Transparency (our flat colour, nothing live to save) and the lab's
/// `liveframe`.
@MainActor
public enum MiniWindowVideoGlass {
  /// How long a stopped video keeps the picture under a mini-window before live glass comes back.
  public static let exitDelay: TimeInterval = 0.4
  /// The A/B switch: `1` keeps every mini-window's glass live over a video.
  public static let optOutVariable = "DEW_NO_MINI_VIDEO_WALLPAPER_GLASS"

  /// A window, by what the rule reads of it: where it is on the global screen and which display it's on.
  public struct Surface: Equatable, Sendable {
    public var frame: CGRect
    public var screen: UInt32?
    public var number: Int
    public init(frame: CGRect, screen: UInt32?, number: Int) {
      self.frame = frame
      self.screen = screen
      self.number = number
    }
  }

  /// Whether mini-windows switch at all: our glass on the desktop-picture backdrop, drawn (not our flat colour), not the
  /// lab's `liveframe`, and not switched off.
  public static func isEnabled(environment: [String: String], ownGlass: Bool, backdrop: MaxGlass.Backdrop,
                               drawsFlat: Bool, tests: Set<String>) -> Bool {
    environment[optOutVariable] != "1" && ownGlass && backdrop == .wallpaper && !drawsFlat && !tests.contains("liveframe")
  }

  /// Whether the mini-window `mini` should lie on the picture: not in full screen, and another window with a video
  /// playing in view overlaps it on its display.
  public static func wantsPicture(mini: Surface, fullScreen: Bool, videos: [Surface]) -> Bool {
    guard !fullScreen else { return false }
    return videos.contains { video in
      guard video.number != mini.number, video.screen == mini.screen else { return false }
      let overlap = video.frame.intersection(mini.frame)
      return !overlap.isNull && overlap.width > 0 && overlap.height > 0
    }
  }

  /// The backdrop layers in `window` WindowServer samples now: on, and neither hidden nor under a hidden layer (as the
  /// glass census counts them, `MaxGlassCensus`). A mini-window on the picture has none: its glass is clear and AppKit's
  /// titlebar backdrop off.
  public static func liveBackdrops(in window: NSWindow) -> Int {
    guard let top = window.contentView?.superview?.layer ?? window.contentView?.layer else { return 0 }
    return liveBackdrops(in: top)
  }

  static func liveBackdrops(in layer: CALayer) -> Int {
    guard !layer.isHidden else { return 0 }
    let own = layer.responds(to: NSSelectorFromString("setWindowServerAware:"))
      && (layer.value(forKey: "enabled") as? Bool) != false ? 1 : 0
    return own + (layer.sublayers ?? []).reduce(0) { $0 + liveBackdrops(in: $1) }
  }

  /// One mini-window's state: on at once, off `exitDelay` after the last want (a want meanwhile keeps it on), or at
  /// once when asked. The clock is the caller's (`after`), so tests move it by hand.
  @MainActor
  public final class Hold {
    /// Runs `work` after a delay; returns its cancel.
    public typealias After = @MainActor (TimeInterval, @escaping @MainActor () -> Void) -> @MainActor () -> Void

    public private(set) var isOn = false
    /// Told on each change, after it.
    public var onChange: (@MainActor (Bool) -> Void)?
    private let after: After
    private var cancelOff: (@MainActor () -> Void)?

    public init(after: @escaping After = Hold.mainQueue) { self.after = after }

    /// Whether an off is waiting its delay.
    public var isLeaving: Bool { cancelOff != nil }

    public func update(wanted: Bool, immediately: Bool = false) {
      if wanted {
        stopLeaving()
        set(true)
      } else if immediately {
        stopLeaving()
        set(false)
      } else if isOn, cancelOff == nil {
        cancelOff = after(MiniWindowVideoGlass.exitDelay) { [weak self] in
          guard let self else { return }
          self.cancelOff = nil
          self.set(false)
        }
      }
    }

    private func stopLeaving() {
      cancelOff?()
      cancelOff = nil
    }

    private func set(_ on: Bool) {
      guard on != isOn else { return }
      isOn = on
      onChange?(on)
    }

    public static let mainQueue: After = { delay, work in
      let item = DispatchWorkItem { MainActor.assumeIsolated { work() } }
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
      return { item.cancel() }
    }
  }
}
