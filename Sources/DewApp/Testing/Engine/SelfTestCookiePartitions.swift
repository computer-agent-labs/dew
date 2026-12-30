#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import Darwin
import DewCore
import DewEngine

/// `cookiepartitions`: Chromium's cookies with their partition, and which sites' cookies changed (Chromium patch 0119).
///
/// Cookies set by a page on `localhost` and by its frame under `127.0.0.1` (two sites): a plain Secure one, a partitioned
/// one first-party and third-party, one set through DevTools with a partition, and one a `credentialless` frame sets
/// (a nonce partition: opaque). The engine's read must give each its partition and leave the plain one unflagged. Then
/// the change notice, watching `localhost`: it comes for `document.cookie`, a fetch's Set-Cookie, an extension's
/// `chrome.cookies` and a delete; not for another site, a partitioned cookie or an overwrite that changes nothing; after
/// the network service is killed it says changes were missed and keeps working; with no site list it names every site;
/// after an unwatch, nothing. A separate-cookies profile: a read right after its context is made (before it loads) waits
/// for it and tells its partitions, its watch hears its changes, and a read across a network service restart still tells
/// them (never CEF's read). Cookie sync's set for the site leaves the partitioned ones out. Without the patch: the
/// engine says it doesn't know partitions and watches nothing, and what cookie sync does with them today is reported.
/// The change notices a self-test heard, oldest first.
@MainActor
private final class Notices {
  var list: [CookieChangeNotice] = []
}

extension SelfTestRunner {
  var cookieProbeExtensionURL: URL { probeExtensionURL.deletingLastPathComponent().appendingPathComponent("cookie-probe") }

