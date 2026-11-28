#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// Engine self-test `accounts`: one engine, two accounts' profiles
/// in one Chromium root, switched in place. Run alone; the harness then opens account A's profiles
/// (`EngineWiring.accountProfile`).
enum SelfTestAccounts {
  static let folderA = "selftest-account-A"
  static let folderB = "selftest-account-B"
}

extension SelfTestRunner {
  func suiteAccounts() async {
    guard DewEngineBootstrap.accountProfile(engine) == SelfTestAccounts.folderA, let root = DewEngineBootstrap.engineRoot(engine) else {
      check("account-profiles-open", false, "the harness didn't open account A's profiles (run the suite alone)")
      return
    }
    let profilesA = root.appendingPathComponent(SelfTestAccounts.folderA, isDirectory: true)
    let profilesB = root.appendingPathComponent(SelfTestAccounts.folderB, isDirectory: true)
    let isolated = ProfileKind.isolated(id: "selftest-accounts-workspace")
    let fm = FileManager.default

    // 1. Account A: a cookie and local storage in the shared profile, a cookie in an isolated one.
    let a = harness.newTab(url: fixture("basic.html?account=a"))
    let aIso = harness.newTab(url: fixture("basic2.html?account=a"), profile: isolated, select: false)
    let loadedA = await waitLoaded(a.handle)
    _ = await waitLoaded(aIso.handle)
    _ = await eval(a.handle, "document.cookie = 'acct=A; max-age=86400; path=/'; localStorage.setItem('acct', 'A'); true")
    _ = await eval(aIso.handle, "document.cookie = 'iso=A; max-age=86400; path=/'; true")
    let docA = await documentCookie(a.handle)
    check("account-a-page", loadedA && docA.contains("acct=A"), "loaded=\(loadedA)")
    await engine.flushCookies(profile: .shared)
    await engine.flushCookies(profile: isolated)
    let cookiesA = profilesA.appendingPathComponent("Cookies")
    // Chromium's `Default` (the parent of private pages) is every account's: nothing of theirs is stored in it.
    let defaultCookies = Self.cookieNames(in: root.appendingPathComponent("Default/Cookies"))
    check("account-profile-in-its-folder", fm.fileExists(atPath: cookiesA.path) && Self.cookieNames(in: cookiesA).contains("acct")
            && !defaultCookies.contains("acct") && !defaultCookies.contains("iso"),
          "account A cookies: \(Self.cookieNames(in: cookiesA)); Default's: \(defaultCookies)")
    let isoFolders = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? []).filter { $0.hasPrefix(SelfTestAccounts.folderA + ".Isolated-") }
    check("isolated-profile-in-account-folder", isoFolders.count == 1, "\(isoFolders)")

    // 2. Switch to B: every page closes, nothing of A is reachable.
    let t0 = Date()
    await engine.closeAccountProfiles()
    engine.openProfiles(ofAccount: SelfTestAccounts.folderB)
    let switchMs = Date().timeIntervalSince(t0) * 1000
    metrics["accountSwitchCloseMs"] = switchMs
    check("switch-closes-pages", DewEngineBootstrap.isClosed(a.handle) && DewEngineBootstrap.isClosed(aIso.handle),
          "a closed=\(DewEngineBootstrap.isClosed(a.handle)) iso closed=\(DewEngineBootstrap.isClosed(aIso.handle))", ms: switchMs)
    check("switch-is-fast", switchMs < 1500, String(format: "%.0f ms to close account A's pages and let its profiles go", switchMs), ms: switchMs)
    check("switch-account-profile", DewEngineBootstrap.accountProfile(engine) == SelfTestAccounts.folderB,
          DewEngineBootstrap.accountProfile(engine) ?? "nil")
    let t1 = Date()
    let b = harness.newTab(url: fixture("basic.html?account=b"))
    let loadedB = await waitLoaded(b.handle)
    metrics["accountSwitchFirstPageMs"] = Date().timeIntervalSince(t1) * 1000
    let docB = await documentCookie(b.handle)
    let storageB = await eval(b.handle, "String(localStorage.getItem('acct'))")
    let jarB = await engine.allCookies(profile: .shared).map(\.name)
    check("account-b-sees-nothing-of-a", loadedB && !docB.contains("acct=A") && storageB == "\"null\"" && !jarB.contains("acct"),
          "loaded=\(loadedB) cookie=\(docB) storage=\(storageB ?? "nil") jar=\(jarB)")
    let bIso = harness.newTab(url: fixture("basic2.html?account=b"), profile: isolated, select: false)
    _ = await waitLoaded(bIso.handle)
    let isoB = await documentCookie(bIso.handle)
    check("account-b-isolated-sees-nothing-of-a", !isoB.contains("iso=A"), "cookie=\(isoB)")
    _ = await eval(b.handle, "document.cookie = 'acct=B; max-age=86400; path=/'; localStorage.setItem('acct', 'B'); true")
    await engine.flushCookies(profile: .shared)
    check("account-b-profile-in-its-folder", fm.fileExists(atPath: profilesB.appendingPathComponent("Cookies").path), profilesB.path)

    // A private page still works on an account's profiles.
    let privateID = UUID().uuidString
    let p = harness.newTab(url: fixture("basic.html?account=b-private"), profile: .incognito(id: privateID), select: false)
    let privateLoaded = await waitLoaded(p.handle)
    let privateCookie = await documentCookie(p.handle)
    check("private-page-on-account-profiles", privateLoaded && !privateCookie.contains("acct="), "loaded=\(privateLoaded) cookie=\(privateCookie)")

