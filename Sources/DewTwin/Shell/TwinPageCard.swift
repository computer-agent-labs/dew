import AppKit
import DewCore

/// A page card (PaneCards.swift's `PaneCard` + `PaneContent` + `BrowserHostView`, in AppKit): the card's clip, 1 pt inside
/// its outline and concentric with it, and in it the engine's page view, framed at the pane's content frame by the shared
/// `BrowserContainerView`. Ownership of the page view is BrowserHostView's: a page in its fullscreen window or a
/// mini-window belongs to that window's host; otherwise to its pane.
///
/// Built so far: the page, the card's faint fill under it and its outline over it, the typing ring (PaneCard's
/// `PeekCardEdges`, the same Core Animation view), the toolbar band (`ToolbarBandFillView`, shared), a new page's backdrop
/// (`TwinNewPage`). Not yet: the incognito new page, the error and popped-out cards, and what's drawn over the page (`TwinStub`).
@MainActor
final class TwinPageCard: NSView {
  enum Pane { case main, side }

  private let app: AppState
  private let pane: Pane
  private let container = BrowserContainerView()
  /// A new page's backdrop, up under the band (made when first needed).
  private var newPage: TwinNewPage?
  /// ⌘F's bar over the page's top, under the band.
  private var findBar: TwinFindBar?
  /// The card's faint fill (white 0.1 at 3 %) under the page, and its outline (primary at 5 %, 1 pt; the typing ring:
  /// the accent, 2 pt, with a 12 % glow) over it.
  private let fill = TwinCardEdges()
  private let outline = TwinCardEdges()
  /// The toolbar band: the page's top colour over the page's top, with its faint divider (PaneCard's `ToolbarBandFill`).
  private let band = ToolbarBandFillView()
  private var bandHeight: CGFloat = 0
  private var bandObservation: TwinObservation?
  private var observation: TwinObservation?
  private var edgesObservation: TwinObservation?
  private var cornerRadius: CGFloat = 0
  private var contentInClip = CGRect.zero
  private var contentRadius: CGFloat = 0
  private var updateGeneration = 0
  /// How far the card is cut back behind a Peek.
  private var peekInset: CGFloat = 0