  func suiteCookiePartitions() async {
    let profile = ProfileKind.shared
    let knows = engine.knowsCookiePartitions(profile: profile)
    let site = altFixtures.host ?? "localhost"
    let otherSite = fixtures.host ?? "127.0.0.1"

    func setCookie(_ base: URL, _ cookies: [String]) -> URL {
      var c = URLComponents(url: base.appendingPathComponent("setcookie"), resolvingAgainstBaseURL: false)!
      c.percentEncodedQueryItems = cookies.map { URLQueryItem(name: "c", value: $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics)) }
      return c.url!
    }
    func embed(_ src: URL, credentialless: Bool = false) -> URL {
      var c = URLComponents(url: fixtures.appendingPathComponent("embed"), resolvingAgainstBaseURL: false)!
      c.percentEncodedQueryItems = [URLQueryItem(name: "src", value: src.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics))]
        + (credentialless ? [URLQueryItem(name: "credentialless", value: "1")] : [])
      return c.url!
    }
    func load(_ url: URL) async -> HarnessTab {
      let tab = harness.newTab(url: url, profile: profile)
      _ = await waitLoaded(tab.handle)
      return tab
    }
    let hour = "Path=/; Max-Age=3600"

    // MARK: Partitions

    let first = await load(setCookie(altFixtures, ["cp-plain=1; Secure; \(hour)", "cp-first=1; Secure; SameSite=None; Partitioned; \(hour)"]))
    let third = await load(embed(setCookie(altFixtures, ["cp-third=1; Secure; SameSite=None; Partitioned; \(hour)"])))
    let opaque = await load(embed(setCookie(altFixtures, ["cp-opaque=1; Secure; SameSite=None; \(hour)"]), credentialless: true))
    let (_, cdpError) = await DewEngineBootstrap.devTools(first.handle, method: "Network.setCookie", params: """
      {"name":"cp-cdp","value":"1","url":"http://\(site)/","secure":true,"sameSite":"None","partitionKey":{"topLevelSite":"https://example.com","hasCrossSiteAncestor":true}}
      """)
    await sleepSeconds(1)  // the frames' responses
    let all = await engine.allCookies(profile: profile)
    func named(_ name: String) -> [CookieRecord] { all.filter { $0.name == name } }
    func describe(_ name: String) -> String {
      let list = named(name)
      return list.isEmpty ? "\(name): none" : list.map { "\(name)@\($0.domain) secure=\($0.isSecure) partition=\($0.partitionKey.map { "\"\($0)\"" } ?? "nil")" }
        .joined(separator: ", ")
    }
    // What cookie sync would send for the site: persistent cookies its read calls unpartitioned.
    let synced = Set(LiveCookies.records(all, profileKey: "personal").values.flatMap { fields in
      (fields[LiveCookies.field]?.array ?? []).compactMap { $0.object?["name"]?.string }
    })
    let partitionedSynced = ["cp-first", "cp-third", "cp-opaque", "cp-cdp"].filter { synced.contains($0) && !named($0).isEmpty }
    notes.append("cookiepartitions: engine knows partitions=\(knows); partitioned cookies in the sync set: \(partitionedSynced.count) of 4 "
                 + "(\(partitionedSynced.joined(separator: ","))); plain in it: \(synced.contains("cp-plain"))")
    guard knows else {
      // Without the patch: what cookie sync does today (CEF's visitor, the same read as before the patch).
      check("today-partitioned-cookies-sync-as-plain", !partitionedSynced.isEmpty,
            "\(partitionedSynced.count) partitioned cookies in the sync set; \(["cp-first", "cp-third", "cp-opaque", "cp-cdp"].map(describe).joined(separator: "; "))")
      let watches = engine.watchCookieChanges(profile: profile, sites: [site]) { _ in }
      check("partitions-unknown-watches-nothing", !watches, "watch=\(watches)")
      for tab in [first, third, opaque] { harness.closeTab(tab) }
      return
    }
    check("sync-leaves-partitioned-out", partitionedSynced.isEmpty && synced.contains("cp-plain"),
          "partitioned in the sync set: \(partitionedSynced); plain: \(synced.contains("cp-plain"))")
    let plain = named("cp-plain")
    check("partition-plain-secure-unflagged", plain.count == 1 && plain[0].isSecure && plain[0].partitionKey == nil && plain[0].value == "1",
          describe("cp-plain"))
    check("partition-first-party", named("cp-first").map(\.partitionKey) == ["http://\(site)"], describe("cp-first"))
    check("partition-third-party", named("cp-third").map(\.partitionKey) == ["http://\(otherSite)"], describe("cp-third"))
    check("partition-devtools-set", cdpError == nil && named("cp-cdp").map(\.partitionKey) == ["https://example.com"],
          "\(describe("cp-cdp")) err=\(cdpError ?? "")")
    check("partition-opaque", named("cp-opaque").map(\.partitionKey) == [""], describe("cp-opaque"))
    // What DevTools says of the same cookies (the read the app used before): names and partition fields only.
    let (json, _) = await DewEngineBootstrap.devTools(first.handle, method: "Network.getAllCookies", params: "{}")
    if let json, let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
       let list = object["cookies"] as? [[String: Any]] {
      let ours = list.filter { ($0["name"] as? String)?.hasPrefix("cp-") == true }.map {
        "\($0["name"] ?? "?") key=\($0["partitionKey"] != nil) opaque=\($0["partitionKeyOpaque"] as? Bool ?? false)"
      }
      notes.append("cookiepartitions: DevTools' read of the same cookies: \(ours.sorted().joined(separator: "; "))")
    }
    for tab in [first, third, opaque] { harness.closeTab(tab) }

    // MARK: Change notice

    let notices = Notices()
    let watching = engine.watchCookieChanges(profile: profile, sites: [site]) { notices.list.append($0) }
    check("watch-starts", watching, "")
    guard watching else { return }
    let page = await load(altFixture("basic.html"))
    let otherPage = await load(fixture("basic.html"))

    func heard(_ name: String, _ sites: Set<String>, timeout: TimeInterval = 3, _ action: () async -> Void) async {
      notices.list.removeAll()
      let started = Date()
      await action()
      let ok = await waitUntil(timeout) { notices.list.contains { $0.sites.isSuperset(of: sites) } }
      check(name, ok, "notices=\(notices.list.map { "\($0.sites.sorted())\($0.missed ? " missed" : "")" })",
            ms: Date().timeIntervalSince(started) * 1000)
    }
    func notHeard(_ name: String, _ action: () async -> Void) async {
      await sleepSeconds(0.5)  // past the window of anything earlier
      notices.list.removeAll()
      await action()
      await sleepSeconds(1)
      check(name, notices.list.allSatisfy { !$0.sites.contains(site) }, "notices=\(notices.list.map { $0.sites.sorted() })")
    }

    await heard("notice-document-cookie", [site]) { _ = await eval(page.handle, "document.cookie = 'cn-doc=1; path=/; max-age=3600'; 'ok'") }
    await heard("notice-fetch-set-cookie", [site]) {
      _ = await eval(page.handle, "fetch('\(setCookie(altFixtures, ["cn-fetch=1; \(hour)"]).absoluteString)'); 'ok'")
    }
    var probeID: String?
    do { probeID = try await engine.extensions.loadUnpacked(at: cookieProbeExtensionURL) } catch { notes.append("cookie-probe load: \(error)") }
    if let probeID, let url = URL(string: "chrome-extension://\(probeID)/page.html") {
      let probePage = await load(url)
      _ = await evalWait(probePage.handle, "typeof window.setCookie", equals: "\"function\"", timeout: 8)
      await heard("notice-extension-write", [site]) {
        _ = await eval(probePage.handle, "window.setCookie('\(altFixtures.absoluteString)', 'cn-ext', '1'); 'ok'")
      }
      await heard("notice-extension-remove", [site]) { _ = await eval(probePage.handle, "window.removeCookie('\(altFixtures.absoluteString)', 'cn-ext'); 'ok'") }
      harness.closeTab(probePage)
      try? await engine.extensions.uninstall(probeID)
    } else {
      check("notice-extension-write", false, "cookie-probe extension didn't load")
    }
    await heard("notice-delete", [site]) { _ = await eval(page.handle, "document.cookie = 'cn-doc=; path=/; max-age=0'; 'ok'") }
    await notHeard("no-notice-other-site") { _ = await eval(otherPage.handle, "document.cookie = 'cn-other=1; path=/; max-age=3600'; 'ok'") }
    await notHeard("no-notice-partitioned") {
      let tab = await load(embed(setCookie(altFixtures, ["cn-part=1; Secure; SameSite=None; Partitioned; \(hour)"])))
      await sleepSeconds(0.5)
      harness.closeTab(tab)
    }
    await heard("notice-session-cookie", [site]) { _ = await eval(page.handle, "document.cookie = 'cn-same=1; path=/'; 'ok'") }
    await notHeard("no-notice-unchanged-overwrite") { _ = await eval(page.handle, "document.cookie = 'cn-same=1; path=/'; 'ok'") }

    // The network service restarts: the listener comes back, and says changes in between were missed.
    if let pid = Self.networkServicePID() {
      notices.list.removeAll()
      let killed = kill(pid, SIGKILL) == 0
      let missed = await waitUntil(15) { notices.list.contains(where: \.missed) }
      check("notice-missed-after-network-restart", killed && missed, "killed=\(killed) notices=\(notices.list.map { "\($0.sites.sorted()) missed=\($0.missed)" })")
      await sleepSeconds(1)
      await heard("notice-after-network-restart", [site], timeout: 5) {
        _ = await eval(page.handle, "document.cookie = 'cn-after=1; path=/; max-age=3600'; 'ok'")
      }
      let after = await engine.allCookies(profile: profile)
      check("read-after-network-restart", after.contains { $0.name == "cn-after" }, "\(after.count) cookies")
    } else {
      check("notice-missed-after-network-restart", false, "no network service process found")
    }

    // No site list: every site's change, by its site.
    _ = engine.watchCookieChanges(profile: profile, sites: nil) { notices.list.append($0) }
    await heard("notice-every-site", [otherSite]) { _ = await eval(otherPage.handle, "document.cookie = 'cn-every=1; path=/; max-age=3600'; 'ok'") }

    engine.unwatchCookieChanges(profile: profile)
    await notHeard("no-notice-after-unwatch") { _ = await eval(page.handle, "document.cookie = 'cn-unwatched=1; path=/; max-age=3600'; 'ok'") }
    harness.closeTab(page)
    harness.closeTab(otherPage)

    // MARK: A separate-cookies profile

    // Its context loads asynchronously: the read asked as it's made, before that, waits for it (CEF's read would give
    // its partitioned cookies as plain ones).
    let separate = ProfileKind.isolated(id: "selftest-cookiepartitions-\(UUID().uuidString.prefix(8))")
    let askedBefore = DewEngineCore.cookieReadsAskedAgain
    let separatePage = harness.newTab(url: setCookie(altFixtures, ["sp-plain=1; Secure; \(hour)", "sp-first=1; Secure; SameSite=None; Partitioned; \(hour)"]),
                                      profile: separate)
    let knowsAtOnce = engine.knowsCookiePartitions(profile: separate)
    let early = await engine.readCookies(profile: separate)
    check("separate-read-waits-for-its-profile", knowsAtOnce && early != nil && DewEngineCore.cookieReadsAskedAgain > askedBefore,
          "knows=\(knowsAtOnce) read=\(early.map { "\($0.count) cookies" } ?? "failed") askedAgain=\(DewEngineCore.cookieReadsAskedAgain - askedBefore)")
    _ = await waitLoaded(separatePage.handle)
    await sleepSeconds(0.5)
    func separateCookies(_ list: [CookieRecord]?) -> String {
      guard let list else { return "read failed" }
      return list.filter { $0.name.hasPrefix("sp-") }.map { "\($0.name) partition=\($0.partitionKey.map { "\"\($0)\"" } ?? "nil")" }.sorted()
        .joined(separator: ", ")
    }
    let loaded = await engine.readCookies(profile: separate)
    check("separate-partitions", loaded?.first { $0.name == "sp-first" }?.partitionKey == "http://\(site)"
          && loaded?.first { $0.name == "sp-plain" }.map { $0.partitionKey == nil } == true, separateCookies(loaded))
    let separateNotices = Notices()
    let separateWatch = engine.watchCookieChanges(profile: separate, sites: [site]) { separateNotices.list.append($0) }
    _ = await eval(separatePage.handle, "document.cookie = 'sp-doc=1; path=/; max-age=3600'; 'ok'")
    let separateHeard = await waitUntil(3) { separateNotices.list.contains { $0.sites.contains(site) } }
    check("separate-notice", separateWatch && separateHeard, "watch=\(separateWatch) notices=\(separateNotices.list.map { $0.sites.sorted() })")
    engine.unwatchCookieChanges(profile: separate)
    // The network service killed as a read is asked: the read is asked again, never CEF's. Its cookies on disk first: a
    // killed network service loses changes its store hadn't written yet.
    await engine.flushCookies(profile: separate)
    if let pid = Self.networkServicePID() {
      let askedThen = DewEngineCore.cookieReadsAskedAgain
      let killed = kill(pid, SIGKILL) == 0
      let during = await engine.readCookies(profile: separate)
      check("separate-read-across-network-restart", killed && during?.first { $0.name == "sp-first" }?.partitionKey == "http://\(site)",
            "killed=\(killed) \(separateCookies(during)) askedAgain=\(DewEngineCore.cookieReadsAskedAgain - askedThen)")
    } else {
      check("separate-read-across-network-restart", false, "no network service process found")
    }
    harness.closeTab(separatePage)
    await engine.deleteProfileData(separate)
  }

  /// The engine's network service process (a child of this app), if it runs out of process.
  static func networkServicePID() -> pid_t? {
    let ps = Process()
    ps.executableURL = URL(fileURLWithPath: "/bin/ps")
    ps.arguments = ["-axo", "pid=,ppid=,command="]
    let pipe = Pipe()
    ps.standardOutput = pipe
    guard (try? ps.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    ps.waitUntilExit()
    let me = getpid()
    for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
      let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
      guard parts.count == 3, let pid = pid_t(parts[0]), pid_t(parts[1]) == me,
            parts[2].contains("network.mojom.NetworkService") else { continue }
      return pid
    }
    return nil
  }
}
