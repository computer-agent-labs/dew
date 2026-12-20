#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import CoreGraphics
import DewCore

/// The runner lets go of input a test left held (explicit only; it presses ⌘ for the whole Mac, so it runs in front).
/// Each pair: a test holds ⌘ down at the HID level (and in the app, and a drag's button), then fails or times out on
/// purpose before any key-up; the next test must see nothing held, and the run's log must say what was let go.
/// On a test Mac, 2026-11-15: ⌘ stayed down 26 minutes after a run failed partway, and later clicks became ⌘-clicks.
final class HeldInputSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("held-input", explicitOnly: true) { s in
      s.summary = "A test that fails or times out with ⌘ down leaves nothing held for the next test; a background Dew doesn't read the Mac's ⌘."

      let failing = "fails on purpose with ⌘ held down"
      s.test(failing, timeout: 20, requires: [.foreground], expectsFailure: true) { ctx in
        try await Self.holdCommand(ctx, failing)
        throw E2EFailure(description: "fails on purpose with ⌘ down and no key-up")
      }
      s.test("the next test sees no modifier held after a failure", timeout: 10, requires: [.foreground]) { ctx in
        try Self.expectNothingHeld(ctx, after: failing)
      }

      let timingOut = "times out on purpose with ⌘ held down"
      s.test(timingOut, timeout: 4, requires: [.foreground], expectsFailure: true) { ctx in
        try await Self.holdCommand(ctx, timingOut)
        try await Task.sleep(nanoseconds: 30_000_000_000)
      }
      s.test("the next test sees no modifier held after a timeout", timeout: 10, requires: [.foreground]) { ctx in
        try Self.expectNothingHeld(ctx, after: timingOut)
      }

