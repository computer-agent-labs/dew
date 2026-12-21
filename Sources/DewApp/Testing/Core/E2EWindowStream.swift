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

  struct Stats: Sendable {
    var complete = 0
    var idle = 0
    var blank = 0
    var suspended = 0
    var otherStatus = 0
    var imageFailed = 0
    var droppedMaxFrames = 0
    var lockWaitMs = 0
    var lockAcquired = true
    var streamError: String?

    var summary: String {
      var parts = [
        "complete=\(complete)",
        "idle=\(idle)",
        "blank=\(blank)",
        "suspended=\(suspended)",
        "other=\(otherStatus)",
        "imgFail=\(imageFailed)",
        "maxDrop=\(droppedMaxFrames)",
      ]
      if !lockAcquired {
        parts.append("lock=none")
      } else if lockWaitMs > 0 {
        parts.append("lockWait=\(lockWaitMs)ms")
      }
      if let streamError { parts.append("err=\(streamError)") }
      return parts.joined(separator: " ")
    }
  }

  private final class Delegate: NSObject, SCStreamDelegate, @unchecked Sendable {
    var onStop: ((Error) -> Void)?
    func stream(_ stream: SCStream, didStopWithError error: any Error) { onStop?(error) }
  }

  private let stream: SCStream
  private let delegate: Delegate
  private let queue = DispatchQueue(label: "e2e.window-stream", qos: .userInteractive)
  private let lock = NSLock()
  private var frames: [Frame] = []
  private var _stats = Stats()
  private var lockFd: Int32?
  private var stopped = false
  private let maxFrames: Int

  var stats: Stats { lock.withLock { _stats } }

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
    // Concurrent `SCStream` captures across parallel background runs share macOS's ScreenCaptureKit pipeline and starve
    // frame delivery down to ~5-10 callbacks/s (`idle=0`). Serialize active streams across processes with a non-blocking
    // `flock` poll so each recording runs uncontested and the kernel releases the lock automatically if a process exits.
    let acquired = try await acquireStreamLock(within: max(limit, 30))
    var handedOff = false
    defer {
      if !handedOff, let fd = acquired?.fd { Self.releaseStreamLock(fd) }
    }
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
    let delegate = Delegate()
    let recorder = E2EWindowStream(stream: SCStream(filter: filter, configuration: config, delegate: delegate),
                                   delegate: delegate, maxFrames: maxFrames,
                                   lockFd: acquired?.fd, lockWaitMs: acquired?.waitMs ?? 0)
    handedOff = true
    delegate.onStop = { [weak recorder] error in
      recorder?.lock.withLock {
        let ns = error as NSError
        recorder?._stats.streamError = "\(ns.domain)(\(ns.code)): \(ns.localizedDescription)"
      }
    }
    var abandoned = false
    do {
      try recorder.stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: recorder.queue)
      let started = await withTimeout(limit) {
        try await recorder.stream.startCapture()
        // Started after the limit had already abandoned it (whose stop failed on a stream not yet started): stopped here.
        if recorder.isStopped { try? await recorder.stream.stopCapture() }
      }
      // Abandoned, a start that comes back later would record for the rest of the launch: stopped now, without waiting.
      if started.isTimeout {
        abandoned = true
        recorder.abandon()
      }
      try bounded(started, "the window stream's start", limit)
    } catch {
      if !abandoned { recorder.releaseStreamLock() }
      throw error
    }
    return recorder
  }

  /// Path to the cross-process lock file shared by parallel E2E runs on this Mac (never unlinked, so every process
  /// locks the same inode).
  private static func streamLockPaths() -> [String] {
    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/dew-gui", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return [
      dir.appendingPathComponent(".window-stream.lock").path,
      "/tmp/dew-e2e-window-stream-\(getuid()).lock",
    ]
  }

  private static func openStreamLockFile() -> Int32? {
    for path in streamLockPaths() {
      let fd = open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
      if fd >= 0 { return fd }
    }
    return nil
  }

  /// Acquires an exclusive `flock` across processes without blocking the main actor or cooperative threads.
  private static func acquireStreamLock(within timeout: TimeInterval) async throws -> (fd: Int32, waitMs: Int)? {
    guard let fd = openStreamLockFile() else { return nil }
    var locked = false
    defer { if !locked { _ = close(fd) } }
    let start = ProcessInfo.processInfo.systemUptime
    let deadline = start + timeout
    while true {
      if flock(fd, LOCK_EX | LOCK_NB) == 0 {
        locked = true
        let waitMs = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
        return (fd, waitMs)
      }
      let err = errno
      if err == EINTR { continue }
      if err != EWOULDBLOCK && err != EAGAIN { return nil }
      if ProcessInfo.processInfo.systemUptime >= deadline {
        throw E2EFailure(description: String(format: "another window stream didn't finish in %.0f s", timeout))
      }
      try await Task.sleep(for: .milliseconds(25))
    }
  }

  private static func releaseStreamLock(_ fd: Int32) {
    _ = flock(fd, LOCK_UN)
    _ = close(fd)
  }

  private func releaseStreamLock() {
    let fd: Int32? = lock.withLock {
      defer { lockFd = nil }
      return lockFd
    }
    if let fd { Self.releaseStreamLock(fd) }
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
    Task { [self] in
      _ = await withTimeout(3) { try await self.stream.stopCapture() }
      self.releaseStreamLock()
    }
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

  private init(stream: SCStream, delegate: Delegate, maxFrames: Int, lockFd: Int32?, lockWaitMs: Int) {
    self.stream = stream
    self.delegate = delegate
    self.maxFrames = maxFrames
    self.lockFd = lockFd
    self._stats.lockAcquired = lockFd != nil
    self._stats.lockWaitMs = lockWaitMs
  }

  deinit {
    releaseStreamLock()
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
  /// hangs (ScreenCaptureKit's, on a host) is left after `limit` seconds: the frames come back all the same, and none
  /// after. Releases the cross-process stream lock once `stopCapture()` finishes or after `limit` seconds if it hangs.
  func stop(within limit: TimeInterval = 3) async -> [Frame] {
    let needsStop = lock.withLock { () -> Bool in
      let wasStopped = stopped
      stopped = true
      return !wasStopped
    }
    if needsStop {
      _ = await withTimeout(limit) { try await self.stream.stopCapture() }
    }
    let collected = lock.withLock {
      defer { frames = [] }
      return frames
    }
    releaseStreamLock()
    return collected
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, sampleBuffer.isValid else { return }
    let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
    let info = attachments?.first
    let status = (info?[.status] as? Int).flatMap(SCFrameStatus.init(rawValue:))
    lock.withLock {
      switch status {
      case .complete: _stats.complete += 1
      case .idle: _stats.idle += 1
      case .blank: _stats.blank += 1
      case .suspended: _stats.suspended += 1
      default: _stats.otherStatus += 1
      }
    }
    guard status == .complete, let info else { return }
    guard let buffer = sampleBuffer.imageBuffer, let image = Self.image(buffer) else {
      lock.withLock { _stats.imageFailed += 1 }
      return
    }
    let time = CMTimeGetSeconds(sampleBuffer.presentationTimeStamp)
    let contentScale = (info[.contentScale] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1
    lock.withLock {
      if stopped { return }
      if frames.count < maxFrames {
        frames.append(Frame(time: time, image: image, contentScale: contentScale))
      } else {
        _stats.droppedMaxFrames += 1
      }
    }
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
