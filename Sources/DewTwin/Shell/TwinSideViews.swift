import AppKit
import DewCore

/// The side view on the split's panel glass (PaneCards.swift's `SidePaneCard.sideContent`, in AppKit): the view for
/// `rightPanel.sideViewType` below the band, clipped to the card's corners, on the frame colour where there is no glass.
///
/// Built so far: the shortcuts cheat sheet, the downloads, the split home, Dew Agent's chat, the band's hairline over it. Not
/// built yet: extensions (`TwinStub`).
@MainActor
final class TwinSideViews: NSView {
  private let app: AppState
  private var current: (type: String, view: NSView)?
  /// The band's hairline over the view (`ToolbarBandDivider`): primary at 5 %, one pixel, at the band's edge (and the
  /// card's outline inset) as it opens or closes, never fading.
  private let divider = TwinStillLayer()

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
    divider.actions = ["frame": NSNull(), "bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
    divider.zPosition = 10
    layer?.addSublayer(divider)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  /// Shows the side view for the panel's type in `card`, `band` below its top.
  func place(card: CGRect, band: CGFloat, cornerRadius: CGFloat, motion: Animation?) {
    layer?.cornerRadius = cornerRadius
    layer?.backgroundColor = LiquidGlass.isAvailable ? nil : app.palette.background.cgColor(in: effectiveAppearance)
    TwinLayerMotion.set(self, frame: card, animation: motion)
    let type = String(describing: app.rightPanel.sideViewType)
    if current?.type != type {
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
        // `default: SplitScreenHomeView()` (tags, to-dos, a side page's slot without one, other side modals).
        view = TwinSplitHome(app: app)
      }
      addSubview(view)
      current = (type, view)
    }
    current?.view.frame = CGRect(x: 0, y: band, width: card.width, height: max(0, card.height - band))
    let pixel = 1 / max(1, window?.backingScaleFactor ?? 2)
    let edge = band > 0.5 ? (band + (cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0)).rounded(.up) : 0
    divider.isHidden = edge == 0
    divider.backgroundColor = NSColor.labelColor.opacity(0.05).cgColor(in: effectiveAppearance)
    TwinLayerMotion.set(divider, frame: CGRect(x: 0, y: edge - pixel, width: card.width, height: pixel), animation: motion)
  }
}
