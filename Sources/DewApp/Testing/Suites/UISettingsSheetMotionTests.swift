#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreImage
import DewCore

/// A question over Settings (`PreferencesView.ask`, as Settings › Profiles › Delete Profile asks), recorded as the
/// window server shows it (ScreenCaptureKit's window stream), opening and closing twice: how long the open holds the
/// main thread, when the first frame changes, and per frame how sharp Settings is beside the card and how far the card
/// has come in. The card, its dim and Settings' blur arrive together (the card never far ahead of the blur), and
/// Settings never shows sharper than at either end (a still's heavier words swapped for Settings' own in one frame).
/// Light, on the 2x screen in a 2x run (`DEW_E2E_PIXEL_2X=1`).
extension UISuites {
  func addSettingsSheetMotionTests(_ s: E2ESuite) {
    s.test("settings sheet motion: a question over Settings opens and closes (frames, timings)",
           timeout: 120, requires: [.shellDriver, .captures]) { ctx in
      guard E2EWindowStream.isAvailable else { try ctx.skip("no Screen Recording permission (the window stream needs it)") }
      let (_, w) = try await ctx.shell()
      try await PixelScreen.moveToTwoX(w, ctx)
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup { env.modals.dismiss() }
      env.modals.present(.accountPreferences(.profiles))
      try await ctx.waitUntil("Settings on Profiles", timeout: 5) {
        PreferencesView.sheets(for: env).map { $0.bounds.width > 100 } ?? false
      }
      await ctx.sleep(1.2)
      let prefs = try ctx.unwrap(PreferencesView.sheets(for: env), "Settings")
      let shotRect = NSRect(origin: .zero, size: w.frame.size)
      let settings = prefs.convert(prefs.bounds, to: nil)
      ctx.log(String(format: "Settings %.0f×%.0f pt at %.1fx", settings.width, settings.height, w.backingScaleFactor))

      // Settings beside where the card goes: its left quarter, the middle half of its height (the page list's rows).
      let beside = NSRect(x: settings.minX + 16, y: settings.midY - settings.height / 4, width: settings.width / 4 - 16,
                          height: settings.height / 2)
      // The card's middle: a box around Settings' center (the card is centered on it), its words included. How far the
      // card has come is how far this box is, pixel by pixel, from the frame before the open: a light card over light
      // Settings hardly moves the box's mean color, but its words and icon move its pixels.
      let middle = NSRect(x: settings.midX - 60, y: settings.midY - 20, width: 120, height: 40)

      let noop: @MainActor () -> Void = {}
      let operation = SensitiveOperation(title: "Delete “Sample”?", message: "Its pages, history and website data are deleted.",
                                         icon: .symbol("trash.fill"),
                                         buttons: [ModalButton(title: "Delete", style: .mildDanger, action: noop),
                                                   ModalButton(title: "Cancel", style: .cancelAction, action: noop)])

      @MainActor func record(_ what: String, _ act: () -> Void) async throws -> (frames: [E2EWindowStream.Frame], t0: Double, held: Double) {
        let stream = try await E2EWindowStream.start(w, maxFrames: 240)
        ctx.onCleanup { _ = await stream.stop() }
        try await ctx.waitUntil("\(what): the stream's first frame", timeout: 3) { stream.frameCount > 0 }
        await ctx.sleep(0.2)
        let t0 = ProcessInfo.processInfo.systemUptime
        act()
        let held = ProcessInfo.processInfo.systemUptime - t0
        await ctx.sleep(0.9)
        return (await stream.stop(), t0, held)
      }

      // Settings under the question at rest: its blur against the look it has as a still blurred by Core Image (sigma
      // `blurRadius` pt, as every Mac without Core Animation's filters gets), and Core Animation's filter at a few radii,
      // so its radius can be set to match. Compared pixel by pixel beside the card (the mean and largest gray difference),
      // not by a sharpness score: the Core Image still's 1-level speckle scores as sharpness and outweighs the blur's own.
      // The frost is the sheet layer's first layer.
      @MainActor func settledBlur() async throws {
        let sheetLayer = try ctx.unwrap(prefs.subviews.compactMap { $0 as? SettingsSheetLayer }.first, "the sheet's layer")
        let frost = try ctx.unwrap(sheetLayer.layer?.sublayers?.first, "the frost")
        guard let filters = frost.filters, let contents = frost.contents,
              CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else {
          ctx.log("settled blur: no Core Animation filter on this Mac")
          return
        }
        let still = contents as! CGImage
        let shown = frost.value(forKeyPath: "filters.blur.inputRadius") as? CGFloat ?? 0
        // `shot`: the frame measured is kept too (`settled-blur-<shot>.png`), to compare the radii by eye.
        @MainActor func besideNow(shot: String? = nil, _ change: () -> Void) async throws -> CGImage {
          CATransaction.begin()
          CATransaction.setDisableActions(true)
          change()
          CATransaction.commit()
          let stream = try await E2EWindowStream.start(w, maxFrames: 40)
          ctx.onCleanup { _ = await stream.stop() }
          await ctx.sleep(0.35)
          let frames = await stream.stop()
          let last = try ctx.unwrap(frames.last { $0.contentScale == 1 } ?? frames.last, "a frame of the settled blur")
          if let shot, let png = E2ECapture.pngData(last.image) {
            ctx.attach(png, name: "settled-blur-\(shot).png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
          }
          return try ctx.unwrap(E2EScreenSampler.crop(last.image, part: beside, of: shotRect), "beside the card")
        }
        let sigma = Double(SettingsSheetMetrics.blurRadius * w.backingScaleFactor)
        let extent = CGRect(x: 0, y: 0, width: still.width, height: still.height)
        let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let ci = CIContext(options: [.workingColorSpace: srgb, .outputColorSpace: srgb])
        let blurred = ci.createCGImage(CIImage(cgImage: still).applyingGaussianBlur(sigma: sigma).cropped(to: extent), from: extent)
        let reference = try await besideNow(shot: "core-image") { frost.filters = nil; frost.contents = blurred }
        var line = String(format: "settled blur against Core Image's, mean/largest gray difference: shipped (%.2f pt) ", shown)
        var shipped: (mean: Double, largest: Int)?
        for radius in [shown, 4, 4.5, 6, 7] as [CGFloat] {
          let live = try await besideNow(shot: String(format: "%.1fpt", radius)) {
            frost.contents = still
            frost.filters = filters
            frost.setValue(radius, forKeyPath: "filters.blur.inputRadius")
          }
          let off = try ctx.unwrap(Self.difference(live, reference), "the frames compared")
          if shipped == nil { shipped = off }
          line += String(format: " %.1f pt %.2f/%d;", radius, off.mean, off.largest)
        }
        _ = try await besideNow { frost.setValue(shown, forKeyPath: "filters.blur.inputRadius") }
        ctx.log(line)
        let off = try ctx.unwrap(shipped, "the shipped radius compared")
        ctx.metric("settings_sheet.settled_off_core_image.mean", off.mean, unit: "levels")
        ctx.metric("settings_sheet.settled_off_core_image.largest", Double(off.largest), unit: "levels")
        // The same radius is within half a level on average and a few at most; 4.5 pt is two levels off and over 20.
        ctx.expect(off.mean <= 1 && off.largest <= 8,
                   String(format: "the settled blur looks as Core Image's (%.2f levels off on average, at most %d)", off.mean, off.largest))
      }

      // Twice: the first open in the launch (the blur filter's first use) and a second one.
      for (what, act) in [("open", { prefs.ask("e2e.sheetMotion", operation) }),
                          ("close", { env.modals.clickOut(keyboardShortcut: true) }),
                          ("open2", { prefs.ask("e2e.sheetMotion", operation) }),
                          ("close2", { env.modals.clickOut(keyboardShortcut: true) })] as [(String, () -> Void)] {
        let (frames, t0, held) = try await record(what, act)
        let kept = frames.filter { $0.contentScale == 1 }
        let shots: [(ms: Double, sharp: Double, middle: CGImage)] = kept.compactMap { f in
          guard let b = E2EScreenSampler.crop(f.image, part: beside, of: shotRect),
                let m = E2EScreenSampler.crop(f.image, part: middle, of: shotRect) else { return nil }
          return ((f.time - t0) * 1000, Self.sharpness(b), m)
        }
        let still = shots.last { $0.ms < 0 }?.middle
        let rows: [SheetSample] = shots.map { r in
          SheetSample(ms: r.ms, sharp: r.sharp, card: still.flatMap { Self.difference(r.middle, $0)?.mean } ?? 0)
        }
        let before = rows.last { $0.ms < 0 }
        let first = rows.first { r in
          guard let before else { return false }
          return r.ms >= 0 && (abs(r.sharp - before.sharp) > 0.05 * max(before.sharp, 1) || abs(r.card - before.card) > 2)
        }
        let series = rows.map { String(format: "%8.1f ms  sharp %7.3f  card %6.1f", $0.ms, $0.sharp, $0.card) }.joined(separator: "\n")
        ctx.attach(Data("\(what): held \(String(format: "%.1f", held * 1000)) ms\n\(series)\n".utf8), name: "\(what)-series.txt",
                   allowedWhenPrivate: true)
        // Every frame as a picture only when asked (`DEW_E2E_SHEET_FRAMES=1` in the app's environment): for a recording.
        var n = ProcessInfo.processInfo.environment["DEW_E2E_SHEET_FRAMES"] == "1" ? 0 : 45
        for f in kept where (f.time - t0) >= -0.03 && (f.time - t0) < 0.6 {
          guard n < 45, let png = E2ECapture.pngData(f.image) else { continue }
          n += 1
          ctx.attach(png, name: String(format: "%@-%02d-%06.1fms.png", what, n, (f.time - t0) * 1000))
        }
        ctx.log(String(format: "%@: main thread held %.1f ms; first changed frame at %@; %d frames", what, held * 1000,
                       first.map { String(format: "%.1f ms", $0.ms) } ?? "none", rows.count))
        // How far the card had come, and how far Settings' blur, in each frame after the change (0 before, 1 at the end
        // state): a card at full strength over a sharp Settings shows as card far ahead of blur. And how far
        // Settings' sharpness passed its end value (a step as the views came back after a close).
        if let before, let end = rows.last {
          // The card's progress is held to 0...1: over a small change a level or two of overshoot on the way would
          // otherwise read as the card far ahead of the blur.
          let progress = rows.filter { $0.ms >= 0 }.map { r -> (ms: Double, card: Double, blur: Double) in
            let card = abs(end.card - before.card) < 0.5 ? 1
              : min(max((r.card - before.card) / (end.card - before.card), 0), 1)
            let blur = abs(end.sharp - before.sharp) < 0.01 ? 1 : (r.sharp - before.sharp) / (end.sharp - before.sharp)
            return (r.ms, card, blur)
          }
          let lead = progress.map { $0.card - $0.blur }.max() ?? 0
          let past = (rows.filter { $0.ms >= 0 }.map(\.sharp).max() ?? end.sharp) - max(end.sharp, before.sharp)
          let range = abs(end.sharp - before.sharp)
          ctx.log(String(format: "%@: the card ahead of the blur by at most %.2f; sharpness past its ends by %.3f (of %.3f)", what,
                         lead, past, range))
          ctx.attach(Data(progress.map { String(format: "%8.1f ms  card %5.2f  blur %5.2f", $0.ms, $0.card, $0.blur) }
            .joined(separator: "\n").utf8), name: "\(what)-progress.txt", allowedWhenPrivate: true)
          ctx.metric("settings_sheet.\(what).card_lead", lead, unit: "fraction")
          ctx.metric("settings_sheet.\(what).sharp_past_end", past, unit: "levels")
          try ctx.require(range > 1, "\(what): Settings sharp at one end, blurred at the other", String(format: "%.3f", range))
          // Before: the card came in at full strength over sharp Settings (1.0). A close's card fades as the blur eases,
          // which comes back to sharp only at its end, so only an open's lead counts.
          // Under 8 levels of change from end to end, a level or two of noise or overshoot is a quarter of it or more:
          // too little to tell how far the card had come, so that fails rather than passing unjudged.
          let cardRange = abs(end.card - before.card)
          if what.hasPrefix("open") {
            try ctx.require(cardRange >= 8, "\(what): the card's sample changes enough to judge its lead",
                            String(format: "%.1f levels", cardRange))
            try ctx.require(lead <= 0.3, "\(what): the card comes in with the blur", String(format: "ahead by %.2f", lead))
          }
          // Before: 13 % (a still's words, heavier than Settings' own, sharp for a frame before the views came back).
          try ctx.require(past <= 0.05 * range, "\(what): Settings never sharper than at its ends",
                          String(format: "%.3f past, of %.3f", past, range))
        }
        ctx.metric("settings_sheet.\(what).held", held * 1000)
        // Before: 65 ms on a later open (150–230 ms on the first in a launch), the still drawn and blurred first.
        if what == "open2" {
          try ctx.require(held <= 0.06, "open2: the main thread held 60 ms at most", String(format: "%.1f ms", held * 1000))
        }
        if let first { ctx.metric("settings_sheet.\(what).first_frame", first.ms) }
        if what.hasPrefix("open") {
          try await ctx.waitUntil("the question is up", timeout: 2) { PreferencesView.sheets(for: env)?.shownSheet != nil }
        }
        if what == "open2" { try await settledBlur() }
      }

      // The still alone, five times (`SettingsSheetLayer.still`, as the sheet opens).
      var stills: [Double] = []
      for _ in 0..<5 {
        let t = ProcessInfo.processInfo.systemUptime
        _ = SettingsSheetLayer.still(of: prefs, hiding: [], scale: w.backingScaleFactor)
        stills.append((ProcessInfo.processInfo.systemUptime - t) * 1000)
        await ctx.sleep(0.1)
      }
      ctx.log("still ms: \(stills.map { String(format: "%.1f", $0) })")
      ctx.metric("settings_sheet.still", samples: stills)

      // Stills for people (a shots run): Settings under the question at rest, light then dark, the question opened in
      // each (the frost is a still of Settings as it opened).
      if E2EShots.enabled {
        let saved = app.preferences.colorScheme
        defer { app.colorScheme = saved }
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.colorScheme = scheme
          await ctx.sleep(1.2)
          prefs.ask("e2e.sheetMotion", operation)
          try await ctx.waitUntil("the question is up", timeout: 2) { PreferencesView.sheets(for: env)?.shownSheet != nil }
          await ctx.sleep(1)
          ctx.capture(w, "settled-sheet-\(scheme.rawValue)")
          env.modals.clickOut(keyboardShortcut: true)
          try await ctx.waitUntil("the question is gone", timeout: 2) { PreferencesView.sheets(for: env)?.shownSheet == nil }
          await ctx.sleep(0.5)
        }
      }
    }

    // A quick second Esc or Return while a question over Settings goes: the question is out of the window as its close
    // starts, so its buttons answer once (a second Return deleting twice) and the second Esc is Settings' own.
    s.test("settings sheet motion: a second Esc or Return while a question closes doesn't press its button again",
           requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
      ctx.onCleanup { env.modals.dismiss() }
      env.modals.present(.accountPreferences(.profiles))
      try await ctx.waitUntil("Settings on Profiles", timeout: 5) {
        PreferencesView.sheets(for: env).map { $0.bounds.width > 100 } ?? false
      }
      var prefs = try ctx.unwrap(PreferencesView.sheets(for: env), "Settings")
      for (key, what) in [(E2EInput.Key.escape, "Esc"), (.returnKey, "Return")] {
        var (deletes, cancels) = (0, 0)
        let operation = SensitiveOperation(title: "Delete “Sample”?", message: "Its pages, history and website data are deleted.",
                                           icon: .symbol("trash.fill"),
                                           buttons: [ModalButton(title: "Delete", style: .mainAction, action: { deletes += 1 }),
                                                     ModalButton(title: "Cancel", style: .cancelAction, action: { cancels += 1 })])
        prefs.ask("e2e.sheetKeys", operation)
        try await ctx.waitUntil("\(what): the question is up", timeout: 2) { E2EViewFrames.frame("modal.button.Cancel", in: w) != nil }
        await ctx.sleep(0.4)
        E2EInput.pressNow(key, in: w)
        await ctx.sleep(0.05)
        E2EInput.pressNow(key, in: w)
        await ctx.sleep(0.4)
        try ctx.require(prefs.shownSheet == nil, "\(what): the question closed")
        ctx.expect((deletes, cancels) == (key == .escape ? (0, 1) : (1, 0)),
                   "\(what) twice, 50 ms apart: its button pressed once", "Delete \(deletes), Cancel \(cancels)")
        // The second Esc is Settings' own: it closes Settings (the question's Cancel kept it, pressed again).
        if key == .escape {
          try ctx.require(env.modals.modal == nil, "Esc: the second Esc closed Settings", "\(String(describing: env.modals.modal))")
        }
        // Settings back for the next one.
        if env.modals.modal != .accountPreferences(.profiles) {
          env.modals.present(.accountPreferences(.profiles))
          try await ctx.waitUntil("\(what): Settings again", timeout: 5) {
            PreferencesView.sheets(for: env).map { $0.bounds.width > 100 } ?? false
          }
          prefs = try ctx.unwrap(PreferencesView.sheets(for: env), "\(what): Settings again")
        }
      }
    }
  }

