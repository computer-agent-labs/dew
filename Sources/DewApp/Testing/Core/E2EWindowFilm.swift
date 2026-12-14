#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreMedia
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// A long video of one of our windows with what floats over it (its child panels: a Tips card, a popover), for a
/// before/after film of a flow that runs a minute or more, written to disk frame by frame as a JPEG, so memory stays
/// flat. How it films, which `marks.txt` says (its first line, and another if the screen recording couldn't start):
/// - A screen recording (ScreenCaptureKit) of the window's part of the display, with this process's windows only, at
///   up to the screen's top refresh rate (the window's screen's `maximumFramesPerSecond`, up to 120 frames a second),
///   at the screen's resolution: what the screen showed, as ScreenCaptureKit hands it over. On a Mac's own 120 Hz
///   display that's nearly every frame it drew (a refresh with nothing new on screen has no frame), but a test Mac's
///   virtual screen can give fewer, with nothing to say so, so a gap in a film is the app's only when its frame pacing
///   (`E2EFrameTimer`) shows it too. The recording's queue copies a frame only once it's kept; other queues draw the
///   input onto that copy and write it (3 at 60 Hz, up to 7 past it, as the Mac's cores allow). A frame that comes more
///   than 8 frames' time after the screen showed it, or finds 12 frames still being written (and is dropped), marks
///   `film: behind, frames may be missing` until `film: caught up`: those gaps are the film's own.
///   Only in a run in front (not background mode), not `alone`, when the run may capture the screen
///   (`E2ECapture.screenCaptureAllowed`: `--e2e-screen-capture` and the Screen Recording grant, checked without
///   asking). Window captures fill the moment before its first frame, and the whole film when the recording can't
///   start. The recording stops at the film's `seconds` even without `finish` (a test that failed before it).
/// - Otherwise window captures (`CGWindowListCreateImage`, as `E2EVideoRecorder`; no Screen Recording permission for
///   our own windows) from a background thread, at `fps`: the window and the windows above it at the screen's
///   resolution, or in background mode and with `alone` the window by itself at its backing scale (a background run's
///   window is on a desktop that isn't shown, and a capture of its part of the screen would show whatever is there).
///   The window alone leaves out its child panels.
/// A window capture can pair a window's new content with its old frame while the window changes size, which the screen
/// never shows: one frame with everything inside the window shifted. So a frame like that in a background film, an
/// `alone` film or a film without `--e2e-screen-capture` (`run-e2e.sh --screen-capture`) isn't an app bug until a
/// screen recording in front shows it too.
/// `finish` writes `frames.ffconcat` (each frame's duration as recorded) for `ffmpeg -f concat -safe 0 -i
/// frames.ffconcat -fps_mode vfr -pix_fmt yuv420p film.mp4` (each file in it is read at `framerate 600`: at the image
/// reader's default 25 fps every frame's time was snapped to 40 ms, and its `option` lines need `-safe 0`), and
/// `marks.txt`: what happened when, in seconds from the film's start.
/// The person's own input is drawn into the film (never into the app): a ripple where a click lands (`click(at:)`), and
/// a key cap at the foot of the frame for a key or typed words (`key(_:)`), since posted events move no real pointer
/// and a window capture shows no keys.
/// Off unless asked for: `DEW_E2E_RECORD_VIDEO=1` in the app's environment (`E2EVideoRecorder.isRequested`).
final class E2EWindowFilm: NSObject, SCStreamOutput, @unchecked Sendable {
  private typealias CreateImageFn = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  nonisolated(unsafe) private static let createImage: CreateImageFn? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil } // RTLD_DEFAULT
    return unsafeBitCast(sym, to: CreateImageFn.self)
  }()

  private let lock = NSLock()
  private var times: [TimeInterval] = []
  private var marks: [(TimeInterval, String)] = []
  /// When the first frame in `frames.ffconcat` was taken (system uptime), once `finish` wrote it: its frame times count
  /// from here, so a time taken in the test (`ProcessInfo.systemUptime`, a key's press) lines up with them.
  private(set) var firstFrameUptime: TimeInterval?
  /// Clicks (window coordinates, from the bottom left) and keys, with when they happened.
  private var clicks: [(time: TimeInterval, point: NSPoint)] = []
  private var keys: [(time: TimeInterval, label: String)] = []
  /// The filmed part's size in points, for the frame's scale, and where it is in the window (from the bottom left).
  private let size: CGSize
  private let origin: CGPoint
  private var stopped = false
  /// The screen recording's first frame came: the window captures stop.
  private var recording = false
  private var frameCount = 0
  private var stream: SCStream?
  /// The recording takes no more frames: stopped at the film's longest, by `finish`, or given up on as it started.
  private var streamEnded = false
  /// Recorded frames copied and not yet written, frames whose write failed (left out of the list), and whether the film
  /// is behind (a frame came late or was dropped) with how many it dropped since.
  private var pending = 0
  private var missing = Set<Int>()
  private var behind = false
  private var droppedBehind = 0
  private let streamQueue = DispatchQueue(label: "e2e.window-film.stream", qos: .userInteractive)
  /// Draws the input on recorded frames and writes them, three at a time at 60 Hz, more past it (`init`): one JPEG of a
  /// Retina window takes about as long as three or four frames at 120 a second.
  private let encoder: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "e2e.window-film.encode"
    queue.qualityOfService = .userInitiated
    return queue
  }()
  /// Recorded frames waiting to be written at most, at any rate (a Retina window's frame is about 20 MB copied).
  private static let pendingLimit = 12
  /// The recording's frames a second at most: the screen's top refresh rate.
  private let rate: Int
  /// How late a frame may come before the film counts as behind: 8 frames' time.
  private var lateLimit: TimeInterval { 8 / Double(rate) }
  private let finished = DispatchSemaphore(value: 0)
  private let directory: URL
  private let start: TimeInterval
  /// The film's longest: no frame after it.
  private let seconds: TimeInterval

  /// Films `window` (and what's above it) into `directory` until `finish`, at most `seconds`. `alone`: the window by
  /// itself, at its backing scale, as a capture takes it (what a background run films in any case). `part`, with
  /// `alone`: only that part of the window (its coordinates, from the bottom left), which films far faster than the
  /// whole window, for motion that needs every frame. `region` (screen coordinates), not alone: that part of the screen
  /// instead of the window's frame as it is now, for a window that grows past where it starts.
  @MainActor init?(window: NSWindow, directory: URL, fps: Double = 15, seconds: TimeInterval = 400, alone: Bool = false,
                   part: NSRect? = nil, region screenRect: NSRect? = nil) {
    guard Self.createImage != nil, window.windowNumber > 0, let primary = NSScreen.screens.first,
          (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)) != nil else { return nil }
    self.directory = directory
    let alone = alone || E2EBackground.enabled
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
    self.seconds = seconds
    rate = min(120, max(30, window.screen?.maximumFramesPerSecond ?? primary.maximumFramesPerSecond))
    super.init()
    // Past 60 Hz up to 7 encoders, leaving the app three cores of its own: 7 kept up with 120 a second on a 10-core Mac.
    encoder.maxConcurrentOperationCount = rate > 60 ? max(3, min(7, ProcessInfo.processInfo.activeProcessorCount - 3)) : 3
    let records = !alone && E2ECapture.screenCaptureAllowed
    let why = E2EBackground.enabled ? "a background run, the window alone" : alone ? "the window alone"
      : E2ECapture.screenCaptureSkipReason ?? ""
    mark(records ? "film: window captures (CGWindowListCreateImage) until the screen recording starts"
                 : "film: window captures (CGWindowListCreateImage): \(why)")
    if records { startRecording(region: region, scale: window.screen?.backingScaleFactor ?? primary.backingScaleFactor) }
    let thread = Thread { [self] in
      var next = start
      while !isStopped, !isRecording, ProcessInfo.processInfo.systemUptime - start < seconds {
        // Each frame's images let go of as it's written: this thread has no run loop to drain them, and a Retina window's
        // frame is about 20 MB.
        autoreleasepool {
          // kCGWindowListOptionOnScreenAboveWindow | kCGWindowListOptionIncludingWindow; kCGWindowImageBoundsIgnoreFraming.
          // Alone: kCGWindowListOptionIncludingWindow, at the best resolution (1 << 3).
          if let captured = (alone ? Self.createImage?(aloneRegion, 1 << 3, windowID, 1 << 0 | 1 << 3)
                                   : Self.createImage?(region, 1 << 1 | 1 << 3, windowID, 1 << 0))?.takeRetainedValue(),
             let jpeg = NSBitmapImageRep(cgImage: self.withInput(captured, at: ProcessInfo.processInfo.systemUptime))
               .representation(using: .jpeg, properties: [.compressionFactor: 0.8]) {
            save(jpeg, at: ProcessInfo.processInfo.systemUptime)
          }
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
  private var isRecording: Bool { lock.withLock { recording } }

  /// Writes a window capture as the film's next frame, unless the film has stopped or the screen recording has taken
  /// over.
  private func save(_ jpeg: Data, at time: TimeInterval) {
    lock.withLock {
      guard !stopped, !recording else { return }
      guard (try? jpeg.write(to: directory.appendingPathComponent(String(format: "frame-%05d.jpg", frameCount)))) != nil else { return }
      frameCount += 1
      times.append(max(time, times.last ?? time))
    }
  }

  /// Starts the screen recording of `region` (the window server's coordinates: top-left origin on the primary screen):
  /// that part of the display, with this process's windows only (not another Dew's, which can share its bundle id on a
  /// test Mac), the rest clear. ScreenCaptureKit's list and
  /// its start can hang on a host: each has a few seconds, and the film goes on with window captures when either fails.
  @MainActor private func startRecording(region: CGRect, scale: CGFloat) {
    Task { @MainActor [self] in
      let listed = FilmListedContent()
      let listing = await withTimeout(5) {
        listed.content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
      }
      let center = CGPoint(x: region.midX, y: region.midY)
      guard case .finished = listing, let content = listed.content,
            let display = content.displays.first(where: { $0.frame.contains(center) }) ?? content.displays.first else {
        mark("film: no screen recording (ScreenCaptureKit's list: \(listing.isTimeout ? "timed out" : "failed")); window captures throughout")
        return
      }
      let apps = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
      let config = SCStreamConfiguration()
      config.sourceRect = region.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
      // The screen's pixels, as the window captures have them: a film's frames are all one size.
      config.width = Int((region.width * scale).rounded())
      config.height = Int((region.height * scale).rounded())
      // Half a refresh: each frame as the screen draws it. Asking for exactly one refresh made ScreenCaptureKit skip a frame
      // that came a moment early, about one in seven at 120 Hz.
      config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(2 * rate))
      config.queueDepth = 8
      config.showsCursor = false
      config.backgroundColor = CGColor.clear
      config.pixelFormat = kCVPixelFormatType_32BGRA
      let stream = SCStream(filter: SCContentFilter(display: display, including: apps, exceptingWindows: []),
                            configuration: config, delegate: nil)
      do { try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: streamQueue) } catch {
        mark("film: no screen recording (\(error.localizedDescription)); window captures throughout")
        return
      }
      guard lock.withLock({ () -> Bool in
        guard !stopped, !streamEnded else { return false }
        self.stream = stream
        return true
      }) else { return }
      let started = await withTimeout(5) { [self] in
        try await stream.startCapture()
        // Started after the film had finished, or after the wait below gave up on it (whose stop came too early for it):
        // stopped here.
        if lock.withLock({ stopped || streamEnded }) { try? await stream.stopCapture() }
      }
      if case .finished = started {
        // At the film's longest the recording stops, even if `finish` never comes (a test that failed before it).
        let left = max(0, start + seconds - ProcessInfo.processInfo.systemUptime)
        streamQueue.asyncAfter(deadline: .now() + left) { [weak self] in
          self?.endRecording("film: the screen recording stopped at the film's longest, \(Int(self?.seconds ?? 0)) s")
        }
        return
      }
      lock.withLock { self.stream = nil; streamEnded = true }
      try? stream.removeStreamOutput(self, type: .screen)
      Task { try? await stream.stopCapture() }
      mark("film: no screen recording (its start \(started.isTimeout ? "timed out" : "failed")); window captures throughout")
    }
  }

  /// Stops the recording now, once, without waiting for ScreenCaptureKit to answer: no frame is taken after this. Marked
  /// only while the film runs; stopped even when `finish` has begun and not yet taken the stream.
  private func endRecording(_ why: String) {
    let ending = lock.withLock { () -> (mark: Bool, stream: SCStream?)? in
      guard !streamEnded else { return nil }
      streamEnded = true
      defer { self.stream = nil }
      return (!stopped, self.stream)
    }
    guard let ending else { return }
    if ending.mark { mark(why) }
    guard let stream = ending.stream else { return }
    Task { [self] in
      try? stream.removeStreamOutput(self, type: .screen)
      try? await stream.stopCapture()
    }
  }

  /// A recorded frame: copied here once it's kept, its input drawn and written by `encoder`, so this queue keeps up with
  /// the screen. A frame that comes late, or that finds `pendingLimit` frames still being written (dropped, and never
  /// copied), marks the film behind.
  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, sampleBuffer.isValid,
          let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
          let info = attachments.first, let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
          let buffer = sampleBuffer.imageBuffer else { return }
    // When the screen showed it, on `systemUptime`'s clock (the host's).
    let time = CMTimeGetSeconds(sampleBuffer.presentationTimeStamp)
    guard time - start < seconds else {
      endRecording("film: the screen recording stopped at the film's longest, \(Int(seconds)) s")
      return
    }
    let lateBy = ProcessInfo.processInfo.systemUptime - time
    let (take, first, fellBehind, caughtUp) = lock.withLock { () -> (FilmTake, Bool, Bool, Int?) in
      guard !stopped, !streamEnded else { return (.none, false, false, nil) }
      let first = !recording
      recording = true
      let dropping = pending >= Self.pendingLimit
      var fellBehind = false, caughtUp: Int?
      if dropping || lateBy > lateLimit {
        fellBehind = !behind
        behind = true
      } else if behind, pending < Self.pendingLimit / 2 {
        behind = false
        caughtUp = droppedBehind
        droppedBehind = 0
      }
      if dropping {
        droppedBehind += 1
        return (.dropped, first, fellBehind, caughtUp)
      }
      let index = frameCount
      frameCount += 1
      // A recorded frame's time is when the screen showed it, which can be a moment before the last window capture.
      times.append(max(time, times.last ?? time))
      pending += 1
      return (.frame(index), first, fellBehind, caughtUp)
    }
    if first { mark("film: screen recording (ScreenCaptureKit, up to \(rate) frames a second) from here", at: time) }
    if fellBehind {
      let why = if case .dropped = take { "dropped: \(Self.pendingLimit) still being written" }
        else { String(format: "%.0f ms after the screen showed it", lateBy * 1000) }
      mark("film: behind, frames may be missing (a frame \(why))", at: time)
    }
    if let caughtUp { mark("film: caught up (\(caughtUp) frame\(caughtUp == 1 ? "" : "s") dropped while behind)", at: time) }
    guard case .frame(let index) = take else { return }
    guard let frame = FrameCopy(buffer) else {
      lock.withLock {
        pending -= 1
        missing.insert(index)
      }
      return
    }
    encoder.addOperation { [self] in
      let written = autoreleasepool { () -> Bool in
        // The input drawn straight onto the copy: no second full-size image while a click or key is on screen.
        let input = input(at: time)
        if !input.isEmpty, let context = frame.context() { draw(input, in: context, width: frame.width, at: time) }
        guard let image = frame.image(), let jpeg = Self.jpeg(image) else { return false }
        return (try? jpeg.write(to: directory.appendingPathComponent(String(format: "frame-%05d.jpg", index)))) != nil
      }
      lock.withLock {
        pending -= 1
        if !written { missing.insert(index) }
      }
    }
  }

  /// A recorded frame as a JPEG, encoded by ImageIO from the frame itself (no full-size conversion copy first, as
  /// `NSBitmapImageRep` makes).
  private static func jpeg(_ image: CGImage) -> Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }

  /// A click now at `point` (the window's coordinates, from its bottom left).
  func click(at point: NSPoint) {
    let time = ProcessInfo.processInfo.systemUptime
    lock.withLock { clicks.append((time, point)) }
    mark("input: click at \(Int(point.x)),\(Int(point.y))")
  }

  /// A key (or typed words) now, as it's labeled on its cap: "Space", "⌘↑", "page two".
  func key(_ label: String) {
    let time = ProcessInfo.processInfo.systemUptime
    lock.withLock { keys.append((time, label)) }
    mark("input: key \(label)")
  }

  /// How long a click's ripple and a key's cap stay in the film.
  private static let rippleTime: TimeInterval = 0.7
  private static let keyTime: TimeInterval = 1.1

  /// The clicks and keys on screen at `time` (a click's ripple and a key's cap last a moment).
  private func input(at time: TimeInterval) -> FilmInput {
    let (clicks, keys) = lock.withLock {
      (self.clicks.filter { time - $0.time >= 0 && time - $0.time < Self.rippleTime },
       self.keys.filter { time - $0.time >= 0 && time - $0.time < Self.keyTime })
    }
    return (clicks, keys, (clicks.isEmpty && keys.isEmpty) || size.width <= 0)
  }

  /// A window capture with the input of the moment drawn over it: a new image, the capture's own pixels untouched.
  private func withInput(_ image: CGImage, at time: TimeInterval) -> CGImage {
    let input = input(at: time)
    guard !input.isEmpty,
          let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    draw(input, in: context, width: image.width, at: time)
    return context.makeImage() ?? image
  }

  /// `input` drawn into `context`, a frame `width` pixels wide (from its bottom left, as AppKit's coordinates).
  private func draw(_ input: FilmInput, in context: CGContext, width: Int, at time: TimeInterval) {
    let scale = CGFloat(width) / size.width
    for click in input.clicks {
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
    if let key = input.keys.last {
      // A dark key cap at the foot of the frame, the latest key on it.
      let t = (time - key.time) / Self.keyTime
      let alpha = t > 0.75 ? CGFloat((1 - t) / 0.25) : 1
      let font = NSFont.systemFont(ofSize: 22 * scale, weight: .semibold)
      let text = NSAttributedString(string: key.label, attributes: [.font: font, .foregroundColor: NSColor.white.withAlphaComponent(alpha)])
      let line = CTLineCreateWithAttributedString(text)
      let bounds = CTLineGetImageBounds(line, context)
      let padX = 18 * scale, padY = 12 * scale
      let w = max(bounds.width + 2 * padX, 56 * scale), h = 22 * scale + 2 * padY
      let cap = CGRect(x: (CGFloat(width) - w) / 2, y: 28 * scale, width: w, height: h)
      context.setFillColor(NSColor.black.withAlphaComponent(0.78 * alpha).cgColor)
      context.addPath(CGPath(roundedRect: cap, cornerWidth: 10 * scale, cornerHeight: 10 * scale, transform: nil))
      context.fillPath()
      context.textPosition = CGPoint(x: cap.midX - bounds.width / 2 - bounds.minX, y: cap.minY + padY + 5 * scale)
      CTLineDraw(line, context)
    }
  }

  /// Something happened now (a press, a card on screen): written to `marks.txt` with its time in the film.
  func mark(_ what: String) {
    mark(what, at: ProcessInfo.processInfo.systemUptime)
  }

  private func mark(_ what: String, at time: TimeInterval) {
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
    let end = ProcessInfo.processInfo.systemUptime
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
      DispatchQueue.global().async { self.finished.wait(); c.resume() }
    }
    // The recording takes no frame once stopped; its stop is left after a few seconds if ScreenCaptureKit doesn't answer
    // (as on a host), and a frame being written as it stopped is waited for.
    let stream = lock.withLock { () -> SCStream? in
      streamEnded = true
      defer { self.stream = nil }
      return self.stream
    }
    if let stream {
      try? stream.removeStreamOutput(self, type: .screen)
      _ = await withTimeout(3) { try await stream.stopCapture() }
    }
    // A frame being copied as it stopped, then every recorded frame still being written.
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in streamQueue.async { c.resume() } }
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
      DispatchQueue.global().async { self.encoder.waitUntilAllOperationsAreFinished(); c.resume() }
    }
    // A film that ends behind says how many frames it dropped since: no later frame came to say it caught up.
    let stillBehind = lock.withLock { behind ? droppedBehind : nil }
    if let stillBehind { mark("film: still behind at its end (\(stillBehind) frame\(stillBehind == 1 ? "" : "s") dropped while behind)", at: end) }
    let (all, missing, marks) = lock.withLock { (self.times, self.missing, self.marks) }
    // A frame whose write failed is left out: the one before it lasts until the next.
    let frames = all.enumerated().filter { !missing.contains($0.offset) }
    guard let last = frames.last else { return 0 }
    lock.withLock { firstFrameUptime = frames[0].element }
    var list = "ffconcat version 1.0\n"
    // Where the video is: each frame starts at its own time, or a millisecond after the last when two came at the same
    // moment, and the next one goes back to its own time, so a frame that short never moves the rest.
    var at = frames[0].element
    for (n, frame) in frames.enumerated() {
      // The last frame lasts until the film stopped: a recording takes a frame only when the screen changes.
      let next = n + 1 < frames.count ? frames[n + 1].element : max(end, frame.element + 1 / 60)
      let until = max(next, at + 0.001)
      list += String(format: "file frame-%05d.jpg\noption framerate 600\nduration %.6f\n", frame.offset, until - at)
      at = until
    }
    list += String(format: "file frame-%05d.jpg\noption framerate 600\n", last.offset)
    try list.write(to: directory.appendingPathComponent("frames.ffconcat"), atomically: true, encoding: .utf8)
    // In time order: a recording's marks carry its frame's time, which can be a moment before a mark added just ahead.
    let ordered = marks.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element)
    let text = ordered.map { String(format: "%7.2f  %@", $0.0 - start, $0.1) }.joined(separator: "\n") + "\n"
    try text.write(to: directory.appendingPathComponent("marks.txt"), atomically: true, encoding: .utf8)
    return frames.count
  }
}

