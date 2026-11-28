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
  private let maxFrames: Int

  static var isAvailable: Bool { CGPreflightScreenCaptureAccess() }

  /// Starts recording `window` at up to 120 frames a second, keeping at most `maxFrames`.
  @MainActor static func start(_ window: NSWindow, maxFrames: Int = 240) async throws -> E2EWindowStream {
    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
    guard let scWindow = content.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }) else {
      throw E2EFailure(description: "window \(window.windowNumber) not in ScreenCaptureKit's list")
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
    let recorder = E2EWindowStream(stream: SCStream(filter: filter, configuration: config, delegate: nil), maxFrames: maxFrames)
    try recorder.stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: recorder.queue)
    try await recorder.stream.startCapture()
    return recorder
  }

  private init(stream: SCStream, maxFrames: Int) {
    self.stream = stream
    self.maxFrames = maxFrames
  }

  /// Stops recording; the frames shown, oldest first.
  func stop() async -> [Frame] {
    try? await stream.stopCapture()
    return lock.withLock { frames }
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, sampleBuffer.isValid,
          let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
          let info = attachments.first, let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
          let buffer = sampleBuffer.imageBuffer, let image = Self.image(buffer) else { return }
    let time = CMTimeGetSeconds(sampleBuffer.presentationTimeStamp)
    let contentScale = (info[.contentScale] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 1
    lock.withLock { if frames.count < maxFrames { frames.append(Frame(time: time, image: image, contentScale: contentScale)) } }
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
