#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import ImageIO
import UniformTypeIdentifiers

/// The first-launch intro under other apps' prompts (explicit only: `--e2e=intro`; it takes the whole screen and slides
/// the other windows aside, so a test Mac runs it exclusive; every test is `.foreground`, as it posts real input and
/// a background run comes back ENV). Automation's switches turn the intro off, so this app
/// only drives: each test opens a second copy of itself as a brand-new person's first launch (an empty profile of its
/// own, signed out, through LaunchServices, `--intro` as a dev copy needs) and watches it from outside
/// (`SignInIntroWatch`: `--intro-watch`), while real macOS prompts come up from other processes at set moments of the
/// intro's clock, or are up before the copy is opened:
/// - a system alert (CFUserNotification: UserNotificationCenter's window, as a permission ask is),
/// - a password prompt (SecurityAgent's, raised by `osascript … with administrator privileges`),
/// - an AppleScript dialog (osascript's own window),
/// - a Keychain box for a read of the copy's own (SecurityAgent's "… wants to use your confidential information stored
///   in …": an item made here that only `security` may read, which the copy reads at that moment from a background
///   thread, `--intro-watch-keychain`, as the engine reads its "Safe Storage" key). It outlives the copy that asked
///   (seen in tests), so it's taken away by ending the SecurityAgent that shows it, by its process id (the test
///   Macs' way: that answers nothing), and only once the box is read, through Accessibility, to name this launch's
///   own item: another app's box is never ended.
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

private struct Seen { var owner: String; var layer: Int; var bounds: CGRect; var first: Double; var last: Double; var ofCopy: Bool }

@MainActor
enum IntroLaunch {
  enum Kind: String {
    case alert, password, dialog, keychain

