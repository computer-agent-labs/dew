#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// `importext` (network): what an import's extension installs rely on, against the real Chrome Web Store
/// (`ImportExtensionInstaller`). Two real store extensions, uninstalled before and after:
/// - an older copy's manifest (JSON Formatter 0.9.0, the same permissions) installs the store's current version, on;
/// - a copy lacking the site access the current version asks for (uBO Lite without `host_permissions`) is refused;
/// - the current manifest read from the store's package lists more (`ExtensionPermissionMessages`), and installs;
/// - an id the store doesn't have: the package lookup says so;
/// - nothing comes forward meanwhile: no activation, no key window, no visible dialog, no Dew prompt;
/// - Chrome records them as store installs (`location` 1, `from_webstore`), which puts them on the store's updates;
/// - the account closing mid-import (one installing, one queued) answers both "account closed" at once, and nothing is
///   left closing the tabs Chrome opens (with `--account-data`: it needs an account's profiles to close).
/// The fixtures (`Tests/Fixtures/engine/importext/`) follow the store's versions: a case fails when one of them asks for
/// a new permission.
extension SelfTestRunner {
  func suiteImportExtensions() async {
    let ext = engine.extensions
    var requests: [any ExtensionInstallRequest] = []
    ext.onInstallRequest = { requests.append($0) }
    defer { ext.onInstallRequest = nil }
    let jsonFormatter = "bcjindcccaagfpapjjmafapmmgkkhgoa"
    let uBOL = "ddkjiahejlhfcafbddmgiahcphecmpfh"
    func manifest(_ file: String) async -> String {
      guard let (data, _) = try? await URLSession.shared.data(from: fixture("importext/\(file)")) else { return "" }
      return String(data: data, encoding: .utf8) ?? ""
    }
    for id in [jsonFormatter, uBOL] where ext.installed.contains(where: { $0.id == id }) { try? await ext.uninstall(id) }
    let activation = await ActivationWatch.start()
    var keyWindows: [String] = []
    let keyWatch = Task { @MainActor in
      while !Task.isCancelled {
        if let w = NSApp.keyWindow, w !== harness.window { keyWindows.append(w.className) }
        try? await Task.sleep(nanoseconds: 100_000_000)
      }
    }
    func install(_ label: String, _ id: String, manifest m: String, name: String, expect: Bool) async -> String {
      let t0 = Date()
      let (installed, result) = await ext.installFromWebStore(id, manifest: m, name: name)
      let ms = Date().timeIntervalSince(t0) * 1000
      metrics["importext.\(label).ms"] = ms
      let info = ext.installed.first { $0.id == id }
      let detail = "installed=\(installed) result=\(result) info=\(info.map { "\($0.name)@\($0.version) on=\($0.isEnabled) unpacked=\($0.isUnpacked)" } ?? "nil") ms=\(Int(ms))"
      progress("importext \(label): \(detail)")
      check("importext-\(label)", installed == expect && (!expect || (info?.isEnabled == true && info?.isUnpacked == false)), detail, ms: ms)
      return result
    }

    _ = await install("older-copy", jsonFormatter, manifest: await manifest("jsonfmt-older.json"), name: "JSON Formatter", expect: true)
    let fewer = await manifest("ubol-fewer.json")
    let refused = await install("less-site-access", uBOL, manifest: fewer, name: "uBlock Origin Lite", expect: false)
    check("importext-refused-for-more", refused.contains("Manifest file is invalid"), refused)

    let t0 = Date()
    let lookup = await WebStoreManifest.fetch(uBOL)
    metrics["importext.fetch.ms"] = Date().timeIntervalSince(t0) * 1000
    guard case .manifest(let current) = lookup else {
      check("importext-current-manifest", false, "\(lookup)")
      keyWatch.cancel()
      activation.stop()
      return
    }
    let wanted = ExtensionPermissionMessages.lines(forManifest: current)
    let had = ExtensionPermissionMessages.lines(forManifest: fewer)
    let more = wanted.filter { !had.contains($0) }
    progress("importext warnings: current=\(wanted) copy=\(had)")
    check("importext-asks-for-more", !more.isEmpty, "more=\(more)")
    _ = await install("current-manifest", uBOL, manifest: current, name: "uBlock Origin Lite", expect: true)

    let unknown = await WebStoreManifest.fetch("abcdefghijklmnopabcdefghijklmnop")
    check("importext-not-on-store", unknown == .notOnStore, "\(unknown)")

    keyWatch.cancel()
    activation.stop()
    checkActivation("importext", activation)
    check("importext-no-dew-prompt", requests.isEmpty, "requests=\(requests.count)")
    check("importext-no-key-window", keyWindows.isEmpty, "keyWindows=\(Set(keyWindows))")
    let strayDialogs = NSApp.windows.filter { $0.isVisible && $0.alphaValue > 0.01 && $0.className.contains("NativeWidgetMacNSWindow") }
    check("importext-no-visible-dialog", strayDialogs.isEmpty, "\(strayDialogs.map(\.className))")
    // How Chrome recorded them (its prefs are written lazily): location 1 = INTERNAL, from the Web Store.
    await sleepSeconds(12)
    if let root = DewEngineBootstrap.engineRoot(engine) {
      let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
        .filter { ["Preferences", "Secure Preferences"].contains($0.lastPathComponent) && $0.pathComponents.count - root.pathComponents.count <= 3 }
      for id in [jsonFormatter, uBOL] {
        var found: [String] = []
        for f in files {
          guard let data = try? Data(contentsOf: f), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let entry = ((json["extensions"] as? [String: Any])?["settings"] as? [String: Any])?[id] as? [String: Any] else { continue }
          found.append("location=\(entry["location"] ?? "-") from_webstore=\(entry["from_webstore"] ?? "-") disable_reasons=\(entry["disable_reasons"] ?? "-")")
        }
        let flags = found.joined(separator: " | ")
        progress("importext prefs \(id): \(flags)")
        check("importext-store-install-\(id.prefix(6))", flags.contains("location=1") && flags.contains("from_webstore=1"), flags)
      }
    }
    for id in [jsonFormatter, uBOL] where ext.installed.contains(where: { $0.id == id }) { try? await ext.uninstall(id) }
    await accountClosesMidInstall(jsonFormatter: (jsonFormatter, await manifest("jsonfmt-older.json")), uBOL: (uBOL, current))
    for id in [jsonFormatter, uBOL] where ext.installed.contains(where: { $0.id == id }) { try? await ext.uninstall(id) }
  }

