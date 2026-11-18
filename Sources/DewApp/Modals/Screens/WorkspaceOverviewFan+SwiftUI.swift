import AppKit
import DewCore
import QuartzCore
import SwiftUI

// SwiftUI's side of WorkspaceOverviewFan (WorkspaceOverviewFan.swift): kept apart so the AppKit twin
// compiles the fan's timing and slides without SwiftUI.

/// Behind the strip's cards while the fan runs: the flat shapes (`WorkspaceOverviewFanView`). Reads `fanning` alone, so
/// the fan's end re-evaluates this view, not the strip.
struct WorkspaceOverviewFanLayer: View {
  let state: WorkspaceOverviewState
  let slides: [WorkspaceOverviewFan.Slide]
  let cornerRadius: CGFloat
  @Environment(Palette.self) private var palette: Palette?
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.self) private var environment

  var body: some View {
    if state.fanning {
      let theme = CommandTheme(palette)
      // A card that isn't raised (`WorkspaceOverviewCardView`): its fill a step back, its hairline edge.
      let fill = theme.background.opacity(colorScheme == .dark ? 0.55 : 0.6).resolve(in: environment).cgColor
      let edge = Color.secondary.opacity(0.14).resolve(in: environment).cgColor
      WorkspaceOverviewFanView(slides: slides, fill: fill, edge: edge, cornerRadius: cornerRadius) { [weak state] in state?.endFan() }
        .allowsHitTesting(false)
    }
  }
}

private struct WorkspaceOverviewFanView: NSViewRepresentable {
  let slides: [WorkspaceOverviewFan.Slide]
  let fill: CGColor
  let edge: CGColor
  let cornerRadius: CGFloat
  let finished: @MainActor () -> Void

  func makeNSView(context: Context) -> FanNSView {
    let view = FanNSView()
    view.configure(slides: slides, fill: fill, edge: edge, cornerRadius: cornerRadius, finished: finished)
    return view
  }

  func updateNSView(_ view: FanNSView, context: Context) {}

  static func dismantleNSView(_ view: FanNSView, coordinator: ()) { view.stop() }

  /// The shapes, made and set sliding once the view has its size; takes no clicks.
  final class FanNSView: NSView {
    private var slides: [WorkspaceOverviewFan.Slide] = []
    private var fill: CGColor?
    private var edge: CGColor?
    private var cornerRadius: CGFloat = 0
    private var finished: (@MainActor () -> Void)?
    private var started = false

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(slides: [WorkspaceOverviewFan.Slide], fill: CGColor, edge: CGColor, cornerRadius: CGFloat,
                   finished: @escaping @MainActor () -> Void) {
      self.slides = slides
      self.fill = fill
      self.edge = edge
      self.cornerRadius = cornerRadius
      self.finished = finished
      wantsLayer = true
    }

    override func layout() {
      super.layout()
      guard !started, bounds.width > 0, let layer else { return }
      started = true
      guard !slides.isEmpty else {
        finish()
        return
      }
      let now = CACurrentMediaTime()
      WorkspaceOverviewFan.lastScheduled = []
      CATransaction.begin()
      CATransaction.setCompletionBlock { [weak self] in MainActor.assumeIsolated { self?.finish() } }
      for slide in slides {
        let shape = CALayer()
        shape.bounds = CGRect(origin: .zero, size: slide.to.size)
        shape.position = CGPoint(x: slide.to.midX, y: slide.to.midY)
        shape.backgroundColor = fill
        shape.borderColor = edge
        shape.borderWidth = 0.5
        shape.cornerRadius = cornerRadius
        shape.cornerCurve = .continuous
        layer.addSublayer(shape)
        let move = CABasicAnimation(keyPath: "position")
        move.fromValue = NSValue(point: CGPoint(x: slide.from.midX, y: slide.from.midY))
        move.toValue = NSValue(point: CGPoint(x: slide.to.midX, y: slide.to.midY))
        move.duration = WorkspaceOverviewFan.duration  // motion: scaled where it's defined
        move.beginTime = now + slide.delay  // motion: scaled where it's defined (ringDelay)
        move.fillMode = .backwards
        move.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shape.add(move, forKey: "fan")
        WorkspaceOverviewFan.lastScheduled.append((move.duration, move.beginTime - now))
      }
      CATransaction.commit()
    }

    private func finish() {
      guard let finished else { return }
      self.finished = nil
      finished()
    }

    func stop() {
      finished = nil
      layer?.sublayers?.forEach { $0.removeAllAnimations() }
    }
  }
}
