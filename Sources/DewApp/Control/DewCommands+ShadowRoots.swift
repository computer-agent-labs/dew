import DewCore
import Foundation

/// A page's closed shadow roots, for `dew snapshot`. A page script gets nothing from a closed root's host, so what's in it
/// was missing from a whole-page read with nothing said. DevTools can hand Dew's own world such a root: the snapshot's walk
/// names the elements that may hold one (`shadowAsk`, elements that take room and show nothing of their own), and the
/// roots found are kept there (`shadowOf`), where the walk, a press's hit test and the focus read them as open ones. The
/// page can't tell. An extension's own (a password manager's button or menu in the page) stays unread, and the read says
/// so: one holding an extension's frame, or one right under the page's root or body, where extensions put theirs
/// (`maybeExtensions`), unless the page's own script listens in it (`pageListens`). Chromium only: WebKit has no such call.
extension DewCommands {
  /// The most elements asked about for one look, those asked longest ago first.
  static let shadowHostsAsked = 24

  /// Looks into the elements the last walk named; true when it found a root to read, or one to say isn't (the walk goes
  /// again).
  func openClosedRoots(_ browser: any BrowserHandle) async throws -> Bool {
    let context = try await dewWorld(browser)
    try refuseMovedPage(browser)
    let group = "dew-shadow"
    defer { Task { @MainActor in _ = try? await browser.devToolsMethod("Runtime.releaseObjectGroup", params: ["objectGroup": group]) } }
    func object(_ answer: String) -> String? { (Self.object(answer)["result"] as? [String: Any])?["objectId"] as? String }
    guard let list = object(try await browser.devToolsMethod("Runtime.evaluate", params: [
      "expression": "self.__dewShadowAsk || []", "contextId": context, "objectGroup": group,
    ])) else { return false }
    let members = Self.object(try await browser.devToolsMethod("Runtime.getProperties", params: ["objectId": list, "ownProperties": true]))
    var found: [[String: any Sendable]] = [], backends: [Int: Int] = [:]
    for member in members["result"] as? [[String: Any]] ?? [] {
      guard let index = (member["name"] as? String).flatMap(Int.init), index < Self.shadowHostsAsked,
            let host = (member["value"] as? [String: Any])?["objectId"] as? String,
            let node = Self.object(try await browser.devToolsMethod("DOM.describeNode", params: ["objectId": host]))["node"] as? [String: Any],
            let root = (node["shadowRoots"] as? [[String: Any]])?.first(where: { $0["shadowRootType"] as? String == "closed" }),
            let id = (root["backendNodeId"] as? NSNumber)?.intValue,
            let resolved = Self.object(try await browser.devToolsMethod("DOM.resolveNode", params: [
              "backendNodeId": id, "executionContextId": context, "objectGroup": group,
            ]))["object"] as? [String: Any], let objectID = resolved["objectId"] as? String else { continue }
      found += [["value": index], ["objectId": objectID]]
      backends[index] = id
    }
    guard !found.isEmpty else { return false }
    /// Keeps what can be read, and gives the indices of the roots that may be an extension's.
    func keep(_ pages: [Int]?) async throws -> (new: Bool, unsure: [Int]) {
      let known: [String: any Sendable] = pages.map { ["value": $0] } ?? [:]
      let answer = Self.object(try await browser.devToolsMethod("Runtime.callFunctionOn", params: [
        "objectId": list, "functionDeclaration": Self.keepClosedRoots, "arguments": [known] + found, "returnByValue": true,
      ]))
      let value = (answer["result"] as? [String: Any])?["value"] as? [String: Any]
      return ((value?["new"] as? NSNumber)?.boolValue == true, (value?["unsure"] as? [NSNumber])?.map(\.intValue) ?? [])
    }
    let first = try await keep(nil)
    guard !first.unsure.isEmpty else { return first.new }
    var pages: [Int] = []
    for index in first.unsure {
      if let id = backends[index], try await pageListens(in: id, browser, dewWorld: context, group: group) { pages.append(index) }
    }
    let second = try await keep(pages)
    return first.new || second.new
  }

