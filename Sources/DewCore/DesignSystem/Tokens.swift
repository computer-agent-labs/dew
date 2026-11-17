import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// Layout constants: the margin, radius and sidebar widths, the top bar, handle and divider, tab and workspace rows,
/// the right panel, windows, modals and notifications.
public enum Metrics {
  // MARK: Frame
  /// Card inset from the window edges and gap between cards.
  public static let appMargin: CGFloat = 8
  /// Content card / hole radius (= margin).
  public static let appCornerRadius: CGFloat = 8
  /// Content cards are clipped `appCornerRadius` inset by 1 (`panelOverlay`).
  public static let cardClipInset: CGFloat = 1

  // MARK: Sidebar
  public static let sidebarMinWidth: CGFloat = 210
  public static let sidebarMaxWidth: CGFloat = 350
  /// 0.9 × max.
  public static let sidebarDefaultWidth: CGFloat = 315
  /// Left divider hover/drag hit area (4 each side) and visible line width.
  public static let leftDividerHitWidth: CGFloat = 8
  public static let leftDividerLineWidth: CGFloat = 3

  // MARK: Top bar
  /// 10 top + 30 row + 8 bottom.
  public static let topBarHeight: CGFloat = 48
  public static let topBarRowHeight: CGFloat = 30
  public static let topBarTopPadding: CGFloat = 10
  public static let topBarBottomPadding: CGFloat = 8
  public static let topBarHorizontalPadding: CGFloat = 15
  public static let topBarButtonMaxWidth: CGFloat = 35
  public static let topBarButtonHeight: CGFloat = 28
  public static let topBarButtonCornerRadius: CGFloat = 5
  public static let topBarSymbolSize: CGFloat = 16
  /// Custom stoplights: 12pt circles, spacing 7.
  public static let stoplightSize: CGFloat = 12
  public static let stoplightSpacing: CGFloat = 7
  /// Full-screen top-bar shift under the menu bar: 30 with a notch, 52 without.
  public static let shiftTopBarAmountNotched: CGFloat = 30
  public static let shiftTopBarAmount: CGFloat = 52
  public static let faviconSize: CGFloat = 15
  public static let faviconCornerRadius: CGFloat = 3.2

  // MARK: BrowserTab rows
  /// The pill.
  public static let tabPillHeight: CGFloat = 36
  /// Pill + 2 above and below.
  public static let tabRowPitch: CGFloat = 40
  public static let tabRowCornerRadius: CGFloat = 10
  public static let leftIconWidth: CGFloat = 25
  public static let tabPadding: CGFloat = 5
  /// A row's favicon from the pill's left edge (padding + the icon slot's margin, 10): the tab column's content edge,
  /// where the workspace title starts; the applet tiles are as wide as they'd be inset by it (2026-10-01).
  public static let tabContentInset: CGFloat = tabPadding + (leftIconWidth - faviconSize) / 2
  public static let subTabIndent: CGFloat = 30
  public static let tabActionCornerRadius: CGFloat = 6

  // MARK: Workspaces
  /// Height of the name field and icon of the Workspace Settings popover.
  public static let workspaceTitleHeight: CGFloat = 35
  /// The workspace title section's icon (above the first page, at a page row's size).
  public static let workspaceTitleIconSize: CGFloat = 18
  public static let workspaceTileSize: CGFloat = 38
  /// Tile + 3 padding each side.
  public static let workspaceTilePitch: CGFloat = 44

  // MARK: Right panel (split screen)
  public static let rightPanelMinWidth: CGFloat = 200
  public static let rightPanelInitialWidth: CGFloat = 400
  /// Max right-panel width as a fraction of the window width.
  public static let rightPanelMaxFraction: CGFloat = 0.40
  public static let rightPanelMaxFractionSideWebView: CGFloat = 0.45
  /// Downloads side view.
  public static let rightPanelMaxFractionCompact: CGFloat = 0.22
  /// Resize handle pill.
  public static let handleSize = CGSize(width: 4, height: 40)
  public static let handleCornerRadius: CGFloat = 5

  // MARK: Windows
  /// Below this width the sidebar is forced to floating.
  public static let smallWindowThreshold: CGFloat = 1000
  public static let windowMinSize = CGSize(width: 700, height: 400)
  public static let onboardingWindowMinSize = CGSize(width: 1000, height: 750)
  /// The signed-out window: the sign-in card, not resizable.
  public static let signInWindowSize = CGSize(width: 940, height: 560)
  public static let miniWindowDefault = CGSize(width: 600, height: 600)
  public static let miniWindowMin = CGSize(width: 400, height: 400)

