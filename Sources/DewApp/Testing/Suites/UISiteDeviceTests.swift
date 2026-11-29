#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Chromium patch 0018: a site's device chooser and its questions about files show as Dew's own
/// modal over the page (Chromium's bubble and tab-modal dialogs went to the page's hidden window), and leaving the
/// question answers it as "no".
extension UISuites {
  func addSiteDeviceTests(_ s: E2ESuite) {
    s.test("prompts: a site's device chooser is Dew's, at the window's top right; dismissing it fails the site's request (patch 0018)",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      if DewEngineBootstrap.diagnostics(ctx.engine)["siteQuestions"] as? Bool != true {
        try ctx.envBlocked("this engine has no Chromium patch 0018 (device choosers and file access questions)")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Devices", tree: [("p", [])], urls: [try ctx.fixture("/dialogs/devices.html")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"])
      ctx.onCleanup { while !app.modals.all.isEmpty { app.modals.dismissNewest() } }
      @MainActor func chooser() -> (any DeviceChooserRequest)? {
        if case .deviceChooser(let r)? = app.modals.corner.last { return r } else { return nil }
      }
      _ = try await ctx.js(b, "(document.getElementById('usb').click(), true)", userGesture: true)
      try await ctx.waitUntil("Dew's device chooser shows", timeout: 10) { chooser() != nil }
      let state = try ctx.unwrap(chooser()?.state, "chooser state")
      ctx.expect(!state.title.isEmpty, "it has Chromium's title", state.title)
      await ctx.sleep(0.4)
      ctx.capture(w, "device-chooser")
      ctx.expect(app.modals.current == nil, "nothing centred: it's a corner card")
      app.modals.dismissNewest()
      let r = try await ctx.waitForJS(b, "window.__result.usb", timeout: 10)
      ctx.expect(r["ok"].bool == false && r["error"].string == "NotFoundError", "dismissed: the site's request fails", r.brief())
      ctx.expect(app.modals.all.isEmpty, "nothing is left over the page")
    }
  }
}

