#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// When something reaches the screen in one of our windows: background threads capture a region of the window as the
/// window server has it, back to back, with the time each capture returned, until `stop()`. How (`Method`): on a
/// window-server connection of the sampler's own (`E2EWindowConnection`), so the captures never stall the app's Core
/// Animation commits; where its SPI is missing, with `CGWindowListCreateImage` on the app's main connection (like
/// `E2ECapture`: no Screen Recording permission for our own windows), said once in the running test's log.
final class E2EScreenSampler: @unchecked Sendable {
  /// How a sampler captures. `DEW_E2E_SAMPLER=connection|app` in the app's environment (set through `DEW_E2E_APP_ENV`)
  /// picks one for every sampler; `connection` falls back to `app` where its SPI is missing.
  enum Method: String, Sendable {
    /// In the app, on a window-server connection of its own (`E2EWindowConnection`): about 1.4 ms a capture idle, 2 ms
    /// during an animation.
    case connection
    /// In the app, with `CGWindowListCreateImage` on the app's main connection: can stall the app's commits (0.5 s).
    /// The baseline for comparing the two.
    case app

    static let chosen: Method = {
      ProcessInfo.processInfo.environment["DEW_E2E_SAMPLER"].flatMap(Method.init(rawValue:)) ?? .connection
    }()
  }

  struct Sample: @unchecked Sendable, CustomStringConvertible {
    let time: TimeInterval
    /// The region's mean colour, 0–255 per channel.
    let r: Double, g: Double, b: Double
    /// The capture itself (`keepsImages`).
    var image: CGImage?
    /// The capture drawn down to `grid` × `grid` cells, RGB per cell (`grid` > 0): a change in one part of the region.
    var cells: [UInt8] = []
    /// The capture drawn down to `thumbnailWidth` pixels wide, RGBA (`thumbnails`): compared pixel by pixel
    /// (`changedFraction`), for every capture, at a fraction of a whole image's memory.
    var thumb: [UInt8]?
    func distance(to other: Sample) -> Double { max(abs(r - other.r), abs(g - other.g), abs(b - other.b)) }
    /// The largest change of one cell's channel from `other` (0–255; 0 without cells).
    /// `skipping`: cells left out (index row × grid + column, row 0 at the top), e.g. a part with its own motion.
    func cellDistance(to other: Sample, skipping: Set<Int> = []) -> Int {
      guard cells.count == other.cells.count else { return 0 }
      var worst = 0
      for i in cells.indices where !skipping.contains(i / 3) { worst = max(worst, abs(Int(cells[i]) - Int(other.cells[i]))) }
      return worst
    }
    var description: String { String(format: "rgb(%.0f, %.0f, %.0f)", r, g, b) }
  }