  // MARK: Modals & toasts
  /// `window.open` popup modal (548 × 548).
  public static let popupModalSize = CGSize(width: 548, height: 548)
  public static let modalWidthSkinny: CGFloat = 300
  public static let modalWidthDefault: CGFloat = 548
  public static let modalWidthWide: CGFloat = 590
  public static let modalWidthLazySearch: CGFloat = 822
  public static let modalWidthArchive: CGFloat = 840
  /// Notification stack width (padding 20 top/sides, 13 bottom).
  public static let toastWidth: CGFloat = 350
}

// MARK: - Animations

/// How long the app's animations are, wherever there is one: every move plays in `factor` of its designed length, on
/// the same curve with the same bounce. A spring keeps its damping and plays `1 / factor` as fast (its response ×
/// `factor`); a timed curve's duration, and a delay inside an animation, × `factor`.
///
/// Where it applies:
/// - every SwiftUI animation through `AnimationPolicy` (`animationWrapper`, `withAppAnimation`, `AnimationPolicy.app(_:)`,
///   `animationPolicy(_:)`), so an animation written the house way gets it with nothing more;
/// - Core Animation and AppKit motions take `Motion.duration(_:)` / `Motion.response(_:)`;
/// - the few SwiftUI animations that skip the policy on purpose take `Motion.scaled(_:)`.
/// Loops (pulses, shimmers, spinners, glows) keep their period, and waits before a motion (hover rests, dismiss times)
/// keep theirs: neither is a move. With "Allow Animations" off, or Reduce Motion on, every animation keeps its designed
/// length (`effectiveFactor`), so what animates then, and how, is as before: the policy's animations are instant with
/// animations off, and the few that animate anyway (`Motion.scaled`, AppKit's) play as designed.
public enum Motion {
  /// The share of each animation's designed length it plays in, Reduce Motion aside (`effectiveFactor`). Only tests
  /// change it (to compare with 1).
  public nonisolated(unsafe) static var factor: Double = 0.75

  /// Tests only: stands in for the system's Reduce Motion (nil: the system's).
  public nonisolated(unsafe) static var reduceMotionOverride: Bool?

  /// Whether Reduce Motion is on: then every animation plays as designed, so what it reduces or keeps is unchanged.
  public static var reduceMotion: Bool { reduceMotionOverride ?? SystemReduceMotion.value }

  /// Whether "Allow Animations" is on (`AnimationPolicy.app` keeps it).
  public nonisolated(unsafe) static var animationsAllowed = true

  /// The factor in effect now: `factor`, or 1 with Reduce Motion on or "Allow Animations" off (as designed: as before).
  public static var effectiveFactor: Double { reduceMotion || !animationsAllowed ? 1 : factor }

  /// Whether the first-launch intro (`FirstLaunchIntro`, `GlassIntro`, `SignInIntro`) plays at `factor` too. Off: it
  /// keeps its designed 6 s (flip this one line to include it).
  public static let introScaled = false

  /// How much faster than designed an animation plays.
  public static var speed: Double { 1 / effectiveFactor }

  /// A timed motion's length (or a delay inside it), in seconds.
  public static func duration(_ seconds: Double) -> Double { seconds * effectiveFactor }

  /// A spring's response (SwiftUI's `response`, Core Animation's stiffness (2π / response)²), in seconds.
  public static func response(_ seconds: Double) -> Double { seconds * effectiveFactor }

  /// `animation` played at `effectiveFactor` of its length: the same curve and bounce, `speed` times as fast.
  public static func scaled(_ animation: Animation) -> Animation {
    let factor = effectiveFactor
    return factor == 1 ? animation : animation.speed(1 / factor)
  }

  /// `scaled(_:)` for an optional animation (nil stays nil: no animation).
  @_disfavoredOverload
  public static func scaled(_ animation: Animation?) -> Animation? { animation.map { scaled($0) } }

  /// `fastSnap` / `slowSmooth` rebuilt at the app's length (response × `factor`, still critically damped), for AppKit's
  /// `NSAnimationContext.animate(_:)`, which takes the spring's own terms rather than a `.speed`.
  public static var fastSnap: Animation { spring(response: Animation.fastSnapResponse) }
  public static var slowSmooth: Animation { spring(response: Animation.slowSmoothResponse) }

