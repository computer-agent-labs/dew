#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

private final class ReEnableWindows { var windows: [String] = []; var watching = true }

private final class Prompts { var got: [any ExtensionPromptRequest] = [] }

private final class RemovalWindows { var windows: Set<String> = []; var watching = true; var phase = "before the answer" }

// Engine self-test `extpermissions`: an extension whose update asks for more (Chrome's "permissions increase").
//
// Chrome checks an update for new permissions only for packed extensions (Web Store ones and CRXs, location kInternal;
// an unpacked extension gets its new permissions on reload). The suite packs a probe as a CRX with a key of its own and
// an update URL on the fixture server, installs it as a file dropped on chrome://extensions, then serves version 2,
// which adds a host permission for every site, and has Chrome check for updates. Every confirmation on the way (the
// drop install, the re-enable, the extension's own requests, removals) is Chrome asking Dew (patch 0032); on an engine
// without the patch Chrome's own dialogs ask a person, so the suite is ENV there.
extension SelfTestRunner {
  /// Chrome Views windows a person could see (dialogs, bubbles): visible, not nearly transparent, not a ghost.
  func visibleChromeWindowList() -> [NSWindow] {
    NSApp.windows.filter { w in
      NSStringFromClass(type(of: w)).contains("NativeWidgetMacNSWindow") && w.isVisible && w.alphaValue > 0.05
        && !DewEngineBootstrap.isGhostWindow(w)
    }
  }

  func visibleChromeWindows() -> [String] { visibleChromeWindowList().map(describeChromeWindow) }

  func describeChromeWindow(_ w: NSWindow) -> String {
    "\(Int(w.frame.width))x\(Int(w.frame.height)) alpha=\(w.alphaValue) \"\(Self.axTexts(w).prefix(4).joined(separator: " | ").prefix(160))\""
  }

  // Chromium's AX objects implement only part of NSAccessibility: the legacy attribute API is the common ground.
  private static func ax(_ node: NSObject, _ attribute: NSAccessibility.Attribute) -> Any? {
    node.accessibilityAttributeValue(attribute)
  }

  private static func axNodes(_ w: NSWindow) -> [NSObject] {
    var out: [NSObject] = []
    var stack: [NSObject] = [w]
    while !stack.isEmpty, out.count < 2000 {
      let node = stack.removeFirst()
      out.append(node)
      stack.append(contentsOf: (ax(node, .children) as? [NSObject]) ?? [])
    }
    return out
  }

