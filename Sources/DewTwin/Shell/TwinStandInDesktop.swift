import AppKit
import DewCore

/// The fixed stand-in for the desktop under the glass frame in snapshots and tests (DevTools/UIScenarios+SwiftUI.swift's
/// `StandInDesktopView`, on Core Animation): a diagonal blue → yellow → green → red gradient, top left to bottom right,
/// with 30 pt white stripes at 55 % every 120 pt from the left edge. Inside the window, under the glass, only while
/// `AppState.showsStandInDesktop`.
@MainActor
final class TwinStandInDesktop: NSView {
  private let gradient = CAGradientLayer()
  private var stripes: [CALayer] = []

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    gradient.colors = [NSColor(srgbRed: 0.12, green: 0.44, blue: 0.85, alpha: 1), NSColor(srgbRed: 0.95, green: 0.69, blue: 0.20, alpha: 1),
                       NSColor(srgbRed: 0.17, green: 0.71, blue: 0.45, alpha: 1), NSColor(srgbRed: 0.91, green: 0.25, blue: 0.18, alpha: 1)]
      .map(\.cgColor)
    gradient.startPoint = CGPoint(x: 0, y: 0)
    gradient.endPoint = CGPoint(x: 1, y: 1)
    gradient.actions = ["bounds": NSNull(), "position": NSNull()]
    layer?.addSublayer(gradient)
    layer?.masksToBounds = true
    for _ in 0..<40 {
      let stripe = CALayer()
      stripe.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor
      stripe.actions = ["bounds": NSNull(), "position": NSNull()]
      layer?.addSublayer(stripe)
      stripes.append(stripe)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func layout() {
    super.layout()
    gradient.frame = bounds
    for (index, stripe) in stripes.enumerated() {
      stripe.frame = CGRect(x: CGFloat(index) * 120, y: 0, width: 30, height: bounds.height)
    }
  }
}
