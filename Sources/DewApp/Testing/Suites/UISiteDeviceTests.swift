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
    s.test("prompts: a site's device chooser is Dew's, its page's card; dismissing it fails the site's request (patch 0018)",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      if DewEngineBootstrap.diagnostics(ctx.engine)["siteQuestions"] as? Bool != true {
        try ctx.envBlocked("this engine has no Chromium patch 0018 (device choosers and file access questions)")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Devices", tree: [("p", [])], urls: [try ctx.fixture("/dialogs/devices.html")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"])
      ctx.onCleanup { while app.cards.top != nil { app.cards.topList.dismiss() } }
      @MainActor func chooser() -> (any DeviceChooserRequest)? {
        if case .deviceChooser(let r)? = app.cards.top { return r } else { return nil }
      }
      _ = try await ctx.js(b, "(document.getElementById('usb').click(), true)", userGesture: true)
      try await ctx.waitUntil("Dew's device chooser shows", timeout: 10) { chooser() != nil }
      let state = try ctx.unwrap(chooser()?.state, "chooser state")
      ctx.expect(!state.title.isEmpty, "it has Chromium's title", state.title)
      await ctx.sleep(0.4)
      ctx.capture(w, "device-chooser")
      app.cards.topList.dismiss()
      let r = try await ctx.waitForJS(b, "window.__result.usb", timeout: 10)
      ctx.expect(r["ok"].bool == false && r["error"].string == "NotFoundError", "dismissed: the site's request fails", r.brief())
      ctx.expect(app.cards.top == nil, "nothing is left over the page")
    }
  }
}

