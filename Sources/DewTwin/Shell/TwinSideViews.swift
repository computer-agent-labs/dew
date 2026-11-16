import AppKit
import DewCore

/// The side view on the split's panel glass (PaneCards.swift's `SidePaneCard.sideContent`, in AppKit): the view for
/// `rightPanel.sideViewType` below the band, clipped to the card's corners, on the frame colour where there is no glass.
///
/// The panel glass itself is the root's `sidePanel` (a `TwinPanelGlass` under this view, TwinRootView's layout): this
/// view draws no fill on it from macOS 26, as today's side views draw none on `PanelGlass`; before, `palette.background`.
/// The extensions manager comes from `Group3Shell.sideView` (its "From folders on your Mac" row fills with
/// `palette.background.highlighted(.low)` on that glass, as today's).
@MainActor
final class TwinSideViews: NSView {
  /// Fading out on its close (`TwinRootView.fadeOutSidePanel`): still drawn, but the pointer goes through it and
  /// VoiceOver doesn't find it, as today's card leaving the tree. Keys are left alone: the
  /// chat's field keeps the keyboard until the fade ends on purpose.
  var leaving = false
  override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }
  override func accessibilityChildren() -> [Any]? { leaving ? [] : super.accessibilityChildren() }
  override func accessibilityHitTest(_ point: NSPoint) -> Any? { leaving ? nil : super.accessibilityHitTest(point) }

  private let app: AppState
  private var current: (type: String, view: NSView)?
  /// The band's hairline over the view (`ToolbarBandDivider`): primary at 5 %, one pixel, at the band's edge (and the
  /// card's outline inset) as it opens or closes, never fading.
  private let divider = TwinStillLayer()
  /// The frame colour where there's no glass (`place` runs in the root's layout pass and reads only this: port rule 1).
  private var background: NSColor?
  private var observation: TwinObservation?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
    divider.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
    divider.zPosition = 10
    layer?.addSublayer(divider)
    observation = TwinObservation(value: { [weak app] in app?.palette.background }, changed: { [weak self] _ in
      guard let self else { return }
      self.background = self.app.palette.background
      self.layer?.backgroundColor = LiquidGlass.isAvailable ? nil : self.background?.cgColor(in: self.effectiveAppearance)
    })
    background = app.palette.background
  }

  /// Makes the view for the panel's type (outside layout: the root asks on each change of its state while the panel
  /// shows a side view; a view made in a layout pass starts its observations inside it).
  func prepare() {
    let type = String(describing: app.rightPanel.sideViewType)
    guard current?.type != type else { return }
    current?.view.removeFromSuperview()
    let view: NSView
    if app.rightPanel.sideViewType == .cheatSheet, let commands = app.commandSystem {
      view = TwinCheatSheet(env: commands.env, palette: app.palette)
    } else if app.rightPanel.sideViewType == .downloadManager {
      view = TwinDownloadsSide(app: app)
    } else if app.rightPanel.sideViewType == .home {
      view = TwinSplitHome(app: app)
    } else if app.rightPanel.sideViewType == .assistant {
      // Ask Dew: Dew Agent's chat (`ShellExtras.askDewPanel`), or, in a build without it, the panel with only its
      // composer (`AskDewPanel`).
      view = AppExtras.shell?.askDewPanel(app: app) ?? AskDewPanel(app: app)
    } else if let group3 = Group3Shell.sideView(app: app) {
      view = group3
    } else {
      // `default: SplitScreenHomeView()` (tags, a side page's slot without one, other side modals).
      view = TwinSplitHome(app: app)
    }
    addSubview(view)
    current = (type, view)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Shows the side view `prepare` made in `card`, `band` below its top (in the root's layout pass: stored state only).
  func place(card: CGRect, band: CGFloat, cornerRadius: CGFloat, motion: Animation?) {
    layer?.cornerRadius = cornerRadius
    layer?.backgroundColor = LiquidGlass.isAvailable ? nil : background?.cgColor(in: effectiveAppearance)
    TwinLayerMotion.set(self, frame: card, animation: motion)
    current?.view.frame = CGRect(x: 0, y: band, width: card.width, height: max(0, card.height - band))
    let pixel = 1 / max(1, window?.backingScaleFactor ?? 2)
    let edge = band > 0.5 ? (band + (cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0)).rounded(.up) : 0
    divider.isHidden = edge == 0
    divider.backgroundColor = NSColor.labelColor.opacity(0.05).cgColor(in: effectiveAppearance)
    TwinLayerMotion.set(divider, frame: CGRect(x: 0, y: edge - pixel, width: card.width, height: pixel), animation: motion)
  }
}
