import AppKit
import DewCore

/// A page card (PaneCards.swift's `PaneCard` + `PaneContent` + `BrowserHostView`, in AppKit): the card's clip, 1 pt inside
/// its outline and concentric with it, and in it the engine's page view, framed at the pane's content frame by the shared
/// `BrowserContainerView`. Ownership of the page view is BrowserHostView's: a page in its fullscreen window or a
/// mini-window belongs to that window's host; otherwise to its pane.
///
/// Built so far: the page itself. Not yet: the toolbar band, the outline and typing ring, the new page, the error and
/// popped-out cards, and what's drawn over the page (`TwinStub`).
@MainActor
final class TwinPageCard: NSView {
  enum Pane { case main, side }

  private let app: AppState
  private let pane: Pane
  private let container = BrowserContainerView()
  private var observation: TwinObservation?
  private var contentInClip = CGRect.zero
  private var contentRadius: CGFloat = 0
  private var updateGeneration = 0

  init(app: AppState, pane: Pane) {
    self.app = app
    self.pane = pane
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(container)
    observation = TwinObservation(read: { [weak self] in self?.readPage() }, changed: { [weak self] motion in
      self?.updatePage(animated: motion != nil)
    })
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
    if band > 0 { TwinStub.notBuilt("toolbar band and top bar") }
    frame = CGRect(x: clip.minX, y: clip.minY, width: max(0, clip.width), height: max(0, clip.height))
    container.frame = bounds
    updatePage(animated: motion != nil)
  }

  private func readPage() {
    guard let tab else { return }
    _ = tab.isNewPage
    _ = tab.liveState.miniWindowID
    _ = tab.liveState.inFullscreenWindow
    _ = tab.liveState.loadState.error
    _ = tab.liveState.pendingDeletion
    _ = tab.liveState.browserGeneration
  }

  /// BrowserHostView's `updateBrowser`.
  private func updatePage(animated: Bool) {
    updateGeneration &+= 1
    let generation = updateGeneration
    container.layer?.cornerRadius = contentRadius
    guard let tab, !tab.isNewPage else {
      if tab?.isNewPage == true { TwinStub.notBuilt("new page") }
      container.show(nil, frame: contentInClip)
      return
    }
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