    /// Whose window it is.
    var owner: String {
      switch self {
      case .alert: return "UserNotificationCenter"
      case .password, .keychain: return "SecurityAgent"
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
      s.test(name, timeout: 150, requires: [.foreground]) { ctx in try await run(ctx, steps, film: film) }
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
    // The intro's last frame is at about 12 s; the card stays raised while the other windows slide back, a second or so.
    launch("a password prompt at 12.05 s as the other windows slide back", [Step(.password, at: 12.05)])
    launch("a system alert at 12.05 s as the other windows slide back", [Step(.alert, at: 12.05)])
    launch("again: a password prompt up before it starts", [Step(.password)])
    launch("again: a password prompt at 3.5 s just before the ring", [Step(.password, at: 3.5)])
    // Around the ring's start (3.8 s), where a prompt taking the focus once left the mark out (1 launch of 28).
    for n in 1...6 { launch("ring \(n): a password prompt at 3.5 s", [Step(.password, at: 3.5)]) }
    launch("ring 7: a password prompt at 3.0 s", [Step(.password, at: 3.0)])
    launch("ring 8: a password prompt at 3.7 s", [Step(.password, at: 3.7)])
    launch("ring 9: a system alert at 3.5 s", [Step(.alert, at: 3.5)])
    // Dew's own Keychain read asking (the box names Dew): as the intro begins, before the ring, while the welcome waits.
    launch("keychain: the copy's own Keychain box at 0.3 s", [Step(.keychain, at: 0.3)], film: true)
    launch("keychain: the copy's own Keychain box at 3.5 s just before the ring", [Step(.keychain, at: 3.5)], film: true)
    launch("keychain: the copy's own Keychain box at 8.2 s while the welcome waits", [Step(.keychain, at: 8.2)], film: true)
    // The box keeps the keyboard under the intro (in front in 142 of 145 looks), so Return can't reach Get
    // started: a real click on it must.
    // Several launches: who has the keyboard at the click differs from one to the next (the box, in about half).
    for n in 1...6 {
      s.test("keychain click \(n): a real click on Get started with the box under the intro", timeout: 150, requires: [.foreground]) { ctx in
        try await run(ctx, [Step(.keychain, at: 0.3)], film: n == 1, clickGetStarted: true)
      }
    }
    // The welcome's keyboard: whoever has it when Get started comes, Dew takes it, so a key presses
    // Get started; once the intro is done a password box that's up has it, to be typed into. Space, not Return: should
    // the box have the keyboard after all, a space lands in its password field and answers nothing.
    func welcome(_ n: Int, _ name: String, _ steps: [Step], _ extra: [String] = []) {
      s.test("welcome \(n): \(name) and Space on Get started", timeout: 150, requires: [.foreground]) { ctx in
        try await run(ctx, steps, film: n == 1 || n == 4, keyGetStarted: true, extra: extra)
      }
    }
    for n in 1...3 { welcome(n, "a Keychain box at 0.3 s", [Step(.keychain, at: 0.3)]) }
    for n in 4...6 { welcome(n, "a Keychain box at 8.2 s", [Step(.keychain, at: 8.2)]) }
    welcome(7, "a password prompt at 8.2 s", [Step(.password, at: 8.2)])
    welcome(8, "no prompt", [])
    welcome(12, "a system alert at 8.2 s", [Step(.alert, at: 8.2)])
    // An alert early in the launch: while the key panel took an alert's keys too and handed them to the card as Dew came
    // forward, the card read as Dew's key window with the alert under the intro having the keys again (4 of 53
    // launches). The panel is for password boxes only now, and keeps the keys while the box is up.
    for n in 13...16 { welcome(n, "a system alert at 1 s", [Step(.alert, at: 1)]) }
    // A box that goes while the intro plays (answered, for a person): the keys are the card's again.
    welcome(17, "a password prompt at 3.5 s gone at 6 s", [Step(.password, at: 3.5, until: 6)])
    for n in 9...10 { welcome(n, "the key panel alone under a Keychain box at 8.2 s", [Step(.keychain, at: 8.2)], ["--intro-keyboard=panel"]) }
    // Now and then macOS refuses every ask of Dew's to be the active app under a box (3 of 24 launches): there
    // the key panel has the keys, as in the launches that leave it alone to.
    welcome(11, "the key panel alone under a Keychain box at 0.3 s", [Step(.keychain, at: 0.3)], ["--intro-keyboard=panel"])
    s.test("a swipe to another Space at 2.5 s ends it and leaves nothing behind", timeout: 150, requires: [.foreground]) { ctx in
      try await run(ctx, [], swipeAt: 2.5)
    }
    s.test("census: the macOS asks a fresh copy raises at its first launch", timeout: 240, requires: [.foreground]) { ctx in try await census(ctx) }
  }

  // MARK: Census

  /// Runs a tool to its end; its output (both streams) and status.
  @discardableResult
  private static func tool(_ path: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
  }

  /// Which of macOS's own asks a published build raises at a new person's first launch, and when. A copy of this app
  /// under bundle ids never used before, the app's and its
  /// Alerts helper's (so macOS has no answer on record for either: permissions, Local Network, notifications), opened
  /// as the launches above are but with what a published build has and a dev copy turns off: Chromium's own DNS client
  /// (`--chromium-dns`) and macOS notifications (`--system-notifications`), and the component updater left alone. The
  /// Keychain stays the mock one (another id's "Safe Storage" item would be a different question). This app watches
  /// from before the copy is opened: every window that comes on screen (owner, layer, place, from when to when), the
  /// whole screen twice a second, the copy's launch marks, and what tccd, usernoted and the network helpers logged.
  /// Nothing is pressed; the copy is ended by its process id, and what stays on screen after it is named. A census, not
  /// a check: it fails only if the copy can't be made or opened.
  static func census(_ ctx: E2EContext) async throws {
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { try ctx.skip("Reduce Motion is on: the card fades in, no intro") }
    let tag = UUID().uuidString.prefix(8).lowercased()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dew-census-\(tag)", isDirectory: true)
    let watch = root.appendingPathComponent("watch", isDirectory: true), shots = root.appendingPathComponent("shots", isDirectory: true)
    try FileManager.default.createDirectory(at: watch, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
    let copy = root.appendingPathComponent("Dew Census.app", isDirectory: true)
    let appID = "com.dewbrowser.census.c\(tag)", helperID = "com.dewbrowser.census.c\(tag).helper.alerts"
    var child: pid_t?
    ctx.onCleanup {
      let copies = NSWorkspace.shared.runningApplications.filter { app in
        if let child, app.processIdentifier == child { return true }
        return app.bundleURL?.standardizedFileURL == copy.standardizedFileURL
      }
      for app in copies { app.terminate() }
      _ = await ctx.poll(timeout: 6, interval: 0.2) { copies.allSatisfy(\.isTerminated) }
      for app in copies where !app.isTerminated { app.forceTerminate() }
      // The ids are never used again: their answers (none were given) leave macOS's lists.
      tool("/usr/bin/tccutil", ["reset", "All", appID])
      tool("/usr/bin/tccutil", ["reset", "All", helperID])
      // On test Macs that have it: their own clean-up for the two notification asks the copy leaves in the corner
      // (their style set to None, Notification Center restarted; nothing pressed). Nothing to run anywhere else.
      let bin = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("q10/bin", isDirectory: true)
      let quiet = bin.appendingPathComponent("nc-quiet").path, clear = bin.appendingPathComponent("nc-clear").path
      if FileManager.default.isExecutableFile(atPath: quiet), FileManager.default.isExecutableFile(atPath: clear) {
        let cleaned = tool("/bin/zsh", ["-c", "\"$0\" && \"$1\"", quiet, clear])
        ctx.log("the Mac's notification clean-up (status \(cleaned.status)): " + cleaned.output.split(separator: "\n").suffix(4).joined(separator: " | "))
      }
      await e2eCloseLeftoverMissionControl(ctx)
      try? FileManager.default.removeItem(at: root)
    }

    // The copy: a clone of this app, its id and its Alerts helper's new, signed again (the helper, then the app around it).
    let cloned = tool("/bin/cp", ["-cR", Bundle.main.bundleURL.path, copy.path])
    guard cloned.status == 0 else { try ctx.fail("the copy wasn't made: \(cloned.output)") }
    let frameworks = copy.appendingPathComponent("Contents/Frameworks", isDirectory: true)
    let helper = ((try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []).first { $0.hasSuffix("(Alerts).app") }
      .map { frameworks.appendingPathComponent($0, isDirectory: true) }
    var report = ["source: \(Bundle.main.bundleURL.path) (\(Bundle.main.bundleIdentifier ?? "?"))",
                  "copy: \(appID); Alerts helper: \(helper.map { "\($0.lastPathComponent) as \(helperID)" } ?? "not found")"]
    report.append("source signature:\n" + tool("/usr/bin/codesign", ["-dvv", Bundle.main.bundleURL.path]).output)
    func setID(_ bundle: URL, _ id: String, name: String?) {
      let plist = bundle.appendingPathComponent("Contents/Info.plist").path
      report.append("id of \(bundle.lastPathComponent): " + tool("/usr/libexec/PlistBuddy", ["-c", "Print :CFBundleIdentifier", plist]).output
        .trimmingCharacters(in: .whitespacesAndNewlines) + " -> \(id)")
      tool("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleIdentifier \(id)", plist])
      guard let name else { return }
      for key in ["CFBundleName", "CFBundleDisplayName"] {
        if tool("/usr/libexec/PlistBuddy", ["-c", "Set :\(key) \(name)", plist]).status != 0 {
          tool("/usr/libexec/PlistBuddy", ["-c", "Add :\(key) string \(name)", plist])
        }
      }
      // A dev build shows by an English localization of its name: the copy shows by its own.
      try? FileManager.default.removeItem(at: bundle.appendingPathComponent("Contents/Resources/en.lproj/InfoPlist.strings"))
      tool("/usr/libexec/PlistBuddy", ["-c", "Delete :LSHasLocalizedDisplayName", plist])
    }
    if let helper { setID(helper, helperID, name: nil) }
    setID(copy, appID, name: "Dew Census")
    for bundle in [helper, copy].compactMap({ $0 }) {
      let signed = tool("/usr/bin/codesign", ["--force", "--sign", "-", "--timestamp=none", "--preserve-metadata=entitlements,flags", bundle.path])
      report.append("signed \(bundle.lastPathComponent): status \(signed.status) \(signed.output.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    let verified = tool("/usr/bin/codesign", ["--verify", "--strict", "--verbose=2", copy.path])
    report.append("verify: status \(verified.status) \(verified.output.trimmingCharacters(in: .whitespacesAndNewlines))")
    ctx.log(report.filter { !$0.hasPrefix("source signature") }.joined(separator: "\n"))
    guard verified.status == 0 else {
      ctx.attach(Data(report.joined(separator: "\n").utf8), name: "copy.txt")
      try ctx.fail("the copy's signature doesn't verify")
    }

    // Watching starts before the copy is opened: the engine starts (and asks) before the intro's first frame.
    let mine = ProcessInfo.processInfo.processIdentifier
    let known = Set(windows().map(\.number))
    var seen: [Int: Seen] = [:]
    var order: [Int] = []
    var lines: [String] = []
    let askOwners: Set<String> = ["UserNotificationCenter", "NotificationCenter", "Notification Center", "SecurityAgent",
                                  "CoreServicesUIAgent", "universalAccessAuthWarn"]
    let logStart = Date().addingTimeInterval(-2)
    let stderrFile = root.appendingPathComponent("copy-stderr.txt")
    let openedAt = Date()
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-n", copy.path, "--env", "DEW_LAUNCH_MARKS=1", "--stderr", stderrFile.path,
                      "--args", "-ApplePersistenceIgnoreState", "YES", "--use-mock-keychain",
                      "--passwords-test-store", "--user-data-dir=\(root.appendingPathComponent("profile").path)", "--settings-in-profile",
                      "--dew-api=http://127.0.0.1:9/mock-api",
                      "--intro", "--intro-watch=\(watch.path)", "--intro-watch-press=9", "--intro-watch-no-pictures",
                      "--system-notifications", "--chromium-dns"]
    ctx.runner.startedCopy(profile: root.appendingPathComponent("profile"))
    try open.run()
    var openStatus: Int32?
    var startedAt: Double?, doneAt: Double?, restAt: Double?
    var lastShot = -1
    var frontLost = 0, samples = 0
    let deadline = Date().addingTimeInterval(75)
    while Date() < deadline {
      let t = Date().timeIntervalSince(openedAt)
      if openStatus == nil, !open.isRunning { openStatus = open.terminationStatus }
      if child == nil {
        child = NSWorkspace.shared.runningApplications.first { $0.bundleURL?.standardizedFileURL == copy.standardizedFileURL }?.processIdentifier
        if let child { lines.append(String(format: "%6.2f the copy runs: pid %d", t, child)) }
      }
      // Every window that wasn't there before: whose, where, from when to when.
      let all = windows()
      var asks: [String] = []
      for window in all where !known.contains(window.number) && window.pid != mine {
        let ofCopy = window.pid == child
        if var s = seen[window.number] {
          if s.bounds != window.bounds || s.layer != window.layer {
            if !ofCopy || askOwners.contains(window.owner) {
              lines.append(String(format: "%6.2f window %d of %@ now layer %d %@", t, window.number, window.owner, window.layer, "\(window.bounds)"))
            }
            s.bounds = window.bounds
            s.layer = window.layer
          }
          s.last = t
          seen[window.number] = s
        } else {
          seen[window.number] = Seen(owner: window.owner, layer: window.layer, bounds: window.bounds, first: t, last: t, ofCopy: ofCopy)
          order.append(window.number)
          lines.append(String(format: "%6.2f + window %d of %@%@ layer %d %@ (%d of %d from the front)", t, window.number, window.owner,
                              ofCopy ? " (the copy)" : "", window.layer, "\(window.bounds)", all.firstIndex { $0.number == window.number } ?? -1, all.count))
        }
        if askOwners.contains(window.owner) { asks.append(window.owner) }
      }
      for (number, s) in seen where s.last < t - 0.35 && s.last >= 0 {
        lines.append(String(format: "%6.2f - window %d of %@ gone (on screen %.2f to %.2f)", t, number, s.owner, s.first, s.last))
        seen[number]?.last = -1 - s.last
      }
      if startedAt == nil, let start = json(watch.appendingPathComponent("started.json")), let at = start["at"] as? Double {
        startedAt = at - openedAt.timeIntervalSince1970
        lines.append(String(format: "%6.2f the intro's first frame (at %.2f)", t, startedAt ?? 0))
      }
      if doneAt == nil, let done = json(watch.appendingPathComponent("done.json")), let at = done["at"] as? Double {
        doneAt = at - openedAt.timeIntervalSince1970
        lines.append(String(format: "%6.2f the intro has ended (at %.2f): %@", t, doneAt ?? 0, "\(done)"))
      }
      if restAt == nil, let rest = json(watch.appendingPathComponent("rest.json")), let at = rest["at"] as? Double {
        restAt = at - openedAt.timeIntervalSince1970
        lines.append(String(format: "%6.2f the card at rest (at %.2f): %@", t, restAt ?? 0, "\(rest)"))
      }
      if let child, startedAt != nil, doneAt == nil {
        samples += 1
        if NSWorkspace.shared.frontmostApplication?.processIdentifier != child { frontLost += 1 }
      }
      // The whole screen, twice a second.
      let half = Int(t / 0.5)
      if half > lastShot, let window = ownWindow ?? NSApp.windows.first, let image = SignInIntroCapture.screenImage(of: window) {
        lastShot = half
        let url = shots.appendingPathComponent(String(format: "c%04d.jpg", half * 50))
        if let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
          CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
          CGImageDestinationFinalize(destination)
        }
      }
      // To 20 s past the card at rest; without an intro, 45 s from the open.
      if let restAt, t >= restAt + 20 { break }
      if startedAt == nil, t >= 45 { break }
      await ctx.sleep(0.1)
    }
    let endedAt = Date().timeIntervalSince(openedAt)
    lines.append(String(format: "%6.2f the watch ends; `open` status %@", endedAt, openStatus.map { "\($0)" } ?? "still running"))

    // What came up, by owner.
    var summary: [String] = []
    for number in order {
      guard let s = seen[number], !s.ofCopy || askOwners.contains(s.owner) else { continue }
      let last = s.last < 0 ? -1 - s.last : s.last
      summary.append(String(format: "%@ window %d, layer %d, %@: on screen %.2f to %.2f s%@", s.owner, number, s.layer, "\(s.bounds)", s.first, last,
                            s.last < 0 ? "" : " (still there when the watch ended)"))
    }
    let asked = order.compactMap { seen[$0] }.filter { askOwners.contains($0.owner) }
    ctx.log("the intro's first frame \(startedAt.map { String(format: "%.2f", $0) } ?? "never") s after the open, its end \(doneAt.map { String(format: "%.2f", $0) } ?? "never"), "
      + "the card at rest \(restAt.map { String(format: "%.2f", $0) } ?? "never"); the copy not in front in \(frontLost) of \(samples) looks while it played")
    ctx.log("windows that came on screen (not the copy's own):\n" + (summary.isEmpty ? "none" : summary.joined(separator: "\n")))
    ctx.metric("census.askWindows", Double(asked.count), unit: "windows")
    ctx.metric("census.firstFrameAfterOpen", (startedAt ?? -1) * 1000)
    if let first = asked.map(\.first).min() { ctx.metric("census.firstAskAfterOpen", first * 1000) }

    // The copy is ended (nothing was pressed); what's still on screen a moment later.
    if let child, let app = NSRunningApplication(processIdentifier: child) {
      app.terminate()
      _ = await ctx.poll(timeout: 8, interval: 0.2) { app.isTerminated }
      if !app.isTerminated { app.forceTerminate() }
    }
    await ctx.sleep(3)
    let left = windows().filter { !known.contains($0.number) && $0.pid != mine && askOwners.contains($0.owner) }
    let leftText = left.map { "\($0.owner) window \($0.number), layer \($0.layer), \($0.bounds)" }
    ctx.log("left on screen 3 s after the copy was ended: " + (leftText.isEmpty ? "nothing" : leftText.joined(separator: "; ")))
    lines.append("left on screen 3 s after the copy was ended: " + (leftText.isEmpty ? "nothing" : leftText.joined(separator: "; ")))
    ctx.metric("census.asksLeftAfterEnd", Double(left.count), unit: "windows")

    // What macOS logged about the two ids and its asks.
    let stamp = DateFormatter()
    stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let processes = ["tccd", "usernoted", "nehelper", "UserEventAgent", "UserNotificationCenter", "NotificationCenter", "SecurityAgent",
                     "CoreServicesUIAgent"].map { "process == \"\($0)\"" }.joined(separator: " OR ")
    let predicate = "(\(processes)) AND "
      + "(eventMessage CONTAINS[c] \"\(appID)\" OR eventMessage CONTAINS[c] \"Dew Census\" OR eventMessage CONTAINS \"PROMPT\" "
      + "OR eventMessage CONTAINS[c] \"LocalNetwork\" OR eventMessage CONTAINS[c] \"local network\" OR eventMessage CONTAINS[c] \"request for permission\" "
      + "OR eventMessage CONTAINS[c] \"AUTHREQ_PROMPTING\")"
    let logged = tool("/usr/bin/log", ["show", "--start", stamp.string(from: logStart), "--style", "compact", "--info", "--predicate", predicate])
    let logLines = logged.output.split(separator: "\n").filter { !$0.hasPrefix("Timestamp") }
    ctx.log("macOS's log: \(logLines.count) lines (status \(logged.status)); opened at \(stamp.string(from: openedAt))")
    ctx.attach(Data(logLines.prefix(1500).joined(separator: "\n").utf8), name: "oslog.txt")

    // The record.
    report.append("opened at \(stamp.string(from: openedAt)) (\(openedAt.timeIntervalSince1970))")
    report.append("this Mac's resolvers:\n" + tool("/bin/sh", ["-c", "scutil --dns | grep -E 'nameserver|resolver #' | head -12; ifconfig | grep -E 'inet ' | grep -v 127.0.0.1"]).output)
    ctx.attach(Data(report.joined(separator: "\n").utf8), name: "copy.txt")
    ctx.attach(Data((summary + ["", "the watch, seconds from the open:"] + lines).joined(separator: "\n").utf8), name: "asks.txt")
    if let marks = try? Data(contentsOf: stderrFile) { ctx.attach(marks, name: "copy-stderr.txt") }
    if let engine = try? Data(contentsOf: root.appendingPathComponent("profile/dew-engine.log")) { ctx.attach(engine.prefix(200_000), name: "dew-engine.log") }
    let pictures = ((try? FileManager.default.contentsOfDirectory(atPath: shots.path)) ?? []).filter { $0.hasSuffix(".jpg") }.sorted()
    for name in pictures {
      if let data = try? Data(contentsOf: shots.appendingPathComponent(name)) { ctx.attach(data, name: name) }
    }
    ctx.log("\(pictures.count) pictures of the screen, one each half second from the open")
    ctx.expect(child != nil, "the copy opened", "`open` status \(openStatus.map { "\($0)" } ?? "?")")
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

  /// SecurityAgent's windows on screen that weren't there `before`.
  static func securityBoxes(since before: Set<Int>) -> [Window] {
    windows().filter { $0.owner == Kind.keychain.owner && !before.contains($0.number) }
  }

  // MARK: Prompts

  /// A prompt this test put on screen, and how it's taken away (never by a press).
  final class Raised {
    let kind: Kind
    var window: Int?
    var process: Process?
    var watchdog: Process?
    var note: CFUserNotification?
    /// The process showing a Keychain box (SecurityAgent).
    var ownerPid: pid_t?
    /// A Keychain box's item (its service), which the box names: what ties the box to this launch.
    var service: String?
    var until: Double?
    var ended = false

    init(_ kind: Kind) { self.kind = kind }

    /// A window of `pid` shows `text`, read through Accessibility (the Keychain box names the item it asks for). False
    /// when this app isn't trusted for Accessibility, or the box can't be read.
    static func boxShows(_ pid: pid_t, _ text: String) -> Bool {
      guard AXIsProcessTrusted() else { return false }
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, 1)
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
            let windows = value as? [AXUIElement] else { return false }
      var left = 400
      func holds(_ element: AXUIElement) -> Bool {
        left -= 1
        guard left > 0 else { return false }
        for attribute in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
          var found: CFTypeRef?
          if AXUIElementCopyAttributeValue(element, attribute as CFString, &found) == .success,
             let string = found as? String, string.contains(text) { return true }
        }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children) == .success,
              let list = children as? [AXUIElement] else { return false }
        return list.contains(where: holds)
      }
      return windows.contains(where: holds)
    }

    /// What a screen reader has to go on just now, read through Accessibility: the app and the element macOS says have
    /// the keyboard focus, and what `pid` (the copy) says of its focused window and of each window it has. Not what
    /// VoiceOver speaks. Nil when this app isn't trusted for Accessibility.
    static func screenReaderView(of pid: pid_t) -> ScreenReaderView? {
      guard AXIsProcessTrusted() else { return nil }
      func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
      }
      func element(_ from: AXUIElement, _ attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(from, attribute as CFString, &value) == .success, let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
      }
      // Role, subrole, title and label only: never a field's value.
      func says(_ element: AXUIElement?) -> String {
        guard let element else { return "none" }
        return [("role", kAXRoleAttribute), ("subrole", kAXSubroleAttribute), ("title", kAXTitleAttribute), ("label", kAXDescriptionAttribute)]
          .map { "\($0.0) \(string(element, $0.1).map { "\"\($0)\"" } ?? "-")" }.joined(separator: ", ")
      }
      let system = AXUIElementCreateSystemWide(), copy = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(system, 1)
      AXUIElementSetMessagingTimeout(copy, 1)
      var lines: [String] = []
      let focused = element(system, kAXFocusedApplicationAttribute)
      var owner: pid_t = 0
      if let focused { AXUIElementGetPid(focused, &owner) }
      lines.append("the app with the keyboard focus: \(focused.flatMap { string($0, kAXTitleAttribute) } ?? "none") (\(owner == pid ? "the copy" : "not the copy"))")
      let item = element(system, kAXFocusedUIElementAttribute)
      var itemOwner: pid_t = 0
      if let item { AXUIElementGetPid(item, &itemOwner) }
      lines.append("the element with the keyboard focus (\(item == nil ? "none" : itemOwner == pid ? "the copy's" : "not the copy's")): \(says(item))")
      let label = item.flatMap { string($0, kAXDescriptionAttribute) } ?? ""
      let window = element(copy, kAXFocusedWindowAttribute)
      lines.append("the copy's focused window: \(says(window))")
      // What that window holds for a screen reader to go through: its buttons by name, and how many fields.
      var buttons: [String] = [], unnamed: [String] = [], fields = 0, left = 600
      func walk(_ item: AXUIElement) {
        left -= 1
        guard left > 0 else { return }
        switch string(item, kAXRoleAttribute) {
        case "AXButton":
          let name = [kAXTitleAttribute, kAXDescriptionAttribute].compactMap { string(item, $0) }.first { !$0.isEmpty }
          if let name { buttons.append(name) } else { unnamed.append(string(item, kAXSubroleAttribute) ?? "no subrole") }
        case "AXTextField", "AXTextArea", "AXSecureTextField": fields += 1
        default: break
        }
        var children: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, kAXChildrenAttribute as CFString, &children) == .success,
              let list = children as? [AXUIElement] else { return }
        list.forEach(walk)
      }
      if let window { walk(window) }
      lines.append("in that window: \(fields) field(s), buttons by name: \(buttons.isEmpty ? "none" : buttons.joined(separator: ", "))"
                   + ", buttons without a name: \(unnamed.isEmpty ? "none" : unnamed.joined(separator: ", "))")
      // The window's own buttons, asked for by name rather than found among its children (a tool that presses by them).
      let own = [("close", kAXCloseButtonAttribute), ("minimize", kAXMinimizeButtonAttribute), ("zoom", kAXZoomButtonAttribute)]
        .filter { button in window.flatMap { element($0, button.1) } != nil }.map(\.0)
      lines.append("that window's own buttons, asked for by name: \(own.isEmpty ? "none given" : own.joined(separator: ", "))")
      lines.append("the copy's focused element: \(says(element(copy, kAXFocusedUIElementAttribute)))")
      var value: CFTypeRef?
      if AXUIElementCopyAttributeValue(copy, kAXWindowsAttribute as CFString, &value) == .success, let windows = value as? [AXUIElement] {
        for window in windows.prefix(12) { lines.append("a window of the copy: \(says(window))") }
      } else {
        lines.append("the copy's windows: not read")
      }
      return ScreenReaderView(lines: lines, focusIsTheCopys: item != nil && owner == pid && itemOwner == pid, focusLabel: label,
                              windowLabel: window.flatMap { string($0, kAXDescriptionAttribute) } ?? "", fields: fields,
                              buttons: buttons.count + unnamed.count)
    }

    struct ScreenReaderView {
      var lines: [String]
      /// The app and the element macOS says have the keyboard focus are the copy's.
      var focusIsTheCopys: Bool
      /// That element's label ("" for none).
      var focusLabel: String
      /// The copy's focused window: its label ("" for none), and how many fields and buttons it holds (named or not).
      var windowLabel: String
      var fields: Int
      var buttons: Int
    }

    /// Ends the process showing this launch's Keychain box: nothing is pressed, and the read that asked fails as if
    /// canceled. Only a box that names this launch's own item (`boxShows`): another app's box, should one come at the
    /// same moment, is never ended. Whether it was ended.
    @discardableResult
    static func endBox(_ pid: pid_t, naming service: String) -> Bool {
      guard boxShows(pid, service) else { return false }
      guard kill(pid, SIGKILL) != 0 else { return true }
      let sudo = Process()
      sudo.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
      sudo.arguments = ["-n", "/bin/kill", "-9", "\(pid)"]
      sudo.standardOutput = FileHandle.nullDevice
      sudo.standardError = FileHandle.nullDevice
      if (try? sudo.run()) != nil { sudo.waitUntilExit() }
      return true
    }

    func end() {
      guard !ended else { return }
      ended = true
      if kind == .keychain, let ownerPid, let service { Self.endBox(ownerPid, naming: service) }
      if let note { CFUserNotificationCancel(note) }
      if let process, process.isRunning { process.terminate() }
      if let watchdog, watchdog.isRunning { watchdog.terminate() }
    }
  }

  /// Puts a prompt of `kind` on screen and waits for its window; nil if none came (it's taken away again).
  /// `before`: its owner's windows that were there already (else: those there now).
  /// `service`: a Keychain box's item, which the box must name to count as this launch's.
  static func raise(_ kind: Kind, _ ctx: E2EContext, before known: Set<Int>? = nil, service: String? = nil) async -> Raised? {
    let raised = Raised(kind)
    raised.service = service
    let before = known ?? Set(windows().filter { $0.owner == kind.owner }.map(\.number))
    switch kind {
    case .keychain: break // The copy asks (`--intro-watch-keychain`).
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
    // A Keychain box counts only once it is read to name this launch's item (its text comes a moment after its window):
    // another app's box, should one come at the same moment, is neither taken for this launch's nor ended by it.
    let came = await ctx.poll(timeout: 8, interval: 0.1) {
      raised.window = windows().first { window in
        guard window.owner == kind.owner, !before.contains(window.number) else { return false }
        guard kind == .keychain, let service else { return true }
        return Raised.boxShows(window.pid, service)
      }?.number
      return raised.window != nil
    }
    guard came else {
      if kind == .keychain {
        ctx.log("no SecurityAgent box naming this launch's item came (trusted for Accessibility: \(AXIsProcessTrusted()))")
      }
      raised.end()
      return nil
    }
    let window = windows().first { $0.number == raised.window }
    raised.ownerPid = window?.pid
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
    E2ERealInput.post(CGEvent(keyboardEventSource: nil, virtualKey: control, keyDown: true))
    for down in [true, false] {
      let event = CGEvent(keyboardEventSource: nil, virtualKey: right ? 124 : 123, keyDown: down)
      event?.flags = [.maskControl, .maskSecondaryFn, .maskNumericPad]
      E2ERealInput.post(event)
    }
    // Let go, with no modifier left on the event.
    let up = CGEvent(keyboardEventSource: nil, virtualKey: control, keyDown: false)
    up?.flags = []
    E2ERealInput.post(up)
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
  /// `clickGetStarted`: nothing presses Get started for it; this app clicks it, for real, once the welcome waits.
  /// `keyGetStarted`: nor then; this app presses Space, for real, once the copy says it has the keyboard there.
  /// `extra`: more switches for the copy.
  static func run(_ ctx: E2EContext, _ steps: [Step], swipeAt: Double? = nil, film: Bool = false,
                  clickGetStarted: Bool = false, keyGetStarted: Bool = false, extra: [String] = []) async throws {
    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { try ctx.skip("Reduce Motion is on: the card fades in, no intro") }
    let me = ProcessInfo.processInfo.processIdentifier
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dew-intro-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let watch = root.appendingPathComponent("watch", isDirectory: true)
    try FileManager.default.createDirectory(at: watch, withIntermediateDirectories: true)
    var raised: [Raised] = []
    var child: pid_t?
    var swipedAway = false
    // The copy's own Keychain ask: an item of this launch's that only `security` may read. Never with the login keychain
    // locked (`security` itself would ask to unlock it).
    let securityBefore = Set(windows().filter { $0.owner == Kind.keychain.owner }.map(\.number))
    // With Full Keyboard Access a dialog's buttons take Space: no key is posted then.
    if keyGetStarted, ((UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleKeyboardUIMode"] as? Int) ?? 0) & 2 != 0 {
      try ctx.skip("Full Keyboard Access is on: a posted Space could press a dialog's button")
    }
    var keychainService: String?
    if let step = steps.first(where: { $0.kind == .keychain }) {
      guard KeychainHindsightKeyStore.defaultKeychainUnlocked() else { try ctx.skip("the login keychain is locked") }
      guard securityBefore.isEmpty else { try ctx.skip("a SecurityAgent box is on screen already") }
      let service = "dew-intro-test-\(UUID().uuidString.prefix(8).lowercased())"
      let made = tool("/usr/bin/security", ["add-generic-password", "-s", service, "-a", "dew-intro-test", "-w", "not-a-secret",
                                           "-T", "/usr/bin/security"])
      guard made.status == 0 else { try ctx.fail("the Keychain item couldn't be made: \(made.output)") }
      keychainService = service
      ctx.log("Keychain item \(service) made (only `security` may read it); the copy reads it at \(step.at ?? 0) s")
    }
    let launchedAt = Date()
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
      if let keychainService {
        // The box outlives the copy that asked: if this launch's is still up, the process that showed it goes, by the id
        // it was seen with (no other SecurityAgent is touched); then the item, by the tool that made it.
        let mine = Set(raised.filter { $0.kind == .keychain }.compactMap(\.ownerPid))
        var ended = 0
        for _ in 0..<3 where securityBoxes(since: securityBefore).contains(where: { mine.contains($0.pid) }) {
          for pid in mine where Raised.endBox(pid, naming: keychainService) { ended += 1 }
          _ = await ctx.poll(timeout: 1.5, interval: 0.1) { !securityBoxes(since: securityBefore).contains(where: { mine.contains($0.pid) }) }
        }
        let removed = tool("/usr/bin/security", ["delete-generic-password", "-s", keychainService])
        let left = securityBoxes(since: securityBefore)
        ctx.log("cleanup: Keychain boxes ended here: \(ended); still on screen: \(left.count); the item removed: \(removed.status == 0)")
        ctx.expect(left.isEmpty, "no SecurityAgent box is left on screen after the launch", left.map { "pid \($0.pid) \($0.bounds)" }.joined(separator: "; "))
        ctx.expect(removed.status == 0, "the launch's Keychain item is removed", removed.output)
      }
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
                      "--dew-api=http://127.0.0.1:9/mock-api",
                      "--component-updater=disable-background-downloads", "--intro", "--intro-watch=\(watch.path)"]
    if !clickGetStarted, !keyGetStarted { open.arguments?.append("--intro-watch-press=9") }
    open.arguments?.append(contentsOf: extra)
    if let keychainService, let at = steps.first(where: { $0.kind == .keychain })?.at {
      open.arguments?.append("--intro-watch-keychain=\(keychainService)@\(at)")
    }
    ctx.runner.startedCopy(profile: root.appendingPathComponent("profile"))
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
    var cardHome: CGRect?, cardMoved: String?
    var doneAt: Double?
    var swipeChecked = false, swipedBack = false, swipeIgnored = false
    var swipeTime: Double?
    var lines: [String] = []
    var clicks = 0, clicksToStart: Int?
    var keys = 0, keysToStart: Int?, lastKeyboard = "none read", pressedUnder: [String] = []
    var screenReader: Raised.ScreenReaderView?
    var tookAt: Double?, laterKeys = 0
    let deadline = Date().addingTimeInterval(60)
    while Date() < deadline {
      let clock = Date().timeIntervalSince1970 - startedAt
      // Prompts due now, and those whose time is up.
      while let next = pending.first, let at = next.at, clock >= at {
        pending.removeFirst()
        if let prompt = await raise(next.kind, ctx, before: next.kind == .keychain ? securityBefore : nil,
                                    service: next.kind == .keychain ? keychainService : nil) {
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
      // Get started, by a real click: at 10 s (the welcome waits by then), and once more 3 s later if it didn't take.
      if clickGetStarted {
        let taken = FileManager.default.fileExists(atPath: watch.appendingPathComponent("resumed.json").path)
        if taken, clicksToStart == nil {
          clicksToStart = clicks
          ctx.log(String(format: "%.2f s: Get started took after \(clicks) click(s)", clock))
        }
        if !taken, clicks < 2, clock >= 10 + 3 * Double(clicks), let frame = windows().first(where: { $0.number == card })?.bounds {
          let point = CGPoint(x: frame.midX, y: frame.minY + SignInWelcomeButton.centerY)
          clicks += 1
          // Never on a macOS box: a click there would answer it.
          if windows().contains(where: { $0.owner == Kind.keychain.owner && $0.bounds.insetBy(dx: -20, dy: -20).contains(point) }) {
            ctx.log(String(format: "%.2f s: a SecurityAgent box is over Get started: no click", clock))
          } else {
            ctx.log(String(format: "%.2f s: click \(clicks) on Get started at (%.0f, %.0f); in front: ", clock, point.x, point.y)
                    + (NSWorkspace.shared.frontmostApplication?.localizedName ?? "?"))
            E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left))
            await ctx.sleep(0.15)
            for type in [CGEventType.leftMouseDown, .leftMouseUp] {
              E2ERealInput.post(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: .left))
              await ctx.sleep(0.06)
            }
          }
        }
        // Neither click took: nothing more to wait for.
        if !taken, clicks == 2, clock >= 18 { break }
      }
      // Get started, by a real Space: from 10.5 s, once more 2.5 s later if it didn't take; and one more a second after
      // it took, while the last of the intro plays over the box (a key then mustn't reach the box either). Only while
      // the copy just said it has the keys (Dew in front with the card the key window, or its key panel the key window),
      // and the app in front agrees: the copy, or, under the key panel, this launch's own box.
      if keyGetStarted {
        let taken = FileManager.default.fileExists(atPath: watch.appendingPathComponent("resumed.json").path)
        if taken, keysToStart == nil {
          keysToStart = keys
          tookAt = clock
          ctx.log(String(format: "%.2f s: Get started took after \(keys) Space(s)", clock))
        }
        let wantsFirst = !taken && keys < 2 && clock >= 10.5 + 2.5 * Double(keys)
        let wantsLater = taken && laterKeys == 0 && doneAt == nil && clock >= (tookAt ?? clock) + 1
        if wantsFirst || wantsLater, let state = json(watch.appendingPathComponent("keyboard.json")) {
          let active = state["active"] as? Bool == true, cardKey = state["cardKey"] as? Bool == true
          let panelKey = state["panelKey"] as? Bool == true, holding = state["holding"] as? Bool == true
          let fresh = (state["clock"] as? Double).map { clock - $0 < 0.35 } ?? false
          let front = NSWorkspace.shared.frontmostApplication
          let boxes = Set(raised.filter { !$0.ended && ($0.kind == .keychain || $0.kind == .password) }.compactMap(\.ownerPid))
          // The copy in front with the card or its key panel the key window, or this launch's own box in front under
          // the key panel.
          let agrees = active && (cardKey || panelKey) ? front?.processIdentifier == pid_t(pid)
            : panelKey && front.map { boxes.contains($0.processIdentifier) } == true
          lastKeyboard = "Dew in front \(active), card key \(cardKey), panel key \(panelKey), welcome waiting \(holding); in front: \(front?.localizedName ?? "?")"
          if fresh, agrees, holding || wantsLater {
            // What a screen reader has to go on, as the first key is about to be pressed.
            if !wantsLater, keys == 0 { screenReader = Raised.screenReaderView(of: pid_t(pid)) }
            if wantsLater { laterKeys += 1 } else { keys += 1 }
            pressedUnder.append(panelKey ? "panel" : "card")
            ctx.log(String(format: "%.2f s: Space (\(wantsLater ? "after Get started" : "\(keys)")); the copy: \(lastKeyboard)", clock))
            for down in [true, false] {
              E2ERealInput.post(CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: down))
              await ctx.sleep(0.06)
            }
          }
        }
        // No key took (or none could be pressed): nothing more to wait for.
        if !taken, clock >= 19 { break }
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
      // While it plays, the card stays where its first frame put it: the other windows slide aside around it.
      // Not once the test swipes to another Space, which carries the card off with its Space.
      if doneAt == nil, swipeTime == nil, let cardIndex {
        let bounds = all[cardIndex].bounds
        if let cardHome {
          if bounds != cardHome, cardMoved == nil { cardMoved = String(format: "%.2f s: ", clock) + "\(bounds), from \(cardHome)" }
        } else {
          cardHome = bounds
        }
      }
      samples += 1
      if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid_t(pid) { front += 1 }
      var line = String(format: "%.2f", clock) + " glass=\(glass.map { "\($0)" } ?? "-") card=\(cardIndex.map { "\($0)" } ?? "-")"
        + "(layer \(cardIndex.map { all[$0].layer } ?? -1)) front=\(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")"
      if let cardIndex, let cardHome, all[cardIndex].bounds != cardHome { line += " card at \(all[cardIndex].bounds)" }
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
      // Until the card has been at rest for a while (`rest.json`, 3 s after the end), and a couple more samples.
      if let rest = json(watch.appendingPathComponent("rest.json")), let at = rest["at"] as? Double,
         Date().timeIntervalSince1970 >= at + 0.2 { break }
      await ctx.sleep(0.1)
    }
    ctx.attach(Data(lines.joined(separator: "\n").utf8), name: "windows.txt")
    ctx.expect(cardMoved == nil, "the card stays in place while the intro plays, as the other windows slide aside",
               cardMoved ?? "")
    if keychainService != nil {
      // Nobody answers the box, so the copy's read is still waiting; an answer here means macOS never asked.
      let answer = json(watch.appendingPathComponent("keychain.json"))
      ctx.log("the copy's Keychain read: \(answer.map { "answered, \($0)" } ?? "still waiting on the box")")
      ctx.expect(answer == nil, "macOS asked for the copy's Keychain read (it waits on the box)", "\(answer ?? [:])")
    }
    if let events = try? Data(contentsOf: watch.appendingPathComponent("events.txt")) {
      ctx.attach(events, name: "events.txt")
      let text = String(data: events, encoding: .utf8) ?? ""
      ctx.log("what the intro did about the focus: " + text.replacingOccurrences(of: "\n", with: " | "))
      // The intro puts a window made opaque under it right again, which would hide that something did.
      ctx.expect(!text.contains("made opaque"), "nothing made the intro's window opaque while it played")
    }
    if keyGetStarted {
      ctx.metric("intro.keysToGetStarted", Double(keysToStart ?? -1), unit: "keys")
      ctx.expect(keys > 0, "Dew has the keyboard while the welcome waits", lastKeyboard)
      ctx.expect(keysToStart != nil, "Space on Get started starts the sign-in", "\(keys) pressed, none took; \(lastKeyboard)")
      ctx.expect(keysToStart == 1, "the first Space takes", "\(keysToStart.map { "\($0)" } ?? "none")")
      // The keys stayed Dew's from the welcome to the end, and the key after Get started reached Dew, not the box.
      let done = json(watch.appendingPathComponent("done.json"))
      let gap = done?["maxKeyboardGap"] as? Double ?? -1, seen = done?["keys"] as? Int ?? -1
      ctx.metric("intro.maxKeyboardGap", gap * 1000)
      ctx.expect(gap >= 0 && gap <= 0.2, "the keys are Dew's from the welcome to the intro's end", String(format: "longest stretch without: %.2f s", gap))
      ctx.expect(laterKeys == 1, "a Space can be pressed after Get started (the keys still Dew's)", lastKeyboard)
      ctx.expect(seen >= keys + laterKeys, "every Space pressed reached the intro", "\(seen) seen of \(keys + laterKeys) pressed")
      if extra.contains("--intro-keyboard=panel") {
        ctx.expect(!pressedUnder.isEmpty && pressedUnder.allSatisfy { $0 == "panel" }, "the key panel had the keys under the box at each press",
                   pressedUnder.joined(separator: ", "))
      }
      ctx.log("keys pressed under: \(pressedUnder.joined(separator: ", "))")
      if let screenReader {
        ctx.attach(Data(screenReader.lines.joined(separator: "\n").utf8), name: "screen-reader.txt")
        for line in screenReader.lines { ctx.log("screen reader: \(line)") }
        // Under a box nobody sees, the welcome and its key are what Accessibility gives, not the box (the key panel's
        // label). With the card the key window, its window says the welcome, and Get started is all there is in it:
        // the sign-in's buttons and field, still out of sight, aren't there to be read out or pressed.
        if pressedUnder.first == "panel" {
          ctx.expect(screenReader.focusIsTheCopys && !screenReader.focusLabel.isEmpty,
                     "under a hidden box, a screen reader is given the welcome (the key panel's label), not the box",
                     screenReader.lines.prefix(2).joined(separator: "; "))
        } else {
          ctx.expect(screenReader.focusIsTheCopys && !screenReader.windowLabel.isEmpty,
                     "the card's window says the welcome to a screen reader while it waits", screenReader.lines.prefix(3).joined(separator: "; "))
          ctx.expect(screenReader.fields == 0 && screenReader.buttons == 1,
                     "Get started is the one thing in the window for a screen reader: nothing out of sight",
                     screenReader.lines.first { $0.hasPrefix("in that window") } ?? "not read")
        }
      }
      // The key panel kept the keys till the card was at rest, and is gone since (the box has them, not a window of Dew's).
      if pressedUnder.contains("panel"), let rest = json(watch.appendingPathComponent("rest.json")) {
        ctx.expect(rest["panelKeyAtRest"] as? Bool == true, "the key panel had the keys till the card was at rest", "\(rest)")
        ctx.expect(rest["panelUp"] as? Bool == false && rest["key"] as? Bool == false, "no window of Dew's has the keys once the box is in sight", "\(rest)")
      }
    }
    if clickGetStarted {
      ctx.metric("intro.clicksToGetStarted", Double(clicksToStart ?? -1), unit: "clicks")
      ctx.expect(clicksToStart != nil, "a click on Get started starts the sign-in while a hidden Keychain box has the keyboard",
                 "\(clicks) clicks, none took")
      ctx.expect(clicksToStart == 1, "the first click takes", "\(clicksToStart.map { "\($0)" } ?? "none")")
    }

    // It started without waiting and played to its end (a swipe that changed the Space cuts it short instead).
    let done = json(watch.appendingPathComponent("done.json"))
    let rest = json(watch.appendingPathComponent("rest.json"))
    guard let done, let rest else { try ctx.fail("the intro didn't end within 60 s of its first frame") }
    let playedThrough = done["playedThrough"] as? Bool ?? false
    let frames = done["frames"] as? Int ?? 0
    ctx.log("ended at \(doneAt.map { String(format: "%.2f", $0) } ?? "?") s: played through \(playedThrough), \(frames) frames; at rest: \(rest); the card in the window list: \(windows().first { $0.number == card }.map { "layer \($0.layer) \($0.bounds)" } ?? "not on screen")")
    ctx.metric("intro.frames", Double(frames), unit: "frames")
    // How long the slide aside waited for the window server to hold the card as stationary (recorded, not judged).
    if let wait = done["stationaryWait"] as? Double {
      ctx.metric("intro.stationaryWait", wait * 1000)
      ctx.log(String(format: "the slide aside waited %.0f ms for the card to be stationary: ", wait * 1000)
              + (done["stationaryHeld"] as? Bool == true ? "stationary" : "not stationary yet"))
    }
    // The frames' pace (recorded, not judged: a prompt's coming costs the Mac a frame or two whatever Dew does).
    if let longest = done["longestFrame"] as? Double {
      ctx.metric("intro.longestFrame", longest * 1000)
      ctx.log(String(format: "the longest wait for a frame: %.0f ms, ending at %.2f s; %d frames late", longest * 1000,
                     done["longestFrameAt"] as? Double ?? -1, done["lateFrames"] as? Int ?? -1))
    }
    // One Space: the swipe's keys moved to none, but they put back the windows the intro slid aside, which macOS reports
    // as a Space change, and the intro ended there as for a swipe (the person acting). It didn't play through, so what
    // needs it to isn't judged; the rest is, and the skip at the end says why.
    let endedOnOneSpace = swipeIgnored && !playedThrough
    if endedOnOneSpace { ctx.log("one Space: the swipe brought back the windows the intro slid aside, and that ended the intro") }
    let cutShort = swipedAway || endedOnOneSpace
    if swipedAway {
      ctx.expect(!playedThrough, "a swipe to another Space ends the intro (not counted as played)")
      ctx.expect((doneAt ?? 99) < (swipeTime ?? 0) + 3, "it ends within 3 s of the swipe", "ended at \(doneAt ?? -1) s")
      ctx.expect(ownWindow?.isOnActiveSpace == true, "back on the first Space after swiping back")
    } else if !endedOnOneSpace {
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
    if !cutShort {
      ctx.expect((bright.min() ?? 0) > 0.04, "the mark is at full brightness after the ring, whoever has the keyboard", "full-brightness share \(bright.min() ?? 0)")
    }
    ctx.log("the mark's place: white share before the ring \(early.map { String(format: "%.3f", $0) }), after it \(shown.map { String(format: "%.3f", $0) }); \(pictures.count) pictures")
    ctx.expect(!early.isEmpty, "pictures of the first 3.5 s were taken", "\(pictures.count) pictures, card width \(cardWidth)")
    ctx.expect(early.allSatisfy { $0 < 0.01 }, "the mark isn't on the glass before the ring", "white share \(early.max() ?? 0)")
    if !cutShort {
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
      // A password box that's up has the keyboard now, to be typed into (Dew hands it over if it had it).
      for prompt in raised where !prompt.ended && (prompt.kind == .keychain || prompt.kind == .password) {
        let boxHasIt = await ctx.poll(timeout: 3, interval: 0.1) { NSWorkspace.shared.frontmostApplication?.processIdentifier == prompt.ownerPid }
        ctx.expect(boxHasIt, "the \(prompt.kind.rawValue) box has the keyboard once the intro is done",
                   "in front: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
      }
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
    if endedOnOneSpace {
      try ctx.skip("this Mac has one Space: the swipe moved to none, but it brought back the windows the intro slid aside, and that ended the intro")
    }
    if swipeIgnored { try ctx.skip("this Mac has one Space (or the move-a-Space shortcut is off): the swipe did nothing") }
  }
}
