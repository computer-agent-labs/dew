#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import QuartzCore
import DewCore

/// How long Settings takes to change tabs (changing sections felt slow in the AppKit app, Shortcuts most of all).
/// From General, a click on each tab
/// and back, 5 rounds: the main thread's busy time from the click until it next waits with nothing to do (the run
/// loop's awake stretches in the second after the click, summed; the longest one alone too), per tab. Then the in-app
/// sampler over 6 trips to Shortcuts and back, and over 2 rounds of the other tabs (`profile-shortcuts.json`,
/// `profile-others.json`). On Shortcuts, Shortcut style Modern ↔ Classic: the time until the Single-key shortcuts row
/// shows or goes (looked for every 2 ms) and, in other rounds left alone, the main thread's busy time, 5 of each; and a
/// profile of 4 round trips (`profile-style.json`). Logged for before / after comparisons; checks only that each tab
/// opened. Its own suite, run only when named (`uiperf-settings`).
final class UISettingsSwitchPerfSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("uiperf-settings", explicitOnly: true) { s in
      s.summary = "Settings' tab switches, each tab 5 times from General: main-thread busy time per switch, and a profile (comparisons)."
      UISuites().addSettingsSwitchPerfTests(s)
    }]
  }
}

/// The main run loop's awake stretches (after waiting → before waiting, the commit included): the work a click caused.
@MainActor
final class RunLoopBusyMeter {
  private var awake: CFRunLoopObserver?
  private var asleep: CFRunLoopObserver?
  private var started: CFTimeInterval?
  private(set) var stretches: [(start: CFTimeInterval, ms: Double)] = []

  func start() {
    // First at waking, last before sleeping: Core Animation's commit (a before-waiting observer) is inside the stretch.
    awake = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.started = CACurrentMediaTime() }
    }
    asleep = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        let now = CACurrentMediaTime()
        if let s = self.started { self.stretches.append((s, (now - s) * 1000)) }
        self.started = nil
      }
    }
    for o in [awake, asleep].compactMap({ $0 }) { CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes) }
  }

  func stop() {
    for o in [awake, asleep].compactMap({ $0 }) { CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes) }
    awake = nil
    asleep = nil
  }

  func reset() { stretches = []; started = CACurrentMediaTime() }

  /// Busy time since `reset`, summed and the longest stretch.
  var total: Double { stretches.reduce(0) { $0 + $1.ms } }
  var longest: Double { stretches.map(\.ms).max() ?? 0 }
}