extension UISuites {
  /// A page's permission questions are cards at the
  /// window's top right, the needs-you card's size: the page stays usable beside them, nothing answers by key, and an
  /// answer waits out the double-click interval after the card comes up or moves.
  func addCornerCardTests(_ s: E2ESuite) {
    s.test("prompts: a site's permission and camera cards sit at the window's top right: no backdrop, the page takes clicks and keys beside them, a click in the cooldown is ignored, X dismisses; a dialog, a sign-in and a passkey stay centred over them",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.forgetSitePermissions([.geolocation, .notifications])
      ctx.onCleanup {
        try? ctx.forgetSitePermissions([.geolocation, .notifications])
        try? ctx.forgetMediaPermission()
      }
      let tree = try await ctx.workspace(d, "Corner cards", tree: [("p", [])], urls: [try ctx.fixture("/agent/permissions.html")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"], fixtureReady: false)
      try await ctx.waitForJS(b, "document.readyState === 'complete' && typeof window.__answers === 'object'", timeout: 15)
      let tabID = try ctx.unwrap(UUID(uuidString: tree["p"]), "the page")
      ctx.onCleanup { while !app.modals.all.isEmpty { app.modals.dismissNewest() } }
      try await ctx.env.ensureForeground(w)
      _ = try await ctx.js(b, "(window.__clicks = 0, window.__keys = [], document.addEventListener('mousedown', () => __clicks++), document.addEventListener('keydown', e => __keys.push(e.key)), 1)")
      @MainActor func clicks() async -> Int { (try? await ctx.js(b, "__clicks").int) ?? -1 }
      @MainActor func keys() async -> String { (try? await ctx.js(b, "__keys.join(',')").string) ?? "" }
      @MainActor func answer(_ name: String) async -> String { (try? await ctx.js(b, "__answers.\(name) || ''").string) ?? "" }
      @MainActor func corner(_ matches: (ModalPresenter.Modal) -> Bool) -> ModalPresenter.Modal? { app.modals.corner.last(where: matches) }
      @MainActor func frame(_ part: String, _ modal: ModalPresenter.Modal) -> CGRect? { E2EViewFrames.frame("corner.\(part).\(modal.id)", in: w) }
      @MainActor func click(_ rect: CGRect) async { await E2EInput.click(at: NSPoint(x: rect.midX, y: rect.midY), in: w) }
      /// Its card once it stopped moving (read every 50 ms): its answers still wait out the guard then.
      @MainActor func settled(_ modal: ModalPresenter.Modal) async throws -> CGRect {
        var last: CGRect?
        try await ctx.waitUntil("its card stops moving", timeout: 5, poll: 0.05) {
          let now = frame("card", modal)
          defer { last = now }
          return now != nil && now == last
        }
        return try ctx.unwrap(last, "its card")
      }
      /// Past the guard (the double-click interval), the slide-in done.
      @MainActor func pastGuard() async { await ctx.sleep(NSEvent.doubleClickInterval + 0.6) }
      @MainActor func isLocation(_ modal: ModalPresenter.Modal) -> Bool {
        if case .permission(let r, _) = modal { return r.kinds.contains(.geolocation) } else { return false }
      }
      ctx.log("double-click interval \(NSEvent.doubleClickInterval) s")

      // 1. Location: a card at the top right, 350 wide; nothing centred, no backdrop.
      _ = try await ctx.js(b, "(document.getElementById('locate').click(), 1)")
      try await ctx.waitUntil("the location card", timeout: 10) { corner(isLocation).flatMap { frame("card", $0) } != nil }
      let location = try ctx.unwrap(corner(isLocation), "the location question")
      guard case .permission(let request, _) = location else { try ctx.fail("not a site's permission") }
      let copy = PromptCopy.permissionAnswers(canAllowOnce: request.canAllowOnce)
      let card = try await settled(location)
      // A press right after it stopped moving answers nothing (as Chromium's bubbles).
      let refuse = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(copy.refuseTitle)", in: w), "its \(copy.refuseTitle)")
      await click(refuse)
      ctx.expect(app.modals.current == nil && !app.isAnyModalShowing, "nothing centred: no backdrop, no modal")
      // What opens by itself over the window waits for it, as for a centred one.
      ctx.expect(!AppDelegate.isFreeForWhatsNew(app), "What's New waits while it asks")
      ctx.expect(app.extensions?.isQuestionShowing() != false, "an extension's popup doesn't open by itself over it")
      ctx.expect(abs(card.width - NeedsYouPlacement.width) < 1, "the needs-you card's width", "\(card.width)")
      ctx.expect(card.midX > w.frame.width / 2 && card.midY > w.frame.height / 2, "in the top-right quadrant", "\(card) in \(w.frame.size)")
      await ctx.sleep(0.3)
      ctx.expect(app.modals.owns(location.id), "a click in the cooldown is ignored: still asking")
      ctx.expectEqual(await answer("locate"), "", "and the page heard nothing")
      await ctx.sleep(0.4)
      ctx.capture(w, "corner-location")
      // 2. The page beside it takes clicks; the card takes its own, none reaching the page.
      let before = await clicks()
      await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: b), in: w)
      try await ctx.waitUntil("the page took the click", timeout: 3) { await clicks() == before + 1 }
      let title = try ctx.unwrap(frame("title", location), "its title")
      await click(title)
      await ctx.sleep(0.4)
      ctx.expectEqual(await clicks(), before + 1, "a click on the card doesn't reach the page")
      ctx.expect(app.modals.owns(location.id), "nor answers it")
      // 3. Return and Esc go to the page (it has the keyboard) and answer nothing.
      await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: b), in: w)
      await E2EInput.press(.returnKey, in: w)
      await E2EInput.press(.escape, in: w)
      try await ctx.waitUntil("the page had the keys", timeout: 3) { let k = await keys(); return k.contains("Enter") && k.contains("Escape") }
      ctx.expect(app.modals.owns(location.id), "Return and Esc answer nothing")
      ctx.expectEqual(await answer("locate"), "", "the page still waits")
      // 4. ✕: the person's dismissal.
      await pastGuard()
      await click(try ctx.unwrap(frame("dismiss", location), "its ✕"))
      try await ctx.waitUntil("✕ dismissed it", timeout: 10) { await answer("locate") == "error 1" }
      ctx.expect(app.modals.all.isEmpty, "the card went")