  /// How far `image` is from `reference` (the same size), in gray levels: the mean and the largest difference.
  static func difference(_ image: CGImage, _ reference: CGImage) -> (mean: Double, largest: Int)? {
    guard image.width == reference.width, image.height == reference.height, let a = gray(image), let b = gray(reference),
          !a.isEmpty else { return nil }
    var (sum, largest) = (0, 0)
    for i in a.indices {
      let d = abs(Int(a[i]) - Int(b[i]))
      sum += d
      largest = max(largest, d)
    }
    return (Double(sum) / Double(a.count), largest)
  }

  private static func gray(_ image: CGImage) -> [UInt8]? {
    let (wd, ht) = (image.width, image.height)
    guard wd > 0, ht > 0, let context = CGContext(data: nil, width: wd, height: ht, bitsPerComponent: 8, bytesPerRow: wd,
                                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
    else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: wd, height: ht))
    guard let base = context.data else { return nil }
    return Array(UnsafeBufferPointer(start: base.bindMemory(to: UInt8.self, capacity: wd * ht), count: wd * ht))
  }

  /// Mean absolute difference between horizontal neighbors, gray 0–255: high for sharp text, low once blurred.
  static func sharpness(_ image: CGImage) -> Double {
    let (wd, ht) = (image.width, image.height)
    guard wd > 1, ht > 0, let context = CGContext(data: nil, width: wd, height: ht, bitsPerComponent: 8, bytesPerRow: wd,
                                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
          let base = { context.draw(image, in: CGRect(x: 0, y: 0, width: wd, height: ht)); return context.data }()
    else { return 0 }
    let px = base.bindMemory(to: UInt8.self, capacity: wd * ht)
    var sum = 0
    for y in 0..<ht {
      let row = px + y * wd
      for x in 1..<wd { sum += abs(Int(row[x]) - Int(row[x - 1])) }
    }
    return Double(sum) / Double((wd - 1) * ht)
  }
}

/// `card`: how far the card's middle is from the frame before the open, in gray levels (`difference`'s mean).
private struct SheetSample { let ms: Double; let sharp: Double; let card: Double }