extension UISuites {
  func addSettingsSwitchPerfTests(_ s: E2ESuite) {
    s.test("settings switch perf: each tab 5 times from General, main-thread busy time per switch, and a profile",
           timeout: 600, requires: [.shellDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let env = try ctx.unwrap(E2ECommandDriver.system?.env, "command system")
      ctx.onCleanup { env.modals.dismiss() }
      env.modals.present(.accountPreferences(.general))
      try await ctx.waitUntil("Settings on General", timeout: 5) { E2EViewFrames.frame("preferences.category.General", in: w) != nil }
      await ctx.sleep(1.5)
      let tabs = PreferencesCategory.allCases.map(\.name).filter { $0 != "General" }
        .filter { E2EViewFrames.frame("preferences.category.\($0)", in: w) != nil }
      ctx.log("tabs: \(tabs.joined(separator: ", "))")

      @MainActor func press(_ name: String) async throws {
        let frame = try await ctx.visibleControl("preferences.category.\(name)", in: w, "the \(name) tab")
        await E2EInput.click(at: NSPoint(x: frame.midX, y: frame.midY), in: w)
      }
      let meter = RunLoopBusyMeter()
      meter.start()
      defer { meter.stop() }
      var busy: [String: [Double]] = [:], longest: [String: [Double]] = [:]
      var back: [Double] = []
      // A round first, unmeasured: each page built once (caches, images, fonts).
      for name in tabs { try await press(name); await ctx.sleep(0.4); try await press("General"); await ctx.sleep(0.4) }
      for _ in 0..<5 {
        for name in tabs {
          await ctx.sleep(0.5)
          meter.reset()
          try await press(name)
          await ctx.sleep(1.0)
          busy[name, default: []].append(meter.total)
          longest[name, default: []].append(meter.longest)
          ctx.expect(env.modals.shownPreferencesCategory?.name == name, "\(name) opened", "\(String(describing: env.modals.shownPreferencesCategory))")
          await ctx.sleep(0.3)
          meter.reset()
          try await press("General")
          await ctx.sleep(1.0)
          back.append(meter.total)
        }
      }
      for name in tabs {
        let key = name.lowercased().replacingOccurrences(of: " & ", with: "-").replacingOccurrences(of: " ", with: "-")
        ctx.metric("settings.switch.\(key).busy_ms", samples: busy[name] ?? [])
        ctx.metric("settings.switch.\(key).longest_ms", samples: longest[name] ?? [])
      }
      ctx.metric("settings.switch.back-to-general.busy_ms", samples: back)

      // Shortcut style, Modern ↔ Classic, on Shortcuts (the Single-key shortcuts row came and went late): the time
      // from the change (what the picker's pick calls) until the
      // Single-key shortcuts row is there or gone, and the main thread's busy time, 5 times each way.
      let settings = env.settings
      let savedSettings = settings.settings
      ctx.onCleanup { settings.settings = savedSettings; env.shortcuts.rebuild() }
      try await press("Shortcuts")
      try await ctx.waitUntil("the Shortcuts list", timeout: 5) { E2EViewFrames.frame("preferences.shortcuts.list", in: w) != nil }
      await ctx.sleep(0.8)
      var shown: [String: [Double]] = [:], modeBusy: [String: [Double]] = [:]
      // Alternate rounds: one looks for the row every 2 ms (its time), the next leaves the main thread alone for the
      // meter (its busy time), so the looking's own wake-ups aren't counted as the change's work.
      for round in 0..<10 {
        let looking = round.isMultiple(of: 2)
        for mode in [ShortcutMappingMode.classic, .modern] {
          let name = mode == .classic ? "classic" : "modern"
          // From the other style.
          if settings.settings.shortcutMappingMode == mode { env.setMappingMode(mode == .modern ? .classic : .modern); await ctx.sleep(1.0) }
          await ctx.sleep(0.5)
          meter.reset()
          let t0 = CACurrentMediaTime()
          env.setMappingMode(mode)
          @MainActor func rowAsWanted() -> Bool { (UIAnchors.frame("settings.single-key-shortcuts", in: w) != nil) == (mode == .classic) }
          if looking {
            var seen: Double?
            while CACurrentMediaTime() - t0 < 3 {
              if rowAsWanted() { seen = (CACurrentMediaTime() - t0) * 1000; break }
              await ctx.sleep(0.002)
            }
            ctx.expect(seen != nil, "\(name): the Single-key shortcuts row \(mode == .classic ? "shows" : "goes")")
            shown[name, default: []].append(seen ?? 3000)
            await ctx.sleep(1.0)
          } else {
            await ctx.sleep(1.0)
            modeBusy[name, default: []].append(meter.total)
            ctx.expect(rowAsWanted(), "\(name): the Single-key shortcuts row \(mode == .classic ? "shows" : "goes")")
          }
        }
      }
      for (mode, values) in shown { ctx.metric("settings.shortcut-style.\(mode).row_ms", samples: values) }
      for (mode, values) in modeBusy { ctx.metric("settings.shortcut-style.\(mode).busy_ms", samples: values) }
      meter.stop()
      let modeSampler = MainThreadSampler()
      modeSampler.start()
      for _ in 0..<4 {
        env.setMappingMode(.classic); await ctx.sleep(0.6)
        env.setMappingMode(.modern); await ctx.sleep(0.6)
      }
      modeSampler.stop()
      try modeSampler.report().write(to: ctx.artifactDirectory.appendingPathComponent("profile-style.json"))
      settings.settings = savedSettings
      env.shortcuts.rebuild()
      try await press("General")
      await ctx.sleep(0.8)

      // Where the time goes: 6 trips to Shortcuts and back, then 2 rounds of the other tabs.
      for (file, names, rounds) in [("shortcuts", ["Shortcuts"], 6), ("others", tabs.filter { $0 != "Shortcuts" }, 2)] {
        let sampler = MainThreadSampler()
        sampler.start()
        for _ in 0..<rounds {
          for name in names { try await press(name); await ctx.sleep(0.8); try await press("General"); await ctx.sleep(0.6) }
        }
        sampler.stop()
        try sampler.report().write(to: ctx.artifactDirectory.appendingPathComponent("profile-\(file).json"))
        ctx.log("profile \(file): \(sampler.samples) main-thread samples")
      }
    }
  }
}
