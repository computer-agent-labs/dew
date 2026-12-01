import AppKit
import DewCore
import Foundation

/// Agents' input never reaches an extension's frame in a page (`ExtensionFrames`): a press is checked at its point
/// through the page's own DevTools (which sees into closed shadow roots), into frames of other sites in their own
/// processes too; keys against the frame the engine says has the keyboard. An extension the person lets agents debug
/// (`AgentDebugExtensions`) is the exception, by its id.
extension DewCommands {
  /// The extensions the person lets agents debug now.
  var agentDebugOpened: Set<String> { (try? app)?.extensions?.model.agentDebugOpened ?? [] }

  /// A refusal at `address`, saying where the switch is when it's an extension the person could open (read only now,
  /// after the refusal).
  func extensionRefusal(at address: String?) -> Failure {
    Failure(ExtensionFrames.refusal(at: address, debuggable: (try? app)?.extensions?.model.agentDebugEligible ?? []))
  }

  /// The site each page a request's commands reached was allowed on (`requireAgentAccess`, read at the moment it asked,
  /// or, where Dew doesn't ask, the page's site then), by tab: what its input and scripts are checked against
  /// (`ExtensionFrames.page`), never the address the page has by then. One per request (`handle`), so a page another
  /// command moved meanwhile isn't taken as allowed.
  @MainActor final class PageSites: Sendable {
    nonisolated init() {}
    var sites: [UUID: String?] = [:]
  }
  @TaskLocal static var pageSites: PageSites?

  /// Notes the site a page was allowed on, for its later checks.
  func notePageSite(_ summary: TabSummary, _ site: String?) {
    Self.pageSites?.sites[summary.id] = .some(site)
  }

  /// The site the page in `browser` was allowed on in this request, if it was checked (`notePageSite`).
  func allowedPageSite(_ browser: any BrowserHandle) -> String?? {
    guard let sites = Self.pageSites, let tab = (try? app)?.runtime.tab(for: browser) else { return nil }
    return sites.sites[tab.id]
  }

  /// The page in `browser`, checked by a command that asked about its site: what `ExtensionFrames.page` says of it now.
  /// Nil when nothing was recorded for it in this request: a DevTools client's input, or `dew ui` where Dew doesn't ask
  /// agents (it asks about the page's site otherwise, `requireAgentAccess(at:)`, and is held to it like any command).
  func pageNow(_ browser: any BrowserHandle) -> (opened: String?, refused: Bool)? {
    guard let allowed = allowedPageSite(browser) else { return nil }
    let at = browser.addresses
    return ExtensionFrames.page(allowedSite: allowed, url: at.url ?? browser.state.url, document: at.document, pending: at.pending)
  }

  /// Throws when the page a command was allowed on is now, or is going to, another extension's own page (a password
  /// manager's popup a parallel `dew navigate` opened, say). Synchronous: called right before each input and script,
  /// with no await between it and the call it guards.
  func refuseMovedPage(_ browser: any BrowserHandle) throws {
    guard let allowed = allowedPageSite(browser) else { return }
    try refuseMovedPage(browser, from: allowed)
  }

  /// The same, against `site`: what the page was as a check began (`dew ui click` holds its click to that too, on top of
  /// the site recorded when Dew asked; where Dew doesn't ask, nothing is recorded, and this is what holds it).
  func refuseMovedPage(_ browser: any BrowserHandle, from site: String?) throws {
    let at = browser.addresses
    guard ExtensionFrames.page(allowedSite: site, url: at.url ?? browser.state.url, document: at.document, pending: at.pending).refused else { return }
    throw extensionRefusal(at: (at.pending ?? at.url ?? browser.state.url)?.absoluteString)
  }

  /// `refuseMovedPage` for each of a window's pages (its screenshot): that window's own, whichever window is in front.
  func refuseMovedPages(in window: NSWindow) throws {
    guard let state = windowState(of: window) else { return }
    for tab in state.windowVisibleTabs {
      guard let browser = state.runtime.browser(for: tab), browser.view.window === window else { continue }
      try refuseMovedPage(browser)
    }
  }

  /// The extensions open to this input: those the person lets agents debug, and, for a page a command was allowed on,
  /// the extension whose own page it was allowed on while the page is still that: an extension's own pages are a site
  /// like any other. Throws when such a page is, or is going to, another extension's own page. An extension's frame
  /// inside a web page stays closed.
  func openedExtensions(in browser: any BrowserHandle) throws -> Set<String> {
    var opened = agentDebugOpened
    try refuseMovedPage(browser)
    if let id = pageNow(browser)?.opened { opened.insert(id) }
    return opened
  }

  /// A DevTools call on a page, or on a frame of it (a session of Dew's own).
  typealias DevToolsCall = @MainActor (_ method: String, _ params: [String: any Sendable]) async throws -> [String: Any]

  /// Throws `ExtensionFrames.refusal` when a press at `x`,`y` (the page's viewport, CSS pixels, as
  /// `Input.dispatchMouseEvent` takes them) would land in an extension's frame. A page or engine without DevTools isn't
  /// checked: it can't host one.
  func refuseExtensionFrame(atX x: Double, y: Double, in browser: any BrowserHandle) async throws {
    let page: DevToolsCall = { method, params in
      Self.object(try await browser.devToolsMethod(method, params: params))
    }
    let opened = try openedExtensions(in: browser)
    var frames: DevToolsSessionClient?
    defer { frames?.close() }
    if let address = await Self.extensionFrame(atX: x, y: y, call: page, depth: 0, opened: opened, frames: {
      if let frames { return frames }
      let client = DevToolsSessionClient()
      try await client.open(on: browser)
      frames = client
      return client
    }) {
      throw extensionRefusal(at: address)
    }
  }

