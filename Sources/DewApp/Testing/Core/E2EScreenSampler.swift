import AppKit

/// When something reaches the screen in one of our windows: a background thread captures a region of the window as the
/// window server has it (`CGWindowListCreateImage`), back to back, with the time each capture returned, until `stop()`.
/// The thread runs in the capture helper (`E2ECaptureHelper`), a process of its own, so the captures never stall the
/// app's Core Animation commits; where the helper can't capture, in the app (like `E2ECapture`: no Screen Recording
/// permission for our own windows).
final class E2EScreenSampler: @unchecked Sendable {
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
  private let finished = DispatchSemaphore(value: 0)

  /// Samples `rect` (window coordinates) of `window`; `keepsImages` keeps each capture (a frame strip); `grid` > 0 also
  /// keeps each capture's `grid` × `grid` cells (`Sample.cells`); `thumbnails` keeps a small copy of every capture,
  /// changed or not (`changedFraction`).
  @MainActor init?(window: NSWindow, rect: NSRect, keepsImages: Bool = false, grid: Int = 0, thumbnails: Bool = false) {
    guard Self.createImage != nil, window.windowNumber > 0, let primary = NSScreen.screens.first else { return nil }
    // Global display coordinates: top-left origin of the primary display.
    let onScreen = window.convertToScreen(rect)
    let region = CGRect(x: onScreen.minX, y: primary.frame.maxY - onScreen.maxY, width: onScreen.width, height: onScreen.height)
    let windowID = UInt32(window.windowNumber)
    if let client = E2ECaptureHelper.client() {
      let answer = client.start(windowID: windowID, region: region, keepsImages: keepsImages, grid: grid, thumbnails: thumbnails,
                                onSample: { [self] in appendFromHelper($0) })
      if case .started(let id) = answer {
        helper = (client, id)
        return
      }
      // Captured in the app from here: none of the helper's samples, so one sampler never mixes the two.
      lock.withLock { helperDropped = true; samples.removeAll() }
    }
    let thread = Thread { [self] in
      Self.captureLoop(region: region, windowID: windowID, keepsImages: keepsImages, grid: grid, thumbnails: thumbnails,
                       isStopped: { isStopped }) { append($0) }
      finished.signal()
    }
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  /// The capture helper's session, when it takes the captures.
  private var helper: (client: E2ECaptureHelper.Client, id: UInt32)?
  /// The helper didn't start this sampler's session: its samples, late ones too, aren't kept (under `lock`).
  private var helperDropped = false
  /// The captures run in the capture helper's process, not the app's.
  var inHelper: Bool { helper != nil }

  /// The last capture whose image was kept, shared by the loops of one sampler (the capture helper runs two).
  final class KeptFrames: @unchecked Sendable {
    private let lock = NSLock()
    private var last: Sample?
    /// Whether to keep `sample`'s image: it differs from the last kept one (memory: a whole window per capture).
    func keeps(_ sample: Sample) -> Bool {
      lock.withLock {
        if let last, sample.distance(to: last) < 0.5 { return false }
        last = sample
        return true
      }
    }
  }

  /// Captures `region` (window-server coordinates) of the window `windowID` back to back until `isStopped`, handing each
  /// sample to `emit`: in the app, or in the capture helper.
  static func captureLoop(region: CGRect, windowID: UInt32, keepsImages: Bool, grid: Int, thumbnails: Bool, kept: KeptFrames = KeptFrames(),
                          isStopped: () -> Bool, emit: (Sample) -> Void) {
    while !isStopped() {
      // kCGWindowListOptionIncludingWindow; kCGWindowImageBoundsIgnoreFraming | kCGWindowImageNominalResolution.
      let image = createImage?(region, 1 << 3, windowID, 1 << 0 | 1 << 4)?.takeRetainedValue()
      let time = ProcessInfo.processInfo.systemUptime
      if let image, var sample = mean(of: image, at: time) {
        if grid > 0 { sample.cells = cells(of: image, side: grid) }
        // Images only of frames that changed.
        if keepsImages, kept.keeps(sample) { sample.image = image }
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

  /// The samples so far, oldest first; the thread is done once this returns.
  func stop() -> [Sample] {
    if let helper {
      helper.client.stop(helper.id)
    } else if !lock.withLock({ stopped }) {
      lock.withLock { stopped = true }
      finished.wait()
    }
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
  private func append(_ sample: Sample) { lock.withLock { samples.append(sample) } }
  /// From the capture helper's reader thread. Its two loops' samples can arrive a little out of time order: each goes in
  /// at its time, so the samples stay oldest first.
  private func appendFromHelper(_ sample: Sample) {
    lock.withLock {
      guard !helperDropped else { return }
      samples.insert(sample, at: samples.lastIndex { $0.time <= sample.time }.map { $0 + 1 } ?? 0)
    }
  }

  /// The mean colour of `part` (window coordinates) in a capture of `rect` (a sample's `image`): two regions read from
  /// one frame.
  static func mean(of image: CGImage, part: NSRect, of rect: NSRect, at time: TimeInterval) -> Sample? {
    let sx = CGFloat(image.width) / rect.width, sy = CGFloat(image.height) / rect.height
    let crop = CGRect(x: (part.minX - rect.minX) * sx, y: (rect.maxY - part.maxY) * sy, width: part.width * sx, height: part.height * sy)
    guard let cropped = image.cropping(to: crop.integral) else { return nil }
    return mean(of: cropped, at: time)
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
