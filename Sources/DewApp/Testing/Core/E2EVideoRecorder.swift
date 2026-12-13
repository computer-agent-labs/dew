#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit

/// A video of a region of one of our windows, for a before/after pair: a background thread captures the region
/// as the window server has it (`CGWindowListCreateImage`, like `E2EScreenSampler`: no Screen Recording permission for
/// our own windows, and nothing of other apps or the desktop) at `fps`, and `finish` writes the frames, with a dot where
/// the posted pointer was (posted events don't move the real cursor, and a window capture has none), for ffmpeg to make
/// a video of. Its films are window captures throughout: while the window changes size, a capture can pair the window's
/// new content with its old frame, a jump the screen never showed (`E2EWindowFilm`, in front with screen capture, films
/// what the screen showed).
/// Off unless asked for: `DEW_E2E_RECORD_VIDEO=1` in the app's environment (`DEW_E2E_APP_ENV` for `run-e2e.sh`).
final class E2EVideoRecorder: @unchecked Sendable {
  static var isRequested: Bool { ProcessInfo.processInfo.environment["DEW_E2E_RECORD_VIDEO"] == "1" }

  private typealias CreateImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  nonisolated(unsafe) private static let createImage: CreateImageFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil } // RTLD_DEFAULT
    return unsafeBitCast(sym, to: CreateImageFn.self)
  }()

  private let lock = NSLock()
  private var frames: [(time: TimeInterval, image: CGImage)] = []
  private var pointer: [(time: TimeInterval, point: NSPoint)] = []
  private var stopped = false
  private let finished = DispatchSemaphore(value: 0)
  /// The region, window coordinates.
  let rect: NSRect

  /// Records `rect` (window coordinates) of `window` until `finish`, at most `seconds` (memory: one image a frame).
  @MainActor init?(window: NSWindow, rect: NSRect, fps: Double = 30, seconds: TimeInterval = 20) {
    guard Self.createImage != nil, window.windowNumber > 0, let primary = NSScreen.screens.first else { return nil }
    self.rect = rect
    let onScreen = window.convertToScreen(rect)
    let region = CGRect(x: onScreen.minX, y: primary.frame.maxY - onScreen.maxY, width: onScreen.width, height: onScreen.height)
    let windowID = UInt32(window.windowNumber)
    let start = ProcessInfo.processInfo.systemUptime
    let thread = Thread { [self] in
      var next = start
      while !isStopped, ProcessInfo.processInfo.systemUptime - start < seconds {
        // kCGWindowListOptionIncludingWindow; kCGWindowImageBoundsIgnoreFraming | kCGWindowImageBestResolution.
        if let image = Self.createImage?(region, 1 << 3, windowID, 1 << 0 | 1 << 3)?.takeRetainedValue() {
          let time = ProcessInfo.processInfo.systemUptime
          lock.withLock { frames.append((time, image)) }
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

  /// Where the posted pointer is now (window coordinates).
  func pointer(at point: NSPoint) {
    let time = ProcessInfo.processInfo.systemUptime
    lock.withLock { pointer.append((time, point)) }
  }

  /// Stops and writes the frames to `directory` as PNGs (`frame-00000.png` …) with `frames.ffconcat`, each frame's
  /// duration as recorded, for `ffmpeg -f concat -safe 0 -i frames.ffconcat -fps_mode vfr -pix_fmt yuv420p video.mp4`
  /// (each file in it is read at `framerate 600`: at the image reader's default 25 fps every frame's time was snapped to
  /// 40 ms, and its `option` lines need `-safe 0`; the host's background session can't encode H.264 itself:
  /// AVAssetWriter failed with -16364). Returns the number of frames written; nothing on a second call.
  @discardableResult
  func finish(to directory: URL) async throws -> Int {
    let first = lock.withLock { () -> Bool in
      defer { stopped = true }
      return !stopped
    }
    guard first else { return 0 }
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
      DispatchQueue.global().async { self.finished.wait(); c.resume() }
    }
    let (frames, pointer) = lock.withLock { (self.frames, self.pointer) }
    guard let firstFrame = frames.first else { return 0 }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let width = firstFrame.image.width, height = firstFrame.image.height
    let scale = CGFloat(width) / rect.width
    var list = "ffconcat version 1.0\n"
    for (i, frame) in frames.enumerated() {
      guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
      context.draw(frame.image, in: CGRect(x: 0, y: 0, width: width, height: height))
      // The pointer as it was at this frame: a white dot ringed in black.
      if let p = pointer.last(where: { $0.time <= frame.time })?.point {
        let x = (p.x - rect.minX) * scale, y = (p.y - rect.minY) * scale
        let r = 7 * scale
        let dot = CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)
        context.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor)
        context.fillEllipse(in: dot)
        context.setStrokeColor(NSColor.black.cgColor)
        context.setLineWidth(1.5 * scale)
        context.strokeEllipse(in: dot)
      }
      guard let image = context.makeImage(),
            let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { continue }
      let name = String(format: "frame-%05d.png", i)
      try png.write(to: directory.appendingPathComponent(name))
      let next = i + 1 < frames.count ? frames[i + 1].time : frame.time + 0.5
      list += "file \(name)\noption framerate 600\nduration \(String(format: "%.4f", max(0.001, next - frame.time)))\n"
    }
    // (The last frame again: ffmpeg's concat demuxer drops the last duration.)
    list += String(format: "file frame-%05d.png\noption framerate 600\n", frames.count - 1)
    try list.write(to: directory.appendingPathComponent("frames.ffconcat"), atomically: true, encoding: .utf8)
    return frames.count
  }
}
