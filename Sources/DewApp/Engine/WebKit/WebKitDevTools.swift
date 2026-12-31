import AppKit
import DewCore
import WebKit

/// What a WebKit page can't do through `devToolsMethod` (`WebKitDevTools`): said in the `dew` command's answer.
struct WebKitDevToolsUnsupported: Error, CustomStringConvertible {
  var what: String
  var description: String { "\(what) isn't available on WebKit pages" }
}

/// Input a WebKit page refuses for now (`WebKitDevTools`): said as is.
struct WebKitDevToolsRefused: Error, CustomStringConvertible {
  var reason: String
  var description: String { reason }
}

extension WKWebView {
  /// The pointer moved, with or without a button held (`WebKitPointerMove`).
  func pointerMoved(with event: NSEvent) {
    switch event.type {
    case .leftMouseDragged: mouseDragged(with: event)
    case .rightMouseDragged: rightMouseDragged(with: event)
    case .otherMouseDragged: otherMouseDragged(with: event)
    default: mouseMoved(with: event)
    }
  }
}

/// The DevTools protocol calls Dew makes, answered on a WebKit page (`WebKitBrowserHandle.devToolsMethod`), in the
/// protocol's own JSON, so `dew`'s page commands, Dew Agent's page tools, Hindsight and tweaks work unchanged. WebKit has
/// no DevTools protocol; each call is made of public API:
/// - `Page.getFrameTree`: the main frame (no child frames, and one id for the page's life, as Chromium's main frame);
/// - `Page.createIsolatedWorld` / `Runtime.evaluate`: a `WKContentWorld` per world name (`cdp-<name>`), an execution
///   context per world and main document (a new document's are new); `callAsyncJavaScript` runs the expression as the
///   function's body (so a page's Content Security Policy has nothing to refuse), else, for statements, through `eval`;
/// - `Runtime.addBinding` / `Runtime.bindingCalled`: a function in that world posting to a message handler;
/// - `Page.addScriptToEvaluateOnNewDocument` / remove: `WKUserScript`s in that world, every frame;
/// - `Page.getLayoutMetrics`, `Page.captureScreenshot` (the view's snapshot; the visible part only);
/// - `Input.dispatchMouseEvent` / `dispatchKeyEvent` / `insertText`: `NSEvent`s sent to the web view, as a person's;
///   a `<select>` is never opened (its menu is native: it would wait for a person and never be in a screenshot): a press
///   on one focuses it, and keys that would open it change its choice in the page;
/// - `Emulation.setFocusEmulationEnabled`: the page is driven (`WebKitBrowserHandle.drive`): one that doesn't show (a
///   background tab, a covered or minimized window's, a hidden Dew's) runs as shown in a window nobody sees
///   while an agent drives it. Input and pictures of such a page start a drive too.
/// Everything else (network and console events, WebMCP, FedCM, DOM nodes, targets) throws
/// `WebKitDevToolsUnsupported`, which the commands report as for an engine without them.
@MainActor
final class WebKitDevTools {
  private weak var page: WebKitBrowserHandle?
  private var webView: WKWebView? { page?.webView }
  /// The main frame's id: one for the page's life.
  let frameID: String
  /// The main document's number (`documentCommitted`): an execution context is of one document.
  private var document = 0
  private struct ContextKey: Hashable {
    var world: String
    var document: Int
  }
  private var contexts: [ContextKey: Int] = [:]
  private var contextWorlds: [Int: ContextKey] = [:]
  private var nextContext = 1
  /// Scripts added for new documents (`Page.addScriptToEvaluateOnNewDocument`), by identifier.
  private var newDocumentScripts: [(id: String, script: WKUserScript)] = []
  private var nextScript = 1
  /// Bindings (`Runtime.addBinding`) by name: the names of the worlds they're in.
  private var bindings: [String: Set<String>] = [:]
  private let bindingHandler = BindingHandler()
  private var observers: [UUID: @MainActor (String, [String: Any]) -> Void] = [:]
  /// A `<select>`'s press or key the page took instead (its release / key up isn't sent either).
  private var heldRelease = false
  private var heldKeyUp = false

  /// The content world named `name` (`cdp-<name>`, apart from Dew's own `WebKitPageScripts.world`), kept for the app's
  /// life: a world nothing holds goes, its globals with it, and the next call would get a new one.
  static func world(_ name: String) -> WKContentWorld {
    if let world = worlds[name] { return world }
    let world = WKContentWorld.world(name: "cdp-\(name)")
    worlds[name] = world
    return world
  }
  private static var worlds: [String: WKContentWorld] = [:]

  /// A world of Dew's own for this file's work (`dewx-<name>`), outside the callers' `cdp-` names.
  static func internalWorld(_ name: String) -> WKContentWorld {
    if let world = internalWorlds[name] { return world }
    let world = WKContentWorld.world(name: "dewx-\(name)")
    internalWorlds[name] = world
    return world
  }
  private static var internalWorlds: [String: WKContentWorld] = [:]

  init(page: WebKitBrowserHandle) {
    self.page = page
    frameID = "webkit-\(page.id.rawValue)"
    bindingHandler.owner = self
    frameSeenHandler.owner = self
  }

  /// A new main document: its contexts are new (`Runtime.executionContextsCleared`).
  func documentCommitted() {
    document &+= 1
    frames.removeAll()
    contexts.removeAll()
    contextWorlds.removeAll()
    emit("Runtime.executionContextsCleared", [:])
  }

  /// The page closed: its handlers go.
  func close() {
    guard let controller = webView?.configuration.userContentController else { return }
    controller.removeScriptMessageHandler(forName: Self.frameHandler, contentWorld: WebKitPageScripts.world)
    restoreTask?.cancel()
    for world in Set(bindings.values.flatMap { $0 }) { controller.removeAllScriptMessageHandlers(from: contentWorld(world)) }
    bindings.removeAll()
    observers.removeAll()
  }

  // MARK: Events