  private static func spring(response designed: Double) -> Animation {
    let d = response(designed)
    return Animation.interpolatingSpring(stiffness: pow(2 * .pi / d, 2), damping: 4 * .pi / d)
  }

  /// A first-launch intro length: designed, or at `factor` with `introScaled`.
  public static func intro(_ seconds: Double) -> Double { introScaled ? duration(seconds) : seconds }
}

/// The system's Reduce Motion, read once and then kept by its change notification (the policy asks on every animated
/// change, so it's not read from `NSWorkspace` each time).
private enum SystemReduceMotion {
  private static let lock = NSLock()
  private nonisolated(unsafe) static var cached: Bool?

  static var value: Bool {
    lock.lock()
    if let cached { lock.unlock(); return cached }
    lock.unlock()
    let now = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    lock.lock()
    let first = cached == nil
    cached = now
    lock.unlock()
    if first { observe() }
    return now
  }

  private static func observe() {
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
                                                      object: nil, queue: nil) { _ in
      let now = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      lock.lock()
      cached = now
      lock.unlock()
    }
  }
}

public extension Animation {
  /// Critically damped ~120 ms spring. Same maths as
  /// `interpolatingSpring(duration:bounce:)`: stiffness (2π/d)², damping 4π(1−bounce)/d.
  static let fastSnap = Animation.interpolatingSpring(stiffness: pow(2 * .pi / fastSnapResponse, 2), damping: 4 * .pi / fastSnapResponse)
  /// Critically damped ~400 ms spring.
  static let slowSmooth = Animation.interpolatingSpring(stiffness: pow(2 * .pi / slowSmoothResponse, 2), damping: 4 * .pi / slowSmoothResponse)
  /// `.instant`: no animation.
  static let instant: Animation? = nil

  /// `fastSnap`'s and `slowSmooth`'s responses as designed (their Core Animation twins take `Motion.response(_:)`).
  static let fastSnapResponse: Double = 0.12
  static let slowSmoothResponse: Double = 0.4
}

/// The "Enable animations" preference (`Preferences.enableAnimations`, default on).
public struct AnimationPolicy: Equatable, Sendable {
  public var enabled: Bool

  public init(enabled: Bool = true) {
    self.enabled = enabled
  }

  public static let enabled = AnimationPolicy(enabled: true)
  public static let disabled = AnimationPolicy(enabled: false)

  /// The animation to use: `animation` at the app's length (`Motion`) when enabled, nil (instant) otherwise.
  public func callAsFunction(_ animation: Animation?) -> Animation? {
    enabled ? Motion.scaled(animation) : nil
  }

  /// `animation` as designed when enabled, nil otherwise: for a loop, whose period isn't a move's length (`Motion`).
  public func loop(_ animation: Animation?) -> Animation? {
    enabled ? animation : nil
  }
}

public extension EnvironmentValues {
  /// Set once near the root from the preference: `.environment(\.animationPolicy, policy)`.
  @Entry var animationPolicy = AnimationPolicy()
}

private struct PolicyAnimationModifier<Value: Equatable>: ViewModifier {
  @Environment(\.animationPolicy) private var policy
  let animation: Animation?
  let value: Value
  var loop = false

  func body(content: Content) -> some View {
    content.animation(loop ? policy.loop(animation) : policy(animation), value: value)
  }
}

public extension View {
  /// `.animation(_:value:)` gated by the environment's `AnimationPolicy`, at the app's length
  /// (`Motion`).
  func animationWrapper<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
    modifier(PolicyAnimationModifier(animation: animation, value: value))
  }

  /// `animationWrapper` for a loop: gated the same, its period as designed (`AnimationPolicy.loop`).
  func loopAnimationWrapper<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
    modifier(PolicyAnimationModifier(animation: animation, value: value, loop: true))
  }
}

public extension AnimationPolicy {
  /// The app's policy from the "Allow Animations" preference, for code outside view bodies (`withAppAnimation`). The
  /// app keeps it in sync with the preference.
  @MainActor static var app = AnimationPolicy() {
    didSet { Motion.animationsAllowed = app.enabled }
  }
}

/// `withAnimation` gated by the app's "Allow Animations" preference.
@MainActor
public func withAppAnimation<Result>(_ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result {
  try withAnimation(AnimationPolicy.app(animation), body)
}

/// `withAnimation` gated by an `AnimationPolicy`.
@MainActor
public func withAnimationWrapper<Result>(_ policy: AnimationPolicy, _ animation: Animation? = .default, _ body: () throws -> Result) rethrows -> Result {
  try withAnimation(policy(animation), body)
}
