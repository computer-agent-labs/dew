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
    s.test("prompts: a site's device chooser is Dew's, over its page; dismissing it fails the site's request (patch 0018)",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      if DewEngineBootstrap.diagnostics(ctx.engine)["siteQuestions"] as? Bool != true {
        try ctx.envBlocked("this engine has no Chromium patch 0018 (device choosers and file access questions)")
      }
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let tree = try await ctx.workspace(d, "Devices", tree: [("p", [])], urls: [try ctx.fixture("/dialogs/devices.html")])
      try await ctx.clickRow(d, w, tree["p"])
      let b = try await ctx.readyBrowser(d, w, tree["p"])
      ctx.onCleanup { while app.modals.current != nil { app.modals.dismiss() } }
      @MainActor func chooser() -> (any DeviceChooserRequest)? {
        if case .deviceChooser(let r)? = app.modals.current { return r } else { return nil }
      }
      _ = try await ctx.js(b, "(document.getElementById('usb').click(), true)", userGesture: true)
      try await ctx.waitUntil("Dew's device chooser shows", timeout: 10) { chooser() != nil }
      let state = try ctx.unwrap(chooser()?.state, "chooser state")
      ctx.expect(!state.title.isEmpty, "it has Chromium's title", state.title)
      await ctx.sleep(0.4)
      ctx.capture(w, "device-chooser")
      app.modals.dismiss()
      let r = try await ctx.waitForJS(b, "window.__result.usb", timeout: 10)
      ctx.expect(r["ok"].bool == false && r["error"].string == "NotFoundError", "dismissed: the site's request fails", r.brief())
      ctx.expect(app.modals.current == nil, "nothing is left over the page")
    }
  }
}

/// A device chooser's stand-in: `onClose` as the engine fires it when its page stops asking; its answers are recorded.
@MainActor
private final class StandInChooser: DeviceChooserRequest {
  var state = DeviceChooserState(title: "example.com wants to connect", options: [.init(name: "E2E Key")])
  var onChange: (@MainActor () -> Void)?
  var onClose: (@MainActor () -> Void)?
  var answers: [String] = []
  func select(_ indices: [Int]) { answers.append("select \(indices)") }
  func cancel() { answers.append("cancel") }
  func dismiss() { answers.append("dismiss") }
  func rescan() {}
}

/// A file question's stand-in: a site asking to change a folder's files.
@MainActor
private final class StandInFileQuestion: FileAccessQuestion {
  let kind = FileAccessQuestionKind.access
  let origin = URL(string: "https://example.com")
  let files = [FileAccessFile(path: "/Users/e2e/Project", name: "Project", isDirectory: true, access: .readwrite)]
  let isDirectory = true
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
      ctx.expect(main.current == nil && mini.current != nil, "it moved with its page")
      chooser.onClose?()
      ctx.expect(mini.current == nil && main.current == nil, "the page stopped asking: it is gone from the window it moved to")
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
          ctx.expect(!answered() && app.modals.current?.id == modal.id, "nothing was answered and it's still up")
          _ = app.modals.take(for: tabID)
        }
      }
    }
  }
}
