import CoreGraphics
import Foundation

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
  /// Ask Dew in the sidebar's row: "Ask Dew" on a raised glass key, 24 pt tall in the
  /// row's 28, at the Lazy Search highlighted row's radius 8; 10 pt either side of the words, 7 either side of the glyph
  /// it shows instead where the row is too narrow for them (the narrowest sidebar). Tips ring the key, not the 28 pt.
  public static let dewAgentKeyHeight: CGFloat = 24
  public static let dewAgentKeyCornerRadius: CGFloat = 8
  public static let dewAgentKeyWordsInset: CGFloat = 10
  public static let dewAgentKeyGlyphInset: CGFloat = 7
  public static let dewAgentKeyGlyphSize: CGFloat = 15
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
  /// where the workspace title starts.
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
  /// 600 wide fits a half-screen tile (or Split View) on a 1280 pt display, 380 tall about a quarter tile on an 800 pt one.
  public static let windowMinSize = CGSize(width: 600, height: 380)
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
/// This part is Foundation only (the AppKit twin compiles it too); `Motion.scaled` and the presets rebuilt for AppKit
/// are in `Animation.swift`, the system's Reduce Motion in `Motion+ReduceMotion.swift`.
/// Loops (pulses, shimmers, spinners, glows) keep their period, and waits before a motion (hover rests, dismiss times)
/// keep theirs: neither is a move. The first-launch intro (`FirstLaunchIntro`, `GlassIntro`, `SignInIntro`) takes none of
/// it, deliberately: the intro always plays as designed. With "Allow Animations" off, or Reduce Motion
/// on, every animation keeps its designed length (`effectiveFactor`), so what animates then, and how, is as before: the
/// policy's animations are instant with animations off, and the few that animate anyway (`Motion.scaled`, AppKit's)
/// play as designed. Developer mode's Animation speed multiplies on top (`developerFactor`, `DeveloperSpeed`), whatever
/// the above: 1 (Normal) unless a developer set it.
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

  /// Developer mode's Animation speed (`DeveloperSpeed.lengthFactor`): every move's length × this, on top of the app's.
  /// 1 (Normal) unless a developer chose a speed; the app sets it from the preference.
  public nonisolated(unsafe) static var developerFactor: Double = 1

  /// Developer mode's Slow motion for SwiftUI's own animations (today's app): they run on SwiftUI's clock, not the
  /// window's layer clock Slow motion slows (`DeveloperWindowClock`), so `Motion.scaled` stretches them by this too. 1
  /// unless Slow motion is set. Nothing on the layer clock takes it (`duration`, `response`, the AppKit app's moves): the
  /// window's clock slows those already. A SwiftUI animation under way keeps its length; the next one takes it.
  public nonisolated(unsafe) static var developerClockFactor: Double = 1

  /// The app's own factor: `factor`, or 1 with Reduce Motion on or "Allow Animations" off (as designed: as before).
  public static var designFactor: Double { reduceMotion || !animationsAllowed ? 1 : factor }

  /// The factor in effect now: the app's (`designFactor`) × developer mode's (`developerFactor`).
  public static var effectiveFactor: Double { designFactor * developerFactor }

  /// How much faster than designed an animation plays.
  public static var speed: Double { 1 / effectiveFactor }

  /// A timed motion's length (or a delay inside it), in seconds.
  public static func duration(_ seconds: Double) -> Double { seconds * effectiveFactor }

  /// A spring's response (SwiftUI's `response`, Core Animation's stiffness (2π / response)²), in seconds.
  public static func response(_ seconds: Double) -> Double { seconds * effectiveFactor }
}

/// The "Enable animations" preference (`Preferences.enableAnimations`, default on).
public struct AnimationPolicy: Equatable, Sendable {
  public var enabled: Bool

  public init(enabled: Bool = true) {
    self.enabled = enabled
  }

  public static let enabled = AnimationPolicy(enabled: true)
  public static let disabled = AnimationPolicy(enabled: false)
}

public extension AnimationPolicy {
  /// The app's policy from the "Allow Animations" preference, for code outside view bodies (`withAppAnimation`). The
  /// app keeps it in sync with the preference.
  @MainActor static var app = AnimationPolicy() {
    didSet { Motion.animationsAllowed = app.enabled }
  }
}
