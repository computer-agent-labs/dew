#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

// MARK: videoflicker — Widevine video, playing and paused, captured every ~16 ms (network, named only)

/// Captures the part of a window over video.html's video every ~16 ms and counts the captures where it blinked. Protected
/// video (Widevine) is a layer macOS keeps out of window captures: they show what's behind it, steadily (the most common
/// capture); one that shows anything else there caught the video drawn another way (into the page) for that frame. Also
/// notes the engine's own captures of the page (`topColorSampleCount`: the page-top colour sample) and those taken while
/// the page had protected video (`hasProtectedVideo`).
@MainActor final class VideoFlickerSampler {
  let handle: any BrowserHandle
  let window: NSWindow
  let points: [NSPoint]  // page-space
  let pagePoint: (CGFloat, CGFloat) -> NSPoint
  let t0 = Date()
  private var timer: Timer?
  private(set) var captures = 0
  private(set) var firstGoodMs: Double?
  private(set) var bad: [(ms: Double, detail: String)] = []
  private(set) var badCount = 0
  private(set) var engineCaptureMs: [Double] = []
  private(set) var protectedSeenMs: Double?
  private(set) var capturesWhileProtected = 0
  private(set) var firstBadImage: CGImage?
  private var lastSampleCount: Int?
  private var seen: [(ms: Double, key: String, image: CGImage?)] = []

  init(handle: any BrowserHandle, window: NSWindow, points: [NSPoint], pagePoint: @escaping (CGFloat, CGFloat) -> NSPoint) {
    self.handle = handle; self.window = window; self.points = points; self.pagePoint = pagePoint
  }
  var ms: Double { Date().timeIntervalSince(t0) * 1000 }

  func start() {
    let t = Timer(timeInterval: 0.016, repeats: true) { _ in MainActor.assumeIsolated { self.sample() } }
    RunLoop.main.add(t, forMode: .common)
    timer = t
  }

  /// Judged once it's over: from the first steady capture on (before it, the page may not have drawn yet).
  func stop() {
    timer?.invalidate()
    timer = nil
    var counts: [String: Int] = [:]
    for s in seen { counts[s.key, default: 0] += 1 }
    guard let steady = counts.max(by: { $0.value < $1.value })?.key, let first = seen.firstIndex(where: { $0.key == steady }) else { return }
    firstGoodMs = seen[first].ms
    for s in seen[first...] where s.key != steady {
      badCount += 1
      if firstBadImage == nil { firstBadImage = s.image }
      if bad.count < 40 { bad.append((s.ms, s.key)) }
    }
  }

  private func sample() {
    let diagnostics = DewEngineBootstrap.diagnostics(handle)
    let isProtected = (diagnostics["hasProtectedVideo"] as? Bool) == true
    if isProtected, protectedSeenMs == nil { protectedSeenMs = ms }
    let count = (diagnostics["topColorSampleCount"] as? Int) ?? 0
    if let last = lastSampleCount, count > last {
      engineCaptureMs.append(ms)
      if isProtected { capturesWhileProtected += count - last }
    }
    lastSampleCount = count
    let wp = points.map { pagePoint($0.x, $0.y) }
    guard let img = WindowCapture.capture(window, region: wp) else { return }
    captures += 1
    let key = wp.map { p -> String in
      guard let c = WindowCapture.pixel(img, in: window, region: wp, at: p) else { return "nil" }
      return String(format: "%d,%d,%d", Int(c.redComponent * 255 + 0.5), Int(c.greenComponent * 255 + 0.5), Int(c.blueComponent * 255 + 0.5))
    }.joined(separator: " ")
    // A picture kept only for what differs from the last one.
    seen.append((ms, key, key == seen.last?.key ? nil : img))
  }
}

extension WindowCapture {
  /// Just the part of `window` around `points` (window coordinates): cheaper than the whole window every frame.
  static func capture(_ window: NSWindow, region points: [NSPoint]) -> CGImage? {
    guard let rect = screenRect(window, points), let fn = createImage else { return nil }
    return fn(rect, 1 << 3, UInt32(window.windowNumber), 1)?.takeRetainedValue()
  }

