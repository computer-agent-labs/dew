import AppKit
import DewCore
import QuartzCore
import SwiftUI

/// The Workspaces sheet's opening fan: the sheet's first frame has this window's card
/// alone; the other cards in view come out from under it as flat card shapes (a card's fill and edge, no name, no
/// gradient) sliding to their places on the render server, while the main thread builds the real cards hidden; when the
/// slide ends the shapes go and the real cards show, in one commit.
///
/// About 150 ms ease-out, the next ring out 20 ms later (190 ms at most with three rings in view), as designed; they play
/// at the app's length (`Motion`), as does `latestEnd`. Any key, click or
/// scroll ends it at once and is then handled as usual. Off with Reduce Motion, with animations off, and with
/// `defaults write <bundle id> WorkspaceOverviewFan -bool NO`.
enum WorkspaceOverviewFan {
  /// The defaults key that turns it off (on when absent).
  static let defaultsKey = "WorkspaceOverviewFan"
  /// The slide, the ring's delay and the latest end at the app's length (`Motion`): 0.15 / 0.02 / 0.35 s designed.
  static var duration: CFTimeInterval { Motion.duration(0.15) }
  static var ringDelay: CFTimeInterval { Motion.duration(0.02) }
  /// When the fan ends whatever its slide did: past its longest slide (three rings: 150 + 2 × 20 ms) and a frame.
  static var latestEnd: CFTimeInterval { Motion.duration(0.35) }

  /// The last opening's slides as scheduled: each shape's length and delay (s; tests check them load-independently).
  @MainActor static var lastScheduled: [(duration: CFTimeInterval, delay: CFTimeInterval)] = []

  /// Whether the sheet opens with the fan now.
  @MainActor static var isOn: Bool {
    (UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true)
      && AnimationPolicy.app.enabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }

  /// One card's slide: from under this window's card to its place, after `delay`.
  struct Slide: Equatable {
    var from: CGRect
    var to: CGRect
    var delay: CFTimeInterval
  }

  /// The slides for the cards in view at the opening (strip coordinates of its visible part, top-left origin), from
  /// under the card at `current`, a ring of `ringDelay` per card of distance.
  static func slides(opening: WorkspaceOverview.StripOpening, current: Int, inset: CGFloat, cardWidth: CGFloat,
                     spacing: CGFloat, top: CGFloat, height: CGFloat) -> [Int: Slide] {
    let pitch = cardWidth + spacing
    func rect(_ index: Int) -> CGRect { CGRect(x: inset + CGFloat(index) * pitch - opening.offset, y: top, width: cardWidth, height: height) }
    var slides: [Int: Slide] = [:]
    for index in opening.inView where index != current {
      slides[index] = Slide(from: rect(current), to: rect(index), delay: Double(abs(index - current) - 1) * ringDelay)
    }
    return slides
  }
}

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
