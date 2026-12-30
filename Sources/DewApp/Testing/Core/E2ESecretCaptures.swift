#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import ImageIO
import Vision

/// Checks that a secret on screen (a recovery code, the field it's typed in) is left out of captures while the rest of
/// its window stays in (`WindowCaptureHiding`): the window's sharing, the secret's mask, and what a capture shows, read
/// back as text (Vision's text recognition), so a frame with the code in it fails whatever moved it there.
@MainActor
enum E2ESecretCaptures {
  /// The window keeps its sharing (never `.none`) over a second after a move has settled: other apps' window picks,
  /// screenshots and recordings still get it.
  static func expectWindowKept(_ ctx: E2EContext, _ w: NSWindow, _ what: String) async {
    await ctx.sleep(1.2)
    var seen: [Int] = []
    for _ in 0..<10 {
      seen.append(Int(w.sharingType.rawValue))
      await ctx.sleep(0.1)
    }
    ctx.expect(!seen.contains(Int(NSWindow.SharingType.none.rawValue)), what + ": the window stays in captures", "sharing \(seen)")
    let others = NSApp.windows.filter { $0.isVisible && $0.sharingType == .none }.map { "\(type(of: $0)) #\($0.windowNumber)" }
    ctx.expect(others.isEmpty, what + ": no other window of Dew's is out of captures", others.joined(separator: ", "))
  }

  /// The views under `view` (itself included) whose layer leaves them out of captures.
  static func masked(in view: NSView) -> [NSView] {
    (WindowCaptureHiding.isHidden(view) ? [view] : []) + view.subviews.flatMap { masked(in: $0) }
  }

  /// The masked views on screen in `w` where the view tagged `id` is (a tag is a probe view over it, not the view itself).
  static func masked(_ id: String, in w: NSWindow) -> [NSView] {
    guard let frame = E2EViewFrames.frame(id, in: w), let root = w.contentView?.superview ?? w.contentView else { return [] }
    return masked(in: root).filter { !$0.isHiddenOrHasHiddenAncestor && $0.convert($0.bounds, to: nil).intersects(frame) }
  }

  /// A capture of `w` taken by another process: `screencapture -l`, run as a child so it has this app's Screen Recording
  /// grant. Nil, with why, when it gives no image (a window left out whole gives none; one that fails now and then
  /// mid-move is tried up to three times). It goes another way than the app's own capture (on macOS 27 a full-screen
  /// window comes with a strip above it). The app's own capture, this one and a capture by a separate app with its own
  /// grant have always agreed on whether a masked layer shows, so a mask that stops working shows in the app's own
  /// capture too.
  static func outsideCapture(_ w: NSWindow) async -> (image: CGImage?, why: String) {
    let number = w.windowNumber
    let (data, why) = await Task.detached { () -> (Data?, String) in
      var why = ""
      for attempt in 0..<3 {
        if attempt > 0 { try? await Task.sleep(nanoseconds: 300_000_000) }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("outside-capture-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let shot = Process()
        shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        shot.arguments = ["-x", "-o", "-t", "png", "-l", String(number), file.path]
        let out = Pipe()
        shot.standardOutput = out
        shot.standardError = out
        do { try shot.run() } catch { return (nil, "screencapture didn't start: \(error)") }
        let said = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        shot.waitUntilExit()
        if let data = try? Data(contentsOf: file), !data.isEmpty { return (data, "") }
        why = "screencapture -l exit \(shot.terminationStatus), no image (\(attempt + 1) tries): "
          + said.trimmingCharacters(in: .whitespacesAndNewlines)
      }
      return (nil, why)
    }.value
    guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      return (nil, (why.isEmpty ? "an unreadable image" : why) + "; " + windowServerView(w))
    }
    return (image, "")
  }