  /// Whether the press at `x`,`y` in the viewport of the document `call` reaches lands in an extension's frame: the node
  /// there (`DOM.getNodeForLocation` takes the document's coordinates: the viewport's plus its scroll), the frame it holds
  /// by its real address, and, for a frame of another site in its own process, the same inside it (a manager's menu in a
  /// sign-in or card frame), at most three frames deep. Any DevTools failure: not refused (nothing to check). The
  /// refused frame's address (empty when only its box was known), nil when the press goes; `opened`'s frames go.
  static func extensionFrame(atX x: Double, y: Double, call: DevToolsCall, depth: Int, opened: Set<String> = [],
                             frames: @MainActor () async throws -> DevToolsSessionClient) async -> String? {
    let viewport = ((try? await call("Page.getLayoutMetrics", [:]))?["cssLayoutViewport"] as? [String: Any]) ?? [:]
    let scrollX = (viewport["pageX"] as? NSNumber)?.doubleValue ?? 0
    let scrollY = (viewport["pageY"] as? NSNumber)?.doubleValue ?? 0
    guard let hit = try? await call("DOM.getNodeForLocation", ["x": Int((x + scrollX).rounded(.down)), "y": Int((y + scrollY).rounded(.down)),
                                                                "includeUserAgentShadowDOM": false]),
          let backend = (hit["backendNodeId"] as? NSNumber)?.intValue,
          let described = try? await call("DOM.describeNode", ["backendNodeId": backend]),
          let node = described["node"] as? [String: Any] else {
      return nil
    }
    guard ExtensionFrames.isFrameOwner(node) else {
      // Inside a frame of another process, a menu it just drew can be missed by its hit test for a moment (seen in E2E,
      // 2026-11-30): its document, closed shadow roots and all, is read for an extension's frame whose box holds the point.
      if depth > 0 { return await extensionFrameBox(holding: x, y, call: call, opened: opened) }
      return nil
    }
    let frameID = node["frameId"] as? String
    var frameURL: String?
    if let frameID, let info = try? await call("Target.getTargetInfo", ["targetId": frameID]) {
      frameURL = (info["targetInfo"] as? [String: Any])?["url"] as? String
    }
    if let address = ExtensionFrames.refusedAddress(describeNode: described, frameURL: frameURL, opened: opened) {
      return address
    }
    // A frame owner the hit test stopped at is a frame in another process (a same-process frame is hit into): its own
    // target, attached on Dew's session, by its real address, then the same inside it.
    guard depth < 3, let frameID,
          let box = try? await call("DOM.getBoxModel", ["backendNodeId": backend]),
          let quad = (box["model"] as? [String: Any])?["content"] as? [NSNumber], quad.count == 8,
          let client = try? await frames(),
          let target = await client.target(frameID, within: .milliseconds(500)) else {
      return nil
    }
    if ExtensionFrames.isExtensionAddress(target.url, opened: opened) { return target.url }
    if depth < 2 { try? await client.attachFrames(of: target.session) }
    let inside: DevToolsCall = { method, params in try await client.call(method, params as [String: Any], target: target.session) }
    return await extensionFrame(atX: x - quad[0].doubleValue, y: y - quad[1].doubleValue, call: inside, depth: depth + 1, opened: opened,
                                frames: frames)
  }

  /// A frame owner in the document `call` reaches that shows an extension's page (by its `src`) and whose box holds the
  /// viewport point `x`,`y`: its address, nil for none (`opened`'s don't count).
  static func extensionFrameBox(holding x: Double, _ y: Double, call: DevToolsCall, opened: Set<String> = []) async -> String? {
    guard let document = (try? await call("DOM.getDocument", ["depth": -1, "pierce": true]))?["root"] as? [String: Any] else { return nil }
    var owners: [(id: Int, address: String)] = []
    func walk(_ node: [String: Any]) {
      if let address = ExtensionFrames.refusedAddress(describeNode: ["node": node], opened: opened),
         let id = (node["backendNodeId"] as? NSNumber)?.intValue { owners.append((id, address)) }
      for key in ["children", "shadowRoots"] { (node[key] as? [[String: Any]])?.forEach(walk) }
    }
    walk(document)
    // Every one, the latest added first (a manager appends its menu last).
    for owner in owners.reversed() {
      guard let box = try? await call("DOM.getBoxModel", ["backendNodeId": owner.id]),
            let q = ((box["model"] as? [String: Any])?["border"] as? [NSNumber])?.map(\.doubleValue), q.count == 8 else { continue }
      let xs = [q[0], q[2], q[4], q[6]], ys = [q[1], q[3], q[5], q[7]]
      if x >= xs.min()!, x <= xs.max()!, y >= ys.min()!, y <= ys.max()! {
        return owner.address
      }
    }
    return nil
  }

  /// Throws `ExtensionFrames.refusal` when keys would go into an extension's frame: the engine's frame with the keyboard
  /// is one (into a web frame's menu too).
  func refuseExtensionFocus(in browser: any BrowserHandle) throws {
    let opened = try openedExtensions(in: browser)
    let focused = browser.focusedFrameURL
    if ExtensionFrames.keysRefused(focusedFrame: focused, opened: opened) { throw extensionRefusal(at: focused?.absoluteString) }
  }

}
