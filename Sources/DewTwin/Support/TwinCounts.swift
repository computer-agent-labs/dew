import AppKit
import ObjectiveC
import QuartzCore

/// `DEW_TWIN_COUNTS=1`: a measuring switch for page-speed runs. Counts, by class, every view laid out
/// (`NSView.layout`), every view drawn (`NSView.draw(_:)` through `displayIfNeeded`) and every layer whose contents were
/// redrawn (`CALayer.display`), every observation that fired (`TwinObservation`, by where it was made, `File:line`) and
/// every one that fired for a write of the same value and so did nothing (`init(value:…)`), and prints the busiest every 5 s
/// to stderr as `twin.counts <seconds> layout … | draw … | display … | fires … | unchanged …`. A Speedometer run with it says which of the twin's views redo work while a page runs: what makes each
/// commit heavier than today's. Off, nothing is swapped.
@MainActor
enum TwinCounts {
  static let isOn = ProcessInfo.processInfo.environment["DEW_TWIN_COUNTS"] == "1"
  nonisolated(unsafe) static var layouts: [String: Int] = [:]
  nonisolated(unsafe) static var draws: [String: Int] = [:]
  nonisolated(unsafe) static var displays: [String: Int] = [:]
  nonisolated(unsafe) static var fires: [String: Int] = [:]
  nonisolated(unsafe) static var unchangedFires: [String: Int] = [:]
  private static var started = false
  private static var timer: Timer?
  private static let start = CACurrentMediaTime()

  static func startIfAsked() {
    guard isOn, !started else { return }
    started = true
    swap(NSView.self, #selector(NSView.layout), #selector(NSView.twinCounts_layout))
    swap(NSView.self, #selector(NSView.draw(_:)), #selector(NSView.twinCounts_draw(_:)))
    swap(CALayer.self, #selector(CALayer.display), #selector(CALayer.twinCounts_display))
    timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
      MainActor.assumeIsolated { report() }
    }
  }

  private static func swap(_ cls: AnyClass, _ original: Selector, _ replacement: Selector) {
    guard let a = class_getInstanceMethod(cls, original), let b = class_getInstanceMethod(cls, replacement) else { return }
    method_exchangeImplementations(a, b)
  }

  private static func top(_ counts: [String: Int]) -> String {
    let total = counts.values.reduce(0, +)
    let busiest = counts.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key)=\($0.value)" }.joined(separator: " ")
    return "total=\(total) \(busiest)"
  }

  private static func report() {
    let seconds = Int(CACurrentMediaTime() - start)
    let line = "twin.counts \(seconds)s layout \(top(layouts)) | draw \(top(draws)) | display \(top(displays))"
      + " | fires \(top(fires)) | unchanged \(top(unchangedFires))\n"
    FileHandle.standardError.write(line.data(using: .utf8)!)
    layouts.removeAll(keepingCapacity: true)
    draws.removeAll(keepingCapacity: true)
    displays.removeAll(keepingCapacity: true)
    fires.removeAll(keepingCapacity: true)
    unchangedFires.removeAll(keepingCapacity: true)
  }
}

extension NSView {
  @objc func twinCounts_layout() {
    if Thread.isMainThread { TwinCounts.layouts[String(describing: type(of: self)), default: 0] += 1 }
    twinCounts_layout()  // swapped: NSView's own layout
  }

  @objc func twinCounts_draw(_ dirtyRect: NSRect) {
    if Thread.isMainThread { TwinCounts.draws[String(describing: type(of: self)), default: 0] += 1 }
    twinCounts_draw(dirtyRect)
  }
}

extension CALayer {
  @objc func twinCounts_display() {
    if Thread.isMainThread {
      let owner = delegate.map { String(describing: type(of: $0)) } ?? String(describing: type(of: self))
      TwinCounts.displays[owner, default: 0] += 1
    }
    twinCounts_display()
  }
}
