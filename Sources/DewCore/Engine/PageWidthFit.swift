import Foundation

/// One document's temporary layout fit. Measurements and zoom writes are supplied by the browser so a
/// reply can be rejected after a new document, resize, or user zoom without touching the new page.
@MainActor
public final class PageWidthFit {
  public struct Measurement: Decodable {
    public let viewport: Int
    public let content: Int
    public let deviceScale: Double

    var overflows: Bool { content > viewport }

    var fitFactor: Double? {
      guard viewport > 0, content > viewport, deviceScale.isFinite, deviceScale > 0 else { return nil }
      let overflow = content - viewport
      guard overflow <= 48, Double(overflow) <= Double(viewport) * 0.05 else { return nil }
      return max(PageWidthFit.minimumFactor, Double(viewport) / Double(content))
    }
  }

  public enum Availability: Equatable {
    case hidden, suspended, ready
  }

  public enum Reading {
    case measured(Measurement), locked, unavailable
  }

  public typealias Measure = (Double?, (width: Double, height: Double), @escaping @MainActor (Reading) -> Void) -> Void
  private nonisolated static let minimumFactor = 0.95
  private static let settle: Duration = .milliseconds(160)

  private let scheduler: any ShellScheduler
  private let dragging: () -> Bool
  private let screenScale: () -> Double?
  private let measure: Measure
  private let observeLayout: (Bool) -> Void
  private let apply: (Double) -> Bool
  private let changed: () -> Void

  private var automatic = false
  private var requested = false
  private var optedOut = false
  private var availability = Availability.hidden
  private var viewport = (width: 0, height: 0)
  private var generation = 0
  private var waiting: ScheduledWork?
  private var waitingForInputEnd = false
  private var applied = 1.0
  private var verifiedFit: (paneWidth: Int, cssWidth: Int)?
  private var baseScale: Double?
  /// Published only after a renderer reading confirms the page fits.
  public private(set) var fittedFactor: Double?

  /// `screenScale` is the window's current backing scale: a window moved to another display changes the
  /// renderer's device scale, and a stale expectation would reject every later reading.
  public init(scheduler: any ShellScheduler = ClockScheduler(), dragging: @escaping () -> Bool,
              screenScale: @escaping () -> Double? = { nil },
              measure: @escaping Measure, observeLayout: @escaping (Bool) -> Void,
              apply: @escaping (Double) -> Bool, changed: @escaping () -> Void) {
    self.scheduler = scheduler
    self.dragging = dragging
    self.screenScale = screenScale
    self.measure = measure
    self.observeLayout = observeLayout
    self.apply = apply
    self.changed = changed
  }

  /// Actual Size opts this document out of automatic fitting only; Fit Page Width can still ask for it.
  public var canRequest: Bool { availability == .ready && viewport.width > 0 }
  private var canCheck: Bool { canRequest && (requested || (automatic && !optedOut)) }

  public func setAutomatic(_ enabled: Bool) {
    guard enabled != automatic else { return }
    automatic = enabled
    if !enabled {
      requested = false
      clear()
    }
    restart()
  }

  public func setAvailability(_ value: Availability) {
    guard value != availability else { return }
    availability = value
    if value == .suspended { clear() }
    restart()
  }

  public func viewportChanged(width: Int, height: Int) {
    guard viewport != (width, height) else { return }
    viewport = (width, height)
    restart()
  }

  public func resizeInputEnded() {
    guard waitingForInputEnd, !dragging() else { return }
    restart()
  }

  public func request() {
    guard canRequest, fittedFactor == nil else { return }
    requested = true
    restart()
  }

  public func documentChanged() {
    optedOut = false
    requested = false
    clear()
    restart()
  }

  /// Chromium has already released its temporary level. Do not re-enter it while it is changing zoom.
  public func engineEnded(manualZoom: Bool) {
    applied = 1
    if manualZoom { cancelForManualZoom() } else { documentChanged() }
  }

  /// True when returning to actual size only needs to remove Dew's temporary fit.
  @discardableResult
  public func cancelForManualZoom() -> Bool {
    let hadFit = applied < 1 || fittedFactor != nil
    optedOut = true
    requested = false
    clear()
    restart()
    return hadFit
  }

  /// A renderer notification only schedules a decision. The next read still has to match the current pane and zoom.
  public func layoutChanged() {
    if canCheck { restart() }
  }

  private func restart() {
    waiting?.cancel()
    generation += 1
    waitingForInputEnd = false
    observeLayout(canCheck)
    guard canCheck else { return }
    guard readyForReading else { return }
    let ticket = generation
    waiting = scheduler.schedule(after: Self.settle) { [weak self] in
      guard let self, self.isCurrent(ticket), self.readyForReading else { return }
      self.read { fit, reading in
        if case .measured(let measurement) = reading { fit.consider(measurement) }
      }
    }
  }

  private var readyForReading: Bool {
    guard dragging() else { return true }
    waitingForInputEnd = true
    return false
  }

  private func isCurrent(_ ticket: Int) -> Bool { generation == ticket && canCheck }

  private func read(then consume: @escaping (PageWidthFit, Reading) -> Void) {
    let ticket = generation
    let expected = (screenScale() ?? baseScale).map { $0 * applied }
    let size = (width: Double(viewport.width) / applied, height: Double(viewport.height) / applied)
    measure(expected, size) { [weak self] reading in
      guard let self, self.isCurrent(ticket), self.readyForReading else { return }
      consume(self, reading)
    }
  }

  private func consider(_ reading: Measurement) {
    let width = Int((Double(reading.viewport) * applied).rounded())
    guard reading.overflows else {
      // A clean root reports the viewport width even if its content is narrower. On widening, use
      // the previous verified CSS viewport as a zoom target, then verify it against the new layout.
      if let verifiedFit, viewport.width > verifiedFit.paneWidth {
        let target = min(1, Double(width) / Double(verifiedFit.cssWidth))
        if target > applied + 0.0001 {
          attempt(target, fallback: applied)
          return
        }
      }
      confirm(reading)
      return
    }

    let actual = Measurement(viewport: width, content: reading.content, deviceScale: baseScale ?? reading.deviceScale)
    guard let factor = actual.fitFactor else { clear(); return }
    baseScale = actual.deviceScale
    attempt(factor, fallback: Self.minimumFactor)
  }

  private func attempt(_ factor: Double, fallback: Double) {
    guard apply(factor) else { clear(); return }
    applied = factor
    read { fit, reading in
      switch reading {
      case .measured(let measurement) where !measurement.overflows:
        fit.confirm(measurement)
      case .measured where factor > fallback:
        fit.attempt(fallback, fallback: fallback)
      case .measured:
        fit.clear()
      case .locked:
        break // The observer rechecks when the scroll lock clears.
      case .unavailable:
        // A temporary renderer failure must not leave an unverified zoom in place.
        if let previous = fit.fittedFactor, fit.apply(previous) {
          fit.applied = previous
        } else {
          fit.clear()
        }
      }
    }
  }

  private func confirm(_ reading: Measurement) {
    guard applied < 1 else { clear(); return }
    verifiedFit = (viewport.width, reading.viewport)
    publish(applied)
  }

  private func clear() {
    if applied < 1 { _ = apply(1) }
    applied = 1
    baseScale = nil
    verifiedFit = nil
    publish(nil)
  }

  private func publish(_ factor: Double?) {
    guard fittedFactor != factor else { return }
    fittedFactor = factor
    changed()
  }
}