  private final class Observation {
    let cancel: @MainActor () -> Void
    init(_ cancel: @escaping @MainActor () -> Void) { self.cancel = cancel }
    deinit {
      let cancel = self.cancel
      Task { @MainActor in cancel() }
    }
  }

  func observe(_ handler: @escaping @MainActor (String, [String: Any]) -> Void) -> AnyObject {
    let id = UUID()
    observers[id] = handler
    return Observation { [weak self] in self?.observers[id] = nil }
  }

  private func emit(_ method: String, _ params: [String: Any]) {
    for handler in observers.values { handler(method, params) }
  }

  // MARK: Calls

  func call(_ method: String, _ params: [String: any Sendable]) async throws -> String {
    guard let webView, let page, !page.closed else { throw WebKitDevToolsUnsupported(what: "a closed page") }
    // A call of a drive under way: it goes on (`WebKitBrowserHandle.drivenFor` from now).
    page.keepDriving()
    let result: [String: Any]
    switch method {
    case "Page.getFrameTree":
      result = ["frameTree": ["frame": ["id": frameID, "url": webView.url?.absoluteString ?? "about:blank",
                                        "securityOrigin": Self.origin(of: webView.url), "mimeType": "text/html"],
                              "childFrames": [Any]()]]
    case "Page.createIsolatedWorld":
      if let frame = params["frameId"] as? String, frame != frameID { throw WebKitDevToolsUnsupported(what: "a frame's own world") }
      result = ["executionContextId": context(for: params["worldName"] as? String ?? "")]
    case "Runtime.evaluate":
      result = try await evaluate(params)
    case "Runtime.addBinding":
      try addBinding(params)
      result = [:]
    case "Runtime.releaseObjectGroup":
      // No objects are kept.
      result = [:]
    case "Emulation.setFocusEmulationEnabled":
      // An agent starts or ends driving the page: one that doesn't show runs as shown meanwhile (as
      // a page in a window that isn't in front: no focus, `WebKitAgentHost`).
      // With the screen locked or asleep no page runs as shown, wherever it goes: said at once, not after a wait.
      if params["enabled"] as? Bool ?? (params["enabled"] as? NSNumber)?.boolValue ?? false {
        if let held = await page.drive(), held == .screenOff { throw WebKitDevToolsRefused(reason: held.reason) }
      } else {
        page.endDrive(because: "focus emulation off")
      }
      result = [:]
    case "Page.addScriptToEvaluateOnNewDocument":
      result = ["identifier": addNewDocumentScript(params)]
    case "Page.removeScriptToEvaluateOnNewDocument":
      removeNewDocumentScript(params["identifier"] as? String ?? "")
      result = [:]
    case "Page.getLayoutMetrics":
      result = try await layoutMetrics()
    case "Page.captureScreenshot":
      result = try await screenshot(params)
    case "Input.dispatchMouseEvent":
      try await mouse(params)
      result = [:]
    case "Input.dispatchKeyEvent":
      try await key(params)
      result = [:]
    case "Input.insertText":
      try await insertText(params["text"] as? String ?? "")
      result = [:]
    case "Network.getAllCookies", "Network.getCookies":
      throw WebKitDevToolsUnsupported(what: "a page's cookies")
    case "Network.enable", "Network.getResponseBody", "Network.getRequestPostData":
      throw WebKitDevToolsUnsupported(what: "a page's network requests")
    case "Runtime.enable", "Log.enable":
      throw WebKitDevToolsUnsupported(what: "a page's console")
    case "Network.disable", "Runtime.disable", "Log.disable":
      result = [:]
    default:
      throw WebKitDevToolsUnsupported(what: method)
    }
    let data = try JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed])
    return String(decoding: data, as: UTF8.self)
  }

  // MARK: Worlds and scripts

  /// The execution context of `world` ("" the page's own) in the current main document, made the first time.
  private func context(for world: String) -> Int {
    let key = ContextKey(world: world, document: document)
    if let id = contexts[key] { return id }
    let id = nextContext
    nextContext += 1
    contexts[key] = id
    contextWorlds[id] = key
    return id
  }

  private func contentWorld(_ name: String) -> WKContentWorld { name.isEmpty ? .page : Self.world(name) }

  /// `expression` in a context (none: the page's own world), as `Runtime.evaluate` answers: `result` (`type`, and its
  /// value when it has one) or `exceptionDetails`.
  private func evaluate(_ params: [String: any Sendable]) async throws -> [String: Any] {
    guard let webView else { return [:] }
    let expression = params["expression"] as? String ?? ""
    var worldName = ""
    if let id = (params["contextId"] as? NSNumber)?.intValue ?? params["contextId"] as? Int {
      guard let key = contextWorlds[id], key.document == document else {
        return Self.exception("Cannot find context with specified id")
      }
      worldName = key.world
    }
    let awaits = params["awaitPromise"] as? Bool == true
    let finish = """
      ; const v = \(awaits ? "await __v" : "__v");
      const t = v === null ? 'object' : typeof v;
      let s = null; try { s = v === undefined ? null : JSON.stringify(v); } catch (e) {}
      return { t, s, d: (t === 'object' || t === 'function') && v !== null ? String(v && v.constructor && v.constructor.name || t) : String(v) };
      """
    let wrap: (String) -> String = { body in "try { \(body)\(finish) } catch (e) { return { x: String(e && e.stack || e), m: String(e) }; }" }
    let world = contentWorld(worldName)
    let began = document
    let answer: Any?
    do {
      // The expression as the function's body: nothing for a page's Content Security Policy to refuse.
      answer = try await webView.callAsyncJavaScript(wrap("const __v = (\n\(expression)\n)"), arguments: [:], in: nil, contentWorld: world)
    } catch {
      // Only statements that aren't an expression (a SyntaxError) go again, and only in the same document: anything else
      // (a navigation meanwhile) is the answer. In a world of its own, through `eval` (a page's policy doesn't reach it
      // there, and the page can't replace it), awaited; in the page's own world, as a program (`eval` may be refused
      // there), not awaited.
      let ns = error as NSError
      let message = ns.userInfo["WKJavaScriptExceptionMessage"] as? String ?? ""
      guard document == began else { return Self.exception("Execution context was destroyed.") }
      guard ns.domain == WKError.errorDomain, ns.code == WKError.javaScriptExceptionOccurred.rawValue, message.contains("SyntaxError") else {
        return Self.exception(message.isEmpty ? ns.localizedDescription : message)
      }
      guard worldName.isEmpty else {
        return Self.result(try await webView.callAsyncJavaScript(wrap("const __v = (0, eval)(__e)"), arguments: ["__e": expression],
                                                                 in: nil, contentWorld: world))
      }
      do {
        return ["result": Self.remoteObject(try await WebKitScriptSource.program(expression, in: world, of: webView))]
      } catch let error as WKError where error.code == .javaScriptResultTypeIsUnsupported {
        return Self.exception(WebKitScriptSource.Unreturnable().description)
      } catch {
        let ns = error as NSError
        return Self.exception(ns.userInfo["WKJavaScriptExceptionMessage"] as? String ?? ns.localizedDescription)
      }
    }
    return Self.result(answer)
  }

  /// The wrapper's answer (`finish`, or what it caught), as `Runtime.evaluate` answers.
  private static func result(_ answer: Any?) -> [String: Any] {
    guard let object = answer as? [String: Any] else { return ["result": ["type": "undefined"]] }
    if let failure = object["m"] as? String {
      // WebKit's `stack` has no message: it goes first.
      let stack = (object["x"] as? String).flatMap { $0.isEmpty || $0 == failure ? nil : $0 }
      return exception(failure, stack: stack.map { "\(failure)\n\($0)" })
    }
    let type = object["t"] as? String ?? "undefined"
    var result: [String: Any] = ["type": type]
    if let json = object["s"] as? String, let data = json.data(using: .utf8),
       let value = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
      result["value"] = value
    } else if type == "object" {
      result["subtype"] = "null"
      result["value"] = NSNull()
    }
    if let description = object["d"] as? String { result["description"] = description }
    return ["result": result]
  }

  /// A program's value, as WebKit hands it over, as `Runtime.evaluate` describes it.
  private static func remoteObject(_ value: Any?) -> [String: Any] {
    switch value {
    case nil: return ["type": "undefined"]
    case is NSNull: return ["type": "object", "subtype": "null", "value": NSNull()]
    case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
      return ["type": "boolean", "value": number.boolValue, "description": number.boolValue ? "true" : "false"]
    case let number as NSNumber where !number.doubleValue.isFinite:
      // JSON has no word for these (`JSONSerialization` would raise): the protocol's own, as on a Chromium page.
      let word = number.doubleValue.isNaN ? "NaN" : number.doubleValue > 0 ? "Infinity" : "-Infinity"
      return ["type": "number", "unserializableValue": word, "description": word]
    case let number as NSNumber: return ["type": "number", "value": number, "description": number.stringValue]
    case let text as String: return ["type": "string", "value": text, "description": text]
    case let value?:
      let json = WebKitScriptSource.json(value).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8), options: [.fragmentsAllowed]) }
      return ["type": "object", "description": value is [Any] ? "Array" : "Object"].merging(json.map { ["value": $0] } ?? [:]) { a, _ in a }
    }
  }

  private static func exception(_ text: String, stack: String? = nil) -> [String: Any] {
    ["result": ["type": "object", "subtype": "error", "description": stack ?? text],
     "exceptionDetails": ["text": "Uncaught", "exception": ["type": "object", "subtype": "error", "description": stack ?? text]]]
  }

  private func addBinding(_ params: [String: any Sendable]) throws {
    guard let webView, let name = params["name"] as? String, !name.isEmpty,
          name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }) else {
      throw WebKitDevToolsUnsupported(what: "that binding")
    }
    let worldName = params["executionContextName"] as? String ?? ""
    guard bindings[name]?.contains(worldName) != true else { return }
    bindings[name, default: []].insert(worldName)
    let world = contentWorld(worldName)
    let handler = "dewBinding_\(name)"
    let controller = webView.configuration.userContentController
    controller.add(bindingHandler, contentWorld: world, name: handler)
    let source = "globalThis[\(Self.literal(name))] = (p) => window.webkit.messageHandlers[\(Self.literal(handler))].postMessage(String(p));"
    controller.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
    webView.evaluateJavaScript(source, in: nil, in: world) { _ in }
  }

  fileprivate func bindingCalled(_ handler: String, payload: String, world: WKContentWorld, isMainFrame: Bool) {
    let name = String(handler.dropFirst("dewBinding_".count))
    let full = world.name ?? ""
    let worldName = world == .page ? "" : full.hasPrefix("cdp-") ? String(full.dropFirst(4)) : full
    guard isMainFrame, bindings[name]?.contains(worldName) == true else { return }
    emit("Runtime.bindingCalled", ["name": name, "payload": payload, "executionContextId": context(for: worldName)])
  }

  private func addNewDocumentScript(_ params: [String: any Sendable]) -> String {
    let id = String(nextScript)
    nextScript += 1
    let script = WKUserScript(source: params["source"] as? String ?? "", injectionTime: .atDocumentStart, forMainFrameOnly: false,
                              in: contentWorld(params["worldName"] as? String ?? ""))
    newDocumentScripts.append((id, script))
    webView?.configuration.userContentController.addUserScript(script)
    return id
  }

  /// WebKit can't take one user script out: they all go, and the rest (Dew's own, bindings, other added ones) come back
  /// in their order, but for the extensions' content scripts, which WebKit keeps (`WebKitFieldScripts.toAdd`).
  private func removeNewDocumentScript(_ id: String) {
    guard let controller = webView?.configuration.userContentController,
          let index = newDocumentScripts.firstIndex(where: { $0.id == id }) else { return }
    let removed = newDocumentScripts.remove(at: index).script
    let rest = controller.userScripts.filter { $0 !== removed }
    controller.removeAllUserScripts()
    for script in WebKitFieldScripts.toAdd(rest, kept: controller.userScripts) { controller.addUserScript(script) }
  }

  // MARK: Layout and pictures

  /// The viewport and document in CSS pixels, from the page (Dew's metrics world).
  private func metrics() async throws -> (scrollX: Double, scrollY: Double, width: Double, height: Double, docWidth: Double,
                                          docHeight: Double, scale: Double) {
    guard let webView else { throw WebKitDevToolsUnsupported(what: "a closed page") }
    let value = try await webView.callAsyncJavaScript("""
      const d = document.documentElement, b = document.body, vv = window.visualViewport;
      return [scrollX, scrollY, innerWidth, innerHeight,
              Math.max(d ? d.scrollWidth : 0, b ? b.scrollWidth : 0, innerWidth),
              Math.max(d ? d.scrollHeight : 0, b ? b.scrollHeight : 0, innerHeight), vv ? vv.scale : 1];
      """, arguments: [:], in: nil, contentWorld: Self.internalWorld("metrics"))
    let n = (value as? [NSNumber])?.map(\.doubleValue) ?? []
    guard n.count == 7 else { throw WebKitDevToolsUnsupported(what: "the page's layout (no document yet)") }
    return (n[0], n[1], n[2], n[3], n[4], n[5], n[6])
  }

  private func layoutMetrics() async throws -> [String: Any] {
    let m = try await metrics()
    let layout: [String: Any] = ["pageX": m.scrollX, "pageY": m.scrollY, "clientWidth": m.width, "clientHeight": m.height]
    let visual: [String: Any] = ["offsetX": 0, "offsetY": 0, "pageX": m.scrollX, "pageY": m.scrollY, "clientWidth": m.width,
                                 "clientHeight": m.height, "scale": m.scale, "zoom": 1]
    let content: [String: Any] = ["x": 0, "y": 0, "width": m.docWidth, "height": m.docHeight]
    return ["cssLayoutViewport": layout, "layoutViewport": layout, "cssVisualViewport": visual, "visualViewport": visual,
            "cssContentSize": content, "contentSize": content]
  }

  /// CSS pixels to the view's points.
  private var zoom: Double { Double((webView?.pageZoom ?? 1) * (webView?.magnification ?? 1)) }

  /// The view's picture: all of it, or a `clip` (page coordinates) inside what's showing. What's past the visible part
  /// isn't drawn by WebKit's snapshot, so a picture beyond it is refused.
  private func screenshot(_ params: [String: any Sendable]) async throws -> [String: Any] {
    guard let webView, let page, !page.state.hasProtectedVideo else {
      throw WebKitDevToolsUnsupported(what: "a picture of a page showing protected video")
    }
    // A page that doesn't show draws what it has now, not what it would: it runs as shown for the picture.
    if !page.showsInPlace { await page.drive() }
    let configuration = WKSnapshotConfiguration()
    if let clip = params["clip"] as? [String: any Sendable] {
      let m = try await metrics()
      func n(_ key: String) -> Double { (clip[key] as? NSNumber)?.doubleValue ?? clip[key] as? Double ?? 0 }
      let rect = CGRect(x: n("x") - m.scrollX, y: n("y") - m.scrollY, width: n("width"), height: n("height"))
      let viewport = CGRect(x: 0, y: 0, width: m.width, height: m.height)
      guard viewport.insetBy(dx: -1, dy: -1).contains(rect) else {
        throw WebKitDevToolsUnsupported(what: "a picture of what's outside the page's visible part")
      }
      let z = zoom
      let points = CGRect(x: rect.minX * z, y: rect.minY * z, width: rect.width * z, height: rect.height * z)
      configuration.rect = webView.isFlipped ? points
        : CGRect(x: points.minX, y: webView.bounds.height - points.maxY, width: points.width, height: points.height)
    } else if params["captureBeyondViewport"] as? Bool == true {
      throw WebKitDevToolsUnsupported(what: "a whole-page picture")
    }
    let image = try await webView.takeSnapshot(configuration: configuration)
    guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) else {
      throw WebKitDevToolsUnsupported(what: "a picture of this page")
    }
    let jpeg = (params["format"] as? String) == "jpeg"
    let quality = ((params["quality"] as? NSNumber)?.doubleValue ?? 80) / 100
    guard let data = jpeg ? bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality])
                          : bitmap.representation(using: .png, properties: [:]) else {
      throw WebKitDevToolsUnsupported(what: "a picture of this page")
    }
    return ["data": data.base64EncodedString()]
  }

  // MARK: Input

  /// The window input goes to: a page that doesn't show runs as shown first (`WebKitBrowserHandle.drive`), so the page
  /// sees it as a person's input to a page in front, and its timers and animation run meanwhile.
  private func drivenWindow() async throws -> NSWindow {
    guard let page, let webView else { throw WebKitDevToolsUnsupported(what: "a closed page") }
    let held = page.showsInPlace ? nil : await page.drive()
    // Held in a window of its own (a background run's desktop, its docked inspector), input still goes there, as before
    // the drive; with the screen locked or asleep, or with no window, it's refused, saying why.
    if let held, held == .screenOff || webView.window == nil { throw WebKitDevToolsRefused(reason: held.reason) }
    guard let window = webView.window else { throw Self.notInAWindow }
    return window
  }

  /// A page out of every window as the input comes (it closed or moved meanwhile).
  static let notInAWindow = WebKitDevToolsRefused(reason: "the page isn't in a window now, so it can't take input")

  /// A point in the viewport (CSS pixels) in the window's coordinates; nil when the page isn't in a window.
  private func windowPoint(_ x: Double, _ y: Double) -> NSPoint? {
    guard let webView, webView.window != nil else { return nil }
    let z = zoom
    let local = NSPoint(x: x * z, y: webView.isFlipped ? y * z : webView.bounds.height - y * z)
    return webView.convert(local, to: nil)
  }

  private static func flags(_ modifiers: Int) -> NSEvent.ModifierFlags {
    var flags: NSEvent.ModifierFlags = []
    if modifiers & 1 != 0 { flags.insert(.option) }
    if modifiers & 2 != 0 { flags.insert(.control) }
    if modifiers & 4 != 0 { flags.insert(.command) }
    if modifiers & 8 != 0 { flags.insert(.shift) }
    return flags
  }

  private static func number(_ value: (any Sendable)?) -> Double { (value as? NSNumber)?.doubleValue ?? value as? Double ?? 0 }

  private func mouse(_ params: [String: any Sendable]) async throws {
    let window = try await drivenWindow()
    guard let webView else { return }
    let type = params["type"] as? String ?? ""
    let x = Self.number(params["x"]), y = Self.number(params["y"])
    guard let point = windowPoint(x, y) else { throw Self.notInAWindow }
    let button = params["button"] as? String ?? "left"
    let flags = Self.flags(Int(Self.number(params["modifiers"])))
    let clicks = max(1, Int(Self.number(params["clickCount"])))
    func event(_ kind: NSEvent.EventType) -> NSEvent? {
      NSEvent.mouseEvent(with: kind, location: point, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
    }
    switch type {
    case "mouseMoved":
      // A press on a list only focused it (`heldRelease`): nothing is held, so nothing is dragged.
      let kind = heldRelease ? .mouseMoved : WebKitPointerMove.eventType(buttons: Int(Self.number(params["buttons"])))
      // Past Dew's pointer shield (a card or the floating sidebar over the page): it shields the person's pointer only.
      if let e = event(kind) { (webView as? DewWebView)?.agentMouseMoved(with: e) ?? webView.pointerMoved(with: e) }
    case "mousePressed":
      // A right click opens a native menu (it would wait for a person), and a `<select>`'s list too: never opened here.
      guard button != "right" else { throw WebKitDevToolsUnsupported(what: "a right click") }
      if try await focusSelect(atX: x, y: y) {
        heldRelease = true
        return
      }
      // A press takes the keyboard into the page (WebKit's own doing): what had it is noted first.
      noteKeyboard(window)
      if let e = event(.leftMouseDown) { webView.mouseDown(with: e) }
      scheduleRestore(window)
    case "mouseReleased":
      guard button != "right" else { throw WebKitDevToolsUnsupported(what: "a right click") }
      if heldRelease {
        heldRelease = false
        return
      }
      if let e = event(.leftMouseUp) { webView.mouseUp(with: e) }
    case "mouseWheel":
      let dy = Self.number(params["deltaY"]) * zoom, dx = Self.number(params["deltaX"]) * zoom
      guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: Int32(-dy.rounded()),
                             wheel2: Int32(-dx.rounded()), wheel3: 0) else { return }
      // An event made from a CGEvent has no window: its `locationInWindow` is the CGEvent's point flipped on the primary
      // display, and WebKit reads it as the window's. So the window's point goes in, flipped that way.
      guard let primary = NSScreen.screens.first?.frame.height else { return }
      cg.location = CGPoint(x: point.x, y: primary - point.y)
      cg.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
      if let e = NSEvent(cgEvent: cg) { webView.scrollWheel(with: e) }
    default:
      throw WebKitDevToolsUnsupported(what: "a \(type) mouse event")
    }
  }

  /// A press on a single-choice `<select>`: focused instead (its native list would open); true when it was one. In the
  /// page, its same-site frames, or another site's frame Dew knows (`frames`), where the press goes at its offset.
  private func focusSelect(atX x: Double, y: Double) async throws -> Bool {
    guard let webView else { return false }
    let hit = try await webView.callAsyncJavaScript(Self.selectHitScript, arguments: ["x": x, "y": y], in: nil,
                                                    contentWorld: Self.internalWorld("select")) as? [String: Any]
    if hit?["s"] as? Bool == true { return true }
    // Several frames at one address in the page: which one is under the press can't be told, so it goes as a person's.
    guard let src = hit?["f"] as? String, (hit?["n"] as? NSNumber)?.intValue == 1, let frame = frames[src]?.last,
          let fx = (hit?["x"] as? NSNumber)?.doubleValue, let fy = (hit?["y"] as? NSNumber)?.doubleValue else { return false }
    let inner = try? await webView.callAsyncJavaScript(Self.selectHitScript, arguments: ["x": fx, "y": fy], in: frame,
                                                       contentWorld: Self.internalWorld("select")) as? [String: Any]
    return inner?["s"] as? Bool == true
  }

  /// A key that would open a focused single-choice `<select>`'s native list: done instead (arrows move its choice, with
  /// `input` and `change`; space and Return do nothing more), in the page, its same-site frames, or another site's
  /// frame Dew knows. True when it was taken.
  private func selectKey(_ key: String) async throws -> Bool {
    guard let webView, ["ArrowUp", "ArrowDown", " ", "Enter", "Home", "End"].contains(key) else { return false }
    let world = Self.internalWorld("select")
    let taken = try await webView.callAsyncJavaScript(Self.selectKeyScript, arguments: ["key": key, "act": true], in: nil,
                                                      contentWorld: world) as? [String: Any]
    if taken?["t"] as? Bool == true { return true }
    // The focus is in another site's frame. Every document keeps its own focus while another has the page's, so each
    // frame at that address is asked whether its focus is on a list, changing nothing; one still at that address and of
    // the focused frame's size counts. Not `document.hasFocus()`, which no frame has while Dew isn't the app in front.
    guard let src = taken?["f"] as? String, let known = frames[src] else { return false }
    let width = (taken?["w"] as? NSNumber)?.doubleValue, height = (taken?["h"] as? NSNumber)?.doubleValue
    var claims: [WKFrameInfo] = []
    for frame in known {
      guard let inner = try? await webView.callAsyncJavaScript(Self.selectKeyScript, arguments: ["key": key, "act": false],
                                                               in: frame, contentWorld: world) as? [String: Any],
            inner["t"] as? Bool == true, inner["u"] as? String == src else { continue }
      if let width, let height, let w = (inner["w"] as? NSNumber)?.doubleValue, let h = (inner["h"] as? NSNumber)?.doubleValue,
         abs(w - width) > 1 || abs(h - height) > 1 { continue }
      claims.append(frame)
    }
    guard claims.count <= 1 else {
      // Which one has the focus can't be told, and the key itself would open the list's native menu there.
      throw WebKitDevToolsRefused(reason: "several of the page's frames at one address have a drop-down list focused, so which one the key is for can't be told")
    }
    guard let frame = claims.first else { return false }
    let done = try? await webView.callAsyncJavaScript(Self.selectKeyScript, arguments: ["key": key, "act": true], in: frame,
                                                      contentWorld: world) as? [String: Any]
    return done?["t"] as? Bool == true
  }

  /// What's at `x`, `y` (through shadow roots and same-site frames): a single-choice `<select>`, focused (`s`); or another
  /// site's frame, its address (`f`) and the point inside it (`x`, `y`).
  static let selectHitScript = """
    let doc = document, px = x, py = y, e = doc.elementFromPoint(px, py);
    for (;;) {
      while (e && e.shadowRoot) { const inner = e.shadowRoot.elementFromPoint(px, py); if (!inner || inner === e) break; e = inner; }
      if (!e || (e.tagName !== 'IFRAME' && e.tagName !== 'FRAME')) break;
      const r = e.getBoundingClientRect(), s = getComputedStyle(e);
      px -= r.left + e.clientLeft + (parseFloat(s.paddingLeft) || 0); py -= r.top + e.clientTop + (parseFloat(s.paddingTop) || 0);
      let inner = null;
      try { inner = e.contentDocument; } catch (err) {}
      if (!inner) return { f: e.src, x: px, y: py, n: Array.from(doc.querySelectorAll('iframe, frame')).filter(o => o.src === e.src).length };
      doc = inner; e = doc.elementFromPoint(px, py);
    }
    const s = e && e.closest ? e.closest('select') : null;
    if (!s || s.multiple || s.size > 1 || s.disabled) return { s: false };
    s.focus();
    return { s: true };
    """

  /// The focus (through shadow roots and same-site frames): a single-choice `<select>`'s (`t`), the key done there when
  /// `act`, with the document's address and viewport size (`u`, `w`, `h`); or in another site's frame, its address (`f`)
  /// and size (`w`, `h`).
  static let selectKeyScript = """
    let s = document.activeElement;
    for (;;) {
      while (s && s.shadowRoot && s.shadowRoot.activeElement) s = s.shadowRoot.activeElement;
      if (!s || (s.tagName !== 'IFRAME' && s.tagName !== 'FRAME')) break;
      let inner = null;
      try { inner = s.contentDocument; } catch (err) {}
      if (!inner) {
        const st = getComputedStyle(s);
        return { f: s.src, w: s.clientWidth - (parseFloat(st.paddingLeft) || 0) - (parseFloat(st.paddingRight) || 0),
                 h: s.clientHeight - (parseFloat(st.paddingTop) || 0) - (parseFloat(st.paddingBottom) || 0) };
      }
      if (!inner.activeElement) break;
      s = inner.activeElement;
    }
    if (!(s instanceof HTMLSelectElement) || s.multiple || s.size > 1 || s.disabled) return { t: false };
    if (!act) return { t: true, u: location.href, w: innerWidth, h: innerHeight };
    const options = Array.from(s.options).map((o, i) => [o, i]).filter(([o]) => !o.disabled && !(o.parentElement && o.parentElement.disabled));
    const at = options.findIndex(([, i]) => i === s.selectedIndex);
    let next = null;
    if (key === 'ArrowDown') next = options[Math.min(options.length - 1, at + 1)];
    else if (key === 'ArrowUp') next = options[Math.max(0, at - 1)];
    else if (key === 'Home') next = options[0];
    else if (key === 'End') next = options[options.length - 1];
    if (next && next[1] !== s.selectedIndex) {
      s.selectedIndex = next[1];
      s.dispatchEvent(new Event('input', { bubbles: true, composed: true }));
      s.dispatchEvent(new Event('change', { bubbles: true }));
    }
    return { t: true };
    """

  // MARK: Frames

  /// The page's frames that said they're there, by address (the last few at each): another site's frame, which the
  /// page's script can't reach, is reached through its `WKFrameInfo`. Matched by its `<iframe>`'s `src`, so a frame that
  /// navigated by itself, one redirected on its way (its document's address isn't its `src`) and a `srcdoc` frame
  /// (`about:srcdoc`, the same site as the page, walked from it anyway) aren't found there.
  private(set) var frames: [String: [WKFrameInfo]] = [:]
  /// The addresses in the order they were last seen (the oldest go past `framesKept`: rotating ad frames).
  private var frameOrder: [String] = []
  static let framesKept = 64
  /// The frame script and handler are on the page's configuration (`prepare`).
  private var prepared = false
  static let frameHandler = "dewFrameSeen"
  /// Every frame but the main one says its address once its document is ready, in Dew's own world (`WebKitPageScripts.world`,
  /// which every frame has already: no world more per frame).
  static let frameScript = WKUserScript(source: """
    (() => { const say = () => { try { window.webkit.messageHandlers.\(WebKitDevTools.frameHandler).postMessage(location.href); } catch (e) {} };
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', say, { once: true }); else say(); })();
    """, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: WebKitPageScripts.world)

  /// Its frames' script and handler, from the page's first document on (`WebKitBrowserHandle.attach`, at each web view
  /// the page gets). A page freed in place gets a new web view on the same configuration, which keeps both: they go on
  /// once (WebKit refuses a second handler of a name), and the frames the old documents told go.
  func prepare() {
    frames.removeAll()
    frameOrder.removeAll()
    guard !prepared, let controller = webView?.configuration.userContentController else { return }
    prepared = true
    controller.addUserScript(Self.frameScript)
    controller.add(frameSeenHandler, contentWorld: WebKitPageScripts.world, name: Self.frameHandler)
    Self.watchPersonKeys()
  }

  fileprivate func frameSeen(_ url: String, _ frame: WKFrameInfo) {
    guard !frame.isMainFrame else { return }
    // The last few at that address (a frame reloaded reports again: its newest is the one that's there).
    frames[url] = Array(((frames[url] ?? []) + [frame]).suffix(4))
    frameOrder.removeAll { $0 == url }
    frameOrder.append(url)
    while frameOrder.count > Self.framesKept { frames[frameOrder.removeFirst()] = nil }
  }

  private let frameSeenHandler = FrameHandler()

  private final class FrameHandler: NSObject, WKScriptMessageHandler {
    weak var owner: WebKitDevTools?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
      guard let url = message.body as? String else { return }
      let frame = message.frameInfo
      MainActor.assumeIsolated { owner?.frameSeen(url, frame) }
    }
  }

  private func key(_ params: [String: any Sendable]) async throws {
    let window = try await drivenWindow()
    guard let webView else { return }
    let type = params["type"] as? String ?? ""
    let key = params["key"] as? String ?? ""
    let modifiers = Int(Self.number(params["modifiers"]))
    if type == "keyUp", heldKeyUp {
      heldKeyUp = false
      return
    }
    if type != "keyUp", modifiers == 0, try await selectKey(key) {
      heldKeyUp = true
      return
    }
    try takeKeyboard(window)
    // ⌘A, ⌘C…: the command itself, as Chromium's `commands` are.
    if type != "keyUp", let commands = params["commands"] as? [String], !commands.isEmpty {
      for command in commands {
        let selector = NSSelectorFromString(command + ":")
        if webView.responds(to: selector) { NSApp.sendAction(selector, to: webView, from: nil) }
      }
      heldKeyUp = true
      return
    }
    let code = params["code"] as? String ?? ""
    let text = params["text"] as? String
    let characters = text ?? Self.characters(key: key)
    let unmodified = (params["unmodifiedText"] as? String) ?? characters.lowercased()
    guard let event = NSEvent.keyEvent(with: type == "keyUp" ? .keyUp : .keyDown, location: .zero,
                                       modifierFlags: Self.flags(modifiers), timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, characters: characters,
                                       charactersIgnoringModifiers: unmodified, isARepeat: false,
                                       keyCode: Self.macKeyCode(code: code, key: key)) else { return }
    // A key the page leaves alone comes back through the app: still the agent's.
    WindowInput.noteSentByAgent(event)
    switch type {
    case "keyDown", "rawKeyDown", "char": webView.keyDown(with: event)
    case "keyUp": webView.keyUp(with: event)
    default: throw WebKitDevToolsUnsupported(what: "a \(type) key event")
    }
  }

  /// Keys go to the window's first responder, so the page must be it. Refused only while the person is typing in that
  /// window (their key in the last moment: their next one would land in the page); a field merely focused (Dew Agent's
  /// chat box after a question) isn't in the way. What had the keyboard gets it back: in a window that isn't in front,
  /// once the input stops (`restoreKeyboard`); in one that is, just before the person's next key, unless they clicked
  /// in the page since (`giveBack`), so the page sees no blur after each burst of input and their key lands where they left off.
  private func takeKeyboard(_ window: NSWindow) throws {
    guard let webView else { return }
    let current = window.firstResponder
    if let view = current as? NSView, view === webView || view.isDescendant(of: webView) {
      scheduleRestore(window)
      return
    }
    if Self.personTyped(in: window) {
      throw WebKitDevToolsRefused(reason: "the person is typing in Dew's window, so their next key would land in the page")
    }
    noteKeyboard(window)
    guard window.makeFirstResponder(webView) else {
      throw WebKitDevToolsRefused(reason: "the WebKit page can't take the keyboard")
    }
    scheduleRestore(window)
  }

  /// What has the keyboard now (before a press or key takes it into the page), to give back. A text field's own (its
  /// shared field editor stands in for it while it's edited, and can't be given the keyboard back).
  private func noteKeyboard(_ window: NSWindow) {
    // A page lent for a drive has its window to itself: nothing there to give the keyboard back to.
    guard let webView, !(window is WebKitAgentHost) else { return }
    let current = window.firstResponder
    if let view = current as? NSView, view === webView || view.isDescendant(of: webView) { return }
    restoreTo = (current as? NSTextView).flatMap { $0.isFieldEditor ? $0.delegate as? NSResponder : nil } ?? current
    if restoreTo != nil { Self.givingBack.add(self) }
  }

  /// What had the keyboard before the input took it, and when to give it back.
  private weak var restoreTo: NSResponder? {
    didSet { if restoreTo == nil { Self.givingBack.remove(self) } }
  }
  private var restoreTask: Task<Void, Never>?
  /// The pages with a keyboard to give back, for the person's next key or click (`watchPersonKeys`).
  private static let givingBack = NSHashTable<WebKitDevTools>.weakObjects()

  private func scheduleRestore(_ window: NSWindow) {
    guard restoreTo != nil else { return }
    restoreTask?.cancel()
    restoreTask = Task { @MainActor [weak self, weak window] in
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled, let self, let window else { return }
      self.restoreKeyboard(window)
    }
  }

  /// The keyboard back to what had it, if the page still holds it and the window still isn't in front. In front, it
  /// waits for the person's next key (`giveBack`).
  private func restoreKeyboard(_ window: NSWindow) {
    guard !(window.isKeyWindow && NSApp.isActive) else { return }
    giveBack()
  }

  /// The keyboard back to what had it, if the page still holds it.
  private func giveBack() {
    defer {
      restoreTo = nil
      restoreTask?.cancel()
    }
    guard let webView, let window = webView.window, let previous = restoreTo else { return }
    if let view = window.firstResponder as? NSView, view === webView || view.isDescendant(of: webView) {
      window.makeFirstResponder(previous)
    }
  }

  /// The person put the keyboard in the page (a click of theirs there): nothing is given back.
  private func keepKeyboard() {
    restoreTo = nil
    restoreTask?.cancel()
  }

  /// The person's own last key in each window (`AutofillSystem.isPersonEvent`: not a synthetic one), by window number.
  private static var personKeys: [Int: TimeInterval] = [:]
  private static var keyMonitor: Any?

  /// The person's keys and clicks in Dew's windows: a key is noted, so `dew` doesn't type over it, and first a keyboard
  /// the input took goes back to what had it (the window dispatches the key after this, so it lands there); a click in
  /// the page leaves the keyboard there.
  static func watchPersonKeys() {
    guard keyMonitor == nil else { return }
    // Pointer action: none — notes the person's typing and clicks; their key goes back to the field they left
    keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
      MainActor.assumeIsolated {
        if event.type == .keyDown {
          personKeyDown(event)
        } else if event.windowNumber != 0, AutofillSystem.isPersonEvent(event) {
          // A click in the page: the person put the keyboard there. One elsewhere (Dew Agent's buttons, a scroller, the
          // sidebar) mostly moves no keyboard, so the give-back waits on; one that does leaves the page without it anyway.
          let hit = event.window?.contentView?.hitTest(event.locationInWindow)
          givingBack.allObjects.filter { page in
            guard let webView = page.webView, webView.window?.windowNumber == event.windowNumber, let hit else { return false }
            return hit === webView || hit.isDescendant(of: webView)
          }.forEach { $0.keepKeyboard() }
        }
      }
      return event
    }
    // A window closing: keys too old to count go (a closed window's number is never typed in again).
    _ = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated {
        let now = ProcessInfo.processInfo.systemUptime
        personKeys = personKeys.filter { now - $0.value < 1.5 }
      }
    }
  }

  /// The person's key in a window, before the window dispatches it: noted, and a keyboard the input took goes back to
  /// what had it. Also called by the agent takeover watch before it reads where the key goes (`AgentTakeoverWatch`):
  /// which local monitor runs first isn't settled, and the key isn't the person's use of the page once it goes back.
  static func personKeyDown(_ event: NSEvent) {
    guard event.windowNumber != 0, AutofillSystem.isPersonEvent(event) else { return }
    personKeys[event.windowNumber] = event.timestamp
    givingBack.allObjects.filter { $0.webView?.window?.windowNumber == event.windowNumber }.forEach { $0.giveBack() }
  }

  private static func personTyped(in window: NSWindow) -> Bool {
    guard let at = personKeys[window.windowNumber] else { return false }
    return ProcessInfo.processInfo.systemUptime - at < 1.5
  }

  private func insertText(_ text: String) async throws {
    let window = try await drivenWindow()
    guard let webView else { return }
    try takeKeyboard(window)
    webView.insertText(text)
  }

  /// What a named key types in AppKit (its function-key character), else its key name's.
  static func characters(key: String) -> String {
    let named: [String: String] = [
      "Enter": "\r", "Tab": "\t", "Backspace": "\u{7F}", "Escape": "\u{1B}", "Delete": "\u{F728}", " ": " ",
      "ArrowUp": "\u{F700}", "ArrowDown": "\u{F701}", "ArrowLeft": "\u{F702}", "ArrowRight": "\u{F703}",
      "Home": "\u{F729}", "End": "\u{F72B}", "PageUp": "\u{F72C}", "PageDown": "\u{F72D}",
    ]
    if let character = named[key] { return character }
    return key.count == 1 ? key.lowercased() : ""
  }

  /// The Mac's key code for a DOM `code` (or a named `key`).
  static func macKeyCode(code: String, key: String) -> UInt16 {
    let named: [String: UInt16] = [
      "Enter": 36, "Tab": 48, " ": 49, "Space": 49, "Backspace": 51, "Escape": 53, "Delete": 117, "Home": 115, "End": 119,
      "PageUp": 116, "PageDown": 121, "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126,
    ]
    if let value = named[key] ?? named[code] { return value }
    let letters: [Character: UInt16] = [
      "A": 0, "S": 1, "D": 2, "F": 3, "H": 4, "G": 5, "Z": 6, "X": 7, "C": 8, "V": 9, "B": 11, "Q": 12, "W": 13, "E": 14,
      "R": 15, "Y": 16, "T": 17, "O": 31, "U": 32, "I": 34, "P": 35, "L": 37, "J": 38, "K": 40, "N": 45, "M": 46,
    ]
    let digits: [Character: UInt16] = ["1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29]
    if code.hasPrefix("Key"), let c = code.dropFirst(3).first, let value = letters[c] { return value }
    if code.hasPrefix("Digit"), let c = code.dropFirst(5).first, let value = digits[c] { return value }
    if let c = key.uppercased().first, key.count == 1 { return letters[c] ?? digits[c] ?? 0 }
    return 0
  }

  // MARK: Cookies

  // MARK: Helpers

  static func origin(of url: URL?) -> String {
    guard let url, let scheme = url.scheme, let host = url.host() else { return "null" }
    return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
  }

  static func literal(_ text: String) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: [text])) ?? Data("[\"\"]".utf8)
    return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
  }

  /// A binding's posts (`Runtime.addBinding`).
  private final class BindingHandler: NSObject, WKScriptMessageHandler {
    weak var owner: WebKitDevTools?
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
      let name = message.name, payload = message.body as? String ?? "", world = message.world, isMain = message.frameInfo.isMainFrame
      MainActor.assumeIsolated { owner?.bindingCalled(name, payload: payload, world: world, isMainFrame: isMain) }
    }
  }
}
