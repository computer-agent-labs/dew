import AppKit
import DewCore

/// The empty place beside the page while another is dragged over it: the main card slides over for it, and a page let go
/// there opens in it. Under the cards, so the main card's edge uncovers it, and the page let go comes in over it.
@MainActor
final class SidePlace: NSView {
  private static let fade = Animation.easeOut(duration: 0.24)
  private var generation = 0
  private(set) var shown = false

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer?.opacity = 0
    isHidden = true
    layer?.borderWidth = 1.5
    layer?.cornerCurve = .continuous
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  /// Its fill, read outside the root's layout.
  func paint(_ fill: NSColor) {
    layer?.backgroundColor = fill.cgColor(in: effectiveAppearance)
    layer?.borderColor = NSColor.line.cgColor(in: effectiveAppearance)
  }

  /// Open at `card`, or gone: `taken`, a page is coming in over it, so it stays till that one covers it.
  func show(_ card: CGRect?, cornerRadius: CGFloat, taken: Bool) {
    if let card {
      layer?.cornerRadius = cornerRadius
      if frame != card { frame = card }
    }
    guard shown != (card != nil), let layer else { return }
    shown = card != nil
    generation &+= 1
    let now = generation
    if shown { isHidden = false }
    let fade = AnimationPolicy.app(Self.fade)
    if !taken { LayerMotion.set(layer, "opacity", to: shown ? 1 : 0, animation: fade) }
    guard !shown else { return }
    DispatchQueue.main.asyncAfter(deadline: .now() + (fade?.duration ?? 0) + 0.05) { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.generation == now else { return }
        self.layer.map { LayerMotion.set($0, "opacity", to: 0, animation: nil) }
        self.isHidden = true
      }
    }
  }
}
