#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreGraphics
import DewCore

/// After every test the runner lets go of any input the test left held: a modifier key (⌘ ⇧ ⌥ ⌃) down for the whole
/// Mac (the HID state, and the session's, which adds posted events), a modifier the test's own flagsChanged left down
/// in the app, and a drag whose button is still down. A test that fails, times out or is cancelled between a down and
/// its up never posts the up; on a test Mac (2026-11-15) ⌘ stayed down 26 minutes after a run failed partway and turned
/// every later test's clicks into ⌘-clicks.
@MainActor
enum E2EHeldModifiers {
  /// The lines this run logged ("modifier key left held after <suite>/<test>: …"), in order.
  static private(set) var notes: [String] = []

  /// The modifiers the Mac has down now: the HID state and the combined session state.
  static func systemFlags() -> (hid: CGEventFlags, session: CGEventFlags) {
    (CGEventSource.flagsState(.hidSystemState), CGEventSource.flagsState(.combinedSessionState))
  }

  static func heldNow() -> [HeldModifierKeys.Key] {
    let f = systemFlags()
    return HeldModifierKeys.held(in: f.hid.union(f.session))
  }

  /// Checks, lets go and logs. `test` is "<suite>/<test>". Returns the lines logged (none when nothing was held).
  static func releaseLeftovers(after test: String, outputDirectory: URL) async -> [String] {
    var lines: [String] = []
    let drags = E2EDragGesture.releaseLeftovers()
    if drags > 0 { lines.append("drag left held after \(test): \(drags) gesture\(drags == 1 ? "" : "s") let go") }
    let inApp = WindowInput.releaseModifiersDown(fallback: NSApp.keyWindow ?? NSApp.mainWindow)
    if !inApp.isEmpty {
      lines.append("modifier key left held after \(test): \(symbols(inApp)) in the app (a flagsChanged down with no up); let go")
    }
    // Background mode's mouse buttons (`E2EVirtualPointer`): a posted down with no up still reads as held.
    let buttons = E2EVirtualPointer.releaseButtons()
    if buttons.held != 0 {
      lines.append("mouse button left held after \(test): buttons 0x\(String(buttons.held, radix: 16)) (a posted down with no up); "
                   + (buttons.posted ? "let go (a mouse-up posted)" : "its window is gone: cleared, no mouse-up"))
    }
    // Posted events are handled on a later run-loop pass: let them land before the next step.
    if drags > 0 || !inApp.isEmpty || buttons.held != 0 { await WindowInput.settle() }

    let before = systemFlags()
    let held = HeldModifierKeys.held(in: before.hid.union(before.session))
    if !held.isEmpty {
      let words = "\(HeldModifierKeys.symbols(held)) for the whole Mac (hid 0x\(String(before.hid.rawValue, radix: 16)), "
        + "session 0x\(String(before.session.rawValue, radix: 16)))"
      // A background run's input stays in the app, so a key held for the whole Mac there is the person's: never let it go.
      if E2EBackground.enabled {
        lines.append("modifier key down at the end of \(test): \(words); not let go (background run: the person's)")
      } else {
        postRelease(from: before.hid.union(before.session))
        var after = heldNow()
        let deadline = Date().addingTimeInterval(1)
        while !after.isEmpty, Date() < deadline {
          try? await Task.sleep(nanoseconds: 50_000_000)
          after = heldNow()
        }
        if after.isEmpty {
          lines.append("modifier key left held after \(test): \(words); let go")
        } else {
          let access = CGPreflightPostEventAccess() ? "yes" : "no"
          lines.append("modifier key left held after \(test): \(words); still held after the release (\(HeldModifierKeys.symbols(after)), event-posting access: \(access))")
        }
      }
    }
    guard !lines.isEmpty else { return [] }
    notes += lines
    for line in lines { e2eLog.notice("⚠︎ \(line, privacy: .public)") }
    let file = outputDirectory.appendingPathComponent("held-input.txt")
    let text = lines.map { "\(ISO8601DateFormatter().string(from: Date())) \($0)\n" }.joined()
    if let handle = try? FileHandle(forWritingTo: file) {
      handle.seekToEndOfFile()
      handle.write(Data(text.utf8))
      try? handle.close()
    } else {
      try? text.write(to: file, atomically: true, encoding: .utf8)
    }
    return lines
  }

  /// A tap of each held key at the HID level (what the test Macs' own fix posts; a bare modifier tap does nothing).
  static func postRelease(from flags: CGEventFlags) {
    let source = CGEventSource(stateID: .hidSystemState)
    for step in HeldModifierKeys.releaseSequence(for: flags) {
      guard let event = CGEvent(keyboardEventSource: source, virtualKey: step.keyCode, keyDown: step.down) else { continue }
      event.flags = step.flags
      event.post(tap: .cghidEventTap)
    }
  }

  private static func symbols(_ flags: NSEvent.ModifierFlags) -> String {
    [(NSEvent.ModifierFlags.command, "⌘"), (.shift, "⇧"), (.option, "⌥"), (.control, "⌃")]
      .filter { flags.contains($0.0) }.map(\.1).joined()
  }
}