      // A background Dew reads the test's own modifiers (E2EVirtualPointer), not a ⌘ held for the whole Mac: a foreground
      // run's beside it turned a background test's link click into a ⌘-click. Background mode only.
      // It presses a real ⌘ for the whole Mac: run it only on a test host with no foreground run beside it and nobody
      // using the Mac. Its ⌘-up comes at the end and in a defer, but nothing lets go if Dew crashes or is killed between
      // the two (a background run's leftover check leaves the Mac's keys alone: they're the person's), and a stuck ⌘
      // would turn the foreground run's or the person's clicks into ⌘-clicks. It refuses (ENV) while any other Dew runs
      // (`DewWire.isDew`: Dew's ids, the host's dev copies among them): a foreground run's,
      // in front or not, reads the Mac's ⌘ too. Other background runs on the host refuse it as well, and so does the
      // user's own Dew: a refusal costs a rerun, a stuck ⌘ costs someone's clicks. Background mode posts no real input
      // (`E2ERealInput`) but here, and only with `--e2e-background-real-input`, which a run passes only when it has the
      // Mac to itself (a test Mac's exclusive run): ENV without it.
      s.test("background: a ⌘ held for the whole Mac isn't a background Dew's", timeout: 15) { ctx in
        guard E2EBackground.enabled else { try ctx.skip("background mode only") }
        try await E2ERealInput.allowingInBackground { try await Self.backgroundCommand(ctx) }
      }
    }]
  }

  /// The background test's body: ⌘ down for the whole Mac, Dew's own modifier flags read, ⌘ up.
  private static func backgroundCommand(_ ctx: E2EContext) async throws {
    guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: can't press ⌘ for the Mac") }
    let me = ProcessInfo.processInfo.processIdentifier
    let otherDews = NSWorkspace.shared.runningApplications.filter { app in
      app.processIdentifier != me
        && DewWire.isDew(bundleIdentifier: app.bundleIdentifier)
    }
    if !otherDews.isEmpty {
      let named = otherDews.map { "\($0.bundleIdentifier ?? "?") pid \($0.processIdentifier)" }.joined(separator: ", ")
      throw E2EEnvBlocked(description: "another Dew is running (\(named)): a ⌘ held for the whole Mac would reach it")
    }
    let source = CGEventSource(stateID: .hidSystemState)
    func command(_ down: Bool) {
      let event = CGEvent(keyboardEventSource: source, virtualKey: 55, keyDown: down)
      event?.flags = down ? .maskCommand : []
      E2ERealInput.post(event)
    }
    command(true)
    defer { command(false) }
    let deadline = Date().addingTimeInterval(2)
    while !Self.commandHeld(), Date() < deadline { await ctx.sleep(0.05) }
    guard Self.commandHeld() else {
      throw E2EEnvBlocked(description: "a posted ⌘ down didn't reach the Mac's key state (\(Self.hex(E2EHeldModifiers.systemFlags())))")
    }
    ctx.log("⌘ down for the Mac: \(Self.hex(E2EHeldModifiers.systemFlags()))")
    ctx.expect(!NSEvent.modifierFlags.contains(.command), "Dew's NSEvent.modifierFlags doesn't have the Mac's ⌘",
               "0x\(String(NSEvent.modifierFlags.rawValue, radix: 16))")
    command(false)
    let up = Date().addingTimeInterval(2)
    while Self.commandHeld(), Date() < up { await ctx.sleep(0.05) }
    ctx.expect(!Self.commandHeld(), "and the Mac's ⌘ is let go after", Self.hex(E2EHeldModifiers.systemFlags()))
  }

  /// Set once the posted ⌘ down really showed in the Mac's key state (else the checks after it prove nothing).
  private static var pressedForWholeMac: [String: Bool] = [:]

  /// ⌘ down for the whole Mac (HID) and in the app, and a drag's button down in a test window; no key-up.
  private static func holdCommand(_ ctx: E2EContext, _ name: String) async throws {
    pressedForWholeMac[name] = false
    guard CGPreflightPostEventAccess() else { throw E2EEnvBlocked(description: "no event-posting access: can't press ⌘ for the Mac") }
    let w = try await ctx.testWindow("held-input")
    let source = CGEventSource(stateID: .hidSystemState)
    let down = CGEvent(keyboardEventSource: source, virtualKey: 55, keyDown: true)
    down?.flags = .maskCommand
    E2ERealInput.post(down)
    E2EInput.modifierTransitions([.command], down: true, in: w)
    _ = await E2EDragGesture.begin(at: NSPoint(x: 60, y: 60), in: w)
    let deadline = Date().addingTimeInterval(2)
    while !commandHeld(), Date() < deadline { await ctx.sleep(0.05) }
    let flags = E2EHeldModifiers.systemFlags()
    guard commandHeld() else {
      throw E2EEnvBlocked(description: "a posted ⌘ down didn't reach the Mac's key state (\(hex(flags)))")
    }
    ctx.log("⌘ down for the Mac: \(hex(flags))")
    pressedForWholeMac[name] = true
  }

  private static func expectNothingHeld(_ ctx: E2EContext, after name: String) throws {
    guard pressedForWholeMac[name] == true else { throw E2EEnvBlocked(description: "the test before couldn't press ⌘ for the Mac") }
    ctx.expect(E2EHeldModifiers.heldNow().isEmpty, "no modifier held for the Mac", hex(E2EHeldModifiers.systemFlags()))
    ctx.expect(WindowInput.modifiersDown.isEmpty, "none held in the app", "\(WindowInput.modifiersDown.rawValue)")
    let notes = E2EHeldModifiers.notes.filter { $0.contains("after held-input/\(name):") }
    let said = notes.joined(separator: " | ")
    ctx.expect(notes.contains { $0.hasPrefix("modifier key left held") && $0.contains("for the whole Mac") && $0.hasSuffix("; let go") },
               "the run's log says ⌘ was left held for the Mac and let go", said)
    ctx.expect(notes.contains { $0.hasPrefix("modifier key left held") && $0.contains("in the app") }, "and in the app", said)
    ctx.expect(notes.contains { $0.hasPrefix("drag left held") }, "and the drag's button", said)
  }

  private static func commandHeld() -> Bool { E2EHeldModifiers.heldNow().contains { $0.keyCode == 55 } }

  private static func hex(_ flags: (hid: CGEventFlags, session: CGEventFlags)) -> String {
    "hid 0x\(String(flags.hid.rawValue, radix: 16)), session 0x\(String(flags.session.rawValue, radix: 16))"
  }
}
