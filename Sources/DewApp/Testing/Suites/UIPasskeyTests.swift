#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Chromium patch 0029: a site's passkey request with a phone or a security key shows as Dew's own
/// card over its page, step by step, instead of Chromium's dialog.
extension UISuites {
  func addPasskeyTests(_ s: E2ESuite) {
    // Every step's card over a page, for the design's screenshots, from a stand-in request (no phone or key needed).
    s.test("prompts: a passkey card shows each step as Dew's; Cancel ends the request, a click beside doesn't (patch 0029)",
           timeout: 120, requires: [.shellDriver, .fixtures]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Passkeys", tree: [("p", [])], urls: [try ctx.fixture("/dialogs/passkeys.html")])
      try await ctx.clickRow(d, w, tree["p"])
      _ = try await ctx.readyBrowser(d, w, tree["p"])
      let tabID = try ctx.unwrap(app.activeTabID, "the page's tab")
      ctx.onCleanup { _ = app.modals.take() }
      @MainActor func shown() -> (any PasskeyRequest)? {
        if case .passkey(let r)? = app.cards.top { return r } else { return nil }
      }

      let request = StandInPasskey()
      app.modals.present(.passkey(request), for: tabID)
      try await ctx.waitUntil("the passkey card shows", timeout: 5) { E2EViewFrames.frame("modal.passkey.button.Cancel", in: w) != nil }
      for (name, state) in StandInPasskey.designStates {
        try await ctx.step(name) {
          request.state = state
          request.onChange?()
          try await ctx.waitUntil("the card shows \(state.step.rawValue)", timeout: 3) {
            E2EViewFrames.frame("modal.passkey.step.\(state.step.rawValue)", in: w) != nil
          }
          await ctx.sleep(0.2)
          ctx.capture(w, "passkey-\(name)")
          let card = PasskeyCard.card(for: state)
          if let first = card.buttons.first {
            ctx.expect(E2EViewFrames.frame("modal.passkey.button.\(first.title)", in: w) != nil, "its \(first.title) button shows")
          }
        }
      }

      // The same steps in a dark theme (the card follows it).
      try await ctx.step("each step in a dark theme") {
        let saved = app.colorScheme
        app.colorScheme = .dark
        defer { app.colorScheme = saved }
        for (name, state) in StandInPasskey.designStates {
          request.state = state
          request.onChange?()
          try await ctx.waitUntil("the card shows \(state.step.rawValue)", timeout: 3) {
            E2EViewFrames.frame("modal.passkey.step.\(state.step.rawValue)", in: w) != nil
          }
          await ctx.sleep(0.2)
          ctx.capture(w, "passkey-dark-\(name)")
        }
      }

      try await ctx.step("a click beside the card doesn't cancel it") {
        request.state = StandInPasskey.designStates.first { $0.0 == "07-continue-on-phone" }!.1
        request.onChange?()
        await ctx.sleep(0.3)
        let content = w.contentView?.bounds ?? .zero
        await E2EInput.click(at: NSPoint(x: content.maxX - 40, y: content.midY), in: w)
        await ctx.sleep(0.3)
        ctx.expect(shown() === request && request.actions.isEmpty, "still up, nothing answered", "\(request.actions)")
      }

      try await ctx.step("Cancel ends the request and the card goes") {
        let button = try await ctx.visibleControl("modal.passkey.button.Cancel", in: w, "Cancel")
        await E2EInput.click(at: NSPoint(x: button.midX, y: button.midY), in: w)
        try await ctx.waitUntil("the card goes", timeout: 3) { shown() == nil }
        ctx.expectEqual(request.actions, [.cancel], "Cancel was the answer")
      }

      try await ctx.step("a passkey the page got: \"Signed in\" for a moment, then the card goes") {
        let done = StandInPasskey()
        done.state = PasskeyState(step: .cableV2Connected, rpID: "github.com")
        app.modals.present(.passkey(done), for: tabID)
        try await ctx.waitUntil("the card shows", timeout: 3) { E2EViewFrames.frame("modal.passkey.button.Cancel", in: w) != nil }
        done.close(succeeded: true)
        try await ctx.waitUntil("it says \"Signed in\"", timeout: 2) { E2EViewFrames.frame("modal.passkey.done", in: w) != nil }
        ctx.capture(w, "passkey-09-done")
        ctx.expect(shown() === done, "it stays a moment")
        try await ctx.waitUntil("then it goes", timeout: 3) { shown() == nil }
        ctx.expect(done.actions.isEmpty, "nothing was answered")
      }

      try await ctx.step("Chromium closing a request takes its card down at once") {
        let gone = StandInPasskey()
        app.modals.present(.passkey(gone), for: tabID)
        try await ctx.waitUntil("the card shows", timeout: 3) { shown() === gone }
        gone.close(succeeded: false)
        ctx.expect(shown() == nil, "it's gone")
      }
    }

    // A passkey is the person's: dew lists the card and can cancel it, nothing else.
    s.test("prompts: dew can only list and cancel a passkey card: accept and ask are refused, dismiss cancels",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      let ws = await d.e2eCreateWorkspace(title: "Passkeys for dew")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dewArgs(["open", try ctx.fixture("/dialogs/passkeys.html").absoluteString, "--wait", "--timeout", "15"])
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let tabID = try ctx.unwrap(app.activeTabID, "the page's tab")
      let request = StandInPasskey()
      ctx.onCleanup { _ = app.modals.take() }
      app.modals.present(.passkey(request), for: tabID)
      let listed = await dewArgs(["dialog"])
      ctx.expect(listed.status == 0 && listed.stdout.contains("github.com asks for a passkey"), "dew dialog lists it", listed.stdout)
      for verb in ["accept", "allow", "yes"] {
        let r = await dewArgs(["dialog", verb])
        ctx.expect(r.status == DewPermissionPrompts.personOnlyCode && r.stderr.contains("the person's"), "dew dialog \(verb): exit 15",
                   "\(r.status) \(r.stderr)")
      }
      let asked = await dewArgs(["dialog", "ask"])
      ctx.expect(asked.status != 0, "dew dialog ask isn't for it", asked.stderr)
      ctx.expect(request.actions.isEmpty && app.cards.top?.id == ModalPresenter.Modal.passkey(request).id, "nothing answered, still up")
      let dismissed = await dewArgs(["dialog", "dismiss"])
      ctx.expect(dismissed.status == 0, "dew dialog dismiss", dismissed.stderr)
      ctx.expectEqual(request.actions, [.cancel], "it cancelled the request")
    }

    // The real thing: Chromium's request, Dew's card. A security key request on a test Mac (no key): Dew's "insert
    // your security key" card, no Chromium window, and Cancel fails the page's call.
    s.test("prompts: a site's security key request shows Dew's card, not Chromium's dialog; Cancel fails it (patch 0029)",
           timeout: 90, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      if DewEngineBootstrap.diagnostics(ctx.engine)["passkeyDialog"] as? Bool != true {
        try ctx.envBlocked("this engine has no Chromium patch 0029 (passkeys in Dew's own card)")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      // localhost: an IP address can't be a passkey's site.
      var page = URLComponents(url: try ctx.fixture("/dialogs/passkeys.html"), resolvingAgainstBaseURL: false)!
      page.host = "localhost"
      let tree = try await ctx.workspace(d, "Passkeys", tree: [("p", [])], urls: [try ctx.unwrap(page.url, "localhost URL")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"])
      ctx.onCleanup { while app.cards.top != nil { app.cards.topList.dismiss() } }
      @MainActor func shown() -> (any PasskeyRequest)? {
        if case .passkey(let r)? = app.cards.top { return r } else { return nil }
      }
      let chromiumWindows = Set(NSApp.windows.filter { $0.className.contains("NativeWidget") }.map(ObjectIdentifier.init))
      _ = try await ctx.js(b, "(document.getElementById('key').click(), true)", userGesture: true)
      try await ctx.waitUntil("Dew's passkey card shows", timeout: 10) { shown() != nil }
      let request = try ctx.unwrap(shown(), "the request")
      try await ctx.waitUntil("it asks for the security key", timeout: 5) { request.state.step == .usbInsertAndActivate }
      ctx.expectEqual(request.state.rpID, "localhost", "it names the site")
      let opened = NSApp.windows.filter {
        $0.isVisible && $0.className.contains("NativeWidget") && !chromiumWindows.contains(ObjectIdentifier($0))
          && $0.frame.width > 200 && $0.frame.height > 100
      }
      ctx.expect(opened.isEmpty, "Chromium opened no dialog of its own", opened.map { "\($0.className) \(NSStringFromRect($0.frame))" }.description)
      await ctx.sleep(0.4)
      ctx.capture(w, "passkey-real-security-key")
      let cancel = try await ctx.visibleControl("modal.passkey.button.Cancel", in: w, "Cancel")
      await E2EInput.click(at: NSPoint(x: cancel.midX, y: cancel.midY), in: w)
      let r = try await ctx.waitForJS(b, "window.__result.key", timeout: 10)
      ctx.expect(r["ok"].bool == false && r["error"].string == "NotAllowedError", "cancelled: the site's call fails", r.brief())
      try await ctx.waitUntil("nothing is left over the page", timeout: 3) { app.cards.top == nil }
    }
  }
}

/// A passkey request's stand-in: its state is set by the test, its answers recorded.
@MainActor
final class StandInPasskey: PasskeyRequest {
  var state = PasskeyState(step: .cableV2QRCode, rpID: "github.com", qr: StandInPasskey.qr, securityKeyOnQR: true,
                           mechanisms: [.init(kind: .hybrid)])
  var onChange: (@MainActor () -> Void)?
  var onClose: (@MainActor (_ succeeded: Bool) -> Void)?
  private(set) var isClosed = false
  private(set) var didSucceed = false
  private(set) var actions: [PasskeyAction] = []
  private(set) var pins = 0
  /// The page's browser, as the engine's request carries it (Dew's card asks for Touch ID only for a known page).
  var browser: BrowserID?

  @discardableResult func perform(_ action: PasskeyAction) -> Bool {
    guard !isClosed else { return false }
    actions.append(action)
    if action == .cancel { close(succeeded: false) }
    return true
  }

  @discardableResult func enterPIN(_ pin: String) -> Bool {
    guard !isClosed else { return false }
    pins += 1
    return true
  }

  func close(succeeded: Bool) {
    guard !isClosed else { return }
    isClosed = true
    didSucceed = succeeded
    onChange?()
    onClose?(succeeded)
  }

  /// A made-up caBLE payload of the real one's shape.
  static let qr = "FIDO:/" + String(repeating: "0123456789", count: 14)

  /// The design's states, by the mockups' names.
  static var designStates: [(String, PasskeyState)] {
    let site = "github.com"
    let phoneAndKey: [PasskeyState.Mechanism] = [.init(kind: .hybrid), .init(kind: .usb)]
    return [
      ("01-start-signin", PasskeyState(step: .cableV2QRCode, rpID: site, qr: qr, securityKeyOnQR: true, mechanisms: [.init(kind: .hybrid)])),
      ("02-start-create", PasskeyState(step: .cableV2QRCode, isCreate: true, rpID: site, qr: qr, securityKeyOnQR: true,
                                       mechanisms: [.init(kind: .hybrid)])),
      ("03-choose", PasskeyState(step: .mechanismSelection, rpID: site,
                                 mechanisms: [.init(kind: .icloud), .init(kind: .hybrid), .init(kind: .usb)])),
      // Bluetooth on: Chromium folds the security key into the phone's QR step, so it has no row of its own.
      ("03b-save-where-key-on-qr", PasskeyState(step: .mechanismSelection, isCreate: true, rpID: site, securityKeyOnQR: true,
                                               mechanisms: [.init(kind: .icloud), .init(kind: .hybrid), .init(kind: .internal)])),
      ("04-bluetooth-off", PasskeyState(step: .blePowerOnAutomatic, rpID: site, bluetoothOn: false, mechanisms: phoneAndKey)),
      ("05-bluetooth-permission", PasskeyState(step: .blePermissionMac, rpID: site, bluetoothOn: false)),
      ("06-connecting", PasskeyState(step: .cableV2Connecting, rpID: site)),
      ("07-continue-on-phone", PasskeyState(step: .cableV2Connected, rpID: site)),
      ("08-phone-error", PasskeyState(step: .cableV2Error, rpID: site)),
      ("10-key-insert-signin", PasskeyState(step: .usbInsertAndActivate, rpID: site, mechanisms: phoneAndKey)),
      ("11-key-insert-create", PasskeyState(step: .usbInsertAndActivate, isCreate: true, rpID: site, mechanisms: [.init(kind: .usb)])),
      ("12-pin-entry", PasskeyState(step: .clientPinEntry, rpID: site, pinAttempts: 2, pinError: .wrong)),
      ("13-pin-setup", PasskeyState(step: .clientPinSetup, rpID: site, pinMinLength: 4)),
      ("14-pin-change", PasskeyState(step: .clientPinChange, rpID: site)),
      ("15-touch-again", PasskeyState(step: .clientPinTapAgain, rpID: site)),
      ("16-choose-account", PasskeyState(step: .selectAccount, rpID: site,
                                         accounts: [.init(name: "maya", displayName: "Maya Chen"),
                                                    .init(name: "maya-at-work", displayName: "Maya Chen (work)"),
                                                    .init(name: "build-bot")])),
      ("17-pin-soft-block", PasskeyState(step: .clientPinErrorSoftBlock, rpID: site)),
      ("18-pin-hard-block", PasskeyState(step: .clientPinErrorHardBlock, rpID: site)),
      ("19-key-removed", PasskeyState(step: .clientPinErrorAuthenticatorRemoved, rpID: site)),
      ("20-key-not-registered", PasskeyState(step: .keyNotRegistered, rpID: site)),
      ("21-key-already-registered", PasskeyState(step: .keyAlreadyRegistered, isCreate: true, rpID: site)),
      ("22-key-full", PasskeyState(step: .storageFull, isCreate: true, rpID: site)),
      ("23-key-cant", PasskeyState(step: .missingCapability, rpID: site)),
      ("24-timed-out", PasskeyState(step: .timedOut, rpID: site)),
      ("25-fingerprint-retry", PasskeyState(step: .retryInternalUserVerification, rpID: site, uvAttempts: 2)),
      ("26-private-workspace", PasskeyState(step: .offTheRecordInterstitial, isCreate: true, rpID: site, offTheRecord: true)),
      ("27-other-step", PasskeyState(step: .other, stepNumber: 44, rpID: site)),
    ]
  }
}
