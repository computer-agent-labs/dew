import AppKit
import DewCore
import ImageIO
import UniformTypeIdentifiers

/// The first-launch intro under other apps' prompts (explicit only: `--e2e=intro`; it takes the whole screen and slides
/// the other windows aside, so a test Mac runs it exclusive). Automation's switches turn the intro off, so this app
/// only drives: each test opens a second copy of itself as a brand-new person's first launch (an empty profile of its
/// own, signed out, through LaunchServices, `--intro` as a dev copy needs) and watches it from outside
/// (`SignInIntroWatch`: `--intro-watch`), while real macOS prompts come up from other processes at set moments of the
/// intro's clock, or are up before the copy is opened:
/// - a system alert (CFUserNotification: UserNotificationCenter's window, as a permission ask is),
/// - a password prompt (SecurityAgent's, raised by `osascript … with administrator privileges`),
/// - an AppleScript dialog (osascript's own window).
/// Nothing is ever pressed: each prompt is taken away by ending what asked for it, and each has its own time limit in
/// case this app dies first.
///
/// What every launch must show, whatever else pops up meanwhile:
/// - the intro starts (it doesn't wait for a prompt) and plays to its end;
/// - the mark isn't on the glass before the ring (3.8 s) and is there once the ring has passed;
/// - while it plays, every prompt is behind the intro's glass; once it's done, in front of the card;
/// - the card is back at its usual level at the end, with nothing of the intro left on screen.
/// A swipe to another Space ends the intro (as it always did) and leaves nothing of it on the Space arrived at.
final class IntroLaunchSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("intro", explicitOnly: true) { s in
      s.summary = "First-launch intro in a second copy of the app (a new person's launch), with real macOS prompts from other processes before and during it, and a Space swipe"
      IntroLaunch.add(s)
    }]
  }
}

@MainActor
enum IntroLaunch {
  enum Kind: String {
    case alert, password, dialog

    /// Whose window it is.
    var owner: String {
      switch self {
      case .alert: return "UserNotificationCenter"
      case .password: return "SecurityAgent"
      case .dialog: return "osascript"
      }
    }
  }

  struct Step {
    var kind: Kind
    /// Seconds on the intro's clock; nil: up before the copy is opened.
    var at: Double?
    /// When it's taken away again (the intro's clock); nil: it stays to the end.
    var until: Double?

    init(_ kind: Kind, at: Double? = nil, until: Double? = nil) {
      self.kind = kind
      self.at = at
      self.until = until
    }
  }

  static func add(_ s: E2ESuite) {
    func launch(_ name: String, _ steps: [Step], film: Bool = false) {
      s.test(name, timeout: 150) { ctx in try await run(ctx, steps, film: film) }
    }
    launch("no prompt: the intro plays to its end", [], film: true)
    launch("a system alert up before it starts", [Step(.alert)], film: true)
    launch("a password prompt up before it starts", [Step(.password)], film: true)
    launch("a dialog up before it starts and gone at 4 s", [Step(.dialog, until: 4)])
    launch("a system alert at 1 s in the dark", [Step(.alert, at: 1)])
    launch("a password prompt at 3.5 s just before the ring", [Step(.password, at: 3.5)], film: true)
    launch("a dialog at 5 s and an alert at 6.5 s while the name writes", [Step(.dialog, at: 5), Step(.alert, at: 6.5)])
    launch("a password prompt at 8.2 s while the welcome waits", [Step(.password, at: 8.2)])
    launch("a system alert at 11 s while the card builds", [Step(.alert, at: 11)])
    launch("all three: an alert before then a dialog at 2 s and a password prompt at 6 s",
           [Step(.alert), Step(.dialog, at: 2), Step(.password, at: 6)], film: true)
    launch("alerts coming and going at 1 3 5 and 7 s",
           [Step(.alert, at: 1, until: 2.5), Step(.alert, at: 3, until: 4.5), Step(.alert, at: 5, until: 6.5),
            Step(.alert, at: 7, until: 8.5)], film: true)
    launch("again: a password prompt up before it starts", [Step(.password)])
    launch("again: a password prompt at 3.5 s just before the ring", [Step(.password, at: 3.5)])
    // Around the ring's start (3.8 s), where a prompt taking the focus once left the mark out (1 launch of 28).
    for n in 1...6 { launch("ring \(n): a password prompt at 3.5 s", [Step(.password, at: 3.5)]) }
    launch("ring 7: a password prompt at 3.0 s", [Step(.password, at: 3.0)])
    launch("ring 8: a password prompt at 3.7 s", [Step(.password, at: 3.7)])
    launch("ring 9: a system alert at 3.5 s", [Step(.alert, at: 3.5)])
    s.test("a swipe to another Space at 2.5 s ends it and leaves nothing behind", timeout: 150) { ctx in
      try await run(ctx, [], swipeAt: 2.5)
    }
  }

