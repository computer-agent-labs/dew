import AppKit
import DewCore

/// A page freed to save memory and coming back (Content/Feedback/PageComebackOverlay.swift's `PageComebackOverlay`, in
/// AppKit): its last picture (`ComebackPictureNSView`, with its sweep of light) over the page view until the live page
/// has painted, then fading out on a 0.2 s ease-out; only while it fits the page (its width within 2 pt) and the page
/// isn't stuck or crashed. A touch on it hands the page back early.
@MainActor
final class TwinPageComebackOverlay: NSView {
  private let app: AppState
  let tab: BrowserTab
  private let picture = ComebackPictureNSView()
  private var observation: TwinObservation?

  init(app: AppState, tab: BrowserTab) {
    self.app = app
    self.tab = tab
    super.init(frame: .zero)
    wantsLayer = true
    picture.touched = { [weak tab, weak app] in if let tab { app?.runtime.comebacks.pageTouched(tab) } }
    addSubview(picture)
    setAccessibilityElement(false)
    observation = TwinObservation(read: { [weak self] in
      guard let self else { return }
      _ = self.tab.liveState.comeback?.phase
      _ = self.tab.liveState.comeback.map { ObjectIdentifier($0) }
      _ = self.tab.liveState.trouble
      _ = self.app.palette.background
    }, changed: { [weak self] _ in self?.refresh(animated: true) })
    refresh(animated: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func removeFromSuperview() {
    observation?.cancel()
    picture.stopWatching()
    super.removeFromSuperview()
  }

  /// The picture that fits now, if any.
  private var fitting: PageComeback? {
    guard let comeback = tab.liveState.comeback, tab.liveState.trouble == nil, app.runtime.comebacks.fits(comeback, tab),
          abs(comeback.pointSize.width - bounds.width) <= 2 else { return nil }
    return comeback
  }

  private func refresh(animated: Bool) {
    guard let comeback = fitting else {
      picture.isHidden = true
      picture.stopWatching()
      return
    }
    picture.isHidden = false
    picture.show(comeback, backing: comeback.background?.nsColor ?? app.palette.background, sweeps: AnimationPolicy.app.enabled)
    picture.wantsLayer = true
    TwinLayerMotion.set(picture.layer!, "opacity", to: comeback.phase == .live ? 0 : 1,
                        animation: animated ? AnimationPolicy.app(.easeOut(duration: 0.2)) : nil)
  }

  /// A new size: shown or not by the width (its fade is the observation's, not this).
  override func layout() {
    super.layout()
    picture.frame = bounds
    let fits = fitting != nil
    if fits == picture.isHidden { refresh(animated: false) }
  }
}