  /// Whether the page's own script listens to something in this closed root. DevTools gives every world's listeners there,
  /// and an extension's scripts have a world of their own, with its own `Object.prototype`: a listener is the page's when
  /// its prototypes end at the page's. Only `===` runs in the page's world, so no code of the page's sees what's compared.
  /// An `onclick="…"` in the markup runs in the page's world whoever wrote it, so it says nothing.
  private func pageListens(in root: Int, _ browser: any BrowserHandle, dewWorld context: Int, group: String) async throws -> Bool {
    func value(_ answer: String) -> [String: Any]? { Self.object(answer)["result"] as? [String: Any] }
    /// The last object up the prototypes of this one.
    func lastPrototype(_ object: String) async throws -> String? {
      var at = object
      for _ in 0..<8 {
        let properties = Self.object(try await browser.devToolsMethod("Runtime.getProperties", params: ["objectId": at, "ownProperties": true]))
        guard let up = (properties["internalProperties"] as? [[String: Any]])?.first(where: { $0["name"] as? String == "[[Prototype]]" }),
              let id = (up["value"] as? [String: Any])?["objectId"] as? String else { return at }
        at = id
      }
      return nil
    }
    // In the page's world: the listeners' functions come with it.
    guard let page = value(try await browser.devToolsMethod("Runtime.evaluate", params: ["expression": "({})", "objectGroup": group]))?["objectId"] as? String,
          let pages = try await lastPrototype(page),
          let there = Self.object(try await browser.devToolsMethod("DOM.resolveNode", params: ["backendNodeId": root, "objectGroup": group]))["object"] as? [String: Any],
          let object = there["objectId"] as? String else { return false }
    let answer = Self.object(try await browser.devToolsMethod("DOMDebugger.getEventListeners", params: ["objectId": object, "depth": -1, "pierce": true]))
    for listener in (answer["listeners"] as? [[String: Any]] ?? []).prefix(Self.shadowListenersAsked) {
      guard let type = listener["type"] as? String, let node = (listener["backendNodeId"] as? NSNumber)?.intValue,
            let handler = (listener["handler"] as? [String: Any])?["objectId"] as? String, let last = try await lastPrototype(handler),
            value(try await browser.devToolsMethod("Runtime.callFunctionOn", params: [
              "objectId": pages, "functionDeclaration": "function (other) { return this === other; }", "arguments": [["objectId": last]], "returnByValue": true,
            ]))?["value"] as? Bool == true,
            let element = (Self.object(try await browser.devToolsMethod("DOM.resolveNode", params: [
              "backendNodeId": node, "executionContextId": context, "objectGroup": group,
            ]))["object"] as? [String: Any])?["objectId"] as? String else { continue }
      let inMarkup = value(try await browser.devToolsMethod("Runtime.callFunctionOn", params: [
        "objectId": element, "functionDeclaration": "function (type) { return this instanceof Element && this.hasAttribute('on' + type); }",
        "arguments": [["value": type]], "returnByValue": true,
      ]))?["value"] as? Bool
      if inMarkup == false { return true }
    }
    return false
  }

  /// The most listeners looked at in one closed root to find one of the page's.
  static let shadowListenersAsked = 12

  /// Extensions put their own boxes right under the page's root or body. A custom element that's defined is the page's:
  /// only its scripts can define one (an extension's own can't).
  static let maybeExtensions = """
    const maybeExtensions = el => (el.parentElement === document.body || el.parentElement === document.documentElement)
      && !(el.localName.includes('-') && el.matches(':defined'));
    """

  /// Keeps each root by its host, in Dew's world: `new` when there's one the last walk didn't know, `unsure` the indices of
  /// those that may be an extension's. `this`: the elements asked about; `pages`: the indices known to be the page's, nothing
  /// before they're looked at; then an index and its root, in turn. What stays unread is kept too (`__dewShadowUnread`),
  /// for the walk to say.
  static let keepClosedRoots = """
    function (pages, ...found) {
      \(maybeExtensions)
      const roots = self.__dewShadow || (self.__dewShadow = new WeakMap());
      const own = self.__dewShadowPages || (self.__dewShadowPages = new WeakSet());
      const unread = self.__dewShadowUnread || (self.__dewShadowUnread = new WeakSet());
      const unsure = [];
      let fresh = false;
      for (let i = 0; i < found.length; i += 2) {
        const host = this[found[i]], root = found[i + 1];
        if (!host || !root || root.host !== host || roots.get(host) === root) continue;
        const framed = [...root.querySelectorAll('iframe')].some(f => /^[a-z-]*-extension:/i.test(f.src));
        if (!framed && maybeExtensions(host)) {
          if (!pages) { unsure.push(found[i]); continue; }
          if (pages.includes(found[i])) own.add(root);
        }
        if (framed || (maybeExtensions(host) && !own.has(root))) {
          fresh = fresh || !unread.has(host);
          unread.add(host);
          continue;
        }
        unread.delete(host);
        roots.set(host, root);
        fresh = true;
      }
      return { new: fresh, unsure };
    }
    """

  /// For the snapshot's walk: notes `el` when it may hold a closed root, and leaves the ones to ask about for
  /// `openClosedRoots`.
  static let shadowAsk = #"""
    const HOSTS = new Set(['ARTICLE', 'ASIDE', 'DIV', 'FOOTER', 'HEADER', 'MAIN', 'NAV', 'P', 'SECTION', 'SPAN']);
    const shadowAsked = self.__dewShadowAsked || (self.__dewShadowAsked = new WeakMap());
    const mayHide = [], unread = self.__dewShadowUnread;
    const noteHost = (el, r) => {
      if (r.width < 40 || r.height < 16 || el.ownerDocument !== document || shadowOf(el)) return;
      const custom = el.tagName.includes('-');
      if (!custom && (!HOSTS.has(el.tagName) || el.firstElementChild || /\S/.test(el.textContent))) return;
      mayHide.push(el);
    };
    const askShadows = most => {
      const ask = mayHide.sort((a, b) => (shadowAsked.get(a) || 0) - (shadowAsked.get(b) || 0)).slice(0, most);
      for (const el of ask) shadowAsked.set(el, performance.now());
      self.__dewShadowAsk = ask;
      return ask.length;
    };
    """#
}