  /// One install running, one queued behind it, and the account's profile closes (a switch, a sign-out): both answer
  /// "account closed" (they waited forever before), and the quiet-tab windows are gone with it.
  private func accountClosesMidInstall(jsonFormatter: (id: String, manifest: String), uBOL: (id: String, manifest: String)) async {
    let ext = engine.extensions
    guard let account = DewEngineBootstrap.accountProfile(engine) else {
      progress("importext account-closed: skipped, no account's profiles open (run with --account-data)")
      return
    }
    let running = Task { await ext.installFromWebStore(jsonFormatter.id, manifest: jsonFormatter.manifest, name: "JSON Formatter") }
    let queued = Task { await ext.installFromWebStore(uBOL.id, manifest: uBOL.manifest, name: "uBlock Origin Lite") }
    try? await Task.sleep(for: .milliseconds(400))
    let quietBefore = DewEngineBootstrap.hasQuietExtensionInstalls(engine)
    let t0 = Date()
    await engine.closeAccountProfiles()
    let quietAfterClose = DewEngineBootstrap.hasQuietExtensionInstalls(engine)
    engine.openProfiles(ofAccount: account)
    let got = MidInstallAnswers()
    Task { @MainActor in got.running = await running.value }
    Task { @MainActor in got.queued = await queued.value }
    while got.running == nil || got.queued == nil, Date().timeIntervalSince(t0) < 15 {
      try? await Task.sleep(for: .milliseconds(100))
    }
    let ms = Date().timeIntervalSince(t0) * 1000
    let detail = "running=\(got.running.map { "\($0)" } ?? "no answer") queued=\(got.queued.map { "\($0)" } ?? "no answer") "
      + "quiet before=\(quietBefore) after close=\(quietAfterClose) now=\(DewEngineBootstrap.hasQuietExtensionInstalls(engine)) ms=\(Int(ms))"
    progress("importext account-closed: \(detail)")
    check("importext-account-closed-answers", got.running?.installed == false && got.queued?.installed == false
            && got.queued?.result == "account closed", detail, ms: ms)
    check("importext-account-closed-quiet-cleared", quietBefore && !quietAfterClose && !DewEngineBootstrap.hasQuietExtensionInstalls(engine), detail)
  }
}

@MainActor private final class MidInstallAnswers {
  var running: (installed: Bool, result: String)?
  var queued: (installed: Bool, result: String)?
}