    // 3. Back to A: its data is there again, B's isn't.
    let t2 = Date()
    await engine.closeAccountProfiles()
    engine.openProfiles(ofAccount: SelfTestAccounts.folderA)
    metrics["accountSwitchBackCloseMs"] = Date().timeIntervalSince(t2) * 1000
    let a2 = harness.newTab(url: fixture("basic.html?account=a-again"))
    let loadedA2 = await waitLoaded(a2.handle)
    metrics["accountSwitchBackFirstPageMs"] = Date().timeIntervalSince(t2) * 1000
    let docA2 = await documentCookie(a2.handle)
    let storageA2 = await eval(a2.handle, "String(localStorage.getItem('acct'))")
    check("account-a-back", loadedA2 && docA2.contains("acct=A") && !docA2.contains("acct=B") && storageA2 == "\"A\"",
          "loaded=\(loadedA2) cookie=\(docA2) storage=\(storageA2 ?? "nil")")
    let a2Iso = harness.newTab(url: fixture("basic2.html?account=a-again"), profile: isolated, select: false)
    _ = await waitLoaded(a2Iso.handle)
    let isoA2 = await documentCookie(a2Iso.handle)
    check("account-a-isolated-back", isoA2.contains("iso=A"), isoA2)
    check("private-page-closed-by-switch", DewEngineBootstrap.isClosed(p.handle) && DewEngineBootstrap.isClosed(b.handle) && DewEngineBootstrap.isClosed(bIso.handle), "")

    // 4. A page asked for while the switch closes everything is never made in the next account: one asked for just
    // before, one while it closes, one between its halves (A let go, B not open: no profile is open at all).
    let late = harness.newTab(url: fixture("basic.html?late=1"), select: false)
    let closing = Task { await engine.closeAccountProfiles() }
    try? await Task.sleep(for: .milliseconds(30))   // the close has started
    let during = harness.newTab(url: fixture("basic.html?during=1"), select: false)
    await closing.value
    let between = harness.newTab(url: fixture("basic.html?between=1"), select: false)
    let readBetween = await engine.allCookies(profile: .shared)
    let fixtureHost = fixture("basic.html").host ?? "127.0.0.1"
    let cookie = HTTPCookie(properties: [.domain: fixtureHost, .path: "/", .name: "between", .value: "1", .expires: Date().addingTimeInterval(86_400)])!
    let wroteBetween = await engine.setCookies([cookie], profile: .shared)
    await engine.flushCookies(profile: .shared)
    check("pages-asked-for-during-switch-closed",
          DewEngineBootstrap.isClosed(late.handle) && DewEngineBootstrap.isClosed(during.handle) && DewEngineBootstrap.isClosed(between.handle),
          "late=\(DewEngineBootstrap.isClosed(late.handle)) during=\(DewEngineBootstrap.isClosed(during.handle)) between=\(DewEngineBootstrap.isClosed(between.handle))")
    check("no-profile-between-switch-halves", readBetween.isEmpty && wroteBetween == 0,
          "read \(readBetween.count) cookies, wrote \(wroteBetween) while no account was open")
    engine.openProfiles(ofAccount: SelfTestAccounts.folderB)
    let b2 = harness.newTab(url: fixture("basic.html?account=b-again"))
    _ = await waitLoaded(b2.handle)
    let docB2 = await documentCookie(b2.handle)
    check("next-account-opens-its-own-profile", docB2.contains("acct=B") && !docB2.contains("acct=A") && !docB2.contains("between"),
          "cookie=\(docB2)")
    await engine.flushCookies(profile: .shared)
    // (Chromium keeps cookie values encrypted on disk: names only.)
    let storeA = Self.cookieNames(in: cookiesA), storeB = Self.cookieNames(in: profilesB.appendingPathComponent("Cookies"))
    check("nothing-written-between-halves", !storeB.contains("between") && storeA == ["acct"], "A's store: \(storeA), B's: \(storeB)")

    // 5. Chrome unloads a profile nothing keeps: none of A's files is still open a moment after the switch.
    var held: [String] = []
    for _ in 0..<10 {
      held = Self.openFiles(under: profilesA)
      if held.isEmpty { break }
      try? await Task.sleep(for: .milliseconds(500))
    }
    metrics["accountProfileFilesStillOpen"] = Double(held.count)
    check("old-account-profile-let-go", held.isEmpty, "\(held.count) files of account A still open 5 s after the switch: \(held.prefix(5))")

    // 6. The profile Chromium starts with is `Default`, whichever account's pages were used (pinned with
    // --profile-directory): `profile.last_used` in Local State only says which was in front.
    let localState = (try? Data(contentsOf: root.appendingPathComponent("Local State")))
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    let lastUsed = (localState?["profile"] as? [String: Any])?["last_used"] as? String
    notes.append("Local State profile.last_used after using both accounts: \(lastUsed ?? "nil")")
    for t in harness.tabs where !DewEngineBootstrap.isClosed(t.handle) { harness.closeTab(t) }
  }

  /// Names of the cookies in a Chromium cookie store (sqlite3), empty when there's none.
  static func cookieNames(in store: URL) -> [String] {
    guard FileManager.default.fileExists(atPath: store.path) else { return [] }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = ["-readonly", store.path, "select name from cookies"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return ["sqlite3 unavailable"] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
  }

  /// Open files under `folder`, across this app's processes (`lsof +D`): relative paths only.
  static func openFiles(under folder: URL) -> [String] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
    process.arguments = ["-n", "-Fn", "+D", folder.resolvingSymlinksInPath().path]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return ["lsof unavailable"] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let base = folder.resolvingSymlinksInPath().path + "/"
    return Array(Set(String(decoding: data, as: UTF8.self).split(separator: "\n")
      .filter { $0.hasPrefix("n") }.map { String($0.dropFirst()).replacingOccurrences(of: base, with: "") })).sorted()
  }
}
