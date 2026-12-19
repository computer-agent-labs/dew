#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore
import DewEngine

/// `extbridge` (no network): one extension, Chromium's, for pages in another engine (Chromium patch 0077,
/// `DewExtensionBridge`). The bridge-probe extension's worker answers with what Chromium told it about the sender.
/// - A stand-in (marked before its first document) runs no content script; a normal page at the same address does.
/// - A port opened from the embedder as the extension's content script in the stand-in reaches its worker, with the
///   stand-in as `sender.tab` and its top frame as the frame; with a frame the stand-in doesn't have, that frame.
/// - The worker's `tabs.sendMessage` to the stand-in comes back to the embedder, whose answer reaches the worker.
/// - chrome.storage through the export: set, read by the worker, the change told to the embedder with its access level; a
///   content script's call to an area it may not reach (session) is refused.
/// - Patch 0101: stand-ins of two sites share one renderer process, a normal page of a stand-in's site isn't in it, and
///   it's still alive at the end of the run. They read the stand-in's process through 0101's export
///   (`dew_stand_in_process_v1`), so on an engine with 0077 but not 0101 they come back ENV.
extension SelfTestRunner {
  var bridgeProbeExtensionURL: URL { probeExtensionURL.deletingLastPathComponent().appendingPathComponent("bridge-probe") }
  /// The local bridge probe's folder (`bridge-probe-local`).
  var narrowSourceURL: URL { probeExtensionURL.deletingLastPathComponent().appendingPathComponent("bridge-probe-local") }

