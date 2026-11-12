import AppKit
import DewCore

/// The side view on the split's panel glass (PaneCards.swift's `SidePaneCard.sideContent`, in AppKit): the view for
/// `rightPanel.sideViewType` below the band, clipped to the card's corners, on the frame colour where there is no glass.
///
/// Built so far: the shortcuts cheat sheet, the downloads, the split home. Not built yet: Dew Agent, extensions, the band's
/// divider over it (`TwinStub`).
@MainActor
final class TwinSideViews: NSView {
  private let app: AppState
  private var current: (type: String, view: NSView)?

  init(app: AppState) {
    self.app = app
    super.init(frame: .zero)
    wantsLayer = true
    layer?.masksToBounds = true
    layer?.cornerCurve = .continuous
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
      } else {
        view = NSView()
        TwinStub.notBuilt("side view \(type)")
      }
      addSubview(view)
      current = (type, view)
    }
    TwinStub.notBuilt("side view band divider")
    current?.view.frame = CGRect(x: 0, y: band, width: card.width, height: max(0, card.height - band))
  }
}
