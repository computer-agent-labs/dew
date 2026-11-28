#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Profiles across a real relaunch (`scripts/run-e2e.sh relaunch`): a profile with a workspace on it, and that
/// workspace's "always open in" rule, come back; a deleted profile's folder, listed at deletion (Chromium holds it open),
/// is gone at the next launch.
extension UISuites {
  func addProfilePersistWriteTest(_ s: E2ESuite) {
    s.test("profiles: a profile with a workspace on it and the workspace's link rule are saved; a deleted one's folder is listed for removal",
           requires: [.shellDriver, .foreground, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let kept = app.actions.createProfile(name: "E2E Kept", color: .teal)
      let keptWorkspace = app.actions.createWorkspace(title: "E2E Kept", icon: "🧪", profileID: kept.id, goTo: false)
      app.library.saveLinkRule(LinkRule(text: "kept.example", workspaceID: keptWorkspace.id))

      // A profile a page loaded in (its folder is on disk), then deleted.
      let gone = app.actions.createProfile(name: "E2E Gone")
      let page = try await ctx.workspace(d, "Gone", tree: [("a", [])], urls: [try ctx.fixture("/nav/a.html")])
      let ws = try ctx.unwrap(UUID(uuidString: page.ws).flatMap { app.library.workspace(withID: $0) }, "workspace")
      let tab = try ctx.unwrap(UUID(uuidString: page["a"]).flatMap { app.library.tab(withID: $0) }, "tab")
      try await ctx.clickRow(d, w, page["a"])
      app.actions.setProfile(gone.id, for: ws)
      try await ctx.waitUntil("the page loaded in the profile", timeout: 10) {
        app.runtime.browser(for: tab)?.profile == gone.engineProfile && tab.liveState.loadState == .loaded(nil)
      }
      let folder = try ctx.unwrap(Self.profileFolder(gone.id), "its folder")
      try await ctx.waitUntil("its folder is on disk", timeout: 5) { FileManager.default.fileExists(atPath: folder.path) }
      await d.e2eDeleteWorkspace(id: page.ws)
      app.actions.deleteProfile(gone.id)
      try await ctx.waitUntil("its folder is listed for removal at the next launch", timeout: 5) {
        let list = folder.deletingLastPathComponent().appendingPathComponent("Deleted Profiles.plist")
        return (NSArray(contentsOf: list) as? [String])?.contains(folder.lastPathComponent) == true
      }
      try ctx.persistExpected(["keptProfile": kept.id.uuidString, "keptWorkspace": keptWorkspace.id.uuidString, "goneFolder": folder.path])
    }
  }

  func addProfilePersistVerifyTest(_ s: E2ESuite) {
    s.test("profiles: the saved profile, its workspace and the workspace's link rule are back; the deleted one's folder is gone",
           requires: [.shellDriver]) { ctx in
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let expected = ctx.persistedExpected()
      let id = try ctx.unwrap(expected["keptProfile"].flatMap(UUID.init(uuidString:)), "saved profile id")
      let kept = try ctx.unwrap(app.library.profile(withID: id), "the profile is back")
      ctx.expectEqual(kept.name, "E2E Kept", "its name")
      ctx.expectEqual(kept.color, .teal, "its colour")
      let ws = try ctx.unwrap(expected["keptWorkspace"].flatMap(UUID.init(uuidString:)).flatMap { app.library.workspace(withID: $0) }, "its workspace")
      ctx.expectEqual(ws.profileID, id, "the workspace is on it")
      ctx.expect(app.library.linkRule(for: URL(string: "https://kept.example/a"))?.workspace === ws, "its link rule")
      let folder = try ctx.unwrap(expected["goneFolder"], "the deleted profile's folder")
      ctx.expect(!FileManager.default.fileExists(atPath: folder), "the deleted profile's folder was removed at launch")
      let list = URL(fileURLWithPath: folder).deletingLastPathComponent().appendingPathComponent("Deleted Profiles.plist")
      ctx.expect(!FileManager.default.fileExists(atPath: list.path), "and the list is gone")
    }
  }
}
