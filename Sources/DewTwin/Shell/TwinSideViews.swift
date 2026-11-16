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
  var leaving = false {
    didSet { if !leaving { reshownWhileLeaving = false } }
  }
  /// The cheat sheet was put back in as a new showing during this fade (`prepare`): once per fade.
  private var reshownWhileLeaving = false
  override func hitTest(_ point: NSPoint) -> NSView? { leaving ? nil : super.hitTest(point) }
  override func accessibilityChildren() -> [Any]? { leaving ? [] : super.accessibilityChildren() }
  override func accessibilityHitTest(_ point: NSPoint) -> Any? { leaving ? nil : super.accessibilityHitTest(point) }

  private let app: AppState
  private var current: (type: String, view: NSView)?
  /// The window's kept cheat sheet while it's `current` (`KeptCheatSheet`): put back as a new one starts when it
  /// leaves (`releaseCurrent`).
  private var heldSheet: KeptCheatSheet?
  /// A release asked for in the root's layout pass, run right after its commit (`releaseAfterCommit`).
  private var pendingRelease: ScheduledWork?
  private static let cheatSheetType = String(describing: SideViewType.cheatSheet)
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
    pendingRelease?.cancel()
    pendingRelease = nil
    // The cheat sheet asked for again while the closing panel still fades out: today's makes a second card with a
    // sheet that starts as a new one (no search, Side Page off, at the top, its rows worked out again). Here the same
    // panel fades back in, so its sheet is let go and put back in as a new showing.
    if leaving, !reshownWhileLeaving, current?.type == Self.cheatSheetType {
      reshownWhileLeaving = true
      releaseCurrent()
    }
    let type = String(describing: app.rightPanel.sideViewType)
    guard current?.type != type else { return }
    releaseCurrent()
    let view: NSView
    if app.rightPanel.sideViewType == .cheatSheet, let commands = app.commandSystem {
      // Kept built after its first showing (`KeptCheatSheet`), its rows worked out again for this showing;
      // `DEW_RIGHT_PANEL_OPEN_OLD=1` (read at every showing): a new one each time, as today's `PaneCards` does.
      if RightPanelOpen.old {
        view = TwinCheatSheet(env: commands.env, palette: app.palette)
      } else {
        let kept = KeptCheatSheet.kept(in: app, commands: commands)
        // Today's slot takes a sheet of its own when the kept one is still in another card (a reopen during the
        // close's fade); here only this view holds it and lets go of it first, so this keeps today's rule only.
        let sheet = kept.host.superview == nil ? kept : KeptCheatSheet(commands: commands, palette: app.palette)
        heldSheet = sheet
        sheet.host.shown()
        view = sheet.host
      }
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

  /// The panel has gone (its fade ended, or it hid at once): the cheat sheet leaves it, as today's slot lets go of it
  /// after the card's own removal (`KeptCheatSheetSlotView.release`): the kept one goes back to the window, put back as a
  /// new one starts, and with `DEW_RIGHT_PANEL_OPEN_OLD=1` the next showing makes a new one. Other side views stay as they
  /// were (made again only for another type, as before).
  func release() {
    pendingRelease?.cancel()
    pendingRelease = nil
    guard current?.type == Self.cheatSheetType else { return }
    releaseCurrent()
  }

  /// `release()` from the root's layout pass (the panel hidden at once): right after the commit that hides it, so the
  /// layout pass reads and writes no state. Nothing to do (the usual case: every layout while the panel is shut) costs no
  /// observer.
  func releaseAfterCommit() {
    guard current?.type == Self.cheatSheetType, pendingRelease == nil else { return }
    pendingRelease = ScheduledWork.afterCommit { [weak self] in
      guard let self else { return }
      self.pendingRelease = nil
      self.release()
    }
    // The after-commit observer runs on the run loop's next pass: wake it, or with nothing else to do the release would
    // wait for the next event.
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }

  /// Takes the current view out; a held kept sheet is put back as a new one starts (`CheatSheetModel.reset()`).
  private func releaseCurrent() {
    guard let current else { return }
    self.current = nil
    current.view.removeFromSuperview()
    if let sheet = heldSheet {
      heldSheet = nil
      if sheet.host === current.view { sheet.model.reset() }
    }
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

extension NSView {
  /// In a side card fading out on its close (`TwinSideViews.leaving`, `TwinPageCard.leaving`): a hover that starts now is
  /// ignored, as today's card leaving the tree takes no hover. For `mouseEntered` of views whose tracking areas are
  /// `.activeAlways` (they get the event whatever `hitTest` says): `guard !isInLeavingSideCard else { return }`. Walks up
  /// the superviews, on entry only.
  var isInLeavingSideCard: Bool {
    var view: NSView? = self
    while let current = view {
      if let side = current as? TwinSideViews, side.leaving { return true }
      if let card = current as? TwinPageCard, card.leaving { return true }
      view = current.superview
    }
    return false
  }
}
