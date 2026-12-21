#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreMedia
import CoreVideo
import ScreenCaptureKit

/// The frames the window server shows of one of our windows, as a screen recording gets them (ScreenCaptureKit), each
/// with the time it was shown. Unlike `E2EScreenSampler` (`CGWindowListCreateImage`), it has the page's pixels when
/// Chromium's GPU runs in its own process, as it does for people (no `--in-process-gpu`). Needs Screen Recording.
final class E2EWindowStream: NSObject, SCStreamOutput, @unchecked Sendable {
  struct Frame: @unchecked Sendable {
    /// `ProcessInfo.systemUptime` clock (host time).
    let time: TimeInterval
    let image: CGImage
    /// How much ScreenCaptureKit scaled the window down to fit the frame (1: not at all). It scales when the window's
    /// bounds take in a child window reaching past it (the engine's, which is the held page's size mid-slide).
    var contentScale: CGFloat = 1
  }

  private let stream: SCStream
  private let queue = DispatchQueue(label: "e2e.window-stream")
  private let lock = NSLock()
  private var frames: [Frame] = []
  private var stopped = false
  private let maxFrames: Int

  static var isAvailable: Bool { CGPreflightScreenCaptureAccess() }
  /// Why ScreenCaptureKit refused this launch's first window stream for want of Screen Recording, though the preflight
  /// (`isAvailable`) allowed it: later starts end the same way without asking again, since each ask puts up macOS's
  /// Screen Recording alert.
  @MainActor private static var declined: String?
  /// The frames kept so far (a recording under way).
  var frameCount: Int { lock.withLock { frames.count } }

  /// Starts recording `window` at up to 120 frames a second, keeping at most `maxFrames`. ScreenCaptureKit's window list
  /// and its start can hang on a host: each has `limit` seconds, and a hang fails with which step it was.
  /// A refusal for want of Screen Recording (`SCStreamError.userDeclined`) is the machine's, not the test's: the test
  /// ends `env-blocked`, with the reason.
  @MainActor static func start(_ window: NSWindow, maxFrames: Int = 240, within limit: TimeInterval = 10) async throws -> E2EWindowStream {
    if let declined { throw E2EEnvBlocked(description: declined) }
    do { return try await record(window, maxFrames: maxFrames, within: limit) } catch { throw blocked(error) }
  }

