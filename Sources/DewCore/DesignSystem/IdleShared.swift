import CoreImage
import Foundation

/// Something costly to hold, made on first use and let go `releaseAfter` seconds after the last use ended (a use in
/// that time keeps it): Core Image's contexts. Creating the first one in the process sets up Core Image's Metal shaders
/// and pipelines, about 155 MB of Dew's memory on macOS 27, held for as long as any context lives; a burst of uses (a
/// sidebar's tiles drawn for a new look) still shares one. Thread-safe: callers run on any thread, at the same time.
public final class IdleShared<Value>: @unchecked Sendable {
  private let lock = NSLock()
  private let make: () -> Value
  private let releaseAfter: TimeInterval?
  /// Runs a release after `releaseAfter` seconds (tests run it themselves).
  private let releaseLater: @Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void
  private var value: Value?
  private var inUse = 0
  private var generation = 0
  private var madeCount = 0
  /// How many times it was made (tests).
  public var made: Int { lock.withLock { madeCount } }

  /// `releaseAfter` nil: never let go.
  public init(releaseAfter: TimeInterval?,
              releaseLater: (@Sendable (TimeInterval, @escaping @Sendable () -> Void) -> Void)? = nil,
              make: @escaping () -> Value) {
    self.releaseAfter = releaseAfter
    let queue = DispatchQueue(label: "dew.idle-shared", qos: .utility)
    self.releaseLater = releaseLater ?? { delay, release in queue.asyncAfter(deadline: .now() + delay, execute: release) }
    self.make = make
  }

  /// Whether it is held now (tests).
  public var isHeld: Bool { lock.withLock { value != nil } }

  /// Runs `body` with it, making it if it was let go.
  public func use<T>(_ body: (Value) -> T) -> T {
    let held: Value = lock.withLock {
      inUse += 1
      generation += 1
      if let value { return value }
      let made = make()
      value = made
      madeCount += 1
      return made
    }
    defer { finished() }
    return body(held)
  }

  private func finished() {
    let idleSince: Int? = lock.withLock {
      inUse -= 1
      return inUse == 0 ? generation : nil
    }
    guard let idleSince, let releaseAfter else { return }
    releaseLater(releaseAfter) { [weak self] in self?.release(ifIdleSince: idleSince) }
  }

  /// Lets it go now unless a use runs (tests).
  public func letGoIfIdle() { release(ifIdleSince: lock.withLock { generation }) }

  /// Lets it go if no use started since `generation` and none runs.
  private func release(ifIdleSince generation: Int) {
    let held: Value? = lock.withLock {
      guard inUse == 0, self.generation == generation else { return nil }
      defer { value = nil }
      return value
    }
    _ = held   // released here, outside the lock
  }
}

public extension IdleShared where Value == CIContext {
  /// Seconds without a picture drawn before a picture's Core Image context goes. Making it again costs about 90 ms
  /// (macOS 27, M1, Release), on the main thread for the pictures a frame needs at once, so a minute: a stretch of use
  /// (a sidebar resized, a sheet's cards hovered, a theme switched back and forth) pays it once.
  static var pictureIdleRelease: TimeInterval { 60 }
}

/// The Core Image context for the pictures baked in sRGB (as the layers composite): the pressed-in glass, the folder
/// card's carve, the archived card's rest picture and its placeholder, Settings' still. One for all of them: while any
/// context lives Core Image keeps its setup, so one each would save no memory, and each would be made again on its own
/// (70-120 ms) when a theme switch after a quiet minute redraws several in one frame. Let go after
/// `IdleShared.pictureIdleRelease`.
public enum PictureContext {
  public static let sRGB = IdleShared<CIContext>(releaseAfter: IdleShared<CIContext>.pictureIdleRelease) {
    let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    return CIContext(options: [.workingColorSpace: srgb, .outputColorSpace: srgb])
  }

  /// A small blur drawn with `sRGB` off the main thread: makes it if it was let go, before a frame that will need it,
  /// and keeps it for another while. At the user's priority, since the main thread may wait on the make.
  public static func warm() {
    DispatchQueue.global(qos: .userInitiated).async {
      let extent = CGRect(x: 0, y: 0, width: 8, height: 8)
      let image = CIImage(color: .black).cropped(to: extent).applyingGaussianBlur(sigma: 3).cropped(to: extent)
      _ = sRGB.use { $0.createCGImage(image, from: extent) }
    }
  }
}
