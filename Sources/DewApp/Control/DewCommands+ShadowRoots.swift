import DewCore
import Foundation

/// A page's closed shadow roots, for `dew snapshot`. A page script gets nothing from a closed root's host, so what's in it
/// was missing from a whole-page read with nothing said. DevTools can hand Dew's own world such a root: the snapshot's walk
/// names the elements that may hold one (`shadowAsk`, elements that take room and show nothing of their own), and the
/// roots found are kept there (`shadowOf`), where the walk, a press's hit test and the focus read them as open ones. The
/// page can't tell. An extension's own (a password manager's button or menu in the page) stays unread: one holding an
/// extension's frame, or one right under the page's root or body, where extensions put theirs, unless the page made it
/// (`maybeExtensions`). Chromium only: WebKit has no such call.
extension DewCommands {
  /// The most elements asked about for one look, those asked longest ago first.
  static let shadowHostsAsked = 24

  /// Looks into the elements the last walk named; true when a root it couldn't read was found (the walk goes again).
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
    var found: [[String: any Sendable]] = []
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
    }
    guard !found.isEmpty else { return false }
    let kept = Self.object(try await browser.devToolsMethod("Runtime.callFunctionOn", params: [
      "objectId": list, "functionDeclaration": Self.keepClosedRoots, "arguments": found, "returnByValue": true,
    ]))
    return ((kept["result"] as? [String: Any])?["value"] as? NSNumber)?.intValue ?? 0 > 0
  }

  /// Keeps each root by its host, in Dew's world, and says how many. `this`: the elements asked about; the arguments: an
  /// index and its root, in turn.
  static let keepClosedRoots = """
    function (...found) {
      const roots = self.__dewShadow || (self.__dewShadow = new WeakMap());
      let kept = 0;
      for (let i = 0; i < found.length; i += 2) {
        const host = this[found[i]], root = found[i + 1];
        if (!host || !root || root.host !== host) continue;
        if ([...root.querySelectorAll('iframe')].some(f => /^[a-z-]*-extension:/i.test(f.src))) continue;
        roots.set(host, root);
        kept++;
      }
      return kept;
    }
    """

  /// For the snapshot's walk: notes `el` when it may hold a closed root, and leaves the ones to ask about for
  /// `openClosedRoots`.
  static let shadowAsk = #"""
    const HOSTS = new Set(['ARTICLE', 'ASIDE', 'DIV', 'FOOTER', 'HEADER', 'MAIN', 'NAV', 'P', 'SECTION', 'SPAN']);
    const shadowAsked = self.__dewShadowAsked || (self.__dewShadowAsked = new WeakMap());
    const mayHide = [];
    const noteHost = (el, r) => {
      if (r.width < 40 || r.height < 16 || el.ownerDocument !== document || shadowOf(el)) return;
      const custom = el.tagName.includes('-');
      if (!custom && (!HOSTS.has(el.tagName) || el.firstElementChild || /\S/.test(el.textContent))) return;
      if (maybeExtensions(el)) return;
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