  /// The static texts and button titles in a Chrome Views window (its accessibility tree).
  static func axTexts(_ w: NSWindow) -> [String] {
    axNodes(w).dropFirst().compactMap { node in
      let role = ax(node, .role) as? String
      guard role == NSAccessibility.Role.staticText.rawValue || role == NSAccessibility.Role.button.rawValue else { return nil }
      let text = (ax(node, .title) as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (ax(node, .value) as? String) ?? (ax(node, .description) as? String) ?? ""
      return text.isEmpty ? nil : role == NSAccessibility.Role.button.rawValue ? "[\(text)]" : text
    }
  }

  func suiteExtensionPermissions() async {
    let ext = engine.extensions
    guard DewEngineBootstrap.asksExtensionPrompts else {
      envBlocked("extpermissions", "engine without patch 0032: Chrome's own dialogs ask, and a person answers them")
      return
    }
    guard let server = harness.fixtures else {
      check("crx-fixture", false, "no fixture server")
      return
    }
    let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("dew-selftest-crx-\(ProcessInfo.processInfo.processIdentifier)")
    try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let crx: SelfTestCRX
    do { crx = try SelfTestCRX() } catch {
      check("crx-fixture", false, "key: \(error)")
      return
    }
    let id = crx.extensionID
    let updateURL = fixture("/ext-update/updates.xml")
    let v1URL = scratch.appendingPathComponent("probe-1.0.crx")
    let v2: Data
    do {
      try crx.pack(SelfTestCRX.permissionsProbe(version: "1.0", hosts: [], updateURL: updateURL), scratch: scratch).write(to: v1URL)
      v2 = try crx.pack(SelfTestCRX.permissionsProbe(version: "2.0", hosts: ["<all_urls>"], updateURL: updateURL), scratch: scratch)
    } catch {
      check("crx-fixture", false, "pack: \(error)")
      return
    }

    // 1. Version 1, packed: listed, on, nothing to approve.
    let t0 = Date()
    let (installedID, installError) = await DewEngineBootstrap.installCRX(engine, at: v1URL)
    metrics["extperm.installMs"] = Date().timeIntervalSince(t0) * 1000
    let v1 = ext.installed.first { $0.id == id }
    check("packed-install", installedID == id && v1?.version == "1.0" && v1?.isEnabled == true && v1?.isUnpacked == false
            && v1?.needsPermissionApproval == false,
          "id=\(installedID ?? "nil") want=\(id) err=\(installError ?? "nil") listed=\(v1.map { "\($0.version) en=\($0.isEnabled) unpacked=\($0.isUnpacked) needs=\($0.needsPermissionApproval)" } ?? "no") chromeUI=\(visibleChromeWindows())")
    guard installedID == id else { return }
    // A dropped CRX shows Chrome's "added" bubble (a test-only path: Dew's own installs are the Web Store's, whose
    // post-install UI is off). Closed, so the checks below see only what the update and Dew's answers bring.
    for w in visibleChromeWindowList() {
      notes.append("extpermissions: after the drop install: \(describeChromeWindow(w)) (closed)")
      w.close()
    }
    await sleepSeconds(0.5)

    // 2. Version 2 asks for every site: Chrome turns it off until that's accepted, and Dew lists what it asks for in
    // Chrome's words. Chrome shows nothing of its own (its bubble is a toolbar one, never in Dew's windows).
    let xml = SelfTestCRX.updateManifest(id: id, version: "2.0", crxURL: fixture("/ext-update/probe-2.0.crx"))
    server.serve("/ext-update/probe-2.0.crx", data: v2, type: "application/x-chrome-extension")
    server.serve("/ext-update/updates.xml", data: xml, type: "text/xml")
    let t1 = Date()
    let updateError = await DewEngineBootstrap.checkExtensionUpdates(engine)
    var updated: ExtensionInfo?
    await sleepSeconds(1)
    for _ in 0..<60 {
      await ext.refresh()
      updated = ext.installed.first { $0.id == id }
      if updated?.version == "2.0", updated?.needsPermissionApproval == true { break }
      await sleepSeconds(0.25)
    }
    metrics["extperm.updateMs"] = Date().timeIntervalSince(t1) * 1000
    let added = updated?.newPermissions ?? []
    // The version whose new permissions were seen here: what the accept below grants, as Dew's prompt passes it.
    let seenVersion = updated?.version
    check("update-needs-approval", updated?.version == "2.0" && updated?.isEnabled == false && updated?.needsPermissionApproval == true,
          "version=\(updated?.version ?? "nil") enabled=\(String(describing: updated?.isEnabled)) new=\(added) updateErr=\(updateError ?? "nil") manifestHits=\(server.requests("/ext-update/updates.xml")) crxHits=\(server.requests("/ext-update/probe-2.0.crx"))")
    check("new-permissions-in-plain-words", added == ["Read and change all your data on all websites"], "new=\(added) granted=\(updated?.permissions ?? [])")
    guard updated?.needsPermissionApproval == true else { return }

    // 3. Enabling it any other way is refused (it would open Chrome's re-enable dialog, unanswered).
    var refused = false
    do { try await ext.setEnabled(id, enabled: true) } catch { refused = true }
    await sleepSeconds(1)
    await ext.refresh()
    let still = ext.installed.first { $0.id == id }
    let shownAfterRefusal = visibleChromeWindows()
    check("enable-refused-without-approval", refused && still?.isEnabled == false && still?.needsPermissionApproval == true && shownAfterRefusal.isEmpty,
          "refused=\(refused) enabled=\(String(describing: still?.isEnabled)) chromeUI=\(shownAfterRefusal)")

    // With patch 0032 Chrome makes no dialog from here on (re-enable, permissions.request, removal): it asks Dew.
    let madeBefore = DewEngineBootstrap.viewsDialogWindowsMade

    // 4. The user accepts in Dew: Chrome's re-enable path, its question answered by the engine, nothing seen.
    let seen = ReEnableWindows()
    Task { @MainActor in
      while seen.watching {
        seen.windows.append(contentsOf: self.visibleChromeWindows().filter { !seen.windows.contains($0) })
        await sleepSeconds(0.05)
      }
    }
    let t2 = Date()
    var acceptError: String?
    do { try await ext.acceptNewPermissions(id, version: seenVersion) } catch { acceptError = "\(error)" }
    seen.watching = false
    let shown = seen.windows
    metrics["extperm.acceptMs"] = Date().timeIntervalSince(t2) * 1000
    let accepted = ext.installed.first { $0.id == id }
    check("accept-new-permissions", acceptError == nil && accepted?.isEnabled == true && accepted?.needsPermissionApproval == false,
          "err=\(acceptError ?? "nil") enabled=\(String(describing: accepted?.isEnabled)) needs=\(String(describing: accepted?.needsPermissionApproval)) granted=\(accepted?.permissions ?? []) in \(Int(Date().timeIntervalSince(t2) * 1000)) ms")
    check("accept-shows-no-chrome-ui", shown.isEmpty, "seen=\(shown)")

    // 5. Accepted permissions stay accepted: off and on again in Dew needs nothing more.
    try? await ext.setEnabled(id, enabled: false)
    var reenableError: String?
    do { try await ext.setEnabled(id, enabled: true) } catch { reenableError = "\(error)" }
    let again = ext.installed.first { $0.id == id }
    check("accepted-stays-accepted", reenableError == nil && again?.isEnabled == true && again?.needsPermissionApproval == false,
          "err=\(reenableError ?? "nil") enabled=\(String(describing: again?.isEnabled))")

    // 6. The extension's own requests from its popup: Dew gets the request, and its answer is Chrome's.
    let prompts = Prompts()
    ext.onExtensionPrompt = { prompts.got.append($0) }
    defer { ext.onExtensionPrompt = nil }
    let page = harness.newTab(url: fixture("basic.html"))
    _ = await waitLoaded(page.handle)
    if let popupHandle = try? await ext.openAction(id, for: page.handle, presentation: .hosted) {
      _ = await waitLoaded(popupHandle)
      for (label, call, allow, want) in [
        ("permissions-request", "chrome.permissions.request({permissions: ['bookmarks']})", true, "\"resolved:true\""),
        ("uninstall-self", "chrome.management.uninstallSelf({showConfirmDialog: true})", false, "rejected:"),
        // Remove, answered through Chrome's question (the app routes a known extension's Remove through Dew's own
        // uninstall instead: E2E): the extension goes, and its popup with it.
        ("uninstall-self-remove", "chrome.management.uninstallSelf({showConfirmDialog: true})", true, ""),
      ] {
        prompts.got = []
        let seen = RemovalWindows()
        Task { @MainActor in
          while seen.watching {
            seen.windows.formUnion(self.visibleChromeWindows().map { "\(seen.phase): \($0)" })
            await sleepSeconds(0.03)
          }
        }
        _ = await eval(popupHandle, "window.__r = 'pending'; \(call).then(r => window.__r = 'resolved:' + r, e => window.__r = 'rejected:' + e.message); 'started'", gesture: true)
        _ = await waitUntil(5) { !prompts.got.isEmpty }
        let request = prompts.got.first
        seen.phase = "after the answer"
        request?.respond(allow: allow)
        var result: String?
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
          result = await eval(popupHandle, "window.__r")
          if result != "\"pending\"" { break }
          await sleepSeconds(0.2)
        }
        seen.watching = false
        let detail = "request=\(request.map { "\($0.kind) \($0.extensionName) id=\($0.extensionID ?? "nil") lines=\($0.lines)" } ?? "none") answered \(allow) → \(result ?? "nil") chromeUI=\(seen.windows)"
        let expected = label == "permissions-request"
          ? request?.kind == .permissions && request?.extensionID == id && request?.lines == ["Read and change your bookmarks"]
          : request?.kind == .removal && request?.extensionID == id
        if label == "uninstall-self-remove" {
          var gone = false
          for _ in 0..<30 where !gone {
            await ext.refresh()
            gone = !ext.installed.contains { $0.id == id }
            if !gone { await sleepSeconds(0.2) }
          }
          check("\(label)-removes-it", expected && gone && seen.windows.isEmpty, "\(detail) gone=\(gone)")
        } else {
          check("\(label)-asks-dew", expected && (result?.contains(want) ?? false) && seen.windows.isEmpty, detail)
        }
      }
      popupHandle.close(force: true)
    } else {
      check("permissions-request-asks-dew", false, "popup didn't open")
    }
    harness.closeTab(page)
    ext.onExtensionPrompt = nil
    let made = DewEngineBootstrap.viewsDialogWindowsMade - madeBefore
    let watcher = DewEngineBootstrap.viewsDialogWatcherInstalled  // without it, 0 means nothing
    metrics["extperm.chromeDialogWindowsMade"] = Double(made)
    check("no-chrome-dialog-made", watcher && made == 0, "Chrome Views dialog windows made for re-enable, permissions.request and removal: \(made) (counted: \(watcher))")

    if ext.installed.contains(where: { $0.id == id }) { try? await ext.uninstall(id) }
    check("packed-uninstall", !ext.installed.contains { $0.id == id }, "installed=\(ext.installed.map(\.name))")
  }
}
