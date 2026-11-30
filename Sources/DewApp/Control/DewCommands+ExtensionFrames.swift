import DewCore
import Foundation

/// Agents' input never reaches an extension's frame in a page (`ExtensionFrames`): a press is checked at its point
/// through the page's own DevTools (which sees into closed shadow roots), into frames of other sites in their own
/// processes too; keys against the frame the engine says has the keyboard.
extension DewCommands {
  /// A DevTools call on a page, or on a frame of it (a session of Dew's own).
  typealias DevToolsCall = @MainActor (_ method: String, _ params: [String: any Sendable]) async throws -> [String: Any]

  /// Throws `ExtensionFrames.refusal` when a press at `x`,`y` (the page's viewport, CSS pixels, as
  /// `Input.dispatchMouseEvent` takes them) would land in an extension's frame. A page or engine without DevTools isn't
  /// checked: it can't host one.
  func refuseExtensionFrame(atX x: Double, y: Double, in browser: any BrowserHandle) async throws {
    let page: DevToolsCall = { method, params in
      Self.object(try await browser.devToolsMethod(method, params: params))
    }
    var frames: DevToolsSessionClient?
    defer { frames?.close() }
    if await Self.extensionFrame(atX: x, y: y, call: page, depth: 0, frames: {
      if let frames { return frames }
      let client = DevToolsSessionClient()
      try await client.open(on: browser)
      frames = client
      return client
    }) {
      throw Failure(ExtensionFrames.refusal)
    }
  }

  /// Whether the press at `x`,`y` in the viewport of the document `call` reaches lands in an extension's frame: the node
  /// there (`DOM.getNodeForLocation` takes the document's coordinates: the viewport's plus its scroll), the frame it holds
  /// by its real address, and, for a frame of another site in its own process, the same inside it (a manager's menu in a
  /// sign-in or card frame), at most three frames deep. Any DevTools failure: not refused (nothing to check).
  static func extensionFrame(atX x: Double, y: Double, call: DevToolsCall, depth: Int,
                             frames: @MainActor () async throws -> DevToolsSessionClient) async -> Bool {
    let viewport = ((try? await call("Page.getLayoutMetrics", [:]))?["cssLayoutViewport"] as? [String: Any]) ?? [:]
    let scrollX = (viewport["pageX"] as? NSNumber)?.doubleValue ?? 0
    let scrollY = (viewport["pageY"] as? NSNumber)?.doubleValue ?? 0
    guard let hit = try? await call("DOM.getNodeForLocation", ["x": Int((x + scrollX).rounded(.down)), "y": Int((y + scrollY).rounded(.down)),
                                                                "includeUserAgentShadowDOM": false]),
          let backend = (hit["backendNodeId"] as? NSNumber)?.intValue,
          let described = try? await call("DOM.describeNode", ["backendNodeId": backend]),
          let node = described["node"] as? [String: Any] else {
      return false
    }
    guard ExtensionFrames.isFrameOwner(node) else {
      // Inside a frame of another process, a menu it just drew can be missed by its hit test for a moment (seen in E2E,
      // 2026-11-30): its document, closed shadow roots and all, is read for an extension's frame whose box holds the point.
      if depth > 0, await extensionFrameBox(holding: x, y, call: call) { return true }
      return false
    }
    let frameID = node["frameId"] as? String
    var frameURL: String?
    if let frameID, let info = try? await call("Target.getTargetInfo", ["targetId": frameID]) {
      frameURL = (info["targetInfo"] as? [String: Any])?["url"] as? String
    }
    if ExtensionFrames.pressRefused(describeNode: described, frameURL: frameURL) {
      return true
    }
    // A frame owner the hit test stopped at is a frame in another process (a same-process frame is hit into): its own
    // target, attached on Dew's session, by its real address, then the same inside it.
    guard depth < 3, let frameID,
          let box = try? await call("DOM.getBoxModel", ["backendNodeId": backend]),
          let quad = (box["model"] as? [String: Any])?["content"] as? [NSNumber], quad.count == 8,
          let client = try? await frames(),
          let target = await client.target(frameID, within: .milliseconds(500)) else {
      return false
    }
    if ExtensionFrames.isExtensionAddress(target.url) { return true }
    if depth < 2 { try? await client.attachFrames(of: target.session) }
    let inside: DevToolsCall = { method, params in try await client.call(method, params as [String: Any], target: target.session) }
    return await extensionFrame(atX: x - quad[0].doubleValue, y: y - quad[1].doubleValue, call: inside, depth: depth + 1, frames: frames)
  }

  /// Whether a frame owner in the document `call` reaches shows an extension's page (by its `src`) and its box holds the
  /// viewport point `x`,`y`.
  static func extensionFrameBox(holding x: Double, _ y: Double, call: DevToolsCall) async -> Bool {
    guard let document = (try? await call("DOM.getDocument", ["depth": -1, "pierce": true]))?["root"] as? [String: Any] else { return false }
    var owners: [Int] = []
    func walk(_ node: [String: Any]) {
      if ExtensionFrames.pressRefused(describeNode: ["node": node]), let id = (node["backendNodeId"] as? NSNumber)?.intValue { owners.append(id) }
      for key in ["children", "shadowRoots"] { (node[key] as? [[String: Any]])?.forEach(walk) }
    }
    walk(document)
    // Every one, the latest added first (a manager appends its menu last).
    for owner in owners.reversed() {
      guard let box = try? await call("DOM.getBoxModel", ["backendNodeId": owner]),
            let q = ((box["model"] as? [String: Any])?["border"] as? [NSNumber])?.map(\.doubleValue), q.count == 8 else { continue }
      let xs = [q[0], q[2], q[4], q[6]], ys = [q[1], q[3], q[5], q[7]]
      if x >= xs.min()!, x <= xs.max()!, y >= ys.min()!, y <= ys.max()! {
        return true
      }
    }
    return false
  }

  /// Throws `ExtensionFrames.refusal` when keys would go into an extension's frame: the engine's frame with the keyboard
  /// is one (into a web frame's menu too).
  func refuseExtensionFocus(in browser: any BrowserHandle) throws {
    if ExtensionFrames.keysRefused(focusedFrame: browser.focusedFrameURL) { throw Failure(ExtensionFrames.refusal) }
  }
}