  init(app: AppState, pane: Pane) {
    self.app = app
    self.pane = pane
    super.init(frame: .zero)
    wantsLayer = true
    layer?.addSublayer(fill.layer)
    addSubview(container)
    addSubview(band)
    // Over the page and the band: its own layer on top, above the subviews' layers.
    outline.layer.zPosition = 10
    layer?.addSublayer(outline.layer)
    observation = TwinObservation(read: { [weak self] in self?.readPage() }, changed: { [weak self] motion in
      self?.updatePage(animated: motion != nil)
    })
    bandObservation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.pane == .main ? PaneToolbarTint.main(self.app, palette: self.app.palette) : PaneToolbarTint.side(self.app, palette: self.app.palette)
    }, changed: { [weak self] _ in self?.updateBand() })
    edgesObservation = TwinObservation(read: { [weak self] in _ = self?.isTyping; _ = self?.app.palette.accent },
                                       changed: { [weak self] _ in self?.updateEdges() })
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }

  private var tab: BrowserTab? { pane == .main ? app.displayedPrimaryTab : app.displayedSecondaryTab }

  /// Lays the card out (PaneCard's frame maths): `card` and `content` in the root's coordinates.
  func place(card: CGRect, content: CGRect, cornerRadius: CGFloat, band: CGFloat, motion: Animation?) {
    let inset: CGFloat = cornerRadius > 0 ? ShellGeometry.cardOutlineInset : 0
    let clip = card.insetBy(dx: inset, dy: inset)
    contentInClip = CGRect(x: content.minX - clip.minX + inset, y: content.minY - clip.minY + inset,
                           width: content.width - 2 * inset, height: content.height - 2 * inset)
    contentRadius = max(0, cornerRadius - inset)
    bandHeight = band
    self.cornerRadius = cornerRadius
    TwinLayerMotion.set(self, frame: CGRect(x: clip.minX, y: clip.minY, width: max(0, clip.width), height: max(0, clip.height)),
                        animation: motion)
    // Its insides move with it, on the same curve: SwiftUI animates every frame inside the card together.
    let inside = CGRect(origin: .zero, size: CGSize(width: max(0, clip.width), height: max(0, clip.height)))
    TwinLayerMotion.set(container, frame: inside, animation: motion)
    // Behind a Peek its edges close in by a gutter on the Peek's spring (PaneCard's `peekInset`): the page's view and the
    // band by their own masks (shared, `BrowserContainerView.cutBack`, `ToolbarBandFillView.cutBack`), the fill and the
    // outline here, the new page with them.
    let peekInset = ModalLayerTwin.peekShown(app) ? ShellGeometry.margin : 0
    let peekMotion = peekInset != self.peekInset ? AnimationPolicy.app(.spring(response: PeekSpring.response, dampingFraction: PeekSpring.dampingFraction)) : motion
    self.peekInset = peekInset
    newPage?.place(inside.insetBy(dx: peekInset, dy: peekInset), cornerRadius: contentRadius, animation: peekMotion)
    fill.place(inside.insetBy(dx: peekInset, dy: peekInset), animation: peekMotion)
    outline.place(inside.insetBy(dx: peekInset, dy: peekInset), animation: peekMotion)
    container.cutBack(by: peekInset, cornerRadius: contentRadius)
    TwinLayerMotion.set(self.band, frame: CGRect(x: 0, y: 0, width: inside.width, height: bandHeight), animation: motion)
    // Its fills and divider on the same curve (the divider rides the band's edge as it opens or closes).
    for (layer, frame) in self.band.insideFrames(at: CGSize(width: inside.width, height: bandHeight)) {
      TwinLayerMotion.set(layer, frame: frame, animation: motion)
    }
    updateBand()
    updateEdges()
    updatePage(animated: motion != nil)
  }

  private func updateBand() {
    let tint = pane == .main ? PaneToolbarTint.main(app, palette: app.palette) : PaneToolbarTint.side(app, palette: app.palette)
    let width = max(1, bounds.width)
    let samePage = band.pageID == tab?.id
    band.pageID = tab?.id
    band.show(ToolbarBandFillView.Look(tint: tint, start: contentInClip.minX / width, end: contentInClip.maxX / width),
              fade: samePage && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    band.showDivider(tint.overBackdrop ? nil : ToolbarBandDivider.color(tint.colorScheme, in: effectiveAppearance),
                     scale: window?.backingScaleFactor ?? 2)
    band.cutBack(by: peekInset, cornerRadius: contentRadius, pane: bounds.size)
  }

  /// The page has the keyboard in a text field (PaneCard's `typing`): not in Traditional with single keys off.
  private var isTyping: Bool {
    guard let tab, tab.liveState.isEditableFocused, app.showsTypingIndicator, let ws = tab.workspace else { return false }
    return (ws.liveState.focusedOn == .secondary) == tab.displayInSideView
  }

  private func updateEdges() {
    let appearance = effectiveAppearance
    fill.show(PeekCardEdgesView.Look(filled: true, color: NSColor(white: 0.1, alpha: 0.03).cgColor, lineWidth: 0,
                                     glow: NSColor.clear.cgColor, cornerRadius: cornerRadius))
    let typing = isTyping
    let accent = app.palette.accent
    outline.show(PeekCardEdgesView.Look(filled: false,
                                        color: typing ? accent.cgColor(in: appearance) : NSColor.labelColor.opacity(0.05).cgColor(in: appearance),
                                        lineWidth: typing ? 2 : 1,
                                        glow: typing ? accent.opacity(0.12).cgColor(in: appearance) : NSColor.clear.cgColor,
                                        cornerRadius: cornerRadius))
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateEdges()
  }

  private func readPage() {
    guard let tab else { return }
    _ = tab.isNewPage
    _ = app.palette.incognito
    _ = tab.liveState.isFinding
    _ = tab.liveState.miniWindowID
    _ = tab.liveState.inFullscreenWindow
    _ = tab.liveState.loadState.error
    _ = tab.liveState.pendingDeletion
    _ = tab.liveState.browserGeneration
  }

  /// PaneContent's find bar: over the page while it's finding, under the band.
  private func showFindBar(_ tab: BrowserTab) {
    if tab.liveState.isFinding {
      if findBar == nil || findBar.map({ $0.tab !== tab }) == true {
        findBar?.removeFromSuperview()
        let bar = TwinFindBar(app: app, tab: tab)
        addSubview(bar, positioned: .below, relativeTo: band)
        findBar = bar
      }
      findBar?.frame = CGRect(x: 0, y: bandHeight, width: bounds.width, height: TwinFindBar.height)
    } else if let bar = findBar {
      bar.removeFromSuperview()
      findBar = nil
    }
  }

  /// PaneContent's `page` for a new page (or none): the backdrop, or in incognito its own new page (not built yet).
  private func showNewPage(_ shown: Bool) {
    let wanted = shown && !app.palette.incognito
    if shown, app.palette.incognito { TwinStub.notBuilt("incognito new page") }
    if wanted, newPage == nil {
      let view = TwinNewPage(app: app)
      addSubview(view, positioned: .below, relativeTo: band)
      newPage = view
      view.place(CGRect(origin: .zero, size: bounds.size), cornerRadius: contentRadius, animation: nil)
    } else if !wanted, let view = newPage {
      view.removeFromSuperview()
      newPage = nil
    }
  }

  /// BrowserHostView's `updateBrowser`.
  private func updatePage(animated: Bool) {
    updateGeneration &+= 1
    let generation = updateGeneration
    container.layer?.cornerRadius = contentRadius
    guard let tab, !tab.isNewPage else {
      container.show(nil, frame: contentInClip)
      showNewPage(true)
      findBar?.removeFromSuperview()
      findBar = nil
      return
    }
    showNewPage(false)
    showFindBar(tab)
    if tab.liveState.miniWindowID != nil || tab.liveState.inFullscreenWindow { TwinStub.notBuilt("popped-out page card") }
    if tab.liveState.loadState.error != nil { TwinStub.notBuilt("error page") }
    guard !tab.liveState.pendingDeletion, tab.liveState.miniWindowID == nil, !tab.liveState.inFullscreenWindow else {
      container.show(nil, frame: contentInClip)
      return
    }
    let runtime = app.runtime
    if let browser = runtime.browser(for: tab) {
      if browser.view.superview !== container { SwitchCost.count("pane.attach") }
      SwitchCost.measure("pane.show") { container.show(browser.view, frame: contentInClip, containerSize: bounds.size, animated: animated) }
    } else {
      // Creating a browser mutates observable state: never inside an update.
      container.show(nil, frame: contentInClip)
      let frame = contentInClip, size = bounds.size
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.updateGeneration == generation, let tab = self.tab, !tab.liveState.pendingDeletion,
                tab.liveState.miniWindowID == nil, !tab.liveState.inFullscreenWindow,
                let browser = SwitchCost.measure("browser.create", { runtime.ensureBrowser(for: tab) }) else { return }
          SwitchCost.measure("pane.show") { self.container.show(browser.view, frame: frame, containerSize: size) }
        }
      }
    }
  }
}
