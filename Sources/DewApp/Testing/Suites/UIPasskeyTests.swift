#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import AuthenticationServices
import DewCore
import DewEngine
import Security

/// Chromium patch 0029: a site's passkey request with a phone or a security key shows as Dew's own
/// card over its page, step by step, instead of Chromium's dialog. Patch 0006: macOS's passkey sheet gets the
/// page's own window, for this Mac's passkeys once the app is signed with Apple's browser passkey capability.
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

      // The way to macOS's sheet names the person's password manager when its Mac app keeps passkeys there (the app and
      // its extension are fakes: nothing is installed).
      try await ctx.step("the person's password manager is named on the way to macOS's sheet, light and dark") {
        let system = try ctx.unwrap(app.extensions, "extensions system")
        let onePassword = try ctx.unwrap(ExtensionDefaults.passwordManagers.first { $0.name == "1Password" }, "1Password")
        // The engine's first listing hands a default that was never installed back to Dew Keychain.
        try await ctx.waitUntil("the engine listed its extensions", timeout: 15) { system.model.isInstalledListCurrent }
        let (savedDefault, savedLocator, savedCheck) = (system.currentPasswordManager, system.appLocator, system.passkeyProviderCheck)
        system.appLocator = { $0 == onePassword.appBundleIDs[0] ? URL(fileURLWithPath: "/Applications/1Password.app") : nil }
        system.passkeyProviderCheck = { _ in true }
        let savedScheme = app.colorScheme
        defer {
          system.model.setDefaultPasswordManager(savedDefault)
          system.appLocator = savedLocator
          system.passkeyProviderCheck = savedCheck
          app.colorScheme = savedScheme
        }
        let state = PasskeyState(step: .mechanismSelection, rpID: "accounts.example.com",
                                 mechanisms: [.init(kind: .icloud), .init(kind: .hybrid)])
        @MainActor func label(_ id: String, in view: NSView?) -> String? {
          guard let view else { return nil }
          if view.accessibilityIdentifier() == id { return view.accessibilityLabel() }
          return view.subviews.lazy.compactMap { label(id, in: $0) }.first
        }
        // Each in the default captures' scheme (as `passkey-03-choose`), then dark; Dew Keychain the default first (the
        // row as it always was), then 1Password.
        for manager in [ExtensionDefaults.builtIn, onePassword.id] {
          system.model.setDefaultPasswordManager(manager)
          let named = manager != ExtensionDefaults.builtIn
          ctx.expectEqual(system.passkeyAppName, named ? "1Password" : nil, named ? "its app is here and keeps passkeys" : "Dew Keychain")
          for (scheme, dark) in [(savedScheme, ""), (.dark, "dark-")] {
            app.colorScheme = scheme
            _ = app.modals.take()
            let ways = StandInPasskey()
            ways.state = state
            app.modals.present(.passkey(ways), for: tabID)
            let title = named ? "1Password or Apple Passwords" : "Passwords"
            try await ctx.waitUntil("the way to macOS's sheet reads \(title)", timeout: 3) {
              label("modal.passkey.mechanism.0", in: w.contentView) == title
            }
            await ctx.sleep(0.2)
            ctx.capture(w, "passkey-\(dark)03c-choose-\(named ? "named" : "plain")")
            // The one-way question names it the same way.
            _ = app.modals.take()
            let one = StandInPasskey()
            one.state = PasskeyState(step: .selectPriorityMechanism, rpID: state.rpID, mechanisms: [.init(kind: .icloud)],
                                     priorityMechanism: 0)
            app.modals.present(.passkey(one), for: tabID)
            try await ctx.waitUntil("the one-way question shows", timeout: 3) {
              E2EViewFrames.frame("modal.passkey.step.selectPriorityMechanism", in: w) != nil
            }
            await ctx.sleep(0.3)
            ctx.capture(w, "passkey-\(dark)03d-with-\(named ? "named" : "plain")")
          }
        }
        _ = app.modals.take()
        app.modals.present(.passkey(request), for: tabID)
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
      ctx.expectEqual(request.actions, [.cancel], "it canceled the request")
    }

    // Why patch 0006: Chromium finds the window for macOS's passkey sheet only through a Chromium widget window, and a
    // page's view lives in Dew's own window, which isn't one. Without the patch Chromium skips this Mac's passkeys.
    s.test("prompts: a page's view is in Dew's own window, not a Chromium widget window (patch 0006 gives it the passkey sheet)",
           timeout: 60, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let tree = try await ctx.workspace(d, "Passkey window", tree: [("p", [])], urls: [try ctx.fixture("/dialogs/passkeys.html")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"])
      let info = DewEngineBootstrap.diagnostics(b)
      ctx.log("page view window: \(info["wcvWindowClass"] ?? "?"), host=\(info["wcvWindowIsHost"] ?? "?"), widget=\(info["wcvWindowIsViewsWidget"] ?? "?")")
      ctx.expect(info["reparented"] as? Bool == true, "the page's view is in Dew's host view")
      ctx.expect(info["wcvWindowIsHost"] as? Bool == true, "its window is Dew's window", "\(info["wcvWindowClass"] ?? "nil")")
      ctx.expect(info["wcvWindowIsViewsWidget"] as? Bool == false, "Dew's window isn't a Chromium widget window",
                 "\(info["wcvWindowClass"] ?? "nil")")
      let patches = DewEngineBootstrap.diagnostics(ctx.engine)["chromiumPatches"] as? [String] ?? []
      ctx.log("patch 0006 in this engine: \(patches.contains { $0.hasPrefix("0006-") })")
    }

    // The real thing: Chromium's request, Dew's card. A security key request on a test Mac (no key): Dew's "insert
    // your security key" card, no Chromium window, and Cancel fails the page's call.
    s.test("prompts: a site's security key request shows Dew's card, not Chromium's dialog; Cancel fails it (patch 0029)",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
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
      ctx.expect(r["ok"].bool == false && r["error"].string == "NotAllowedError", "canceled: the site's call fails", r.brief())
      try await ctx.waitUntil("nothing is left over the page", timeout: 3) { app.cards.top == nil }
    }

    // With Apple's browser passkey capability in the app's signature (a Developer ID build with its profile): Dew's
    // card offers this Mac's passkeys, and choosing them brings up macOS's sheet over the page. Chromium makes the
    // iCloud Keychain way only for a request that has a window for the sheet, which in Dew's windows only patch 0006
    // gives it. A Mac with no iCloud account stops at the sheet; the test says how far it got.
    s.test("prompts: with Apple's passkey capability, Dew's card offers this Mac's passkeys and macOS's sheet shows over the page (patch 0006)",
           timeout: 120, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      guard passkeyCapabilitySigned() else {
        try ctx.envBlocked("this build isn't signed with Apple's browser passkey capability (a Developer ID build with its profile)")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      var page = URLComponents(url: try ctx.fixture("/dialogs/passkeys.html"), resolvingAgainstBaseURL: false)!
      page.host = "localhost"
      let tree = try await ctx.workspace(d, "Passkeys on this Mac", tree: [("p", [])], urls: [try ctx.unwrap(page.url, "localhost URL")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"])
      ctx.onCleanup { while app.cards.top != nil { app.cards.topList.dismiss() } }
      // Reported, not checked: Dew's own passkeys answer it too, and it needs Touch ID or iCloud Keychain on the Mac.
      let uvpaa = try await ctx.js(b, "PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable()")
      ctx.log("isUserVerifyingPlatformAuthenticatorAvailable: \(uvpaa.bool.map(String.init) ?? "?")")
      @MainActor func shown() -> (any PasskeyRequest)? {
        if case .passkey(let r)? = app.cards.top { return r } else { return nil }
      }
      let probe = PasskeySheetProbe(w)
      let over = Self.screenRect(w.frame)
      // A sign-in: the card lists this Mac's passkeys as a way, and choosing it asks macOS. A Mac with no passkeys for
      // the site (a test Mac has no iCloud account) is answered "no matching credentials" by macOS at once, no sheet.
      try await Self.startPasskeyRequest(ctx, b, "get", "navigator.credentials.get({signal: window.__abort.signal, publicKey: {challenge: crypto.getRandomValues(new Uint8Array(32)), timeout: 60000, userVerification: 'preferred'}})")
      try await ctx.waitUntil("Dew's card shows", timeout: 10) { shown() != nil }
      let signIn = try ctx.unwrap(shown(), "the sign-in")
      ctx.log("sign-in card: step \(signIn.state.step) (Chromium step \(signIn.state.stepNumber)), ways \(signIn.state.mechanisms.map(\.kind.rawValue))")
      await ctx.sleep(0.4)
      ctx.capture(w, "passkey-capability-card")
      let icloud = try ctx.unwrap(signIn.state.mechanisms.firstIndex { $0.kind == .icloud },
                                  "Dew's card offers this Mac's passkeys (Passwords): patch 0006 gave the request a window")
      signIn.perform(.mechanism(icloud))
      var sheet: [PasskeySheetProbe.Window] = []
      _ = await ctx.poll(timeout: 4, interval: 0.1) { sheet = probe.newWindows(); return !sheet.isEmpty }
      ctx.log("sign-in with Passwords: new windows \(sheet.map(\.description)), card \(shown().map { "\($0.state.step)" } ?? "gone"), page \((try? await ctx.js(b, "window.__get").string) ?? "?")")
      _ = try? await ctx.js(b, "(window.__abort.abort(), true)")
      try await ctx.waitUntil("the sign-in ends", timeout: 10) { shown() == nil && probe.newWindows().isEmpty }

      // A create needs no passkey on the Mac. With iCloud Keychain set up for passkeys, macOS's sheet comes first by
      // itself (Chromium's choice); without it, as on a test Mac, Dew's save card does, and Passwords is another way.
      try await Self.startPasskeyRequest(ctx, b, "create", "navigator.credentials.create({signal: window.__abort.signal, publicKey: {challenge: crypto.getRandomValues(new Uint8Array(32)), timeout: 60000, rp: {name: 'Dew fixture'}, user: {id: crypto.getRandomValues(new Uint8Array(16)), name: 'e2e@example.com', displayName: 'E2E'}, pubKeyCredParams: [{type: 'public-key', alg: -7}], authenticatorSelection: {residentKey: 'required', userVerification: 'preferred'}}})")
      _ = await ctx.poll(timeout: 10, interval: 0.1) { sheet = probe.newWindows(); return !sheet.isEmpty || shown() != nil }
      if sheet.isEmpty, let create = shown() {
        ctx.log("create card: step \(create.state.step) (Chromium step \(create.state.stepNumber)), ways \(create.state.mechanisms.map(\.kind.rawValue))")
        ctx.capture(w, "passkey-capability-create-card")
        if create.state.mechanisms.firstIndex(where: { $0.kind == .icloud }) == nil, create.state.step != .mechanismSelection {
          create.perform(.startOver)  // Other Ways: the list of ways
          _ = await ctx.poll(timeout: 3, interval: 0.1) { create.state.step == .mechanismSelection }
          ctx.log("create, other ways: step \(create.state.step), ways \(create.state.mechanisms.map(\.kind.rawValue))")
        }
        let way = try ctx.unwrap(create.state.mechanisms.firstIndex { $0.kind == .icloud },
                                 "a create offers Passwords too (ways: \(create.state.mechanisms.map(\.kind.rawValue)))")
        create.perform(.mechanism(way))
        _ = await ctx.poll(timeout: 10, interval: 0.1) { sheet = probe.newWindows(); return !sheet.isEmpty }
      }
      ctx.log("create with Passwords: new windows \(sheet.map(\.description))")
      let pending = (try? await ctx.js(b, "window.__create").string) ?? "?"
      try ctx.require(!sheet.isEmpty, "macOS's passkey sheet shows", "the page's create: \(pending)")
      ctx.expect(sheet.allSatisfy { over.intersects($0.bounds) }, "it shows over the page's window",
                 "window \(over), new \(sheet.map(\.description))")
      // AppKit puts an empty sheet on the page's window first; macOS's panel comes in a moment later.
      _ = await ctx.poll(timeout: 5, interval: 0.1) { probe.newWindows().contains { $0.bounds.width > 100 } }
      await ctx.sleep(0.8)
      let settled = probe.newWindows()
      ctx.log("the sheet, settled: \(settled.map(\.description))")
      ctx.expect(settled.contains { $0.bounds.width > 100 && over.contains($0.bounds) }, "macOS's panel shows within the page's window",
                 "window \(over), new \(settled.map(\.description))")
      // Dew's own windows need no Screen Recording grant: the sheet when AppKit hosts it on the page's window.
      for (i, number) in settled.map(\.number).enumerated() {
        if let own = NSApp.windows.first(where: { $0.windowNumber == number }) {
          ctx.log("sheet window \(own.className) frame \(NSStringFromRect(own.frame)), parent is the page's window: \(own.sheetParent === w)")
          ctx.capture(own, "passkey-capability-sheet-\(i)")
        }
      }
      let ids = settled.map { CGWindowID($0.number) } + [CGWindowID(w.windowNumber)]
      if let image = WindowServerCapture.windowsImage(ids) ?? E2ECapture.screenImage(in: w.frame), let png = E2ECapture.pngData(image) {
        _ = ctx.attach(png, name: "passkey-capability-sheet-over-page.png", allowedWhenPrivate: E2EPrivacy.keepsCaptures)
      }
      _ = try? await ctx.js(b, "(window.__abort.abort(), true)")
      let ended = await ctx.poll(timeout: 10, interval: 0.2) { probe.newWindows().isEmpty }
      ctx.expect(ended, "the sheet goes when the page aborts its request", "\(probe.newWindows().map(\.description))")
      let result = (try? await ctx.js(b, "window.__create").string) ?? "?"
      ctx.expectEqual(result, "rejected:AbortError", "the page's call ends with AbortError")
    }
  }

  /// Starts `call` on the page with a user gesture, its result in `window.__<name>`, aborted by `window.__abort`.
  @MainActor
  private static func startPasskeyRequest(_ ctx: E2EContext, _ b: any BrowserHandle, _ name: String, _ call: String) async throws {
    _ = try await ctx.js(b, "(window.__abort = new AbortController(), window.__\(name) = 'pending', \(call).then(c => window.__\(name) = 'resolved:' + (c && c.type), e => window.__\(name) = 'rejected:' + e.name), true)",
                         userGesture: true)
    ctx.onCleanup { _ = try? await ctx.js(b, "(window.__abort && window.__abort.abort(), true)") }
  }

  /// AppKit's rect (bottom-left origin) in the window server's (top-left origin of the primary screen).
  static func screenRect(_ r: NSRect) -> CGRect {
    let top = NSScreen.screens.first?.frame.maxY ?? r.maxY
    return CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
  }
}

/// The app's own signature carries Apple's browser passkey capability, which Chromium needs for this Mac's passkeys.
func passkeyCapabilitySigned() -> Bool {
  guard let task = SecTaskCreateFromSelf(nil) else { return false }
  let key = "com.apple.developer.web-browser.public-key-credential" as CFString
  return SecTaskCopyValueForEntitlement(task, key, nil) as? Bool == true
}

/// Chromium sees this Mac as set up for iCloud Keychain passkeys (`IsICloudKeychainConfiguredForPasskeys`), so with
/// 0067's update a create opens macOS's passkey sheet first: only with the capability (without it 0069 answers no),
/// then Apple's device check on macOS 26.2 and later, or an iCloud account before.
func macSetUpForSystemPasskeys() -> Bool {
  guard passkeyCapabilitySigned() else { return false }
  if #available(macOS 26.2, *) { return ASAuthorizationWebBrowserPublicKeyCredentialManager.isDeviceConfiguredForPasskeys }
  return FileManager.default.ubiquityIdentityToken != nil
}

/// On-screen windows that weren't there when it was made: macOS's passkey sheet, Dew's own window (a sheet AppKit
/// hosts for AuthenticationServices) or another process's.
@MainActor
struct PasskeySheetProbe {
  struct Window: CustomStringConvertible {
    let number: Int
    let owner: String
    let ownWindow: String?
    let layer: Int
    let bounds: CGRect
    var description: String {
      "\(owner)\(ownWindow.map { " (\($0))" } ?? "") layer \(layer) \(Int(bounds.minX)),\(Int(bounds.minY)) \(Int(bounds.width))x\(Int(bounds.height))"
    }
  }

  let known: Set<Int>
  init(_ window: NSWindow) {
    known = Set(Self.onScreen().map(\.number))
  }

  func newWindows() -> [Window] {
    Self.onScreen().filter { !known.contains($0.number) && $0.owner != "Window Server" }
  }

  private static func onScreen() -> [Window] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let me = ProcessInfo.processInfo.processIdentifier
    return list.compactMap { w in
      guard let n = w[kCGWindowNumber as String] as? Int, let b = w[kCGWindowBounds as String] as? [String: Any],
            let rect = CGRect(dictionaryRepresentation: b as CFDictionary) else { return nil }
      let mine = (w[kCGWindowOwnerPID as String] as? Int32) == me
      let own = mine ? NSApp.windows.first { $0.windowNumber == n }.map { "\($0.className), sheet \($0.isSheet)" } ?? "not AppKit's" : nil
      return Window(number: n, owner: w[kCGWindowOwnerName as String] as? String ?? "?", ownWindow: own,
                    layer: w[kCGWindowLayer as String] as? Int ?? 0, bounds: rect)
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
