import CoreGraphics
import Foundation
import SwiftUI

/// Layout constants of the old shell. Sources: `Model/Services/LayoutState.swift` (margin,
/// radius, sidebar widths), `View/MainView/MainCompositeView.swift` (top bar, handle, divider),
/// `View/LeftPanel/Tabs/TabRow.swift` + `TabStyles.swift` (tab rows), `WorkspaceTitleView.swift`,
/// `WorkspaceRow.swift`, `Model/Services/SideViewState.swift` + `SideViewType.swift` (right panel),
/// `Utils/WindowDelegates.swift`, `View/MainView/ContentView.swift`, `ExternalTabWindowView.swift`,
/// `ModalSwitch.swift`, `NotificationsComponent.swift`.
public enum Metrics {
  // MARK: Frame
  /// `APP_MARGIN`: card inset from the window edges and gap between cards.
  public static let appMargin: CGFloat = 8
  /// `APP_CORNER_RADIUS` (= margin): content card / hole radius.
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
  /// Sidebar footer row: sync and ⌘.
  public static let sidebarFooterHeight: CGFloat = 30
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
  public static let miniWindowCornerRadius: CGFloat = 10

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

public extension Animation {
  /// Critically damped ~120 ms spring. Same maths as
  /// `interpolatingSpring(duration:bounce:)`: stiffness (2π/d)², damping 4π(1−bounce)/d.
  static let fastSnap = Animation.interpolatingSpring(stiffness: pow(2 * .pi / 0.12, 2), damping: 4 * .pi / 0.12)
  /// Critically damped ~400 ms spring.
  static let slowSmooth = Animation.interpolatingSpring(stiffness: pow(2 * .pi / 0.4, 2), damping: 4 * .pi / 0.4)
  /// `.instant`: no animation.
  static let instant: Animation? = nil
}

/// The "Enable animations" preference (default on). Gates `animationWrapper`; the pref is read
/// as stored (reading JSON-encoded defaults as `Bool` would break it).
public struct AnimationPolicy: Equatable, Sendable {
  public var enabled: Bool

  public init(enabled: Bool = true) {
    self.enabled = enabled
  }

  public static let enabled = AnimationPolicy(enabled: true)
  public static let disabled = AnimationPolicy(enabled: false)

  /// The animation to use: `animation` when enabled, nil (instant) otherwise.
  public func callAsFunction(_ animation: Animation?) -> Animation? {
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

  func body(content: Content) -> some View {
    content.animation(policy(animation), value: value)
  }
}

public extension View {
  /// `.animation(_:value:)` gated by the environment's `AnimationPolicy`.
  func animationWrapper<Value: Equatable>(_ animation: Animation?, value: Value) -> some View {
    modifier(PolicyAnimationModifier(animation: animation, value: value))
  }
}

public extension AnimationPolicy {
  /// The app's policy from the "Allow Animations" preference, for code outside view bodies (`withAppAnimation`). The
  /// app keeps it in sync with the preference.
  @MainActor static var app = AnimationPolicy()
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
