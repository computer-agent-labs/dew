#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// A long video of one of our windows with what floats over it (its child panels: a Tips card, a popover), for a
/// before/after film of a flow that runs a minute or more: a background thread captures the window and the
/// windows above it as the window server has them (`CGWindowListCreateImage`, as `E2EVideoRecorder`; no Screen
/// Recording permission for our own windows) and writes each frame to disk as it comes, as a JPEG at the screen's
/// nominal resolution, so memory stays flat. `finish` writes `frames.ffconcat` (each frame's duration as recorded) for
/// `ffmpeg -f concat -i frames.ffconcat -vsync vfr -pix_fmt yuv420p film.mp4`, and `marks.txt`: what happened when,
/// in seconds from the film's start.
/// The person's own input is drawn into the film (never into the app): a ripple where a click lands (`click(at:)`), and
/// a key cap at the foot of the frame for a key or typed words (`key(_:)`), since posted events move no real pointer
/// and a window capture shows no keys.
/// Off unless asked for: `DEW_E2E_RECORD_VIDEO=1` in the app's environment (`E2EVideoRecorder.isRequested`).
final class E2EWindowFilm: @unchecked Sendable {
  private typealias CreateImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  nonisolated(unsafe) private static let createImage: CreateImageFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil } // RTLD_DEFAULT
    return unsafeBitCast(sym, to: CreateImageFn.self)
  }()

  private let lock = NSLock()
  private var times: [TimeInterval] = []
  private var marks: [(TimeInterval, String)] = []
  /// Clicks (window coordinates, from the bottom left) and keys, with when they happened.
  private var clicks: [(time: TimeInterval, point: NSPoint)] = []
  private var keys: [(time: TimeInterval, label: String)] = []
  /// The filmed part's size in points, for the frame's scale, and where it is in the window (from the bottom left).
  private let size: CGSize
  private let origin: CGPoint
  private var stopped = false
  private let finished = DispatchSemaphore(value: 0)
  private let directory: URL
  private let start: TimeInterval

  /// Films `window` (and what's above it) into `directory` until `finish`, at most `seconds`. `alone`: the window by
  /// itself, at its backing scale, as a capture takes it: what a background run films, its window on a desktop that
  /// isn't shown (the screen there shows the desktop picture). `part`, with `alone`: only that part of the window (its
  /// coordinates, from the bottom left), which films far faster than the whole window, for motion that needs every frame.
  /// `region` (screen coordinates), not alone: that part of the screen instead of the window's frame as it is now, for a
  /// window that grows past where it starts.
  @MainActor init?(window: NSWindow, directory: URL, fps: Double = 15, seconds: TimeInterval = 400, alone: Bool = false,
                   part: NSRect? = nil, region screenRect: NSRect? = nil) {
    guard Self.createImage != nil, window.windowNumber > 0, let primary = NSScreen.screens.first,
          (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else { return nil }
    self.directory = directory
    let onScreen = alone ? window.frame : screenRect ?? window.frame
    let part = alone ? part : nil
    size = part?.size ?? onScreen.size
    origin = part?.origin ?? .zero
    let region = CGRect(x: onScreen.minX, y: primary.frame.maxY - onScreen.maxY, width: onScreen.width, height: onScreen.height)
    let aloneRegion = part.map {
      CGRect(x: onScreen.minX + $0.minX, y: primary.frame.maxY - (onScreen.minY + $0.maxY), width: $0.width, height: $0.height)
    } ?? .null
    let windowID = UInt32(window.windowNumber)
    let start = ProcessInfo.processInfo.systemUptime
    self.start = start
    let thread = Thread { [self] in
      var next = start
      var i = 0
      while !isStopped, ProcessInfo.processInfo.systemUptime - start < seconds {
        // kCGWindowListOptionOnScreenAboveWindow | kCGWindowListOptionIncludingWindow; kCGWindowImageBoundsIgnoreFraming.
        // Alone: kCGWindowListOptionIncludingWindow, at the best resolution (1 << 3).
        if let captured = (alone ? Self.createImage?(aloneRegion, 1 << 3, windowID, 1 << 0 | 1 << 3)
                                 : Self.createImage?(region, 1 << 1 | 1 << 3, windowID, 1 << 0))?.takeRetainedValue(),
           let jpeg = NSBitmapImageRep(cgImage: self.withInput(captured, at: ProcessInfo.processInfo.systemUptime))
             .representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
          let time = ProcessInfo.processInfo.systemUptime
          try? jpeg.write(to: directory.appendingPathComponent(String(format: "frame-%05d.jpg", i)))
          i += 1
          lock.withLock { times.append(time) }
        }
        next += 1 / fps
        let wait = next - ProcessInfo.processInfo.systemUptime
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
      }
      finished.signal()
    }
    thread.qualityOfService = .userInteractive
    thread.start()
  }

  private var isStopped: Bool { lock.withLock { stopped } }

  /// A click now at `point` (the window's coordinates, from its bottom left).
  func click(at point: NSPoint) {
    let time = ProcessInfo.processInfo.systemUptime
    lock.withLock { clicks.append((time, point)) }
    mark("input: click at \(Int(point.x)),\(Int(point.y))")
  }

  /// A key (or typed words) now, as it's labelled on its cap: "Space", "⌘↑", "page two".
  func key(_ label: String) {
    let time = ProcessInfo.processInfo.systemUptime
    lock.withLock { keys.append((time, label)) }
    mark("input: key \(label)")
  }

  /// How long a click's ripple and a key's cap stay in the film.
  private static let rippleTime: TimeInterval = 0.7
  private static let keyTime: TimeInterval = 1.1

  /// The frame with the input of the moment drawn over it.
  private func withInput(_ image: CGImage, at time: TimeInterval) -> CGImage {
    let (clicks, keys) = lock.withLock {
      (self.clicks.filter { time - $0.time >= 0 && time - $0.time < Self.rippleTime },
       self.keys.filter { time - $0.time >= 0 && time - $0.time < Self.keyTime })
    }
    guard !clicks.isEmpty || !keys.isEmpty, size.width > 0,
          let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
    let scale = CGFloat(image.width) / size.width
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    for click in clicks {
      // A dot where it landed, and a ring spreading out from it and fading.
      let t = CGFloat((time - click.time) / Self.rippleTime)
      let x = (click.point.x - origin.x) * scale, y = (click.point.y - origin.y) * scale
      let dot = 6 * scale
      context.setFillColor(NSColor.systemBlue.withAlphaComponent(0.85 * (1 - t)).cgColor)
      context.fillEllipse(in: CGRect(x: x - dot, y: y - dot, width: 2 * dot, height: 2 * dot))
      let r = (10 + 26 * t) * scale
      context.setStrokeColor(NSColor.systemBlue.withAlphaComponent(0.9 * (1 - t)).cgColor)
      context.setLineWidth(3 * scale)
      context.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    if let key = keys.last {
      // A dark key cap at the foot of the frame, the latest key on it.
      let t = (time - key.time) / Self.keyTime
      let alpha = t > 0.75 ? CGFloat((1 - t) / 0.25) : 1
      let font = NSFont.systemFont(ofSize: 22 * scale, weight: .semibold)
      let text = NSAttributedString(string: key.label, attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(alpha)])
      let line = CTLineCreateWithAttributedString(text)
      let bounds = CTLineGetImageBounds(line, context)
      let padX = 18 * scale, padY = 12 * scale
      let w = max(bounds.width + 2 * padX, 56 * scale), h = 22 * scale + 2 * padY
      let cap = CGRect(x: (CGFloat(image.width) - w) / 2, y: 28 * scale, width: w, height: h)
      context.setFillColor(NSColor.black.withAlphaComponent(0.78 * alpha).cgColor)
      context.addPath(CGPath(roundedRect: cap, cornerWidth: 10 * scale, cornerHeight: 10 * scale, transform: nil))
      context.fillPath()
      context.textPosition = CGPoint(x: cap.midX - bounds.width / 2 - bounds.minX, y: cap.minY + padY + 5 * scale)
      CTLineDraw(line, context)
    }
    return context.makeImage() ?? image
  }

  /// Something happened now (a press, a card on screen): written to `marks.txt` with its time in the film.
  func mark(_ what: String) {
    let time = ProcessInfo.processInfo.systemUptime
    lock.withLock { marks.append((time, what)) }
  }

  /// Stops, and writes `frames.ffconcat` and `marks.txt`. Returns the number of frames; nothing on a second call.
  @discardableResult
  func finish() async throws -> Int {
    let first = lock.withLock { () -> Bool in
      defer { stopped = true }
      return !stopped
    }
    guard first else { return 0 }
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
      DispatchQueue.global().async { self.finished.wait(); c.resume() }
    }
    let (times, marks) = lock.withLock { (self.times, self.marks) }
    guard !times.isEmpty else { return 0 }
    var list = "ffconcat version 1.0\n"
    for (i, time) in times.enumerated() {
      let next = i + 1 < times.count ? times[i + 1] : time + 0.5
      list += String(format: "file frame-%05d.jpg\nduration %.4f\n", i, max(0.001, next - time))
    }
    list += String(format: "file frame-%05d.jpg\n", times.count - 1)
    try list.write(to: directory.appendingPathComponent("frames.ffconcat"), atomically: true, encoding: .utf8)
    let text = marks.map { String(format: "%7.2f  %@", $0.0 - start, $0.1) }.joined(separator: "\n") + "\n"
    try text.write(to: directory.appendingPathComponent("marks.txt"), atomically: true, encoding: .utf8)
    return times.count
  }
}