  @MainActor private static func record(_ window: NSWindow, maxFrames: Int, within limit: TimeInterval) async throws -> E2EWindowStream {
    let scWindow = try await ownWindow(window, within: limit)
    let filter = SCContentFilter(desktopIndependentWindow: scWindow)
    let config = SCStreamConfiguration()
    // The window's own frame as the window server has it, at its pixels: one point of the window is `scale` pixels.
    let scale = window.backingScaleFactor
    config.width = Int(scWindow.frame.width * scale)
    config.height = Int(scWindow.frame.height * scale)
    config.scalesToFit = false
    config.minimumFrameInterval = CMTime(value: 1, timescale: 120)
    config.queueDepth = 8
    config.showsCursor = false
    config.pixelFormat = kCVPixelFormatType_32BGRA
    let recorder = E2EWindowStream(stream: SCStream(filter: filter, configuration: config, delegate: nil), maxFrames: maxFrames)
    try recorder.stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: recorder.queue)
    let started = await withTimeout(limit) {
      try await recorder.stream.startCapture()
      // Started after the limit had already abandoned it (whose stop failed on a stream not yet started): stopped here.
      if recorder.isStopped { try? await recorder.stream.stopCapture() }
    }
    // Abandoned, a start that comes back later would record for the rest of the launch: stopped now, without waiting.
    if started.isTimeout { recorder.abandon() }
    try bounded(started, "the window stream's start", limit)
    return recorder
  }

  /// `error`, or an environment block when it's ScreenCaptureKit refusing Screen Recording (kept for the launch).
  @MainActor private static func blocked(_ error: Error) -> Error {
    let ns = error as NSError
    guard ns.domain == SCStreamErrorDomain, ns.code == SCStreamError.Code.userDeclined.rawValue else { return error }
    let reason = "Screen Recording refused at the window stream's start though its preflight allows it (\(ns.domain) "
      + "\(ns.code): \(ns.localizedDescription))"
    declined = reason
    return E2EEnvBlocked(description: reason)
  }

  private var isStopped: Bool { lock.withLock { stopped } }

  /// Takes no more frames and stops the stream, without waiting for ScreenCaptureKit to answer.
  private func abandon() {
    lock.withLock { stopped = true }
    try? stream.removeStreamOutput(self, type: .screen)
    Task { [self] in try? await self.stream.stopCapture() }
  }

  @MainActor private final class Listed { var content: SCShareableContent? }

  /// `window` in ScreenCaptureKit's list of what this process may record of its own, without the Screen Recording
  /// consent: a list of every app's windows makes macOS 15 and later ask, now and then and for each new place the app
  /// runs from, to let the app "bypass the system private window picker", an alert that takes the keyboard from the
  /// tests after it. Only when the window isn't in that list does it come from the whole list, as before.
  @MainActor static func ownWindow(_ window: NSWindow, within limit: TimeInterval) async throws -> SCWindow {
    let id = CGWindowID(window.windowNumber)
    let own = Listed()
    if case .finished = await withTimeout(limit, { own.content = try await SCShareableContent.currentProcess }),
       let scWindow = own.content?.windows.first(where: { $0.windowID == id }) {
      return scWindow
    }
    let listed = Listed()
    try bounded(await withTimeout(limit) { listed.content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false) },
                "ScreenCaptureKit's window list", limit)
    guard let scWindow = listed.content?.windows.first(where: { $0.windowID == id }) else {
      throw E2EFailure(description: "window \(window.windowNumber) not in ScreenCaptureKit's list")
    }
    return scWindow
  }

  /// `outcome`'s error, or a failure naming `what` when it ran past `limit`.
  private static func bounded(_ outcome: E2EOutcome, _ what: String, _ limit: TimeInterval) throws {
    switch outcome {
    case .finished: return
    case .threw(let error): throw error
    case .timedOut: throw E2EFailure(description: String(format: "%@ didn't come back in %.0f s", what, limit))
    }
  }

  private init(stream: SCStream, maxFrames: Int) {
    self.stream = stream
    self.maxFrames = maxFrames
  }

  /// Hands over the frames recorded so far and clears the buffer while keeping the stream running.
  func drain() -> [Frame] {
    lock.withLock {
      defer { frames = [] }
      return frames
    }
  }

  /// Unscaled frames recorded at or after `since`.
  func validFrameCount(since: TimeInterval) -> Int {
    lock.withLock { frames.filter { $0.contentScale == 1 && $0.time >= since }.count }
  }

  /// Stops recording; the frames shown, oldest first, handed over: the stream keeps none, so a later stop (a test's
  /// cleanup) returns none and a test's many streams don't hold their full-window images until it ends. A stop that
  /// hangs (ScreenCaptureKit's, on a host) is left after `limit` seconds: the frames come back all the same, and none after.
  func stop(within limit: TimeInterval = 3) async -> [Frame] {
    _ = await withTimeout(limit) { try await self.stream.stopCapture() }
    return lock.withLock {
      stopped = true
      defer { frames = [] }
      return frames
    }
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, sampleBuffer.isValid,
          let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
          let info = attachments.first, let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
          let buffer = sampleBuffer.imageBuffer, let image = Self.image(buffer) else { return }
    let time = CMTimeGetSeconds(sampleBuffer.presentationTimeStamp)
    let contentScale = (info[.contentScale] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1
    lock.withLock { if !stopped, frames.count < maxFrames { frames.append(Frame(time: time, image: image, contentScale: contentScale)) } }
  }

  private static func image(_ buffer: CVPixelBuffer) -> CGImage? {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer), let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: base, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                                  bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    return context.makeImage()
  }
}