extension UISuites {
  /// A page's permission, camera, open-app, device and files questions are its own cards (`PageCards`),
  /// centred over the page in the modals' layout (one row of buttons against the card's right edge, the main answer
  /// rightmost); the window's top right is the agents' questions' only.
  func addPageQuestionCardTests(_ s: E2ESuite) {
    s.test("prompts: a site's permission, camera, open-app, device and files questions are their page's cards, centred over the page with one row of buttons; What's New and an extension's popup wait; a dialog comes on top and the question waits under it",
           timeout: 180, requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      try ctx.forgetSitePermissions([.geolocation, .notifications])
      ctx.onCleanup {
        try? ctx.forgetSitePermissions([.geolocation, .notifications])
        try? ctx.forgetMediaPermission()
      }
      let tree = try await ctx.workspace(d, "Page questions", tree: [("p", [])], urls: [try ctx.fixture("/agent/permissions.html")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"], fixtureReady: false)
      try await ctx.waitForJS(b, "document.readyState === 'complete' && typeof window.__answers === 'object'", timeout: 15)
      let tabID = try ctx.unwrap(UUID(uuidString: tree["p"]), "the page")
      let questions = PageCards.presenter(for: tabID)
      // Taken down as Dew's own uncounted no: three dismissals of the fixtures' site would have Chromium stop it asking
      // (its embargo), and every fixture shares that site with the next tests.
      ctx.onCleanup {
        while let modal = questions.all.last {
          questions.remove(id: modal.id)
          if case .permission(let r, _) = modal { r.dismissUnseen() } else { ModalPresenter.answerDefault(modal) }
        }
      }
      try await ctx.env.ensureForeground(w)
      @MainActor func answer(_ name: String) async -> String { (try? await ctx.js(b, "__answers.\(name) || ''").string) ?? "" }
      @MainActor func button(_ title: String) -> CGRect? { E2EViewFrames.frame("promptModal.button.\(title)", in: w) }
      @MainActor func click(_ rect: CGRect) async { await E2EInput.click(at: NSPoint(x: rect.midX, y: rect.midY), in: w) }
      /// Its card once it stopped moving (read every 50 ms).
      @MainActor func settled() async throws -> CGRect {
        var last: CGRect?
        try await ctx.waitUntil("its card stops moving", timeout: 5, poll: 0.05) {
          let now = E2EViewFrames.frame("contentModal.card", in: w)
          defer { last = now }
          return now != nil && now == last
        }
        return try ctx.unwrap(last, "its card")
      }
      @MainActor func shows(_ matches: (ModalPresenter.Modal) -> Bool) -> Bool { questions.current.map(matches) == true }
      @MainActor func isLocation(_ modal: ModalPresenter.Modal) -> Bool {
        if case .permission(let r, _) = modal { return r.kinds.contains(.geolocation) } else { return false }
      }

      // 1. Location: its page's card, centred over the page; nothing over the window or at its top right.
      _ = try await ctx.js(b, "(document.getElementById('locate').click(), 1)")
      try await ctx.waitUntil("the location card", timeout: 10) { shows(isLocation) && E2EViewFrames.frame("contentModal.card", in: w) != nil }
      let location = try ctx.unwrap(questions.current, "the location question")
      guard case .permission(let request, _) = location else { try ctx.fail("not a site's permission") }
      let copy = PromptCopy.permissionAnswers(canAllowOnce: request.canAllowOnce)
      let card = try await settled()
      let page = try ctx.unwrap(b.view.superview.map { $0.convert(b.view.frame, to: nil) }, "the page's frame")
      // Centred on its pane's card layer: across the page, and inside it.
      ctx.expect(abs(card.midX - page.midX) <= 1 && page.contains(card), "centred over its page", "\(card) over \(page)")
      ctx.expect(app.modals.all.isEmpty && !questions.isInCorner(location), "its page's own: nothing over the window or at its top right")
      // What opens by itself over the window waits for it.
      ctx.expect(!AppDelegate.isFreeForWhatsNew(app), "What's New waits while it asks")
      ctx.expect(app.extensions?.isQuestionShowing() != false, "an extension's popup doesn't open by itself over it")
      // The modals' layout: one row against the card's right edge, the main answer rightmost; 300 to 460 pt wide.
      let allow = try ctx.unwrap(button(copy.allowTitle), "its \(copy.allowTitle)")
      let refuse = try ctx.unwrap(button(copy.refuseTitle), "its \(copy.refuseTitle)")
      ctx.expect(abs(allow.midY - refuse.midY) < 1 && allow.minX > refuse.maxX, "one row, the main answer rightmost", "\(refuse) \(allow)")
      ctx.expect(card.maxX - allow.maxX <= 21, "against the card's right edge", "\(allow) in \(card)")
      ctx.expect(card.width >= 299 && card.width <= 461, "300 to 460 wide", "\(card.width)")
      await ctx.sleep(0.3)
      ctx.capture(w, "page-card-location")

      // 2. A dialog comes on top in its page's list; the question waits under it and is back once it's answered.
      _ = try await ctx.js(b, "(setTimeout(() => { window.__confirm = confirm('Stay?') }, 0), 1)")
      try await ctx.waitUntil("the dialog, on top", timeout: 5) { shows { if case .jsDialog = $0 { true } else { false } } }
      ctx.expect(questions.owns(location.id), "the location question waits under it")
      _ = try await settled()
      await click(try ctx.unwrap(button("Cancel"), "the dialog's Cancel"))
      try await ctx.waitUntil("back once the dialog is answered", timeout: 5) { questions.current?.id == location.id }

      // 3. Its refusal answers it.
      _ = try await settled()
      await click(try ctx.unwrap(button(copy.refuseTitle), "its \(copy.refuseTitle)"))
      try await ctx.waitUntil("\(copy.refuseTitle) answered it", timeout: 10) { await answer("locate") == "error 1" }
      ctx.expect(questions.all.isEmpty, "the card went")

      // 4. The camera, the same card; its refusal turns it down.
      _ = try await ctx.js(b, "(document.getElementById('camera').click(), 1)")
      try await ctx.waitUntil("the camera card, or an answer", timeout: 10) {
        let said = await answer("camera")
        return shows { if case .mediaCapture = $0 { true } else { false } } || !said.isEmpty
      }
      if shows({ if case .mediaCapture = $0 { true } else { false } }) {
        let cameraCard = try await settled()
        ctx.expect(abs(cameraCard.midX - page.midX) <= 1, "centred over its page too", "\(cameraCard)")
        ctx.capture(w, "page-card-camera")
        await click(try ctx.unwrap(button("Don't allow") ?? button("Not now"), "its refusal"))
        try await ctx.waitUntil("turned down", timeout: 10) { await answer("camera") == "NotAllowedError" }
      } else {
        ctx.log("no camera question on this Mac: \(await answer("camera"))")
      }

      // 5. Notifications: its main answer allows.
      _ = try await ctx.js(b, "(document.getElementById('notify').click(), 1)")
      try await ctx.waitUntil("the notifications card", timeout: 10) {
        shows { if case .permission(let r, _) = $0 { r.kinds.contains(.notifications) } else { false } } && E2EViewFrames.frame("contentModal.card", in: w) != nil
      }
      guard case .permission(let notifyRequest, _)? = questions.current else { try ctx.fail("not a site's permission") }
      _ = try await settled()
      let allowTitle = PromptCopy.permissionAnswers(canAllowOnce: notifyRequest.canAllowOnce).allowTitle
      await click(try ctx.unwrap(button(allowTitle), "its \(allowTitle)"))
      try await ctx.waitUntil("allowed", timeout: 10) { await answer("notify") == "granted" }
      ctx.expect(questions.all.isEmpty, "answered once, the card went")
      try ctx.forgetSitePermissions([.notifications])

      // 6. Opening another app: Cancel and Go! tell the engine.
      for (title, expected) in [("Cancel", "cancel false"), ("Go!", "open false")] {
        let launcher = RecordingProtocol()
        let opens = ModalPresenter.Modal.externalProtocol(launcher)
        questions.present(opens, for: tabID)
        try await ctx.waitUntil("the open-app card", timeout: 5) { button(title) != nil }
        _ = try await settled()
        await click(try ctx.unwrap(button(title), "its \(title)"))
        try await ctx.waitUntil("answered", timeout: 5) { !launcher.answers.isEmpty }
        ctx.expectEqual(launcher.answers, [expected], "\(title) tells the engine \(expected)")
        questions.remove(id: opens.id)
      }

      // 7. A device chooser: Cancel is its safe answer.
      let chooser = StandInChooser()
      chooser.state = DeviceChooserState(title: "example.com wants to connect", options: [.init(name: "E2E Key"), .init(name: "E2E Pad")])
      questions.present(.deviceChooser(chooser), for: tabID)
      try await ctx.waitUntil("the chooser's card", timeout: 5) { button(chooser.state.cancelLabel) != nil }
      _ = try await settled()
      ctx.capture(w, "page-card-device")
      await click(try ctx.unwrap(button(chooser.state.cancelLabel), "its \(chooser.state.cancelLabel)"))
      ctx.expectEqual(chooser.answers, ["cancel"], "Cancel is its safe answer")

      // 8. A site asking to open its files again: its three answers, the card no wider than 460.
      let restore = StandInFileQuestion(kind: .restore, files: (1...12).map {
        FileAccessFile(path: "/Users/e2e/Notes/Chapter \($0).md", name: "Chapter \($0).md", isDirectory: false, access: .read)
      })
      questions.present(.fileAccess(restore), for: tabID)
      try await ctx.waitUntil("the files card", timeout: 5) { button("Allow this time") != nil }
      let restoreCard = try await settled()
      ctx.expect(button("Allow on every visit") != nil && button("Don't allow") != nil, "every visit, this time and Don't allow")
      ctx.expect(restoreCard.width <= 461, "no wider than 460", "\(restoreCard.width)")
      ctx.capture(w, "page-card-files-restore")
      await click(try ctx.unwrap(button("Don't allow"), "its Don't allow"))
      ctx.expectEqual(restore.answers, [.deny], "Don't allow answers it")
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
  /// A page's questions are its own (`PageCards`): a chooser its page stops asking goes, wherever the page shows then.
  func addSiteDeviceMoveTests(_ s: E2ESuite) {
    s.test("prompts: a device chooser goes when its page stops asking", requires: []) { ctx in
      let list = ModalPresenter()
      let tab = UUID()
      let chooser = StandInChooser()
      list.present(.deviceChooser(chooser), for: tab)
      ctx.expect(list.current != nil, "it shows")
      chooser.onClose?()
      ctx.expect(list.current == nil, "the page stopped asking: it is gone")
    }

    // A pop-up's questions stay on it; once it goes, what its page asked meanwhile is the page's next
    // card, centred over the page (`PageCards`).
    s.test("prompts: a question asked while its page's pop-up is up is the page's next card once the pop-up goes", requires: []) { ctx in
      let presenter = ModalPresenter()
      let tab = UUID()
      let popup = MockBrowserEngine().createBrowser(BrowserConfig(initialURL: URL(string: "about:blank")))
      presenter.present(.popup(popup, sourceTabID: tab), for: tab)
      let chooser = ModalPresenter.Modal.deviceChooser(StandInChooser())
      presenter.present(chooser, for: tab)
      ctx.expect(!presenter.isInCorner(chooser), "centred with the pop-up while it's up")
      // The pop-up going to another document takes its document's open-app question with it, through the runtime's
      // hook as the app wires it (`onPopupDocumentLoadStarted`; TabRuntimeTests checks the runtime calls it once per
      // pop-up document), in its page's own cards: answered Cancel, once.
      if let app = (NSApp.delegate as? AppDelegate)?.appState, let hook = app.runtime.onPopupDocumentLoadStarted {
        let earlier = StandInPopupProtocol(popup: popup)
        let earlierModal = ModalPresenter.Modal.externalProtocol(earlier)
        let pageCards = PageCards.presenter(for: tab)
        pageCards.present(earlierModal, for: tab)
        ctx.onCleanup { pageCards.remove(id: earlierModal.id) }
        hook(popup)
        hook(popup)
        ctx.expect(!pageCards.owns(earlierModal.id), "the pop-up's earlier document's open-app question went when it navigated")
        ctx.expectEqual(earlier.answers, ["cancel"], "answered Cancel, exactly once")
      } else {
        try ctx.fail("the app's pop-up document hook isn't wired")
      }
      // An open-app question the pop-up itself asked goes with it, never left over its opener.
      let launcher = StandInPopupProtocol(popup: popup)
      let opens = ModalPresenter.Modal.externalProtocol(launcher)
      presenter.present(opens, for: tab)
      presenter.dismissPopup(popup)
      ctx.expect(presenter.current?.id == chooser.id && !presenter.isInCorner(chooser), "the page's next card once it went, centred")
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
      let pageCards = PageCards.presenter(for: tabID)
      ctx.onCleanup { _ = pageCards.take() }
      for (label, modal, answered) in [("device chooser", ModalPresenter.Modal.deviceChooser(chooser), { !chooser.answers.isEmpty }),
                                       ("file question", ModalPresenter.Modal.fileAccess(files), { !files.answers.isEmpty })] {
        try await ctx.step(label) {
          pageCards.present(modal, for: tabID)
          for verb in ["accept", "allow", "yes"] {
            let r = await dewArgs(["dialog", verb])
            ctx.expect(r.status == DewPermissionPrompts.personOnlyCode && r.stderr.contains("only the person"),
                       "dew dialog \(verb) is refused: exit 15", "\(r.status) \(r.stderr)")
          }
          let picked = await dewArgs(["dialog", "accept", "E2E Key"])
          ctx.expectEqual(picked.status, DewPermissionPrompts.personOnlyCode, "naming a device doesn't pick it either")
          let asked = await dewArgs(["dialog", "ask"])
          ctx.expect(asked.status != 0 && asked.stderr.contains("they answer it in Dew"), "dew dialog ask isn't for it yet", asked.stderr)
          ctx.expect(!answered() && pageCards.current?.id == modal.id, "nothing was answered and it's still up")
          _ = pageCards.take()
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