  // MARK: Windows on screen

  struct Window {
    var number: Int
    var pid: pid_t
    var owner: String
    var layer: Int
    var bounds: CGRect
  }

  /// Every window on screen, front to back (owner names and layers need no screen-recording permission).
  static func windows() -> [Window] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
    return list.compactMap { info in
      guard let number = info[kCGWindowNumber as String] as? Int, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
            (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
            let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
      else { return nil }
      return Window(number: number, pid: pid, owner: info[kCGWindowOwnerName as String] as? String ?? "",
                    layer: info[kCGWindowLayer as String] as? Int ?? 0, bounds: bounds)
    }
  }

  // MARK: Prompts

  /// A prompt this test put on screen, and how it's taken away (never by a press).
  final class Raised {
    let kind: Kind
    var window: Int?
    var process: Process?
    var watchdog: Process?
    var note: CFUserNotification?
    var until: Double?
    var ended = false

    init(_ kind: Kind) { self.kind = kind }

    func end() {
      guard !ended else { return }
      ended = true
      if let note { CFUserNotificationCancel(note) }
      if let process, process.isRunning { process.terminate() }
      if let watchdog, watchdog.isRunning { watchdog.terminate() }
    }
  }

  /// Puts a prompt of `kind` on screen and waits for its window; nil if none came (it's taken away again).
  static func raise(_ kind: Kind, _ ctx: E2EContext) async -> Raised? {
    let raised = Raised(kind)
    let before = Set(windows().filter { $0.owner == kind.owner }.map(\.number))
    switch kind {
    case .alert:
      var error: Int32 = 0
      let text: [CFString: Any] = [kCFUserNotificationAlertHeaderKey: "Dew intro test",
                                   kCFUserNotificationAlertMessageKey: "A test alert. It goes away by itself.",
                                   kCFUserNotificationDefaultButtonTitleKey: "OK"]
      // Gone by itself after 40 s, whatever happens to this app.
      raised.note = CFUserNotificationCreate(nil, 40, kCFUserNotificationNoteAlertLevel, &error, text as CFDictionary)
    case .password, .dialog:
      let script = kind == .password ? "do shell script \"true\" with administrator privileges"
        : "display dialog \"Dew intro test dialog. It goes away by itself.\" giving up after 40"
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
      process.arguments = ["-e", script]
      process.standardOutput = FileHandle.nullDevice
      process.standardError = FileHandle.nullDevice
      do { try process.run() } catch {
        ctx.log("\(kind.rawValue): osascript didn't start: \(error)")
        return nil
      }
      raised.process = process
      // The password prompt has no time limit of its own: this ends what asked for it after 45 s, should this app die.
      let watchdog = Process()
      watchdog.executableURL = URL(fileURLWithPath: "/bin/sh")
      watchdog.arguments = ["-c", "sleep 45; kill \(process.processIdentifier) 2>/dev/null"]
      try? watchdog.run()
      raised.watchdog = watchdog
    }
    let came = await ctx.poll(timeout: 8, interval: 0.1) {
      raised.window = windows().first { $0.owner == kind.owner && !before.contains($0.number) }?.number
      return raised.window != nil
    }
    guard came else {
      raised.end()
      return nil
    }
    let window = windows().first { $0.number == raised.window }
    ctx.log("\(kind.rawValue) prompt up: window \(raised.window ?? 0) of \(kind.owner), layer \(window?.layer ?? -1), \(window?.bounds ?? .zero)")
    return raised
  }

  // MARK: One launch

  /// This app's own main window (the Space it's on is the Space the tests start on).
  private static var ownWindow: NSWindow? {
    NSApp.windows.first { $0.isVisible && $0.level == .normal && $0.frame.width > 300 }
  }