      // 5. The camera, the same card; ✕ turns it down.
      _ = try await ctx.js(b, "(document.getElementById('camera').click(), 1)")
      @MainActor func isCamera(_ modal: ModalPresenter.Modal) -> Bool { if case .mediaCapture = modal { true } else { false } }
      try await ctx.waitUntil("the camera card, or an answer", timeout: 10) {
        let said = await answer("camera")
        return corner(isCamera) != nil || !said.isEmpty
      }
      if let camera = corner(isCamera) {
        let cameraCard = try await settled(camera)
        ctx.expect(abs(cameraCard.width - NeedsYouPlacement.width) < 1 && cameraCard.midX > w.frame.width / 2 && cameraCard.midY > w.frame.height / 2,
                   "the camera card at the top right, 350 wide", "\(cameraCard)")
        ctx.expect(app.modals.current == nil, "nothing centred")
        await ctx.sleep(0.4)
        ctx.capture(w, "corner-camera")
        await pastGuard()
        await click(try ctx.unwrap(frame("dismiss", camera), "its ✕"))
        try await ctx.waitUntil("turned down", timeout: 10) { await answer("camera") == "NotAllowedError" }
      } else {
        ctx.log("no camera question on this Mac: \(await answer("camera"))")
      }

      // 6. Its main button answers, past the guard: notifications, which only Chromium decides.
      _ = try await ctx.js(b, "(document.getElementById('notify').click(), 1)")
      @MainActor func isNotify(_ modal: ModalPresenter.Modal) -> Bool {
        if case .permission(let r, _) = modal { return r.kinds.contains(.notifications) } else { return false }
      }
      try await ctx.waitUntil("the notifications card", timeout: 10) { corner(isNotify).flatMap { frame("card", $0) } != nil }
      let notify = try ctx.unwrap(corner(isNotify), "the notifications question")
      guard case .permission(let notifyRequest, _) = notify else { try ctx.fail("not a site's permission") }
      _ = try await settled(notify)
      await pastGuard()
      let allowTitle = PromptCopy.permissionAnswers(canAllowOnce: notifyRequest.canAllowOnce).allowTitle
      await click(try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(allowTitle)", in: w), "its \(allowTitle)"))
      try await ctx.waitUntil("allowed", timeout: 10) { await answer("notify") == "granted" }
      ctx.expect(app.modals.all.isEmpty, "answered once, the card went")
      try ctx.forgetSitePermissions([.notifications])

      // 6b. what a card's ⌄ rows keep is really kept, read back from the engine: location's
      // Always allow (in Allow once ⌄) and Never allow (in Don't allow ⌄) as the site's setting; Don't allow keeps nothing.
      // An engine that can't grant location once has no ⌄ there (Always allow is its main answer, step 1's copy).
      let site = try ctx.fixture("/")
      @MainActor func kept() -> ContentSettingValue { ctx.engine.contentSetting(.geolocation, origin: site, profile: .shared) }
      @MainActor func askLocation() async throws -> ModalPresenter.Modal {
        _ = try await ctx.js(b, "(document.getElementById('locate').click(), 1)")
        try await ctx.waitUntil("the location card", timeout: 10) { corner(isLocation).flatMap { frame("card", $0) } != nil }
        let modal = try ctx.unwrap(corner(isLocation), "the location question")
        _ = try await settled(modal)
        await pastGuard()
        return modal
      }
      // Read from a live request: one that ended can't be granted once any more.
      let probe = try await askLocation()
      guard case .permission(let fresh, _) = probe else { try ctx.fail("not a site's permission") }
      let once = fresh.canAllowOnce
      fresh.dismissUnseen()
      app.modals.remove(id: probe.id)
      if once {
        let lasting: [(String, String, String, ContentSettingValue)] = [("Always allow", "promptModal.button.Allow once.more", "promptModal.button.Allow once.list.2", .allow),
                                                                        ("Never allow", "promptModal.button.Don't allow.more", "promptModal.button.Don't allow.list.0", .block)]
        for (name, control, row, value) in lasting {
          let asked = try await askLocation()
          try await AgentDialogE2E.pick(ctx, w, control: control, row: row)
          try await ctx.waitUntil("\(name) answered it", timeout: 10) { !app.modals.owns(asked.id) }
          ctx.expectEqual(kept(), value, "\(name) is kept as the site's setting")
          try ctx.forgetSitePermissions([.geolocation])
        }
        let asked = try await askLocation()
        await click(try ctx.unwrap(E2EViewFrames.frame("promptModal.button.Don't allow", in: w), "its Don't allow"))
        try await ctx.waitUntil("Don't allow answered it", timeout: 10) { !app.modals.owns(asked.id) }
        ctx.expect(kept() != .block && kept() != .allow, "Don't allow keeps nothing: asked again next visit", "\(kept())")
        try ctx.forgetSitePermissions([.geolocation])
      } else {
        // No ⌄ here: Always allow is its main answer, kept; Not now keeps nothing.
        let none = PromptCopy.permissionAnswers(canAllowOnce: false)
        let asked = try await askLocation()
        await click(try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(none.allowTitle)", in: w), "its \(none.allowTitle)"))
        try await ctx.waitUntil("\(none.allowTitle) answered it", timeout: 10) { !app.modals.owns(asked.id) }
        ctx.expectEqual(kept(), .allow, "\(none.allowTitle) is kept as the site's setting")
        try ctx.forgetSitePermissions([.geolocation])
        let again = try await askLocation()
        await click(try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(none.refuseTitle)", in: w), "its \(none.refuseTitle)"))
        try await ctx.waitUntil("\(none.refuseTitle) answered it", timeout: 10) { !app.modals.owns(again.id) }
        ctx.expect(kept() != .block && kept() != .allow, "\(none.refuseTitle) keeps nothing", "\(kept())")
        try ctx.forgetSitePermissions([.geolocation])
      }

      // 6c. An app's Always open (in Open <App> ⌄) is kept: the engine is told to remember it; Cancel and Open aren't.
      // (The list's ticked first row is the main answer already chosen: picking it changes nothing, so Open is the button.)
      for (row, expected) in [(nil as String?, "cancel false"), ("open", "open false"), ("promptModal.button.Open Mail.list.2", "open true")] {
        let launcher = RecordingProtocol()
        let opens = ModalPresenter.Modal.externalProtocol(launcher)
        app.modals.present(opens, for: tabID)
        try await ctx.waitUntil("the open-app card", timeout: 5) { frame("card", opens) != nil }
        _ = try await settled(opens)
        await pastGuard()
        let name = PromptCopy.appName(at: NSWorkspace.shared.urlForApplication(toOpen: launcher.url)) ?? "another app"
        let list = row.flatMap { $0 == "open" ? nil : $0.replacingOccurrences(of: "Open Mail", with: "Open \(name)") }
        if let list {
          try await AgentDialogE2E.pick(ctx, w, control: "promptModal.button.Open \(name).more", row: list)
        } else {
          let title = row == nil ? "Cancel" : "Open \(name)"
          await click(try ctx.unwrap(E2EViewFrames.frame("promptModal.button.\(title)", in: w), "its \(title)"))
        }
        try await ctx.waitUntil("answered", timeout: 5) { !launcher.answers.isEmpty }
        ctx.expectEqual(launcher.answers, [expected], "\(list ?? "Cancel") tells the engine \(expected)")
        app.modals.remove(id: opens.id)
      }

      // 7. A device chooser: the arrow keys go to the page, never pick a device; ✕ closes it.
      let chooser = StandInChooser()
      chooser.state = DeviceChooserState(title: "example.com wants to connect", options: [.init(name: "E2E Key"), .init(name: "E2E Pad")])
      let device = ModalPresenter.Modal.deviceChooser(chooser)
      app.modals.present(device, for: tabID)
      try await ctx.waitUntil("the chooser's card", timeout: 5) { frame("card", device) != nil }
      _ = try await settled(device)
      await ctx.sleep(0.4)
      ctx.capture(w, "corner-device")
      await E2EInput.click(at: try await ctx.windowPoint(for: "#plain", handle: b), in: w)
      await E2EInput.press(.downArrow, in: w)
      await E2EInput.press(.returnKey, in: w)
      await ctx.sleep(0.5)
      // Whether the page saw the arrow is the shell's (Dew's own arrow keys); the card takes none of them.
      ctx.log("the page's keys after ↓ and Return: \(await keys())")
      ctx.expect(chooser.answers.isEmpty && app.modals.owns(device.id), "no key picks or answers", "\(chooser.answers)")
      await pastGuard()
      await click(try ctx.unwrap(frame("dismiss", device), "its ✕"))
      ctx.expectEqual(chooser.answers, ["dismiss"], "✕ is its safe answer")

      // 7b. A site asking to open its files again lists every one before it offers every visit (in a well
      // that scrolls inside the card), and its three answers sit in one row: this time, with every visit in its list.
      let restore = StandInFileQuestion(kind: .restore, files: (1...12).map {
        FileAccessFile(path: "/Users/e2e/Notes/Chapter \($0).md", name: "Chapter \($0).md", isDirectory: false, access: .read)
      })
      let restoring = ModalPresenter.Modal.fileAccess(restore)
      app.modals.present(restoring, for: tabID)
      try await ctx.waitUntil("the files card", timeout: 5) { frame("card", restoring) != nil }
      _ = try await settled(restoring)
      let well = try ctx.unwrap(E2EViewFrames.frame("promptModal.fileAccess.files", in: w), "its list of files")
      let restoreCard = try ctx.unwrap(frame("card", restoring), "its card")
      ctx.expect(restoreCard.contains(well), "the list inside the card", "\(well) in \(restoreCard)")
      // Twelve 12 pt lines need more than the well's 160: it scrolls inside, not cut at the body's end.
      ctx.expect(well.height >= 150 && well.height <= 161, "the list at the well's full height, scrolling inside", "\(well.height)")
      ctx.expect(E2EViewFrames.frame("promptModal.button.Allow this time", in: w) != nil
                   && E2EViewFrames.frame("promptModal.button.Don't allow", in: w) != nil, "this time and Don't allow in its row")
      ctx.capture(w, "corner-files-restore")
      await pastGuard()
      await click(try ctx.unwrap(frame("dismiss", restoring), "its ✕"))
      ctx.expectEqual(restore.answers, [.dismiss], "✕ is its safe answer")

      // 8. A dialog, a sign-in and a passkey stay centred; the corner gives way to them, its input with it.
      _ = try await ctx.js(b, "(document.getElementById('locate').click(), 1)")
      try await ctx.waitUntil("the location card again", timeout: 10) { corner(isLocation).flatMap { frame("card", $0) } != nil }
      let again = try ctx.unwrap(corner(isLocation), "the location question")
      let spot = try await settled(again)
      let layer = try ctx.unwrap(app.services.needsYou.cornerLayers.allObjects.first { $0.window === w }, "the corner layer")
      @MainActor func takesClick(at rect: CGRect) -> Bool {
        layer.hitTest(layer.superview?.convert(NSPoint(x: rect.midX, y: rect.midY), from: nil) ?? .zero) != nil
      }
      ctx.expect(takesClick(at: spot), "the card takes clicks in its frame")
      _ = try await ctx.js(b, "(setTimeout(() => { window.__confirm = confirm('Stay?') }, 0), 1)")
      try await ctx.waitUntil("the dialog, centred", timeout: 5) { if case .jsDialog? = app.modals.current { true } else { false } }
      try await ctx.waitUntil("the corner gives way", timeout: 3) { frame("card", again) == nil && !takesClick(at: spot) }
      ctx.expect(app.modals.owns(again.id), "the location question still waits under it")
      app.modals.dismiss()
      try await ctx.waitUntil("back once the dialog is answered", timeout: 5) { frame("card", again) != nil }
      for (name, modal) in [("sign-in", ModalPresenter.Modal.httpAuth(StandInAuth())), ("passkey", .passkey(StandInPasskey()))] {
        app.modals.present(modal, for: tabID)
        ctx.expect(app.modals.current?.id == modal.id && !app.modals.isInCorner(modal), "a \(name) is centred")
        try await ctx.waitUntil("the corner gives way to the \(name)", timeout: 3) { frame("card", again) == nil }
        app.modals.remove(id: modal.id)
      }
      // Taken down as Dew's own uncounted no: three dismissals of the fixtures' site would have Chromium stop it asking
      // (its embargo), and every fixture shares that site with the next tests.
      if case .permission(let r, _) = again { r.dismissUnseen() }
      app.modals.remove(id: again.id)
    }
  }
}

/// A device chooser's stand-in: `onClose` as the engine fires it when its page stops asking; its answers are recorded.
@MainActor
final class StandInChooser: DeviceChooserRequest {
  var state = DeviceChooserState(title: "example.com wants to connect", options: [.init(name: "E2E Key")])
  var onChange: (@MainActor () -> Void)?
  var onClose: (@MainActor () -> Void)?
  var answers: [String] = []
  func select(_ indices: [Int]) { answers.append("select \(indices)") }
  func cancel() { answers.append("cancel") }
  func dismiss() { answers.append("dismiss") }
  func rescan() {}
}

/// A file question's stand-in: a site asking to change a folder's files (or another kind, other files).
@MainActor
private final class StandInFileQuestion: FileAccessQuestion {
  let kind: FileAccessQuestionKind
  let origin = URL(string: "https://example.com")
  let files: [FileAccessFile]
  let isDirectory: Bool
  init(kind: FileAccessQuestionKind = .access,
       files: [FileAccessFile] = [FileAccessFile(path: "/Users/e2e/Project", name: "Project", isDirectory: true, access: .readwrite)]) {
    self.kind = kind
    self.files = files
    self.isDirectory = files.first?.isDirectory ?? false
  }
  var onClose: (@MainActor () -> Void)?
  var answers: [FileAccessAnswer] = []
  func respond(_ answer: FileAccessAnswer) { answers.append(answer) }
}

extension UISuites {
  /// A page's questions move between the main window and its mini-window (`ModalPresenter.take` / `present`): a chooser
  /// its page stops asking goes from wherever it shows then.
  func addSiteDeviceMoveTests(_ s: E2ESuite) {
    s.test("prompts: a device chooser that moved to another window's questions goes when its page stops asking", requires: []) { ctx in
      let main = ModalPresenter()
      let mini = ModalPresenter()
      let tab = UUID()
      let chooser = StandInChooser()
      main.present(.deviceChooser(chooser), for: tab)
      for modal in main.take(for: tab) { mini.present(modal, for: tab) }
      ctx.expect(main.all.isEmpty && !mini.all.isEmpty, "it moved with its page")
      ctx.expect(mini.current == nil && mini.isInCorner(.deviceChooser(chooser)), "a corner card in the mini-window too")
      chooser.onClose?()
      ctx.expect(mini.all.isEmpty && main.all.isEmpty, "the page stopped asking: it is gone from the window it moved to")
    }

    // A pop-up's questions stay on it; once it goes, what its page asked meanwhile is at the top right.
    s.test("prompts: a question asked while its page's pop-up is up moves to the top right once the pop-up goes", requires: []) { ctx in
      let presenter = ModalPresenter()
      let tab = UUID()
      let popup = MockBrowserEngine().createBrowser(BrowserConfig(initialURL: URL(string: "about:blank")))
      presenter.present(.popup(popup, sourceTabID: tab), for: tab)
      let chooser = ModalPresenter.Modal.deviceChooser(StandInChooser())
      presenter.present(chooser, for: tab)
      ctx.expect(!presenter.isInCorner(chooser), "centred with the pop-up while it's up")
      // The pop-up going to another document takes its document's open-app question with
      // it, through the runtime's hook as the app wires it (`onPopupDocumentLoadStarted`; TabRuntimeTests checks the
      // runtime calls it once per pop-up document), in a window's own questions: answered Cancel, once.
      if let app = (NSApp.delegate as? AppDelegate)?.appState, let hook = app.runtime.onPopupDocumentLoadStarted {
        let earlier = StandInPopupProtocol(popup: popup)
        let earlierModal = ModalPresenter.Modal.externalProtocol(earlier)
        app.modals.present(earlierModal, for: tab)
        ctx.onCleanup { app.modals.remove(id: earlierModal.id) }
        hook(popup)
        hook(popup)
        ctx.expect(!app.modals.owns(earlierModal.id), "the pop-up's earlier document's open-app question went when it navigated")
        ctx.expectEqual(earlier.answers, ["cancel"], "answered Cancel, exactly once")
      } else {
        try ctx.fail("the app's pop-up document hook isn't wired")
      }
      // An open-app question the pop-up itself asked goes with it, never to the opener's corner.
      let launcher = StandInPopupProtocol(popup: popup)
      let opens = ModalPresenter.Modal.externalProtocol(launcher)
      presenter.present(opens, for: tab)
      presenter.dismissPopup(popup)
      ctx.expect(presenter.isInCorner(chooser) && presenter.current == nil, "at the top right once it went, nothing centred")
      ctx.expect(presenter.owns(chooser.id), "still asking")
      ctx.expect(!presenter.owns(opens.id), "the pop-up's own open-app question went with it")
      ctx.expectEqual(launcher.answers, ["cancel"], "answered Cancel, never opened")
    }

    // The rule for page permissions: dew never allows one, whoever runs it.
    // A device and the person's files are theirs to give too: dew dialog accept (or allow / ok / yes) exits 15, dew
    // dialog ask isn't for them yet, and nothing is answered.
    s.test("prompts: dew can't give a site a device or the person's files: dew dialog accept exits 15",
           timeout: 90, requires: [.shellDriver, .fixtures, .realEngine]) { [self] ctx in
      let (d, _) = try await ctx.shell()
      let delegate = try ctx.unwrap(NSApp.delegate as? AppDelegate, "app delegate")
      let app = try ctx.unwrap(delegate.appState, "app state")
      let (dewArgs, _) = try await dewTool(ctx, delegate)
      let ws = await d.e2eCreateWorkspace(title: "Devices for dew")
      ctx.onCleanup { await d.e2eDeleteWorkspace(id: ws) }
      await d.e2eSelectWorkspace(id: ws)
      let opened = await dewArgs(["open", try ctx.fixture("/dialogs/devices.html").absoluteString, "--wait", "--timeout", "15"])
      try ctx.require(opened.status == 0, "dew open", opened.stderr)
      let tabID = try ctx.unwrap(app.activeTabID, "the page's tab")
      let chooser = StandInChooser()
      let files = StandInFileQuestion()
      ctx.onCleanup { _ = app.modals.take(for: tabID) }
      for (label, modal, answered) in [("device chooser", ModalPresenter.Modal.deviceChooser(chooser), { !chooser.answers.isEmpty }),
                                       ("file question", ModalPresenter.Modal.fileAccess(files), { !files.answers.isEmpty })] {
        try await ctx.step(label) {
          app.modals.present(modal, for: tabID)
          for verb in ["accept", "allow", "yes"] {
            let r = await dewArgs(["dialog", verb])
            ctx.expect(r.status == DewPermissionPrompts.personOnlyCode && r.stderr.contains("only the person"),
                       "dew dialog \(verb) is refused: exit 15", "\(r.status) \(r.stderr)")
          }
          let picked = await dewArgs(["dialog", "accept", "E2E Key"])
          ctx.expectEqual(picked.status, DewPermissionPrompts.personOnlyCode, "naming a device doesn't pick it either")
          let asked = await dewArgs(["dialog", "ask"])
          ctx.expect(asked.status != 0 && asked.stderr.contains("they answer it in Dew"), "dew dialog ask isn't for it yet", asked.stderr)
          ctx.expect(!answered() && app.modals.all.last?.id == modal.id, "nothing was answered and it's still up")
          _ = app.modals.take(for: tabID)
        }
      }
    }
  }
}

/// An open-app question whose answers are recorded with whether the engine is told to keep them: `open true` for
/// Always open.
@MainActor private final class RecordingProtocol: ExternalProtocolRequest {
  let url = URL(string: "mailto:someone@example.com")!
  let origin = URL(string: "https://example.com")
  let userGesture = true
  var answers: [String] = []
  func respond(open: Bool, remember: Bool) { answers.append("\(open ? "open" : "cancel") \(remember)") }
}

/// An open-app question a page's pop-up asked.
@MainActor private final class StandInPopupProtocol: ExternalProtocolRequest {
  let url = URL(string: "mailto:someone@example.com")!
  let origin = URL(string: "https://example.com")
  let userGesture = false
  weak var askingPopup: (any BrowserHandle)?
  var answers: [String] = []
  init(popup: any BrowserHandle) { askingPopup = popup }
  func respond(open: Bool, remember: Bool) { answers.append(open ? "open" : "cancel") }
}
