#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

private final class Seen { var windows: Set<String> = []; var watching = true }
/// The version whose new permissions the test saw (and Dew's prompt showed): what Allow grants.
private final class ShownVersion { var value: String? }

/// Dew never shows Chromium's UI. An extension whose update asks for more (uBlock Origin Lite asking
/// to "Read and change all your data on all websites") is turned off by Chrome behind its own bubble, hidden in Dew,
/// so it would just stay off. Dew says so and asks.
extension UISuites {
  func addExtensionPermissionsTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .realEngine]

    s.test("extensions: an update asking for new permissions turns the extension off in Dew's own UI — a toast, its tile says \"Needs your OK\", a click shows Dew's prompt with what it asks for, and Allow turns it on with no Chrome window; its own request to be removed is Dew's prompt too",
           timeout: 180, requires: shell) { ctx in
      let (d, w) = try await ctx.shell()
      // A page of its own, shown: the popup steps open the extension's popup on the active page (`togglePopup` says "Open
      // a page first" without one). Left to earlier tests, it failed whenever the run before it left no page open.
      let page = try await ctx.workspace(d, "Extension permissions", tree: [("page", [])])
      await d.e2eSelectTab(id: page["page"])
      _ = try await ctx.readyBrowser(d, w, page["page"])
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let extensions = try ctx.unwrap(system.extensions, "extensions system")
      let model = extensions.model
      let env = system.env

      // A packed probe updating from a server of the test's own (Chrome checks packed extensions' updates only).
      let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-e2e-crx-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
      let server = FixtureServer(root: scratch)
      try server.start()
      let crx = try SelfTestCRX()
      let id = crx.extensionID
      let shown = ShownVersion()
      ctx.onCleanup {
        env.modals.dismiss()
        if app.rightPanel.sideViewType == .extensions { system.env.context.toggleSideView(.extensions) }
        if model.info(id) != nil { try? await model.uninstall(id) }
        server.stop()
        try? FileManager.default.removeItem(at: scratch)
      }
      let updateURL = server.baseURL.appendingPathComponent("updates.xml")
      let v1 = scratch.appendingPathComponent("probe-1.0.crx")
      // With an icon of its own: Dew's prompts below show its picture, which must sit in the card's icon box.
      try crx.pack(SelfTestCRX.permissionsProbe(version: "1.0", hosts: [], updateURL: updateURL, icon: true), scratch: scratch).write(to: v1)
      let v2 = try crx.pack(SelfTestCRX.permissionsProbe(version: "2.0", hosts: ["<all_urls>"], updateURL: updateURL, icon: true), scratch: scratch)

      try await ctx.step("version 1 installs, on everywhere") {
        let (installed, error) = await DewEngineBootstrap.installCRX(ctx.engine, at: v1)
        ctx.expectEqual(installed, id, "installed as the key's id (\(error ?? "no error"))")
        try await ctx.waitUntil("Dew lists it, active everywhere", timeout: 10) {
          model.info(id)?.isEnabled == true && model.onProfiles(id).count == model.profileIDs.count
        }
        // A dropped CRX gets Chrome's "added" bubble (a test-only path: Dew's own installs are the Web Store's, whose
        // post-install UI is off). Closed, as the `extpermissions` self-test does, so the steps below see only what the
        // update and Dew's answers bring.
        @MainActor func chromeWindows() -> [NSWindow] {
          NSApp.windows.filter { NSStringFromClass(type(of: $0)).contains("NativeWidgetMacNSWindow") && $0.isVisible
            && $0.alphaValue > 0.05 && !DewEngineBootstrap.isGhostWindow($0) }
        }
        _ = await ctx.poll(timeout: 5, interval: 0.1) { !chromeWindows().isEmpty }
        for win in chromeWindows() {
          ctx.log("after the drop install: \(Int(win.frame.width))x\(Int(win.frame.height)) \"\(win.title)\" (closed)")
          win.close()
        }
      }

      try await ctx.step("version 2 asks for every site: Chrome turns it off, Dew says so once") {
        server.serve("/probe-2.0.crx", data: v2, type: "application/x-chrome-extension")
        server.serve("/updates.xml", data: SelfTestCRX.updateManifest(id: id, version: "2.0", crxURL: server.baseURL.appendingPathComponent("probe-2.0.crx")),
                     type: "text/xml")
        let error = await DewEngineBootstrap.checkExtensionUpdates(ctx.engine)
        try await ctx.waitUntil("it needs the user's OK", timeout: 30, poll: 0.5) {
          await ctx.engine.extensions.refresh()
          extensions.model.reloadInstalled()
          return model.info(id)?.needsPermissionApproval == true
        }
        shown.value = model.info(id)?.version  // when its new permissions are seen
        ctx.log("update check: \(error ?? "ok"), new: \(model.info(id)?.newPermissions ?? []) in \(shown.value ?? "?")")
        ctx.expectEqual(model.info(id)?.newPermissions, ["Read and change all your data on all websites"], "what it asks for, in plain words")
        ctx.expect(model.info(id)?.isEnabled == false, "off")
        try await ctx.waitUntil("the toast says it's off", timeout: 5) {
          app.toasts.visibleToasts.contains { $0.id == "extension.newPermissions.\(id)" }
        }
        _ = ctx.capture(w, "needs-permissions-toast")
      }

      try await ctx.step("the manager's tile says so, and a click shows Dew's prompt") {
        if app.rightPanel.sideViewType != .extensions || !app.rightPanel.showing { env.run(.toggleExtensionsManager) }
        try await ctx.waitUntil("the tile's \"Needs your OK\"", timeout: 5) {
          E2EViewFrames.frame("extension.tile.needsPermissions.\(id)", in: w) != nil
        }
        _ = ctx.capture(w, "needs-permissions-manager")
        let tile = try ctx.unwrap(E2EViewFrames.frame("extension.tile.\(id)", in: w), "the tile")
        await E2EInput.click(at: NSPoint(x: tile.midX, y: tile.midY), in: w)
        try await ctx.waitUntil("Dew's prompt", timeout: 5) { env.modals.modal == .extensionPermissionsPrompt(extensionID: id) }
        try await ctx.waitUntil("its list of what the update asks for", timeout: 3) {
          E2EViewFrames.frame("extension.permissionsPrompt.list", in: w) != nil
        }
        // Its three answers in one row, never stacked: Not now on the left edge, Remove and Allow and turn on against the
        // right (a name too long for the row says just "Remove").
        let allow = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.Allow and turn on", in: w), "its Allow and turn on")
        let notNow = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.Not now", in: w), "its Not now")
        let name = model.info(id)?.name ?? ""
        let remove = try ctx.unwrap(E2EViewFrames.frame("promptModal.button.Remove \(name)", in: w)
          ?? E2EViewFrames.frame("promptModal.button.Remove", in: w), "its Remove")
        ctx.expect(abs(allow.midY - remove.midY) < 1 && abs(remove.midY - notNow.midY) < 1, "one row, never stacked",
                   "\(notNow) \(remove) \(allow)")
        ctx.expect(notNow.maxX < remove.minX && remove.maxX < allow.minX, "Not now, Remove, Allow and turn on",
                   "\(notNow) \(remove) \(allow)")
        Self.expectPictureInIconBox(ctx, w, "the permissions prompt")
        _ = ctx.capture(w, "needs-permissions-prompt")
      }

      try await ctx.step("Allow turns it on: Chrome's re-enable question is answered by the engine, no Chrome window seen") {
        let seen = Seen()
        Task { @MainActor in
          while seen.watching {
            for win in NSApp.windows where NSStringFromClass(type(of: win)).contains("NativeWidgetMacNSWindow") && win.isVisible
              && win.alphaValue > 0.05 && !DewEngineBootstrap.isGhostWindow(win) {
              seen.windows.insert("\(Int(win.frame.width))x\(Int(win.frame.height)) \"\(win.title)\" \(SelfTestRunner.axTexts(win).prefix(6))")
            }
            try? await Task.sleep(for: .milliseconds(50))
          }
        }
        // What "Allow and turn on" runs: the version whose permissions were seen.
        extensions.answerNewPermissions(id, allow: true, version: shown.value)
        try await ctx.waitUntil("on, nothing left to approve", timeout: 20, poll: 0.3) {
          model.info(id)?.isEnabled == true && model.info(id)?.needsPermissionApproval == false
        }
        seen.watching = false
        ctx.expect(env.modals.modal == nil, "the prompt closed")
        ctx.expect(seen.windows.isEmpty, "no Chrome window showed", "\(seen.windows)")
      }

      try await ctx.step("a centered popup (a mini-window's) asking for more stays open behind Dew's prompt and comes back after it") {
        extensions.togglePopup(id, placement: .center)
        let shown = await ctx.poll(timeout: 10, interval: 0.1) {
          extensions.popup?.handle != nil && env.modals.modal == .extensionPopup(extensionID: id)
        }
        if !shown {
          ctx.log("no centered popup: popup=\(extensions.popup.map { "\($0.extensionID) \($0.placement) handle=\($0.handle != nil)" } ?? "nil") "
                  + "modal=\(env.modals.modal.map { "\($0)".prefix(60) } ?? "nil") page=\(extensions.activeBrowser() != nil) "
                  + "on=\(model.isActive(id, in: extensions.currentWorkspaceID)) enabled=\(model.info(id)?.isEnabled ?? false) "
                  + "needsOK=\(model.info(id)?.needsPermissionApproval ?? false) workspace=\(extensions.currentWorkspaceID != nil)")
        }
        try ctx.require(shown, "the centered popup")
        let popup = try ctx.unwrap(extensions.popup?.handle, "popup")
        try await ctx.waitUntil("its page is loaded", timeout: 10) { !popup.state.isLoading }
        _ = try? await popup.evaluateJavaScript("window.__r = 'pending'; chrome.permissions.request({permissions: ['bookmarks']}).then(r => window.__r = 'resolved:' + r, e => window.__r = 'rejected:' + e.message); 1", userGesture: true)
        try? await Task.sleep(for: .milliseconds(300))
        ctx.log("after the request: \((try? await popup.evaluateJavaScript("window.__r")) ?? "nil"); Chrome windows: \(NSApp.windows.filter { NSStringFromClass(type(of: $0)).contains("NativeWidget") }.map { "\(Int($0.frame.width))x\(Int($0.frame.height)) visible=\($0.isVisible) alpha=\($0.alphaValue) parent=\(($0.sheetParent ?? $0.parent).map { NSStringFromClass(type(of: $0)) } ?? "nil")" })")
        try await ctx.waitUntil("Dew's prompt", timeout: 5) {
          if case .extensionRequestPrompt = env.modals.modal { return true }
          return false
        }
        ctx.expect(extensions.popup?.handle === popup, "the popup's page is still open under the prompt")
        Self.expectPictureInIconBox(ctx, w, "asks for more")
        _ = ctx.capture(w, "asks-for-more-prompt")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "asks-for-more-prompt")
        let chromeShown = NSApp.windows.filter { NSStringFromClass(type(of: $0)).contains("NativeWidgetMacNSWindow") && $0.isVisible
          && $0.alphaValue > 0.05 && !DewEngineBootstrap.isGhostWindow($0) }
        ctx.expect(chromeShown.isEmpty, "Chrome's own dialog isn't seen", "\(chromeShown.map { "\(Int($0.frame.width))x\(Int($0.frame.height)) alpha=\($0.alphaValue) \"\($0.title)\" \(SelfTestRunner.axTexts($0).prefix(6))" })")
        extensions.answerExtensionPrompt(allow: false)   // what "Deny" runs
        try await ctx.waitUntil("the popup is back", timeout: 5) { env.modals.modal == .extensionPopup(extensionID: id) }
        try await ctx.waitUntil("its request got the answer", timeout: 8, poll: 0.2) {
          (try? await popup.evaluateJavaScript("window.__r")) == "\"resolved:false\""
        }
        extensions.closePopup()
      }

      try await ctx.step("its popup asks to remove it: Dew's prompt, and Remove is Dew's own uninstall") {
        extensions.togglePopup(id)
        try await ctx.waitUntil("its popup is open", timeout: 10) { extensions.popup?.extensionID == id && extensions.popup?.handle != nil }
        let popup = try ctx.unwrap(extensions.popup?.handle, "popup")
        try await ctx.waitUntil("its page is loaded", timeout: 10) { !popup.state.isLoading }
        _ = try? await popup.evaluateJavaScript("chrome.management.uninstallSelf({showConfirmDialog: true}).catch(() => 0); 1", userGesture: true)
        try await ctx.waitUntil("Dew's prompt", timeout: 5) {
          if case .extensionRequestPrompt = env.modals.modal { return true }
          return false
        }
        ctx.expect(extensions.pendingPrompt?.kind == .removal && extensions.pendingPrompt?.extensionID == id, "a removal, of this extension")
        Self.expectPictureInIconBox(ctx, w, "Remove it?")
        _ = ctx.capture(w, "uninstall-self-prompt")
        extensions.answerExtensionPrompt(allow: true)   // within a double-click interval of showing: ignored
        ctx.expect(extensions.pendingPrompt != nil, "a yes right away is ignored")
        try await E2EWindowHelpers.captureBothAppearances(ctx, w, "uninstall-self-prompt")
        try await Task.sleep(for: .milliseconds(800))
        extensions.answerExtensionPrompt(allow: true)   // what "Remove" runs
        try await ctx.waitUntil("uninstalled through Dew", timeout: 20, poll: 0.3) {
          await ctx.engine.extensions.refresh()
          return model.info(id) == nil && !ctx.engine.extensions.installed.contains { $0.id == id }
        }
      }
    }
  }

  /// The extension's own picture on its prompt sits in the card's icon box (inline before the title, or centered above it),
  /// never over the title.
  @MainActor static func expectPictureInIconBox(_ ctx: E2EContext, _ window: NSWindow, _ name: String) {
    func find(_ view: NSView) -> ExtensionIconCard? {
      if let card = view as? ExtensionIconCard { return card }
      for sub in view.subviews { if let found = find(sub) { return found } }
      return nil
    }
    guard let root = window.contentView, let prompt = find(root) else {
      _ = ctx.expect(false, "\(name): its card is on screen")
      return
    }
    prompt.layoutSubtreeIfNeeded()
    let picture = prompt.pictureFrame, box = prompt.card.convert(prompt.card.iconBox, to: prompt)
    guard ctx.expect(!picture.isNull, "\(name): the extension's own picture is on its card") else { return }
    _ = ctx.expect(abs(picture.midX - box.midX) < 0.5 && abs(picture.midY - box.midY) < 0.5,
                   "\(name): the extension's picture sits in the card's icon box", "picture \(picture), box \(box)")
  }
}