/// A recorded frame's pixels, copied into memory of its own from the kernel and given back the moment its image is
/// released (the recording reuses its buffers once the handler returns, and the frame is written later). A heap copy
/// this size (about 20 MB for a Retina window) stays counted in the app's memory after it's freed until the allocator
/// returns it, and at 120 frames a second those piled up to more than a gigabyte between its clean-ups.
private struct FrameCopy: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  let size: Int
  let width: Int
  let height: Int
  let bytesPerRow: Int

  init?(_ buffer: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    width = CVPixelBufferGetWidth(buffer)
    height = CVPixelBufferGetHeight(buffer)
    bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
    size = bytesPerRow * height
    guard let source = CVPixelBufferGetBaseAddress(buffer),
          let copy = mmap(nil, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0), copy != MAP_FAILED else { return nil }
    memcpy(copy, source, size)
    base = copy
  }

  private static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

  /// A context drawing straight onto the copy.
  func context() -> CGContext? {
    CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
              space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: Self.bitmapInfo)
  }

  /// The copy as an image, which owns it from here: unmapped when the image is released, or now if none can be made.
  func image() -> CGImage? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let provider = CGDataProvider(dataInfo: nil, data: base, size: size, releaseData: { _, data, size in
            _ = munmap(UnsafeMutableRawPointer(mutating: data), size)
          }) else {
      _ = munmap(base, size)
      return nil
    }
    return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow, space: space,
                   bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo), provider: provider, decode: nil, shouldInterpolate: false,
                   intent: .defaultIntent)
  }
}

/// The clicks and keys on screen at a moment, and whether there's nothing to draw.
private typealias FilmInput = (clicks: [(time: TimeInterval, point: NSPoint)], keys: [(time: TimeInterval, label: String)],
                               isEmpty: Bool)

/// What became of a recorded frame: kept as the film's frame `n`, dropped (the film behind), or neither (stopped).
private enum FilmTake { case none, dropped, frame(Int) }

/// ScreenCaptureKit's list, handed out of a bounded wait (`withTimeout`).
private final class FilmListedContent: @unchecked Sendable { var content: SCShareableContent? }