  /// sRGB colour at a window point in a capture of `region`.
  static func pixel(_ image: CGImage, in window: NSWindow, region points: [NSPoint], at point: NSPoint) -> NSColor? {
    guard let rect = screenRect(window, points) else { return nil }
    let scale = CGFloat(image.width) / rect.width
    let screen = window.convertPoint(toScreen: point)
    let flippedY = (NSScreen.screens.first?.frame.height ?? 0) - screen.y
    let x = Int((screen.x - rect.minX) * scale)
    let y = Int((flippedY - rect.minY) * scale)
    guard x >= 0, y >= 0, x < image.width, y < image.height else { return nil }
    return NSBitmapImageRep(cgImage: image).colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
  }

  /// The points' bounding box (plus a margin) in global display coordinates (top-left origin).
  private static func screenRect(_ window: NSWindow, _ points: [NSPoint]) -> CGRect? {
    guard !points.isEmpty, let primary = NSScreen.screens.first else { return nil }
    let screen = points.map { window.convertPoint(toScreen: $0) }
    let xs = screen.map(\.x), ys = screen.map { primary.frame.height - $0.y }
    return CGRect(x: xs.min()! - 4, y: ys.min()! - 4, width: xs.max()! - xs.min()! + 8, height: ys.max()! - ys.min()! + 8)
  }

  private typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
  private static let createImage: CreateImage? = {
    guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    return unsafeBitCast(sym, to: CreateImage.self)
  }()
}