  /// What the window server says of `w` (its entry in the window list) beside what AppKit says, for a capture that failed.
  static func windowServerView(_ w: NSWindow) -> String {
    let entry = (CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(w.windowNumber)) as? [[String: Any]])?.first
    let bounds = (entry?[kCGWindowBounds as String] as? [String: Any]).map { "\($0["X"] ?? "?"),\($0["Y"] ?? "?") \($0["Width"] ?? "?")x\($0["Height"] ?? "?")" }
    let onScreen = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return "window list: " + (entry.map { e in
      "bounds \(bounds ?? "?"), on screen \(e[kCGWindowIsOnscreen as String] ?? "no"), sharing \(e[kCGWindowSharingState as String] ?? "?"), "
        + "layer \(e[kCGWindowLayer as String] ?? "?"), alpha \(e[kCGWindowAlpha as String] ?? "?")"
    } ?? "no entry") + "; in the on-screen list \(onScreen.contains { ($0[kCGWindowNumber as String] as? Int) == w.windowNumber }); "
      + "AppKit: frame \(w.frame), visible \(w.isVisible), on the active Space \(w.isOnActiveSpace), occlusion \(w.occlusionState.rawValue), "
      + "child windows \(w.childWindows?.count ?? 0), Dew's windows on screen \(onScreen.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == getpid() }.count)"
  }

  /// The secret under the view tagged `id`, on screen in `w`: masked, and none of `secret` (the code's groups, as shown)
  /// in a capture of the window, Dew's own and another process's, while `kept` (text on screen beside it) is.
  @discardableResult
  static func expectLeftOut(_ ctx: E2EContext, _ w: NSWindow, _ id: String, _ what: String, secret: [String],
                            kept: String) async throws -> NSView {
    _ = try ctx.unwrap(E2EViewFrames.frame(id, in: w), "\(what) on screen")
    let views = masked(id, in: w)
    ctx.expect(!views.isEmpty, what + ": masked from captures", "no masked view where \(id) is")
    if WindowCaptureHiding.masksLayers, w is MainWindow {
      // On macOS 15 the mask held in see-through windows and drifted in solid ones, so only a capture of a solid window
      // would catch that drift coming back. The main window is solid over its desktop picture; a mini-window is
      // see-through for everyone, so it's captured as it is.
      ctx.expect(w.isOpaque, what + ": the window is solid, the state a mask that drifts shows in",
                 "a test setup failure, not a leak: the \(type(of: w)) is see-through, and on macOS 15 the mask held in "
                 + "see-through windows and drifted in solid ones, so this check needs a solid window to catch that (backdrop "
                 + "\(MaxGlassWallpaperView.shown[w.windowNumber]?.shows ?? "none"))")
    }
    for view in views { view.scrollToVisible(view.bounds) }
    await ctx.sleep(0.3)
    let image = try ctx.unwrap(E2ECapture.windowImage(w), "a capture of the window")
    let words = text(in: image)
    if words.isEmpty, E2EBackground.enabled, w.styleMask.contains(.fullScreen) {
      // A background run's full-screen window is on a desktop no screen shows: its capture is blank, mask or not.
      ctx.log("\(what): a background run's full-screen window captures blank; its mask is what's checked")
      return try ctx.unwrap(views.first, what + ": the masked view")
    }
    let outside = await outsideCapture(w)
    if outside.image == nil, !w.isOnActiveSpace, w.childWindows?.isEmpty == false {
      // A window with child windows (the side pane's) on a desktop no screen shows (a background run's): screencapture -l
      // gives no image of it at all, so nothing of it reaches another process there; Dew's capture is still checked.
      ctx.log("\(what): another process's capture not checked: no image of a window with child windows on a desktop no "
              + "screen shows (\(outside.why))")
    } else {
      ctx.expect(outside.image != nil, what + ": another process's capture of the window (screencapture -l) has an image", outside.why)
    }
    for (image, whose) in [(image, "Dew's capture of the window")] + (outside.image.map { [($0, "another process's capture of the window")] } ?? []) {
      let words = text(in: image)
      let found = secret.filter { contains(words, $0) }
      let shares = views.map { ink(image, w, $0) }
      ctx.expect(found.isEmpty, what + ": not in " + whose, "read: \(found)")
      ctx.expect(contains(words, kept), what + ": the rest of the window is in " + whose, "'\(kept)' not read in \(words.prefix(12))")
      for share in shares {
        ctx.expect(share < 0.002, what + ": nothing drawn where it is in " + whose, String(format: "ink %.2f%%", share * 100))
      }
      if !found.isEmpty || !contains(words, kept) || shares.contains(where: { $0 >= 0.002 }) {
        // The capture itself, to tell a leak from a capture of another size or place.
        ctx.log("\(what): \(whose) \(image.width)x\(image.height) px of a \(Int(w.frame.width))x\(Int(w.frame.height)) pt window at "
                + "\(w.backingScaleFactor)x, full screen \(w.styleMask.contains(.fullScreen)), on screen \(w.isOnActiveSpace)")
        if let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
          _ = ctx.attach(png, name: "\(what)-\(whose)".replacingOccurrences(of: "/", with: "-") + ".png")
        }
      }
    }
    return try ctx.unwrap(views.first, what + ": the masked view")
  }

  /// The share of `view`'s pixels in `image` (a capture of `w`, `E2ECapture.windowImage`) that stand out from the rest of
  /// its rect (luminance more than 0.2 from the rect's median): text, bullets or a caret, where a left-out view shows
  /// only what's behind it.
  static func ink(_ image: CGImage, _ w: NSWindow, _ view: NSView) -> Double {
    guard view.window === w, w.frame.width > 0 else { return 1 }
    let scale = CGFloat(image.width) / w.frame.width
    // A full-screen window's capture by another process has a strip above the window (the menu bar's place): rows the
    // window doesn't have, at the top.
    let above = max(0, CGFloat(image.height) - w.frame.height * scale)
    let r = view.convert(view.bounds, to: nil).insetBy(dx: 2, dy: 2)
    let crop = CGRect(x: r.minX * scale, y: above + (w.frame.height - r.maxY) * scale, width: r.width * scale,
                      height: r.height * scale).integral
    guard let part = image.cropping(to: crop) else { return 1 }
    let width = part.width, height = part.height
    guard width > 0, height > 0 else { return 1 }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      context.draw(part, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return 1 }
    var lum = [Double](repeating: 0, count: width * height)
    for i in 0..<(width * height) {
      lum[i] = (0.2126 * Double(bytes[i * 4]) + 0.7152 * Double(bytes[i * 4 + 1]) + 0.0722 * Double(bytes[i * 4 + 2])) / 255
    }
    let median = lum.sorted()[lum.count / 2]
    return Double(lum.filter { abs($0 - median) > 0.2 }.count) / Double(lum.count)
  }

  /// That the reading isn't blind: `view`'s mask taken off for a moment, a capture shows one of `secret`, Dew's own and
  /// another process's, then the mask is back. Only for a test's own made-up or throwaway code.
  static func expectReadableUnmasked(_ ctx: E2EContext, _ w: NSWindow, _ view: NSView, _ what: String, secret: [String]) async throws {
    WindowCaptureHiding.hide(view, false)
    defer { WindowCaptureHiding.hide(view) }
    await ctx.sleep(0.4)
    let image = try ctx.unwrap(E2ECapture.windowImage(w), "a capture of the window")
    let outside = await outsideCapture(w)
    if outside.image == nil, !w.isOnActiveSpace, w.childWindows?.isEmpty == false {
      // As in `expectLeftOut`: screencapture -l has no image of such a window there.
      ctx.log("\(what): not read without the mask in another process's capture: no image of a window with child windows on a "
              + "desktop no screen shows (\(outside.why))")
    } else {
      _ = try ctx.unwrap(outside.image, what + ": another process's capture of the window (screencapture -l)")
    }
    for (image, whose) in [(image, "Dew's capture")] + (outside.image.map { [($0, "another process's capture")] } ?? []) {
      if secret.isEmpty {   // a secure field: its bullets, not text
        let share = ink(image, w, view)
        ctx.expect(share > 0.004, what + ": drawn in \(whose) without the mask (the check can see it)", String(format: "ink %.2f%%", share * 100))
        continue
      }
      let words = text(in: image)
      ctx.expect(secret.contains { contains(words, $0) }, what + ": read in \(whose) without the mask (the check can see it)",
                 "\(words.prefix(16))")
    }
  }

  /// The text Vision reads in `image`, each line upper-cased with spaces and dashes taken out, and the letters a reading
  /// mistakes for digits taken as them (as the recovery code reads: O as 0, I and L as 1). English only, and each line's
  /// three likeliest readings: a code group in the monospaced face comes back as Cyrillic look-alikes, a slashed zero
  /// or a near miss often enough that one reading in English letters misses it.
  nonisolated static func text(in image: CGImage, fast: Bool = false) -> [String] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = fast ? .fast : .accurate
    request.usesLanguageCorrection = false
    request.recognitionLanguages = ["en-US"]
    request.automaticallyDetectsLanguage = false
    try? VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).flatMap { $0.topCandidates(3).map { normalized($0.string) } }
  }

  /// Characters from other scripts a reading gives for the code's (Cyrillic and Greek look-alikes, a slashed zero, a
  /// times sign).
  nonisolated static let lookalikes: [Character: Character] = [
    "А": "A", "В": "B", "Е": "E", "З": "3", "К": "K", "М": "M", "Н": "H", "О": "0", "Р": "P", "С": "C", "Т": "T",
    "У": "Y", "Х": "X", "Ѕ": "S", "Ј": "J", "І": "1", "Α": "A", "Β": "B", "Ε": "E", "Ζ": "Z", "Η": "H", "Κ": "K",
    "Μ": "M", "Ν": "N", "Ο": "0", "Ρ": "P", "Τ": "T", "Υ": "Y", "Χ": "X", "Ø": "0", "∅": "0", "×": "X",
  ]

  nonisolated static func normalized(_ s: String) -> String {
    String(s.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "\u{2013}" && $0 != "\u{2014}" }
      .map { lookalikes[$0] ?? $0 }
      .map { String($0).folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX")) }
      .joined().uppercased()
      .map { $0 == "O" ? "0" : ($0 == "I" || $0 == "L") ? "1" : $0 })
  }

  nonisolated static func contains(_ words: [String], _ s: String) -> Bool {
    let n = normalized(s)
    return words.contains { $0.contains(n) }
  }

  /// Another process's captures of window `number` (`screencapture -l`, as `outsideCapture`), one after another into
  /// `directory` as `outside-NNNN.png` until the task is canceled: a second capture path through a film's moves, beside
  /// the film, which is Dew's own recording.
  nonisolated static func outsideShots(_ number: Int, into directory: URL) async {
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var n = 0
    while !Task.isCancelled {
      let shot = Process()
      shot.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
      shot.arguments = ["-x", "-o", "-t", "png", "-l", String(number), directory.appendingPathComponent(String(format: "outside-%04d.png", n)).path]
      shot.standardOutput = FileHandle.nullDevice
      shot.standardError = FileHandle.nullDevice
      guard (try? shot.run()) != nil else { return }
      shot.waitUntilExit()
      n += 1
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
  }

  /// Every frame of a film (`E2EWindowFilm`'s `frame-NNNNN.jpg` in `directory`, or `outsideShots`' with their prefix and
  /// suffix), read for `secret` and `kept`: the frames showing any of `secret`, and how many show `kept`.
  nonisolated static func readFilm(_ directory: URL, secret: [String], kept: String, prefix: String = "frame-",
                                   suffix: String = ".jpg") -> (leaks: [String], keptIn: Int, frames: Int) {
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [])
      .filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }.sorted()
    var leaks: [String] = []
    var keptIn = 0
    for name in files {
      guard let source = CGImageSourceCreateWithURL(directory.appendingPathComponent(name) as CFURL, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
      let words = text(in: image, fast: true)
      if secret.contains(where: { contains(words, $0) }) { leaks.append(name) }
      if contains(words, kept) { keptIn += 1 }
    }
    return (leaks, keptIn, files.count)
  }
}
