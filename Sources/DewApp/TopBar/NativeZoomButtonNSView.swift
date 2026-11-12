import AppKit
import DewCore

// The stoplights' system zoom button (moved out of TrafficLightsView.swift): SwiftUI-free, so the AppKit twin
// shares it.

final class NativeZoomButtonNSView: TopBarTrackingNSView {
  /// Transparent parent: the button is still hit-tested, hover-tracked and accessible, but never drawn.
  private let veil = NSView()
  private let button = NSWindow.standardWindowButton(.zoomButton, for: [.titled, .closable, .miniaturizable, .resizable])

  override init(frame: NSRect) {
    super.init(frame: frame)
    veil.alphaValue = 0
    addSubview(veil)
    if let button { veil.addSubview(button) }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override func layout() {
    super.layout()
    veil.frame = bounds
    button?.frame = veil.bounds
  }
}