  private typealias CreateImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  nonisolated(unsafe) private static let createImage: CreateImageFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil } // RTLD_DEFAULT
    return unsafeBitCast(sym, to: CreateImageFn.self)
  }()

  private let lock = NSLock()
  private var samples: [Sample] = []
  private var stopped = false
  private let finished = DispatchGroup()

  /// Samples `rect` (window coordinates) of `window`; `keepsImages` keeps each capture (a frame strip); `grid` > 0 also
  /// keeps each capture's `grid` × `grid` cells (`Sample.cells`); `thumbnails` keeps a small copy of every capture,
  /// changed or not (`changedFraction`). `method`: how, falling back as `Method` says (default: `Method.chosen`).
  @MainActor init?(window: NSWindow, rect: NSRect, keepsImages: Bool = false, grid: Int = 0, thumbnails: Bool = false,
                   method wanted: Method = .chosen) {
    guard window.windowNumber > 0, let primary = NSScreen.screens.first else { return nil }
    // Global display coordinates: top-left origin of the primary display.
    let onScreen = window.convertToScreen(rect)
    let region = CGRect(x: onScreen.minX, y: primary.frame.maxY - onScreen.maxY, width: onScreen.width, height: onScreen.height)
    let windowID = UInt32(window.windowNumber)
    // The connection's SPI is there or not for the whole run: a capture that comes back empty (a window just ordered in,
    // not composited yet) is skipped by the loop, never a reason to change method.
    if wanted == .connection, let connection = E2EWindowConnection.shared {
      method = .connection
      start(keepsImages: keepsImages, grid: grid, thumbnails: thumbnails) { connection.capture(region, of: windowID) }
      return
    }
    if wanted == .connection { Self.noteFallback() }
    guard Self.createImage != nil else { return nil }
    method = .app
    start(keepsImages: keepsImages, grid: grid, thumbnails: thumbnails) { Self.windowListImage(region, of: windowID) }
  }

  /// How this sampler captures (after any fallback; set once, in `init`).
  private(set) var method: Method = .app

  private static let noteLock = NSLock()
  nonisolated(unsafe) private static var notedFallback = false
  nonisolated(unsafe) private static var notes: [String] = []

  /// What happened with the samplers since the last call, for the running test's log (the runner takes it after each
  /// test).
  static func takeNotes() -> [String] {
    noteLock.withLock {
      defer { notes = [] }
      return notes
    }
  }

  /// Once a run: samplers asked for their own connection but its SPI is missing, so they capture on the app's main
  /// connection, where a capture can stall the app's commits.
  private static func noteFallback() {
    let text = "the screen sampler has no window-server connection of its own (SkyLight's SPI is missing): samplers capture "
      + "in the app on its main connection, which can stall its commits (0.5 s)"
    let first: Bool = noteLock.withLock {
      guard !notedFallback else { return false }
      notedFallback = true
      notes.append(text)
      return true
    }
    if first { FileHandle.standardError.write(Data("dew e2e: \(text)\n".utf8)) }
  }

  /// The capture thread. One is enough on the sampler's own connection: a capture every 10–11 ms (p90 12–13 ms) during
  /// an animation, under a 60 Hz refresh, so `wso-speed`'s on-screen scores (`seesEveryFrame`) are as with two
  /// (exclusive runs on two test Macs: two loops came every 5.5 ms and scored the same). At 120 Hz (8.3 ms a
  /// refresh) one loop's 10–13 ms gaps won't see every frame, nor would two loops' p90 of 9.4 ms: testing 120 Hz needs
  /// two loops again, or better, such as one capture thread feeding several processing threads.
  private func start(keepsImages: Bool, grid: Int, thumbnails: Bool, capture: @escaping @Sendable () -> CGImage?) {
    finished.enter()
    let thread = Thread { [self] in
      Self.captureLoop(capture: capture, keepsImages: keepsImages, grid: grid, thumbnails: thumbnails,
                       isStopped: { isStopped }) { sample in lock.withLock { samples.append(sample) } }
      finished.leave()
    }
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  /// `CGWindowListCreateImage` of `region` (window-server coordinates) of `windowID`.
  private static func windowListImage(_ region: CGRect, of windowID: UInt32) -> CGImage? {
    // kCGWindowListOptionIncludingWindow; kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution.
    createImage?(region, 1 << 3, windowID, 1 << 0 | 1 << 4)?.takeRetainedValue()
  }

  /// Captures back to back with `capture` until `isStopped`, handing each sample to `emit`.
  private static func captureLoop(capture: () -> CGImage?, keepsImages: Bool, grid: Int, thumbnails: Bool,
                                  isStopped: () -> Bool, emit: (Sample) -> Void) {
    var lastKept: Sample?
    while !isStopped() {
      let image = capture()
      let time = ProcessInfo.processInfo.systemUptime
      if let image, var sample = mean(of: image, at: time) {
        if grid > 0 { sample.cells = cells(of: image, side: grid) }
        // Images only of frames that changed (memory: a whole window per capture).
        if keepsImages, lastKept.map({ sample.distance(to: $0) >= 0.5 }) ?? true {
          sample.image = image
          lastKept = sample
        }
        if thumbnails { sample.thumb = thumbnail(of: image) }
        emit(sample)
      }
      // Leaves the window server and a core some room: the app being measured runs meanwhile.
      Thread.sleep(forTimeInterval: 0.002)
    }
  }

  /// The samples so far, oldest first, while it goes on sampling.
  var snapshot: [Sample] { lock.withLock { samples } }

  /// How many captures are in so far.
  var count: Int { lock.withLock { samples.count } }

  /// The samples so far, oldest first; the threads are done once this returns.
  func stop() -> [Sample] {
    lock.withLock { stopped = true }
    finished.wait()
    return lock.withLock { samples }
  }

  /// When the region first got at least half way from how it looked at `before` to how it looks in the last sample:
  /// nearer the settled look than half the change (a frame changing some other way doesn't count). Nil: no visible change.
  static func firstChange(in samples: [Sample], before: TimeInterval) -> TimeInterval? {
    guard let baseline = samples.last(where: { $0.time < before }), let settled = samples.last else { return nil }
    let full = settled.distance(to: baseline)
    guard full >= 8 else { return nil }
    return samples.first { $0.time >= before && $0.distance(to: settled) <= full / 2 }?.time
  }

  static let thumbnailWidth = 64

  /// `image` drawn down to `thumbnailWidth` pixels wide (its aspect kept), RGBA.
  static func thumbnail(of image: CGImage) -> [UInt8]? {
    let width = thumbnailWidth
    let height = max(4, Int((Double(width) * Double(image.height) / Double(max(1, image.width))).rounded()))
    var buffer = [UInt8](repeating: 0, count: width * height * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: &buffer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return buffer
  }

  /// The share of pixels (0–1) that differ between two thumbnails of the same region by more than `threshold` in any
  /// channel; nil when they can't be compared. A blinking caret or a few pixels of antialiasing stay far under 2 %.
  static func changedFraction(_ a: [UInt8]?, _ b: [UInt8]?, threshold: Int = 24) -> Double? {
    guard let a, let b, a.count == b.count, a.count >= 4 else { return nil }
    var changed = 0
    for i in stride(from: 0, to: a.count, by: 4) {
      let d = max(abs(Int(a[i]) - Int(b[i])), abs(Int(a[i + 1]) - Int(b[i + 1])), abs(Int(a[i + 2]) - Int(b[i + 2])))
      if d > threshold { changed += 1 }
    }
    return Double(changed) / Double(a.count / 4)
  }

  private var isStopped: Bool { lock.withLock { stopped } }

  /// The mean colour of `part` (window coordinates) in a capture of `rect` (a sample's `image`): two regions read from
  /// one frame.
  static func mean(of image: CGImage, part: NSRect, of rect: NSRect, at time: TimeInterval) -> Sample? {
    crop(image, part: part, of: rect).flatMap { mean(of: $0, at: time) }
  }

  /// `part` (window coordinates) of a capture of `rect`: a region read from a bigger frame (a window stream's).
  static func crop(_ image: CGImage, part: NSRect, of rect: NSRect) -> CGImage? {
    let sx = CGFloat(image.width) / rect.width, sy = CGFloat(image.height) / rect.height
    let crop = CGRect(x: (part.minX - rect.minX) * sx, y: (rect.maxY - part.maxY) * sy, width: part.width * sx, height: part.height * sy)
    return image.cropping(to: crop.integral)
  }

  /// A sample of `part` read from a capture of `rect`, as this sampler takes them: its mean colour and, with `grid` > 0,
  /// its cells (for frames recorded another way, a window stream's).
  static func sample(of image: CGImage, part: NSRect, of rect: NSRect, at time: TimeInterval, grid: Int = 0) -> Sample? {
    guard let cropped = crop(image, part: part, of: rect), var sample = mean(of: cropped, at: time) else { return nil }
    if grid > 0 { sample.cells = cells(of: cropped, side: grid) }
    return sample
  }

  /// The cells (as `Sample.cellDistance(to:skipping:)` numbers them) of a `grid` × `grid` capture of `rect` that `part`
  /// touches; both in window coordinates.
  static func cells(touching part: NSRect, of rect: NSRect, grid: Int) -> Set<Int> {
    let hit = part.intersection(rect)
    guard grid > 0, !hit.isNull, hit.width > 0, hit.height > 0 else { return [] }
    let w = rect.width / CGFloat(grid), h = rect.height / CGFloat(grid)
    let clampCell = { (v: CGFloat) in min(grid - 1, max(0, Int(v))) }
    let columns = clampCell((hit.minX - rect.minX) / w)...clampCell((hit.maxX - rect.minX).nextDown / w)
    let rows = clampCell((rect.maxY - hit.maxY) / h)...clampCell((rect.maxY - hit.minY).nextDown / h)
    return Set(rows.flatMap { row in columns.map { row * grid + $0 } })
  }

  /// The image drawn down to `side` × `side`, RGB per cell (row 0 at the top: a bitmap context's first row).
  private static func cells(of image: CGImage, side: Int) -> [UInt8] {
    var buffer = [UInt8](repeating: 0, count: side * side * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: &buffer, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    var rgb = [UInt8]()
    rgb.reserveCapacity(side * side * 3)
    for i in stride(from: 0, to: buffer.count, by: 4) { rgb += [buffer[i], buffer[i + 1], buffer[i + 2]] }
    return rgb
  }

  /// The image's mean colour, drawn down to 8 × 8.
  private static func mean(of image: CGImage, at time: TimeInterval) -> Sample? {
    let side = 8
    var buffer = [UInt8](repeating: 0, count: side * side * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: &buffer, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    var r = 0.0, g = 0.0, b = 0.0
    for i in stride(from: 0, to: buffer.count, by: 4) { r += Double(buffer[i]); g += Double(buffer[i + 1]); b += Double(buffer[i + 2]) }
    let n = Double(side * side)
    return Sample(time: time, r: r / n, g: g / n, b: b / n)
  }
}

extension E2EContext {
  /// Waits for `sampler`'s first capture (up to 2 s), then `settle` more, before the action it watches: a test
  /// that compares with a frame from before the action needs one in by then. A host's first capture of a session can
  /// take 0.3–0.5 s (measured), longer than a fixed pause would allow for. No sampler (it couldn't
  /// start): only the pause.
  func firstCapture(_ sampler: E2EScreenSampler?, settle: TimeInterval = 0.05) async throws {
    if let sampler {
      try require(await poll(timeout: 2) { sampler.count > 0 }, "the screen sampler's first capture", "none in 2 s")
    }
    await sleep(settle)
  }
}