  private static func json(_ url: URL) -> [String: Any]? {
    (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
  }

  /// ⌃→ or ⌃←: Mission Control's move to the next or the previous Space.
  private static func swipe(right: Bool) {
    let control: CGKeyCode = 59
    CGEvent(keyboardEventSource: nil, virtualKey: control, keyDown: true)?.post(tap: .cghidEventTap)
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: right ? 124 : 123, keyDown: down)
      event?.flags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
      event?.post(tap: .cghidEventTap)
    }
    // Let go, with no modifier left on the event.
    let up = CGEvent(keyboardEventSource: nil, virtualKey: control, keyDown: false)
    up?.flags = []
    up?.post(tap: .cghidEventTap)
  }

  /// The share of light pixels (every channel over `floor`) in a picture of the card's middle, the card alone
  /// (see-through counts as none): 0 with nothing there, about a quarter with the mark's tile. The tile is near white
  /// (about 242 of 255) and a little dimmer (about 225) while a password prompt has the focus and Dew's window draws as
  /// inactive (seen in 5 of 74 launches): 200 takes both for the mark, 232 only the full brightness.
  static func whiteShare(_ url: URL, floor: UInt8 = 200) -> Double? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width > 0, image.height > 0 else { return nil }
    let width = image.width, height = image.height
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
      guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { return nil }
    var white = 0
    for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i] > floor && pixels[i + 1] > floor && pixels[i + 2] > floor && pixels[i + 3] > 200 {
      white += 1
    }
    return Double(white) / Double(width * height)
  }

  /// The watch pictures at `clocks` (hundredths of a second) side by side in rows of five, as a JPEG.
  private static func sheet(_ directory: URL, _ names: [String]) -> Data? {
    let images = names.compactMap { name -> CGImage? in
      guard let source = CGImageSourceCreateWithURL(directory.appendingPathComponent(name) as CFURL, nil) else { return nil }
      return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
    guard let first = images.first else { return nil }
    let width = 520, height = Int(520 * CGFloat(first.height) / CGFloat(first.width)), columns = 5
    let rows = (images.count + columns - 1) / columns
    guard let context = CGContext(data: nil, width: width * columns, height: height * rows, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    for (n, image) in images.enumerated() {
      context.draw(image, in: CGRect(x: (n % columns) * width, y: (rows - 1 - n / columns) * height, width: width, height: height))
    }
    let data = NSMutableData()
    guard let whole = context.makeImage(),
          let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(destination, whole, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
    CGImageDestinationFinalize(destination)
    return data as Data
  }

  /// One first launch of a second copy, with `steps`' prompts, and (if `swipeAt`) a swipe to the next Space then.
  static func run(_ ctx: E2EContext, _ steps: [Step], swipeAt: Double? = nil, film: Bool = false) async throws {
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { try ctx.skip("Reduce Motion is on: the card fades in, no intro") }
    let me = ProcessInfo.processInfo.processIdentifier
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dew-intro-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let watch = root.appendingPathComponent("watch", isDirectory: true)
    try FileManager.default.createDirectory(at: watch, withIntermediateDirectories: true)
    var raised: [Raised] = []
    var child: pid_t?
    let launchedAt = Date()
    var swipedAway = false
    ctx.onCleanup {
      raised.forEach { $0.end() }
      // The copy this test opened: by its id once it said it, else by its bundle and launch time.
      let copies = NSWorkspace.shared.runningApplications.filter { app in
        guard app.processIdentifier != me else { return false }
        if let child { return app.processIdentifier == child }
        return app.bundleURL == Bundle.main.bundleURL && (app.launchDate ?? .distantPast) >= launchedAt
      }
      for copy in copies { copy.terminate() }
      _ = await ctx.poll(timeout: 6, interval: 0.2) { copies.allSatisfy(\.isTerminated) }
      for copy in copies where !copy.isTerminated { copy.forceTerminate() }
      if swipedAway, ownWindow?.isOnActiveSpace == false {
        swipe(right: false)
        await ctx.sleep(1.5)
        ctx.log("cleanup: swiped back; this app's window on the Space in front: \(ownWindow?.isOnActiveSpace ?? false)")
      }
      await e2eCloseLeftoverMissionControl(ctx)
      try? FileManager.default.removeItem(at: root)
    }

    // Prompts that are up before the copy is opened.
    for step in steps where step.at == nil {
      guard let prompt = await raise(step.kind, ctx) else { try ctx.fail("no \(step.kind.rawValue) prompt came up before the launch") }
      prompt.until = step.until
      raised.append(prompt)
    }

    // A new person's launch: through LaunchServices, an empty profile with its own settings, signed out (nothing answers
    // at the backend's address), `--intro` as a dev copy needs.
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-n", Bundle.main.bundleURL.path, "--args", "-ApplePersistenceIgnoreState", "YES", "--use-mock-keychain",
                      "--passwords-test-store", "--user-data-dir=\(root.appendingPathComponent("profile").path)", "--settings-in-profile",
                      "--dew-api=http://127.0.0.1:9/mock-api", "--dew-files=http://127.0.0.1:9/mock-files",
                      "--component-updater=disable-background-downloads", "--intro", "--intro-watch=\(watch.path)",
                      "--intro-watch-press=9"]
    try open.run()
    open.waitUntilExit()
    let started = await ctx.poll(timeout: 40, interval: 0.1) { FileManager.default.fileExists(atPath: watch.appendingPathComponent("started.json").path) }
    guard started, let start = json(watch.appendingPathComponent("started.json")), let pid = start["pid"] as? Int,
          let card = start["card"] as? Int, let startedAt = start["at"] as? Double else {
      try ctx.fail("the intro never started (no first frame within 40 s of opening the copy)")
    }
    child = pid_t(pid)
    ctx.log(String(format: "the intro's first frame %.2f s after the copy was opened; copy pid %d, card window %d",
                   startedAt - launchedAt.timeIntervalSince1970, pid, card))
    ctx.metric("intro.firstFrameAfterOpen", (startedAt - launchedAt.timeIntervalSince1970) * 1000)

    var pending = steps.filter { $0.at != nil }.sorted { ($0.at ?? 0) < ($1.at ?? 0) }
    var behindGlass = 0, overGlass = 0, samples = 0, front = 0
    var firstOver: String?
    var cardWidth: CGFloat = 0
    var doneAt: Double?
    var swipeChecked = false, swipedBack = false, swipeIgnored = false
    var swipeTime: Double?
    var lines: [String] = []
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline {
      let clock = Date().timeIntervalSince1970 - startedAt
      // Prompts due now, and those whose time is up.
      while let next = pending.first, let at = next.at, clock >= at {
        pending.removeFirst()
        if let prompt = await raise(next.kind, ctx) {
          prompt.until = next.until
          raised.append(prompt)
        } else {
          ctx.expect(false, "a \(next.kind.rawValue) prompt comes up at \(at) s")
        }
      }
      for prompt in raised where !prompt.ended {
        if let until = prompt.until, clock >= until {
          prompt.end()
          ctx.log(String(format: "%.2f", clock) + " s: the \(prompt.kind.rawValue) prompt is taken away")
        }
      }
      if let swipeAt, swipeTime == nil, clock >= swipeAt {
        swipe(right: true)
        swipeTime = clock
        ctx.log(String(format: "%.2f s: swiped to the next Space", clock))
      }

      // Where everything is, front to back.
      let all = windows()
      let glass = all.firstIndex { $0.pid == pid_t(pid) && $0.layer > 1000 && $0.number != card && $0.bounds.width >= (NSScreen.main?.frame.width ?? 0) - 2 }
      let cardIndex = all.firstIndex { $0.number == card }
      if let cardIndex { cardWidth = all[cardIndex].bounds.width }
      samples += 1
      if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid_t(pid) { front += 1 }
      var line = String(format: "%.2f", clock) + " glass=\(glass.map { "\($0)" } ?? "-") card=\(cardIndex.map { "\($0)" } ?? "-")"
        + "(layer \(cardIndex.map { all[$0].layer } ?? -1)) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")"
      for prompt in raised where !prompt.ended {
        guard let index = all.firstIndex(where: { $0.number == prompt.window }) else { continue }
        line += " \(prompt.kind.rawValue)=\(index)(layer \(all[index].layer))"
        // While it plays: behind the glass, or, once the glass has cleared, behind the card (still raised until the end).
        let cardRaised = cardIndex.map { all[$0].layer > 1000 } ?? false
        guard doneAt == nil, let cover = glass ?? (cardRaised ? cardIndex : nil) else { continue }
        if index > cover { behindGlass += 1 } else {
          overGlass += 1
          if firstOver == nil {
            firstOver = "\(prompt.kind.rawValue) at " + String(format: "%.2f", clock) + " s: window \(index) of \(all.count), the intro's \(cover)"
          }
        }
      }
      lines.append(line)

      if let swipeTime, !swipeChecked, clock >= swipeTime + 1.5 {
        swipeChecked = true
        if ownWindow?.isOnActiveSpace == false {
          swipedAway = true
          let left = all.filter { $0.pid == pid_t(pid) }
          ctx.expect(left.isEmpty, "nothing of the intro is on the Space arrived at",
                     left.map { "\($0.owner) layer \($0.layer) \($0.bounds)" }.joined(separator: "; "))
        } else {
          swipeIgnored = true
          ctx.log("the swipe changed no Space (one Space, or the shortcut is off): the intro plays on")
        }
      }
      if doneAt == nil, FileManager.default.fileExists(atPath: watch.appendingPathComponent("done.json").path) {
        doneAt = clock
        ctx.log(String(format: "%.2f s: the intro has ended", clock))
      }
      if swipedAway, !swipedBack, doneAt != nil {
        swipedBack = true
        swipe(right: false)
        ctx.log(String(format: "%.2f s: swiped back", clock))
      }
      // Until the card has been at rest for a while (`rest.json`, 3 s after the end), and a second more.
      if let rest = json(watch.appendingPathComponent("rest.json")), let at = rest["at"] as? Double,
         Date().timeIntervalSince1970 >= at + 0.8 { break }
      await ctx.sleep(0.1)
    }
    ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "windows.txt")

    // It started without waiting and played to its end (a swipe that changed the Space cuts it short instead).
    let done = json(watch.appendingPathComponent("done.json"))
    let rest = json(watch.appendingPathComponent("rest.json"))
    guard let done, let rest else { try ctx.fail("the intro didn't end within 60 s of its first frame") }
    let playedThrough = done["playedThrough"] as? Bool ?? false
    let frames = done["frames"] as? Int ?? 0
    ctx.log("ended at \(doneAt.map { String(format: "%.2f", $0) } ?? "?") s: played through \(playedThrough), \(frames) frames; at rest: \(rest); the card in the window list: \(windows().first { $0.number == card }.map { "layer \($0.layer) \($0.bounds)" } ?? "not on screen")")
    ctx.metric("intro.frames", Double(frames), unit: "frames")
    if swipedAway {
      ctx.expect(!playedThrough, "a swipe to another Space ends the intro (not counted as played)")
      ctx.expect((doneAt ?? 99) < (swipeTime ?? 0) + 3, "it ends within 3 s of the swipe", "ended at \(doneAt ?? -1) s")
      ctx.expect(ownWindow?.isOnActiveSpace == true, "back on the first Space after swiping back")
    } else {
      ctx.expect(playedThrough, "the intro plays to its end")
      ctx.expect(frames > 300, "it drew its frames", "\(frames) frames")
    }
    ctx.expect(rest["level"] as? Int == NSWindow.Level.normal.rawValue, "the card is back at its usual level", "\(rest["level"] ?? "?")")
    ctx.expect(rest["visible"] as? Bool == true, "the card is showing at the end")

    // The mark: not before the ring, there after it.
    let pictures = ((try? FileManager.default.contentsOfDirectory(atPath: watch.path)) ?? []).filter { $0.hasPrefix("m") && $0.hasSuffix(".png") }.sorted()
    var early: [Double] = [], shown: [Double] = [], bright: [Double] = []
    for name in pictures {
      guard let hundredths = Int(name.dropFirst().dropLast(4)), let white = whiteShare(watch.appendingPathComponent(name)) else { continue }
      if hundredths <= 350 { early.append(white) }
      if hundredths >= 475, hundredths <= 575 {
        shown.append(white)
        bright.append(whiteShare(watch.appendingPathComponent(name), floor: 232) ?? 0)
      }
    }
    // The mark at full brightness whoever has the keyboard: the inactive window's dim stays off while the intro plays
    // (`AppState.showsInactiveDim`; under it the share is 0, as in 2 of 10 launches under a password prompt before).
    ctx.metric("intro.markAtFullBrightness", bright.min() ?? 0, unit: "share")
    if !swipedAway {
      ctx.expect((bright.min() ?? 0) > 0.04, "the mark is at full brightness after the ring, whoever has the keyboard", "full-brightness share \(bright.min() ?? 0)")
    }
    ctx.log("the mark's place: white share before the ring \(early.map { String(format: "%.3f", $0) }), after it \(shown.map { String(format: "%.3f", $0) }); \(pictures.count) pictures")
    ctx.expect(!early.isEmpty, "pictures of the first 3.5 s were taken", "\(pictures.count) pictures, card width \(cardWidth)")
    ctx.expect(early.allSatisfy { $0 < 0.01 }, "the mark isn't on the glass before the ring", "white share \(early.max() ?? 0)")
    if !swipedAway {
      ctx.expect(!shown.isEmpty && shown.allSatisfy { $0 > 0.12 }, "the mark is there once the ring has passed", "white share \(shown.min() ?? 0)")
    }
    // Pictures: the card through the intro, the whole screen at the same moments, and the card around the ring.
    func attachSheet(_ name: String, _ wanted: [String]) {
      if let data = sheet(watch, wanted.filter { FileManager.default.fileExists(atPath: watch.appendingPathComponent($0).path) }) {
        ctx.attach(data, name: name)
      }
    }
    let moments = ["0050", "0200", "0350", "0400", "0450", "0650", "0850", "1050", "1150"]
    attachSheet("screen.jpg", moments.map { "s\($0).jpg" } + ["srest.jpg"])
    attachSheet("ring.jpg", stride(from: 375, through: 600, by: 25).map { String(format: "s%04d.jpg", $0) })
    // The screen as it showed, whole: three moments of every launch, and every picture of the launches kept as films.
    let screens = ((try? FileManager.default.contentsOfDirectory(atPath: watch.path)) ?? []).filter { $0.hasPrefix("s") && $0.hasSuffix(".jpg") }.sorted()
    for name in screens where film || ["s0450.jpg", "s0850.jpg", "srest.jpg"].contains(name) {
      if let data = try? Data(contentsOf: watch.appendingPathComponent(name)) { ctx.attach(data, name: name) }
    }

    // Prompts: behind the glass while it played, in front of the card once it's done.
    ctx.log("prompts behind the intro in \(behindGlass) looks, over it in \(overGlass); this copy in front in \(front) of \(samples) looks")
    if !raised.isEmpty, !swipedAway {
      // Recorded, not judged: macOS lists its own alerts and password prompts in front of every app window, whatever
      // their level (seen on macOS 27); `screen.jpg` shows what that looks like.
      ctx.metric("intro.promptLooksBehind", Double(behindGlass), unit: "looks")
      ctx.metric("intro.promptLooksOver", Double(overGlass), unit: "looks")
      if let firstOver { ctx.log("a prompt listed in front of the intro: \(firstOver)") }
      let all = windows()
      let cardIndex = all.firstIndex { $0.number == card }
      for prompt in raised where !prompt.ended {
        let index = all.firstIndex { $0.number == prompt.window }
        ctx.expect(index != nil && cardIndex != nil && index! < cardIndex!, "the \(prompt.kind.rawValue) prompt is in front of the card once the intro is done",
                   "prompt \(index.map(String.init) ?? "gone"), card \(cardIndex.map(String.init) ?? "gone")")
      }
    }
    ctx.expect(!windows().contains { $0.pid == pid_t(pid) && $0.layer >= 1000 }, "nothing of the intro is left on screen")
    if !swipedAway {
      // The card is the front window among the apps' own (a prompt of macOS's may be over it), and once every prompt is
      // gone (taken away here; answered, for a person) the copy has the focus.
      let front = windows().first { $0.layer == 0 && $0.bounds.width > 300 && $0.bounds.height > 200 }
      ctx.expect(front?.number == card, "the card is in front of the other apps' windows at the end",
                 front.map { "in front: \($0.owner) \($0.bounds)" })
      raised.forEach { $0.end() }
      let focused = await ctx.poll(timeout: 5, interval: 0.1) { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid_t(pid) }
      // A copy opened under a password prompt never had the focus, and macOS doesn't let it take it afterwards: the app in
      // front before gets it back, the card in front of its windows. Judged only when the prompts came after the launch.
      if steps.contains(where: { $0.at == nil && $0.kind == .password }) {
        ctx.log("the copy has the focus once no prompt is left: \(focused) (opened under a password prompt: not judged)")
      } else {
        ctx.expect(focused, "the copy has the focus once no prompt is left", "in front: pid \(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0), the copy \(pid)")
      }
    }
    if swipeIgnored { try ctx.skip("this Mac has one Space (or the move-a-Space shortcut is off): the swipe did nothing") }
  }
}
