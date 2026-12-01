#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// `import-live` (explicit, network): Dew's import against a real Chrome profile that
/// `Tests/Fixtures/import/real-chrome/run.sh` made on a test Mac (Chrome stable, real Web Store extensions whose
/// settings were changed there). Without its environment (`DEW_E2E_CHROME_HOME`, `DEW_E2E_CHROME_EXPECT`) it skips.
final class ImportLiveSuites: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("import-live", explicitOnly: true) { s in
      s.test("extension data: each extension comes from the Web Store with its own data from Chrome, kept through its first run",
             timeout: 600, requires: [.shellDriver, .commandDriver]) { ctx in
        let environment = ProcessInfo.processInfo.environment
        guard let homePath = environment["DEW_E2E_CHROME_HOME"], let expectPath = environment["DEW_E2E_CHROME_EXPECT"] else {
          try ctx.skip("no real Chrome profile (Tests/Fixtures/import/real-chrome/run.sh makes one)")
        }
        let expect = try ctx.unwrap(try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: expectPath))) as? [String: Any],
                                    "expect.json")
        let extensions = try ctx.unwrap(expect["extensions"] as? [String: [String: Any]], "its extensions")
        _ = try await ctx.commandTrackShell()
        let system = try ctx.unwrap(E2ECommandDriver.system, "command system")
        let importer = try ctx.unwrap(system.importer, "ImportSystem wired")
        let controller = try ctx.unwrap(system.extensions?.controller, "extensions")
        let original = importer.locator
        importer.locator = BrowserImportLocator(homeDirectory: URL(fileURLWithPath: homePath))
        ctx.onCleanup {
          importer.dismiss()
          importer.locator = original
          for id in extensions.keys { try? await controller.uninstall(id) }
        }

        let flow = try await ctx.step("import Chrome's extensions: installed from the store, one at a time") { () -> ImportFlow in
          importer.presentImport(browser: .chrome)
          try await ctx.waitUntil("import modal", timeout: 5) { E2EDrivers.commands?.e2ePresentedModalID == "syncBrowserView" }
          let flow = try ctx.unwrap(importer.currentFlow, "import flow")
          try await ctx.waitUntil("counted", timeout: 20) { !flow.scanning }
          // Passwords and logins ticked, so the extensions' data comes; counted as none, so Chrome's Keychain item isn't
          // asked for and no logins are read.
          flow.selectedTypes = [.extensions, .passwords, .cookies]
          flow.kinds = flow.kinds.map { kind in
            var kind = kind
            if kind.type == .passwords || kind.type == .cookies { kind.count = 0 }
            return kind
          }
          importer.startImport(flow)
          try await ctx.waitUntil("installs done", timeout: 400, poll: 0.5) { flow.installer?.isFinished == true }
          let states = flow.installer?.items.map { "\($0.id)=\($0.state)" } ?? []
          ctx.log("installs: \(states)")
          ctx.expect(flow.installer?.addedCount == extensions.count, "every one added", "\(states)")
          return flow
        }
        _ = flow

        for (id, info) in extensions.sorted(by: { $0.key < $1.key }) {
          let name = info["name"] as? String ?? id
          try await ctx.step("\(name): its storage in Dew after its first run is Chrome's") {
            let page = try ctx.unwrap(URL(string: "chrome-extension://\(id)/\(info["page"] as? String ?? "manifest.json")"), "page")
            await ctx.sleep(6)  // its first run in Dew: onInstalled, its start-up
            let br = try await ctx.openBrowser(page, foreground: false)
            _ = try await ctx.waitForJS(br.handle, "typeof chrome !== 'undefined' && !!(chrome.storage && chrome.storage.local)", timeout: 15)
            await ctx.sleep(2)
            let raw = try await ctx.js(br.handle, "(async () => JSON.stringify({local: await chrome.storage.local.get(null), sync: await chrome.storage.sync.get(null)}))()",
                                       timeout: 20)
            let dew = (raw.string.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: [String: Any]] }) ?? [:]
            let chrome = info["storage"] as? [String: [String: Any]] ?? [:]
            var same = 0, differ: [String] = [], missing: [String] = []
            for area in ["local", "sync"] {
              for (key, value) in chrome[area] ?? [:] {
                guard let mine = dew[area]?[key] else { missing.append("\(area):\(key)"); continue }
                if NSDictionary(dictionary: ["v": value]).isEqual(to: ["v": mine]) { same += 1 } else { differ.append("\(area):\(key)") }
              }
            }
            ctx.log("\(name): \(same) keys the same, differ \(differ), missing \(missing)")
            ctx.attachJSON(["id": id, "same": same, "differ": differ, "missing": missing], name: "extension-data-\(id).json")
            // What was changed in Chrome (and our mark) must be there as Chrome had it: a fresh install's defaults don't pass.
            for changed in info["changed"] as? [String] ?? [] {
              ctx.expect(!differ.contains(changed) && !missing.contains(changed), "\(changed) as in Chrome", "differ=\(differ) missing=\(missing)")
            }
            ctx.expect(missing.isEmpty, "every key Chrome had is there", "\(missing)")
          }
        }
      }
    }]
  }
}