extension SelfTestRunner {
  /// A protected video (Crunchyroll's player, say) mustn't flicker, paused or playing, even after a minute of it.
  /// The end-to-end check of the blink itself: a Dew-like host
  /// (`selfTestHostView`, a 1500×1100 window of its own per case) plays Shaka's Widevine demo stream (network) in
  /// video.html for SELFTEST_VIDEOFLICKER_SECONDS (default 40: several of the engine's 5 s re-checks of a page top
  /// that's a video), its video captured every ~16 ms. Cases (SELFTEST_VIDEOFLICKER_CASES): drm-playing, drm-paused.
  /// Each: no blink, no engine page capture while the protected video is there, and once it's taken out of the page
  /// it's no longer protected and the held page-top sample is taken. The offline pin of the engine side is in `media`
  /// (protected-video-*).
  func suiteVideoFlicker() async {
    let env = ProcessInfo.processInfo.environment
    let seconds = Double(env["SELFTEST_VIDEOFLICKER_SECONDS"] ?? "") ?? 40
    let cases = env["SELFTEST_VIDEOFLICKER_CASES"].map { $0.split(separator: ",").map(String.init) } ?? ["drm-playing", "drm-paused"]
    let probe = HarnessProbeDelegate()
    for name in cases {
      // A window of its own per case (a page swapped into a window that held a closed one may never be shown).
      let w = NSWindow(contentRect: NSRect(x: 60, y: 60, width: 1500, height: 1100), styleMask: [.titled, .closable, .resizable, .miniaturizable],
                       backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      w.title = "Self-test video flicker host \(name)"
      let h = engine.createBrowser(BrowserConfig(initialURL: nil, profile: .shared))
      h.delegate = probe
      w.contentView = selfTestHostView(h.view)
      w.makeKeyAndOrderFront(nil)
      h.setVisible(true)
      h.activate()
      h.load(fixture("video.html?drm=1" + (name.hasSuffix("paused") ? "&paused=1" : "")))
      _ = await waitLoaded(h)
      // A first frame: the CDM installs a few seconds after a fresh launch, then the license.
      var ready = false
      let deadline = Date().addingTimeInterval(90)
      while !ready && Date() < deadline {
        ready = await evalBool(h, "document.getElementById('v').readyState >= 2")
        if !ready { await sleepSeconds(0.25) }
      }
      if !ready {
        let state = await eval(h, "videoState()") ?? "nil"
        envBlocked("videoflicker-\(name)", "no Widevine playback: \(state)")
        h.close(force: true)
        w.orderOut(nil)
        w.close()
        continue
      }
      // Inside the 960×540 video: near its top edge, the corners and the middle.
      let points = [NSPoint(x: 480, y: 12), NSPoint(x: 40, y: 40), NSPoint(x: 920, y: 40), NSPoint(x: 480, y: 270),
                    NSPoint(x: 40, y: 500), NSPoint(x: 920, y: 500)]
      let s = VideoFlickerSampler(handle: h, window: w, points: points) { x, y in self.windowPoint(h, x: x, y: y) }
      let before = DewEngineBootstrap.diagnostics(h)
      s.start()
      await sleepSeconds(seconds)
      s.stop()
      let state = await eval(h, "videoState()") ?? "nil"
      let after = DewEngineBootstrap.diagnostics(h)
      func delta(_ key: String) -> Int { ((after[key] as? Int) ?? 0) - ((before[key] as? Int) ?? 0) }
      if let img = s.firstBadImage {
        let url = output.appendingPathComponent("engine-videoflicker-\(name)-first-bad.png")
        if WindowCapture.write(img, to: url) { artifacts.append(url.lastPathComponent) }
      }
      // Blinks within 0.5 s after an engine page capture.
      let near = s.bad.filter { b in s.engineCaptureMs.contains { b.ms >= $0 - 100 && b.ms <= $0 + 500 } }.count
      let detail = String(format: "%.0f s, %d window captures (video +%.0f ms), %d blinked (%d of the first %d within 0.5 s of a page capture); "
                          + "engine page captures %d at [%@] s, %d while protected video (seen +%.0f ms), %d held for it; video %@",
                          seconds, s.captures, s.firstGoodMs ?? -1, s.badCount, near, s.bad.count, delta("topColorSampleCount"),
                          s.engineCaptureMs.map { String(format: "%.1f", $0 / 1000) }.joined(separator: ","), s.capturesWhileProtected,
                          s.protectedSeenMs ?? -1, delta("topSampleProtectedHolds"), state)
        + (s.bad.isEmpty ? "" : " | blinks at [" + s.bad.map { String(format: "%.2f", $0.ms / 1000) }.joined(separator: ",") + "] s | "
           + s.bad.prefix(6).map { String(format: "+%.0f ms %@", $0.ms, $0.detail) }.joined(separator: "; "))
      progress("videoflicker \(name): \(detail)")
      check("videoflicker-\(name)", s.firstGoodMs != nil && s.badCount == 0, detail)
      check("videoflicker-\(name)-no-page-capture", s.protectedSeenMs != nil && s.capturesWhileProtected == 0,
            "protected video seen +\(Int(s.protectedSeenMs ?? -1)) ms; engine page captures while it was: \(s.capturesWhileProtected)")
      // Taken out of the page (no media event reaches the document): not protected any more, and the held sample taken.
      func count() -> Int { (DewEngineBootstrap.diagnostics(h)["topColorSampleCount"] as? Int) ?? 0 }
      func isProtected() -> Bool { (DewEngineBootstrap.diagnostics(h)["hasProtectedVideo"] as? Bool) == true }
      let samples = count()
      let removedAt = Date()
      _ = await eval(h, "document.getElementById('v').remove(), true")
      let cleared = await waitUntil(5) { !isProtected() }
      let clearedMs = Date().timeIntervalSince(removedAt) * 1000
      let sampled = await waitUntil(5) { count() > samples }
      check("videoflicker-\(name)-removed", cleared && sampled,
            "video removed: protected \(cleared ? String(format: "cleared +%.0f ms", clearedMs) : "still set after 5 s"); "
            + "page-top sample \(sampled ? "taken" : "not taken") (\(count() - samples))")
      h.close(force: true)
      await sleepSeconds(0.3)
      w.orderOut(nil)
      w.close()
    }
    _ = probe
    harness.window.makeKeyAndOrderFront(nil)
  }
}