  func suiteExtensionBridge() async {
    guard DewExtensionBridge.available else {
      check("extbridge-available", false, "the engine has no patch 0077 exports")
      return
    }
    check("extbridge-available", true)
    var events: [[String: Any]] = []
    // When set, the handler closes a `connect` at once, inside the event (an app answering "nothing listens").
    var closeOnConnect = false
    let handler: ([AnyHashable: Any]) -> Void = { event in
      MainActor.assumeIsolated {
        let event = event as? [String: Any] ?? [:]
        events.append(event)
        if closeOnConnect, event["event"] as? String == "connect", let port = event["port"] as? String {
          DewExtensionBridge.closePort(port, error: "Could not establish connection. Receiving end does not exist.")
        }
      }
    }
    DewExtensionBridge.setEventHandler(handler)
    defer { DewExtensionBridge.setEventHandler(nil) }
    func event(_ label: String, timeout: TimeInterval = 10, _ matches: ([String: Any]) -> Bool) async -> [String: Any]? {
      let deadline = Date().addingTimeInterval(timeout)
      while Date() < deadline {
        if let found = events.first(where: matches) { return found }
        await sleepSeconds(0.05)
      }
      progress("extbridge: no \(label) event; events: \(events.map { $0["event"] as? String ?? "?" })")
      return nil
    }
    func json(_ text: Any?) -> [String: Any] {
      guard let text = text as? String, let data = text.data(using: .utf8) else { return [:] }
      return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
    func storage(_ browser: Int, _ id: String, _ area: String, _ op: String, _ args: String?, contentScript: Bool) async -> (Bool, String) {
      await withCheckedContinuation { c in
        let started = DewExtensionBridge.storage(inBrowser: browser, extension: id, area: area, operation: op, argumentsJSON: args,
                                                fromContentScript: contentScript) { ok, json in c.resume(returning: (ok, json)) }
        if !started { c.resume(returning: (false, "not started")) }
      }
    }

    let ext = engine.extensions
    guard let id = try? await ext.loadUnpacked(at: bridgeProbeExtensionURL) else {
      check("extbridge-load", false, "loadUnpacked failed")
      return
    }
    await sleepSeconds(1)
    let page = fixtures.appendingPathComponent("basic.html")

    // A normal page at that address runs the content script.
    let normal = harness.newTab(url: page)
    _ = await waitLoaded(normal.handle)
    let marked = await evalWait(normal.handle, "document.documentElement.dataset.bridgeProbe || ''", equals: "\"cs\"", timeout: 8)
    check("extbridge-normal-page-runs-content-script", marked == "\"cs\"", marked ?? "nil")

    // The stand-in: made with no document, marked, then at the page's address.
    let standIn = harness.newTab(url: nil)
    var waited = 0.0
    while standIn.handle.id.rawValue <= 0, waited < 10 {
      await sleepSeconds(0.05)
      waited += 0.05
    }
    let browser = standIn.handle.id.rawValue
    check("extbridge-stand-in-marked", browser > 0 && DewExtensionBridge.setStandIn(true, browser: browser), "browser \(browser)")
    // At the page's address as a placeholder: nothing fetched (the fixture's own text never arrives), the page's title.
    check("extbridge-placeholder-load", DewExtensionBridge.loadPlaceholder(inBrowser: browser, url: page, title: "Stand <in> & title"))
    _ = await waitLoaded(standIn.handle)
    await sleepSeconds(1.5)
    let placeholder = await eval(standIn.handle, "JSON.stringify([location.href, document.title, document.body ? document.body.innerText.length : -1, performance.getEntriesByType('navigation')[0] ? performance.getEntriesByType('navigation')[0].transferSize : -1])")
    let placed = (placeholder.flatMap { try? JSONDecoder().decode(String.self, from: Data($0.utf8)) })
      .flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [Any] } ?? []
    check("extbridge-placeholder-at-address", placed.first as? String == page.absoluteString && placed.dropFirst().first as? String == "Stand <in> & title"
            && (placed.dropFirst(2).first as? NSNumber)?.intValue == 0, placeholder ?? "nil")
    let quiet = await eval(standIn.handle, "document.documentElement.dataset.bridgeProbe || 'none'")
    check("extbridge-stand-in-runs-no-content-script", quiet == "\"none\"", quiet ?? "nil")

    // Patch 0101: stand-ins of every site share one renderer process, which no other page uses (a normal page of a
    // stand-in's site included). A stand-in's frames don't answer for their process (0101 refuses them the frame
    // interface that asks), so its pid is the engine's, read in its browser process (`dew_stand_in_process_v1`).
    let shareRows = ["extbridge-stand-ins-share-a-process", "extbridge-normal-page-not-in-stand-ins-process",
                     "extbridge-stand-ins-process-alive-at-end"]
    let tellsStandInProcess = DewExtensionBridge.standInProcessAvailable
    func pids(_ tab: HarnessTab) async -> Set<Int32> {
      let deadline = Date().addingTimeInterval(5)
      while Date() < deadline {
        let found = Set(await tab.handle.rendererProcessIDs())
        if !found.isEmpty { return found }
        await sleepSeconds(0.1)
      }
      return []
    }
    func standInPID(_ tab: HarnessTab) async -> Set<Int32> {
      let deadline = Date().addingTimeInterval(5)
      while Date() < deadline {
        let pid = DewExtensionBridge.standInProcess(ofBrowser: tab.handle.id.rawValue)
        if pid > 0 { return [Int32(pid)] }
        await sleepSeconds(0.1)
      }
      return []
    }
    let otherStandIn = harness.newTab(url: nil)
    var otherWaited = 0.0
    while otherStandIn.handle.id.rawValue <= 0, otherWaited < 10 {
      await sleepSeconds(0.05)
      otherWaited += 0.05
    }
    let otherBrowser = otherStandIn.handle.id.rawValue
    let otherSite = URL(string: "https://example.org/shared")!
    if otherBrowser > 0, DewExtensionBridge.setStandIn(true, browser: otherBrowser),
       DewExtensionBridge.loadPlaceholder(inBrowser: otherBrowser, url: otherSite, title: "Other site") {
      _ = await waitLoaded(otherStandIn.handle)
    }
    let standInPIDs = await standInPID(standIn), otherPIDs = await standInPID(otherStandIn), normalPIDs = await pids(normal)
    if tellsStandInProcess {
      check(shareRows[0], standInPIDs.count == 1 && otherPIDs == standInPIDs,
            "\(page.host ?? "?") \(standInPIDs), \(otherSite.host ?? "?") \(otherPIDs)")
      check(shareRows[1], !normalPIDs.isEmpty && !standInPIDs.isEmpty && normalPIDs.isDisjoint(with: standInPIDs),
            "normal page \(normalPIDs), stand-ins \(standInPIDs)")
    }
    harness.closeTab(otherStandIn)

    // A port as the content script of the stand-in's top frame.
    var started = Date()
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"ping":7}"#, userGesture: false)
      let reply = await event("reply") { $0["event"] as? String == "message" && $0["port"] as? String == port }
      let ms = Date().timeIntervalSince(started) * 1000
      let answer = json(reply?["data"])
      check("extbridge-port-reaches-worker", (answer["pong"] as? NSNumber)?.intValue == 7, "\(answer)", ms: ms)
      // The stand-in is the sender's tab (Chromium's tab id, not the CEF browser's): at the page's address.
      check("extbridge-sender-is-stand-in", ((answer["tab"] as? NSNumber)?.intValue ?? 0) > 0
              && answer["tabUrl"] as? String == page.absoluteString && (answer["frameId"] as? NSNumber)?.intValue == 0
              && (answer["url"] as? String) == page.absoluteString && answer["id"] as? String == id, "\(answer)")
      DewExtensionBridge.closePort(port, error: nil)
    } else {
      check("extbridge-port-reaches-worker", false, "open refused")
    }

    // A frame the stand-in doesn't have: the sender is that frame.
    let documentID = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    let subOrigin = "http://localhost:\(page.port ?? 80)"
    let frame: [String: Any] = ["frameId": 7, "parentFrameId": 0, "documentId": documentID,
                                "url": subOrigin + "/frame.html", "origin": subOrigin]
    events.removeAll()
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: frame, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"ping":8}"#, userGesture: false)
      let reply = await event("subframe reply") { $0["event"] as? String == "message" && $0["port"] as? String == port }
      let answer = json(reply?["data"])
      check("extbridge-subframe-sender", (answer["frameId"] as? NSNumber)?.intValue == 7 && answer["url"] as? String == subOrigin + "/frame.html"
              && answer["origin"] as? String == subOrigin && (answer["documentId"] as? String)?.uppercased() == documentID.uppercased()
              && answer["tabUrl"] as? String == page.absoluteString, "\(answer)")
    } else {
      check("extbridge-subframe-sender", false, "open refused")
    }

    // The page's subframes as Dew tells them (`frame`): the extension's webNavigation lists them, finds one by its id
    // and its document, gets their events, and no longer lists one that went. The stand-in's tab id is the sender's.
    /// The worker's answer to `message` from the stand-in's top frame.
    func ask(_ message: String, _ label: String) async -> [String: Any] {
      guard let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false,
                                                   name: "") else { return ["error": "open refused"] }
      events.removeAll()
      DewExtensionBridge.post(onPort: port, json: message, userGesture: false)
      let reply = await event(label) { $0["event"] as? String == "message" && $0["port"] as? String == port }
      DewExtensionBridge.closePort(port, error: nil)
      return json(reply?["data"])
    }
    let tabAnswer = await ask(#"{"ping":9}"#, "tab id")
    let tabID = DewExtensionBridge.tabID(ofBrowser: browser)
    check("extbridge-tab-id", tabID > 0 && (tabAnswer["tab"] as? NSNumber)?.intValue == tabID, "export \(tabID), sender \(tabAnswer["tab"] ?? "nil")")
    @MainActor func tell(_ event: String, frameID: Int = 7, document: String = documentID, url: String = subOrigin + "/frame.html") -> Bool {
      let body: [String: Any] = ["event": event, "frameId": frameID, "parentFrameId": 0, "url": url, "documentId": document]
      let text = String(decoding: (try? JSONSerialization.data(withJSONObject: body)) ?? Data(), as: UTF8.self)
      return DewExtensionBridge.reportFrame(inBrowser: browser, extension: id, event: text)
    }
    let told = tell("committed") && tell("domContentLoaded") && tell("completed")
    let listed = (await ask(#"{"frames":true}"#, "frames"))["frames"] as? [[String: Any]] ?? []
    let sub = listed.first { ($0["frameId"] as? NSNumber)?.intValue == 7 }
    check("extbridge-frames-listed", told && listed.count == 2 && sub?["url"] as? String == subOrigin + "/frame.html"
            && (sub?["parentFrameId"] as? NSNumber)?.intValue == 0 && (sub?["documentId"] as? String)?.uppercased() == documentID.uppercased()
            && sub?["parentDocumentId"] as? String != nil, "told \(told), \(listed)")
    let byID = (await ask(#"{"getFrame":{"frameId":7}}"#, "frame by id"))["frame"] as? [String: Any]
    let byDocument = (await ask("{\"getFrame\":{\"documentId\":\"\(documentID)\"}}", "frame by document"))["frame"] as? [String: Any]
    check("extbridge-frame-found", byID?["url"] as? String == subOrigin + "/frame.html" && byDocument?["url"] as? String == subOrigin + "/frame.html"
            && (byDocument?["parentFrameId"] as? NSNumber)?.intValue == 0, "by id \(byID ?? [:]), by document \(byDocument ?? [:])")
    let nav = ((await ask(#"{"nav":true}"#, "events"))["events"] as? [[String: Any]] ?? []).filter { ($0["frameId"] as? NSNumber)?.intValue == 7 }
    check("extbridge-frame-events", nav.map { $0["event"] as? String ?? "" } == ["onBeforeNavigate", "onCommitted", "onDOMContentLoaded", "onCompleted"]
            && nav.dropFirst().allSatisfy { ($0["documentId"] as? String)?.uppercased() == documentID.uppercased() }, "\(nav)")
    // Another extension's view, and a document that isn't the frame's, change nothing; a top frame is refused.
    let stray = !tell("completed", document: UUID().uuidString.replacingOccurrences(of: "-", with: "")) && !tell("committed", frameID: 0)
    let removed = tell("removed")
    let after = (await ask(#"{"frames":true}"#, "frames after"))["frames"] as? [[String: Any]] ?? []
    check("extbridge-frame-removed", stray && removed && after.count == 1, "stray refused \(stray), removed \(removed), \(after)")

    // The worker's tabs.sendMessage to the stand-in comes here; the answer goes back to it.
    events.removeAll()
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"push":"hello","frameId":0}"#, userGesture: false)
      let connect = await event("connect") { $0["event"] as? String == "connect" }
      check("extbridge-tab-message-comes-back", (connect?["browserId"] as? NSNumber)?.intValue == browser
              && connect?["extensionId"] as? String == id && connect?["channelType"] as? String == "sendMessage", "\(connect ?? [:])")
      if let receiver = connect?["port"] as? String {
        let message = await event("pushed message") { $0["event"] as? String == "message" && $0["port"] as? String == receiver }
        check("extbridge-tab-message-data", json(message?["data"])["push"] as? String == "hello", "\(message ?? [:])")
        DewExtensionBridge.post(onPort: receiver, json: #"{"got":"hello"}"#, userGesture: false)
        var pushed = ""
        started = Date()
        while Date().timeIntervalSince(started) < 10 {
          let (ok, value) = await storage(browser, id, "local", "get", #""pushed""#, contentScript: false)
          if ok, let got = (json(value)["pushed"] as? [String: Any])?["got"] as? String { pushed = got; break }
          await sleepSeconds(0.1)
        }
        check("extbridge-answer-reaches-worker", pushed == "hello", pushed)
      }
    } else {
      check("extbridge-tab-message-comes-back", false, "open refused")
    }

    // chrome.storage through the export.
    events.removeAll()
    let (setOK, setResult) = await storage(browser, id, "local", "set", #"{"k":"from-dew"}"#, contentScript: true)
    check("extbridge-storage-set", setOK, setResult)
    let changed = await event("storage change") { $0["event"] as? String == "storageChanged" && $0["extensionId"] as? String == id }
    let change = (changed?["changes"] as? [String: Any])?["k"] as? [String: Any]
    check("extbridge-storage-change-told", change?["newValue"] as? String == "from-dew" && changed?["area"] as? String == "local"
            && changed?["untrusted"] as? Bool == true, "\(changed ?? [:])")
    let (getOK, getResult) = await storage(browser, id, "local", "get", #"["k","missing"]"#, contentScript: true)
    check("extbridge-storage-get", getOK && json(getResult)["k"] as? String == "from-dew" && json(getResult)["missing"] == nil, getResult)
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      events.removeAll()
      DewExtensionBridge.post(onPort: port, json: #"{"ping":9}"#, userGesture: false)
      let reply = await event("storage reply") { $0["event"] as? String == "message" && $0["port"] as? String == port }
      check("extbridge-worker-reads-what-dew-wrote", json(reply?["data"])["k"] as? String == "from-dew", "\(reply ?? [:])")
    }
    let (sessionCS, sessionCSResult) = await storage(browser, id, "session", "get", nil, contentScript: true)
    check("extbridge-storage-session-refused-to-content-scripts", !sessionCS && sessionCSResult.contains("not allowed"), sessionCSResult)
    let (sessionFrame, sessionFrameResult) = await storage(browser, id, "session", "get", nil, contentScript: false)
    check("extbridge-storage-session-for-extension-frames", sessionFrame, sessionFrameResult)
    let (managedSet, managedResult) = await storage(browser, id, "managed", "set", #"{"x":1}"#, contentScript: false)
    check("extbridge-storage-managed-read-only", !managedSet && managedResult.contains("read-only"), managedResult)

    // What the extension sets up at run time (dew_extension_state_v1) and its changes told (extensionStateChanged).
    func state() async -> [String: Any] {
      let (ok, text): (Bool, String) = await withCheckedContinuation { c in
        let started = DewExtensionBridge.extensionState(inBrowser: browser, extension: id) { ok, text in
          c.resume(returning: (ok, text))
        }
        if !started { c.resume(returning: (false, "not started")) }
      }
      return ok ? json(text) : ["error": text]
    }
    func ids(_ state: [String: Any], _ key: String) -> [String] {
      (state[key] as? [[String: Any]] ?? []).map { "\($0["id"] ?? "")" }.sorted()
    }
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      events.removeAll()
      DewExtensionBridge.post(onPort: port, json: #"{"state":"on"}"#, userGesture: false)
      let set = await event("state reply") { $0["event"] as? String == "message" && $0["port"] as? String == port }
      check("extbridge-state-set-by-worker", json(set?["data"])["ok"] as? Bool == true, "\(set ?? [:])")
      let rules = await event("rules change") {
        $0["event"] as? String == "extensionStateChanged" && $0["extensionId"] as? String == id && $0["what"] as? String == "rules"
      }
      let scripts = await event("scripts change") {
        $0["event"] as? String == "extensionStateChanged" && $0["extensionId"] as? String == id && $0["what"] as? String == "scripts"
      }
      check("extbridge-state-changes-told", rules != nil && scripts != nil && !((rules?["profile"] as? String) ?? "").isEmpty,
            "rules \(rules ?? [:]), scripts \(scripts ?? [:])")
      let on = await state()
      let script = (on["contentScripts"] as? [[String: Any]])?.first
      check("extbridge-state-export", Set(on["enabledRulesets"] as? [String] ?? []) == ["base", "later"] && ids(on, "dynamicRules") == ["1"]
              && (on["disabledRules"] as? [String: [Int]]) == ["base": [1]]
              && ids(on, "sessionRules") == ["2"] && script?["id"] as? String == "registered"
              && script?["js"] as? [String] == ["registered.js"], "\(on)")
      let port2 = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "")
      if let port2 {
        events.removeAll()
        DewExtensionBridge.post(onPort: port2, json: #"{"state":"off"}"#, userGesture: false)
        _ = await event("state off reply") { $0["event"] as? String == "message" && $0["port"] as? String == port2 }
      }
      let off = await state()
      check("extbridge-state-export-taken-back", off["enabledRulesets"] as? [String] == ["base"] && ids(off, "dynamicRules").isEmpty
              && (off["disabledRules"] as? [String: Any])?.isEmpty == true
              && ids(off, "sessionRules").isEmpty && (off["contentScripts"] as? [Any])?.isEmpty == true, "\(off)")

      // Read right as an extension loads, while Chromium may still be loading its rulesets: the ruleset it has on by
      // default reads as on (the export waits for that load as Chromium's own ruleset calls do), never as off.
      let fm = FileManager.default
      let early = fm.temporaryDirectory.appending(path: "extbridge-early-\(UUID().uuidString)", directoryHint: .isDirectory)
      if (try? fm.copyItem(at: narrowSourceURL, to: early)) != nil,
         let data = try? Data(contentsOf: early.appending(path: "manifest.json")),
         var manifest = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        manifest["name"] = "Dew Bridge Probe (rules at load)"
        manifest["permissions"] = ((manifest["permissions"] as? [String]) ?? []) + ["declarativeNetRequest"]
        manifest["declarative_net_request"] = ["rule_resources": [["id": "main", "enabled": true, "path": "main.json"]]]
        let rules: [[String: Any]] = (1...20000).map { i in
          ["id": i, "priority": 1, "action": ["type": "block"],
           "condition": ["urlFilter": "||dew-early-\(i).invalid^", "resourceTypes": ["script"]]]
        }
        try? JSONSerialization.data(withJSONObject: rules).write(to: early.appending(path: "main.json"))
        try? JSONSerialization.data(withJSONObject: manifest).write(to: early.appending(path: "manifest.json"))
        if let earlyID = try? await ext.loadUnpacked(at: early) {
          let (ok, text): (Bool, String) = await withCheckedContinuation { c in
            let started = DewExtensionBridge.extensionState(inBrowser: browser, extension: earlyID) { ok, text in
              c.resume(returning: (ok, text))
            }
            if !started { c.resume(returning: (false, "not started")) }
          }
          check("extbridge-state-read-at-load", ok && json(text)["enabledRulesets"] as? [String] == ["main"], text.prefix(300).description)
          try? await ext.uninstall(earlyID)
        } else {
          check("extbridge-state-read-at-load", false, "loadUnpacked failed")
        }
      } else {
        check("extbridge-state-read-at-load", false, "the probe copy couldn't be made")
      }
      try? fm.removeItem(at: early)
    } else {
      check("extbridge-state-export", false, "open refused")
    }

    // scripting.executeScript on the stand-in comes to the app, which runs it on its page (here: answers for frame 0).
    @MainActor func stored(_ key: String) async -> Any? {
      let started = Date()
      while Date().timeIntervalSince(started) < 10 {
        let (ok, value) = await storage(browser, id, "local", "get", "\"\(key)\"", contentScript: false)
        if ok, let found = json(value)[key] { return found }
        await sleepSeconds(0.1)
      }
      return nil
    }
    events.removeAll()
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"exec":true}"#, userGesture: false)
      let inject = await event("inject") { $0["event"] as? String == "inject" }
      let sources = inject?["sources"] as? [String] ?? []
      check("extbridge-script-to-app", inject?["kind"] as? String == "script" && (inject?["browserId"] as? NSNumber)?.intValue == browser
              && inject?["extensionId"] as? String == id && sources.first?.contains("a + b") == true && sources.first?.contains("2,3") == true,
            "\(inject ?? [:])")
      if let request = (inject?["request"] as? NSNumber)?.intValue {
        DewExtensionBridge.answerInjection(request, frames: [["frameId": 0, "result": 5]], error: nil)
        let exec = await stored("exec") as? [[String: Any]]
        check("extbridge-script-result-to-worker", (exec?.first?["result"] as? NSNumber)?.intValue == 5
                && (exec?.first?["frameId"] as? NSNumber)?.intValue == 0, "\(exec ?? [])")
      }
    }
    // scripting.insertCSS and removeCSS on the stand-in come to the app too.
    for (command, kind) in [("css", "insertCSS"), ("uncss", "removeCSS")] {
      events.removeAll()
      guard let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false,
                                                  name: "") else { continue }
      DewExtensionBridge.post(onPort: port, json: "{\"\(command)\":true}", userGesture: false)
      let inject = await event(kind) { $0["event"] as? String == "inject" }
      let sources = inject?["sources"] as? [String] ?? []
      check("extbridge-\(kind)-to-app", inject?["kind"] as? String == kind && sources.first?.contains("rgb(1, 2, 3)") == true
              && (inject?["browserId"] as? NSNumber)?.intValue == browser, "\(inject ?? [:])")
      if let request = (inject?["request"] as? NSNumber)?.intValue {
        DewExtensionBridge.answerInjection(request, frames: [["frameId": 0]], error: nil)
        let done = await stored(command) as? String
        check("extbridge-\(kind)-done-for-worker", done == "ok", done ?? "nil")
      }
    }

    // tabs.captureVisibleTab of the stand-in is the app's picture of its page.
    events.removeAll()
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"capture":true}"#, userGesture: false)
      let capture = await event("capture") { $0["event"] as? String == "capture" }
      check("extbridge-capture-to-app", capture?["format"] as? String == "png" && (capture?["browserId"] as? NSNumber)?.intValue == browser,
            "\(capture ?? [:])")
      if let request = (capture?["request"] as? NSNumber)?.intValue {
        DewExtensionBridge.answerCapture(request, dataURL: "data:image/png;base64,iVBORw0KGgo=", error: nil)
        let url = await stored("capture") as? String
        check("extbridge-capture-to-worker", url == "data:image/png;base64,", url ?? "nil")
      }
    }

    // The app closing a channel inside its `connect` event (events come on a later turn, so it may): the worker's
    // tabs.sendMessage fails as with no receiver, and nothing breaks.
    events.removeAll()
    closeOnConnect = true
    _ = await storage(browser, id, "local", "remove", #""pushed""#, contentScript: false)
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"push":"closed","frameId":0}"#, userGesture: false)
      let pushed = await stored("pushed") as? String
      check("extbridge-close-inside-connect", pushed?.hasPrefix("error:") == true, pushed ?? "nil")
    }
    closeOnConnect = false

    // A frame of the page by its id or its document: executeScript aimed there comes to the app with it.
    for byDocument in [false, true] {
      events.removeAll()
      _ = await storage(browser, id, "local", "remove", #""execFrame""#, contentScript: false)
      guard let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false,
                                                  name: "") else { continue }
      let ask = byDocument ? "{\"execFrame\":7,\"documentId\":\"\(documentID)\"}" : #"{"execFrame":7}"#
      DewExtensionBridge.post(onPort: port, json: ask, userGesture: false)
      let inject = await event("inject for a frame") { $0["event"] as? String == "inject" }
      let named = byDocument ? (inject?["documentIds"] as? [String])?.first?.uppercased() == documentID.uppercased()
                             : (inject?["frameIds"] as? [NSNumber])?.map(\.intValue) == [7]
      check("extbridge-inject-targets-frame-\(byDocument ? "document" : "id")", named && inject?["url"] as? String == page.absoluteString,
            "\(inject ?? [:])")
      if let request = (inject?["request"] as? NSNumber)?.intValue {
        DewExtensionBridge.answerInjection(request, frames: [["frameId": 7, "documentId": documentID, "result": "sub"]], error: nil)
        let results = await stored("execFrame") as? [[String: Any]]
        check("extbridge-inject-frame-result", (results?.first?["frameId"] as? NSNumber)?.intValue == 7 && results?.first?["result"] as? String == "sub",
              "\(results ?? [])")
      }
    }

    // An extension frame (the extension's own page in the page): a port as that frame; refused at another origin or as
    // the top frame.
    let extensionFrame: [String: Any] = ["frameId": 9, "parentFrameId": 0, "documentId": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                                         "url": "chrome-extension://\(id)/frame.html", "origin": "chrome-extension://\(id)"]
    events.removeAll()
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: extensionFrame, extensionFrame: true, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"ping":10}"#, userGesture: false)
      let reply = await event("extension frame reply") { $0["event"] as? String == "message" && $0["port"] as? String == port }
      let answer = json(reply?["data"])
      check("extbridge-extension-frame-port", answer["url"] as? String == "chrome-extension://\(id)/frame.html"
              && (answer["frameId"] as? NSNumber)?.intValue == 9, "\(answer)")
    } else {
      check("extbridge-extension-frame-port", false, "open refused")
    }
    var foreign = extensionFrame
    foreign["url"] = subOrigin + "/frame.html"
    foreign["origin"] = subOrigin
    check("extbridge-extension-frame-other-origin-refused",
          DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: foreign, extensionFrame: true, connect: false, name: "") == nil)
    var elsewhereAddress = extensionFrame
    elsewhereAddress["url"] = subOrigin + "/frame.html"
    check("extbridge-extension-frame-other-address-refused",
          DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: elsewhereAddress, extensionFrame: true, connect: false, name: "") == nil)
    check("extbridge-extension-frame-top-refused",
          DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: true, connect: false, name: "") == nil)
    var noDocument = frame
    noDocument["documentId"] = nil
    check("extbridge-frame-without-document-refused",
          DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: noDocument, extensionFrame: false, connect: false, name: "") == nil)

    // A local probe: its content scripts match 127.0.0.1 only and its host access is localhost only. Its content script's
    // port at the page comes from the matches alone (as many store extensions' do); `can_access` is host access; a frame
    // it has neither for is refused (and, below, scripting on a stand-in there).
    let narrowURL = narrowSourceURL
    let narrow = try? await ext.loadUnpacked(at: narrowURL)
    await sleepSeconds(1)
    let elsewhere = URL(string: "https://example.org/")!
    var noAccess = frame
    noAccess["url"] = "https://example.org/frame.html"
    noAccess["origin"] = "https://example.org"
    if let narrow {
      check("extbridge-can-access", DewExtensionBridge.canAccess(inBrowser: browser, extension: narrow, url: URL(string: subOrigin + "/frame.html")!)
              && !DewExtensionBridge.canAccess(inBrowser: browser, extension: narrow, url: elsewhere))
      check("extbridge-content-script-port-without-access-refused",
            DewExtensionBridge.openPort(inBrowser: browser, extension: narrow, frame: noAccess, extensionFrame: false, connect: false, name: "") == nil)
      events.removeAll()
      if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: narrow, frame: nil, extensionFrame: false, connect: false, name: "") {
        DewExtensionBridge.post(onPort: port, json: #"{"ping":11}"#, userGesture: false)
        let reply = await event("matches-only reply") { $0["event"] as? String == "message" && $0["port"] as? String == port }
        let answer = json(reply?["data"])
        check("extbridge-matches-only-port", (answer["pong"] as? NSNumber)?.intValue == 11 && answer["tabUrl"] as? String == page.absoluteString,
              "\(answer)")
      } else {
        check("extbridge-matches-only-port", false, "open refused")
      }
    } else {
      check("extbridge-can-access", false, "the local probe didn't load")
    }

    // A normal tab (a page in Chromium) still takes Chromium's own path.
    _ = await storage(browser, id, "local", "remove", #""normal""#, contentScript: false)
    events.removeAll()
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"normal":true}"#, userGesture: false)
      let normalResult = await stored("normal") as? [String: Any]
      check("extbridge-normal-tab-chromium-path", normalResult?["answer"] as? String == "normal-cs" && normalResult?["exec"] as? String == "ran in Chromium"
              && !events.contains { $0["event"] as? String == "inject" }, "\(normalResult ?? [:])")
    }

    // No handler: scripting on a stand-in fails at once, and nothing waits.
    DewExtensionBridge.setEventHandler(nil)
    _ = await storage(browser, id, "local", "remove", #""exec""#, contentScript: false)
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"exec":true}"#, userGesture: false)
      let exec = await stored("exec") as? String
      // Without the app, nothing is sent anywhere: Chromium's own path, which a stand-in refuses.
      check("extbridge-no-handler-refuses", exec?.hasPrefix("error:") == true, exec ?? "nil")
    }
    DewExtensionBridge.setEventHandler(handler)

    // A new document of the stand-in ends its channels and its pending scripts.
    events.removeAll()
    _ = await storage(browser, id, "local", "remove", #""exec""#, contentScript: false)
    if let held = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: true, name: "held"),
       let asker = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: asker, json: #"{"exec":true}"#, userGesture: false)
      _ = await event("inject to leave pending") { $0["event"] as? String == "inject" }
      DewExtensionBridge.loadPlaceholder(inBrowser: browser, url: page.appendingPathComponent("next"), title: "Next")
      let ended = await event("the held port ended") { $0["event"] as? String == "disconnect" && $0["port"] as? String == held }
      check("extbridge-new-document-ends-ports", ended != nil, "\(ended ?? [:])")
      let exec = await stored("exec") as? String
      check("extbridge-new-document-fails-pending-scripts", exec?.hasPrefix("error:") == true, exec ?? "nil")
      _ = await waitLoaded(standIn.handle)
    }

    // Scripting on a stand-in at a page the extension may not access: refused, never sent to the app.
    events.removeAll()
    DewExtensionBridge.loadPlaceholder(inBrowser: browser, url: elsewhere, title: "Elsewhere")
    _ = await waitLoaded(standIn.handle)
    await sleepSeconds(0.5)
    _ = await storage(browser, id, "local", "remove", #""exec""#, contentScript: false)
    // The top frame's own port is refused there too, so the worker is asked from a frame of the page that it may access.
    if let narrow, let port = DewExtensionBridge.openPort(inBrowser: browser, extension: narrow, frame: frame, extensionFrame: false, connect: false, name: "") {
      DewExtensionBridge.post(onPort: port, json: #"{"exec":true}"#, userGesture: false)
      var exec: String?
      let deadline = Date().addingTimeInterval(10)
      while exec == nil, Date() < deadline {
        let (ok, value) = await storage(browser, narrow, "local", "get", #""exec""#, contentScript: false)
        if ok { exec = json(value)["exec"] as? String }
        if exec == nil { await sleepSeconds(0.1) }
      }
      check("extbridge-inject-without-access-refused", exec?.hasPrefix("error:") == true && !events.contains { $0["event"] as? String == "inject" },
            exec ?? "nil")
    }

    // A connect port the embedder closes, and one to an extension that isn't there.
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: true, name: "dew") {
      check("extbridge-connect-close", DewExtensionBridge.closePort(port, error: nil), port)
    }
    events.removeAll()
    if let port = DewExtensionBridge.openPort(inBrowser: browser, extension: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", frame: nil, extensionFrame: false,
                                             connect: false, name: "") {
      let gone = await event("no receiver") { $0["event"] as? String == "disconnect" && $0["port"] as? String == port }
      check("extbridge-no-such-extension-disconnects", !((gone?["error"] as? String) ?? "").isEmpty, "\(gone ?? [:])")
    }

    // A placeholder fetches nothing from the site (its document, its icon), and no channel opens while it loads; the
    // first one after is the new document's, and stays.
    let server = harness.fixtures
    let seenBefore = server?.requestsSeen().count ?? 0
    let probeURL = URL(string: "http://localhost:\(page.port ?? 80)/standin-probe.html?n=\(UUID().uuidString)")!
    events.removeAll()
    DewExtensionBridge.loadPlaceholder(inBrowser: browser, url: probeURL, title: "Probe")
    check("extbridge-open-refused-while-placeholder-loads",
          DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: true, name: "early") == nil)
    // Its end is told (`placeholderReady`): the first open after it is taken at once.
    let ready = await event("placeholderReady") {
      $0["event"] as? String == "placeholderReady" && ($0["browserId"] as? NSNumber)?.intValue == browser
    }
    check("extbridge-placeholder-ready-event", ready?["url"] as? String == probeURL.absoluteString && ready?["committed"] as? Bool == true,
          "\(ready ?? [:])")
    let firstPort = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "")
    _ = await waitLoaded(standIn.handle)
    await sleepSeconds(1.5)
    let fetched: [String] = server.map { Array($0.requestsSeen().dropFirst(seenBefore)) } ?? []
    let fromSite = fetched.filter { $0.hasPrefix("localhost") }
    check("extbridge-placeholder-fetches-nothing", server != nil && fromSite.isEmpty, "\(fromSite)")
    if let firstPort {
      // Not ended with the old document: the worker's answer comes back on it.
      DewExtensionBridge.post(onPort: firstPort, json: #"{"ping":13}"#, userGesture: false)
      let reply = await event("the first port's reply") { $0["event"] as? String == "message" && $0["port"] as? String == firstPort }
      let endedByCommit = events.contains {
        $0["event"] as? String == "disconnect" && $0["port"] as? String == firstPort
          && ($0["error"] as? String ?? "").contains("another document")
      }
      check("extbridge-port-after-placeholder-stays", (json(reply?["data"])["pong"] as? NSNumber)?.intValue == 13 && !endedByCommit,
            "\(reply ?? [:])")
    } else {
      check("extbridge-port-after-placeholder-stays", false, "never opened")
    }

    // A placeholder replaced by the next one before it commits (the page went to a second document at once): its end
    // isn't the stand-in's document being in. One ready is told, the second's, once it committed; ports wait for it.
    let replacedURL = URL(string: "http://localhost:\(page.port ?? 80)/standin-probe.html?n=replaced-\(UUID().uuidString)")!
    // The second at the probe's address again, so the stand-in stays where the checks below expect it.
    let replacingURL = probeURL
    events.removeAll()
    DewExtensionBridge.loadPlaceholder(inBrowser: browser, url: replacedURL, title: "Replaced")
    DewExtensionBridge.loadPlaceholder(inBrowser: browser, url: replacingURL, title: "Probe")
    // A subframe of the new document told while its placeholder loads: it reaches the extension after the top frame's
    // commit (an extension that tracks frames starts its list again at a new top document).
    let heldDocument = UUID().uuidString.replacingOccurrences(of: "-", with: "")
    let heldTold = tell("committed", frameID: 9, document: heldDocument, url: subOrigin + "/held.html")
    let firstReady = await event("placeholderReady after a replaced one") {
      $0["event"] as? String == "placeholderReady" && ($0["browserId"] as? NSNumber)?.intValue == browser
    }
    await sleepSeconds(1)
    let readies = events.filter { $0["event"] as? String == "placeholderReady" && ($0["browserId"] as? NSNumber)?.intValue == browser }
    check("extbridge-placeholder-replaced-ready-once", firstReady?["url"] as? String == replacingURL.absoluteString
            && firstReady?["committed"] as? Bool == true && readies.count == 1, "\(readies)")
    let order = ((await ask(#"{"nav":true}"#, "events in order"))["events"] as? [[String: Any]] ?? []).filter { $0["event"] as? String == "onCommitted" }
    let topAt = order.lastIndex { ($0["frameId"] as? NSNumber)?.intValue == 0 && $0["url"] as? String == replacingURL.absoluteString }
    let heldAt = order.firstIndex { ($0["documentId"] as? String)?.uppercased() == heldDocument.uppercased() }
    let topDocument = topAt.flatMap { order[$0]["documentId"] as? String }
    let heldParent = heldAt.flatMap { order[$0]["parentDocumentId"] as? String }
    check("extbridge-held-frame-after-top-commit", heldTold && topAt != nil && heldAt != nil && topAt! < heldAt!
            && heldParent != nil && heldParent == topDocument, "top at \(topAt.map(String.init) ?? "-"), held at \(heldAt.map(String.init) ?? "-"), \(order.suffix(4))")
    _ = await waitLoaded(standIn.handle)

    // Tab calls on a stand-in go to the app, which does them to its page (here: answers them); a stand-in is never
    // discarded.
    @MainActor func tabCall(_ call: String, url: String? = nil, onUrl: String? = nil, wait: TimeInterval = 5) async -> [String: Any]? {
      _ = await storage(browser, id, "local", "remove", #""tabCall""#, contentScript: false)
      events.removeAll()
      guard let port = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false,
                                                  connect: false, name: "") else { return nil }
      var message: [String: Any] = ["tabCall": call]
      if let url { message["url"] = url }
      if let onUrl { message["onUrl"] = onUrl }
      let text = String(decoding: (try? JSONSerialization.data(withJSONObject: message)) ?? Data("{}".utf8), as: UTF8.self)
      DewExtensionBridge.post(onPort: port, json: text, userGesture: false)
      return await event("tabCall \(call)", timeout: wait) { $0["event"] as? String == "tabCall" }
    }
    @MainActor func outcome() async -> [String: Any] { await stored("tabCall") as? [String: Any] ?? [:] }
    let target = page.appendingPathComponent("went")
    let navigate = await tabCall("navigate", url: target.absoluteString)
    if let request = (navigate?["request"] as? NSNumber)?.intValue { DewExtensionBridge.answerTabCall(request, error: nil, madeBrowser: 0) }
    let navigated = await outcome()
    check("extbridge-tab-navigate-to-app", navigate?["call"] as? String == "navigate" && navigate?["url"] as? String == target.absoluteString
            && (navigate?["browserId"] as? NSNumber)?.intValue == browser && navigated["ok"] as? Bool == true
            && navigated["url"] as? String == probeURL.absoluteString, "\(navigate ?? [:]) \(navigated)")
    // An activation needs no answer (it has no request); tabs.update answers as it does.
    let activate = await tabCall("activate")
    let activated = await outcome()
    check("extbridge-tab-activate-to-app", activate?["call"] as? String == "activate" && activate?["request"] == nil
            && activated["ok"] as? Bool == true, "\(activate ?? [:]) \(activated)")
    // A mute is the page's too, with no answer needed; the stand-in's own state follows.
    let mute = await tabCall("mute")
    let muted = await outcome()
    check("extbridge-tab-mute-to-app", mute?["call"] as? String == "mute" && mute?["muted"] as? Bool == true && mute?["request"] == nil
            && muted["ok"] as? Bool == true && muted["muted"] as? Bool == true, "\(mute ?? [:]) \(muted)")
    // A call answered after the stand-in's own navigation committed (the app answers once its page got there): the
    // call stays open through that commit, and the answer is the call's.
    let late = await tabCall("navigate", url: page.appendingPathComponent("later").absoluteString)
    DewExtensionBridge.loadPlaceholder(inBrowser: browser, url: page.appendingPathComponent("later"), title: "Later")
    _ = await event("the stand-in's own commit") {
      $0["event"] as? String == "placeholderReady" && ($0["browserId"] as? NSNumber)?.intValue == browser
    }
    if let request = (late?["request"] as? NSNumber)?.intValue { DewExtensionBridge.answerTabCall(request, error: nil, madeBrowser: 0) }
    let answeredLate = await outcome()
    check("extbridge-tab-call-outlives-own-commit", answeredLate["ok"] as? Bool == true
            && answeredLate["url"] as? String == page.appendingPathComponent("later").absoluteString, "\(answeredLate)")
    let reload = await tabCall("reload")
    if let request = (reload?["request"] as? NSNumber)?.intValue { DewExtensionBridge.answerTabCall(request, error: "No reload here.", madeBrowser: 0) }
    let reloaded = await outcome()
    check("extbridge-tab-reload-to-app", reload?["call"] as? String == "reload" && reload?["bypassCache"] as? Bool == true
            && reloaded["error"] as? String == "No reload here.", "\(reload ?? [:]) \(reloaded)")
    let back = await tabCall("back")
    if let request = (back?["request"] as? NSNumber)?.intValue { DewExtensionBridge.answerTabCall(request, error: nil, madeBrowser: 0) }
    let wentBack = await outcome()
    let forward = await tabCall("forward")
    if let request = (forward?["request"] as? NSNumber)?.intValue {
      DewExtensionBridge.answerTabCall(request, error: "Cannot find a next page in history.", madeBrowser: 0)
    }
    let wentForward = await outcome()
    check("extbridge-tab-history-to-app", back?["call"] as? String == "goBack" && wentBack["ok"] as? Bool == true
            && forward?["call"] as? String == "goForward" && wentForward["error"] as? String == "Cannot find a next page in history.",
          "\(wentBack) \(wentForward)")
    // A duplicate: the app's new page's stand-in is the new tab.
    let twin = harness.newTab(url: nil)
    var twinWaited = 0.0
    while twin.handle.id.rawValue <= 0, twinWaited < 10 {
      await sleepSeconds(0.05)
      twinWaited += 0.05
    }
    let twinBrowser = twin.handle.id.rawValue
    if twinBrowser > 0, DewExtensionBridge.setStandIn(true, browser: twinBrowser) {
      DewExtensionBridge.loadPlaceholder(inBrowser: twinBrowser, url: page, title: "Twin")
      _ = await waitLoaded(twin.handle)
    }
    let duplicate = await tabCall("duplicate")
    if let request = (duplicate?["request"] as? NSNumber)?.intValue {
      DewExtensionBridge.answerTabCall(request, error: nil, madeBrowser: twinBrowser)
    }
    let duplicated = await outcome()
    check("extbridge-tab-duplicate-is-made-stand-in", duplicate?["call"] as? String == "duplicate" && duplicated["ok"] as? Bool == true
            && ((duplicated["id"] as? NSNumber)?.intValue ?? 0) > 0 && (duplicated["id"] as? NSNumber) != (duplicated["of"] as? NSNumber)
            && duplicated["url"] as? String == page.absoluteString, "\(duplicated)")
    harness.closeTab(twin)
    let discard = await tabCall("discard")
    let discarded = await outcome()
    check("extbridge-tab-discard-refused", discard == nil && (discarded["error"] as? String ?? "").contains("Cannot discard"), "\(discarded)")
    _ = await tabCall("get")
    let got = await outcome()
    // A normal tab takes Chromium's own paths: no tab call to the app, Chromium's answers, discardable as any tab.
    let normalURL = page.absoluteString
    let normalReload = await tabCall("reload", onUrl: normalURL, wait: 2)
    let normalReloaded = await outcome()
    let normalBack = await tabCall("back", onUrl: normalURL, wait: 2)
    let normalWentBack = await outcome()
    _ = await tabCall("get", onUrl: normalURL, wait: 1)
    let normalGot = await outcome()
    check("extbridge-normal-tab-calls-chromium-path", normalReload == nil && normalReloaded["ok"] as? Bool == true && normalBack == nil
            && (normalWentBack["error"] as? String ?? "").contains("Cannot find a next page") && normalGot["autoDiscardable"] as? Bool == true
            && (normalGot["of"] as? NSNumber) != (got["of"] as? NSNumber), "\(normalReloaded) \(normalWentBack) \(normalGot)")

    // Near the end (it may discard another of the harness's tabs): a discard with no tab named, where the hidden stand-in would
    // be Chrome's first pick, never takes the stand-in, and the stand-in still answers after.
    _ = await tabCall("discardAny", wait: 1)
    let anyDiscard = await outcome()
    let stillThere = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: false, name: "")
    let tookStandIn = anyDiscard["error"] == nil && (anyDiscard["id"] as? NSNumber) == (anyDiscard["of"] as? NSNumber)
    check("extbridge-discard-any-skips-stand-in", !tookStandIn && stillThere != nil, "\(anyDiscard); port after: \(stillThere != nil)")
    if let stillThere { DewExtensionBridge.closePort(stillThere, error: nil) }

    // Patch 0101: after all of the above, the stand-in is still in the stand-ins' process from the start, and it's
    // alive: nothing a stand-in was refused ended it.
    if tellsStandInProcess {
      let endPIDs = await standInPID(standIn)
      let sharedPID = standInPIDs.count == 1 ? standInPIDs.first : nil
      check(shareRows[2], sharedPID.map { endPIDs == Set([$0]) && kill($0, 0) == 0 } ?? false,
            "start \(standInPIDs), end \(endPIDs)")
    } else {
      for row in shareRows { envBlocked(row, "the engine doesn't tell a stand-in's process (no patch 0101)") }
    }

    // A stand-in that closes ends its channels.
    events.removeAll()
    DewExtensionBridge.loadPlaceholder(inBrowser: browser, url: page, title: "Again")
    _ = await waitLoaded(standIn.handle)
    await sleepSeconds(0.5)
    let last = DewExtensionBridge.openPort(inBrowser: browser, extension: id, frame: nil, extensionFrame: false, connect: true, name: "last")
    harness.closeTab(standIn)
    if let last {
      let ended = await event("closed stand-in's port") { $0["event"] as? String == "disconnect" && $0["port"] as? String == last }
      check("extbridge-closed-stand-in-ends-ports", ended != nil, "\(ended ?? [:])")
    }
    harness.closeTab(normal)
    if let narrow { try? await ext.uninstall(narrow) }
    try? await ext.uninstall(id)
  }
}
