import Foundation

/// Dew's page scripts on a WebKit page (`UserScript.onWebKitPages`): the login and the address / card scripts, in Dew's
/// own content world, as on a Chromium page they run in its main world.
///
/// - A bridge, first in each http(s) frame, gives that world `window.dew.postMessage(name, body)`, which posts to the
///   `dewFields` message handler (added for that world alone: the page's scripts can't post to it or see the bridge).
///   A frame of any other scheme (a blank or srcdoc frame, a `data:` document) gets no bridge, so no Dew script runs
///   there, as on Chromium.
/// - Each field script is wrapped so its hooks (the `[api, rebind, …, dispatchPrimitive, …]` array it returns, which
///   Chromium's renderer takes privately) are kept in that world (`__dewFieldHooks`), never the page's.
/// - The app's answers go to the exact frame that reported, in that world (`passwordDispatch`, `autofillDispatch`),
///   with the payload as an argument, never as source. They call the scripts' own dispatchers as Chromium's renderer
///   does: with a deadline, and for a password fill a callback that says whether a delayed submit ran.
///
/// The page's scripts can't reach what the field scripts capture at document start (each world has its own
/// prototypes and globals), so they need none of Chromium's private renderer natives: the scripts' fallback path
/// (`window.dew`, captured setters, a `MutationObserver` for new forms) is what runs.
public enum WebKitFieldScripts {
  /// The message handler, in Dew's world: `[name, body]`.
  public static let handlerName = "dewFields"
  /// How long a fill may still write after the app sent it (Chromium's renderer gives it the same).
  public static let deadlineMilliseconds = 2000
  /// How long a password fill waits for its delayed submit before answering unanswered (the app waits 2.5 s).
  public static let submitWaitMilliseconds = 2400

  /// A script as a WebKit page takes it (`WKUserScript`, in Dew's world).
  public struct Script: Equatable, Sendable {
    public var source: String
    public var injectionTime: UserScript.InjectionTime
    public var mainFrameOnly: Bool
  }

  /// What a WebKit page runs of `scripts`: those on WebKit pages (`UserScript.onWebKitPages`), in order, each with its
  /// prelude first (once), after the bridge. A script with match patterns stays off: WebKit's user scripts have none,
  /// and none of Dew's that run here needs them.
  public static func scripts(for scripts: [UserScript]) -> [Script] {
    let chosen = scripts.filter { $0.onWebKitPages && $0.matches.isEmpty }
    guard !chosen.isEmpty else { return [] }
    var out = [Script(source: bridge, injectionTime: .documentStart, mainFrameOnly: false)]
    var preludes: Set<String> = []
    for script in chosen {
      guard let source = wrapped(script) else { continue }
      if let prelude = script.prelude, preludes.insert(prelude.name).inserted {
        let allFrames = chosen.contains { $0.prelude?.name == prelude.name && $0.allFrames }
        out.append(Script(source: guarded(prelude.source), injectionTime: script.injectionTime, mainFrameOnly: !allFrames))
      }
      out.append(Script(source: source, injectionTime: script.injectionTime, mainFrameOnly: !script.allFrames))
    }
    return out
  }

  /// A page's user scripts once Dew's go from `previous` to `scripts`: Dew's first, then every other script (DevTools'),
  /// in its order. WebKit runs a document's scripts in that order, so one added after the page was made stays outside
  /// Dew's however late Dew's change comes. An extension's content scripts (WebKit's extension controller's) aren't
  /// among what goes back: `removeAllUserScripts` never takes them out (`toAdd`), so after a change they stay where they
  /// were, ahead of Dew's new scripts, and those in the same world run before them (WebKit keeps no order between worlds).
  public static func pageScripts<S: AnyObject>(_ current: [S], replacing previous: [S], with scripts: [S]) -> [S] {
    scripts + current.filter { script in !previous.contains { $0 === script } }
  }

  /// What to add after `removeAllUserScripts` for the page to have `scripts`: what that call left (`kept`, WebKit's
  /// extension controller's content scripts, which it never takes out) stays where it is and isn't added again, or the
  /// page would list it twice.
  public static func toAdd<S: AnyObject>(_ scripts: [S], kept: [S]) -> [S] {
    scripts.filter { script in !kept.contains { $0 === script } }
  }

  /// `script` (with its prelude and the bridge) as one program for Dew's world: run in a frame whose document is
  /// already up (`BrowserHandle.installPasswordScript`). Each part keeps its own guard, so running it twice is harmless.
  public static func installSource(_ script: UserScript) -> String? {
    guard let source = wrapped(script) else { return nil }
    return [bridge, script.prelude.map { guarded($0.source) }, source].compactMap { $0 }.joined(separator: "\n")
  }

  /// Defines `window.dew` and the hooks' store in Dew's world, in http(s) frames only.
  public static let bridge = """
  (function () {
    'use strict';
    if (window.dew) return;
    var scheme = location.protocol;
    if (scheme !== 'http:' && scheme !== 'https:') return;
    var handlers = window.webkit && window.webkit.messageHandlers;
    var handler = handlers && handlers.\(handlerName);
    if (!handler) return;
    var post = handler.postMessage.bind(handler);
    var dew = Object.freeze({
      postMessage: function (name, body) { try { post([String(name), String(body)]); } catch (e) {} }
    });
    Object.defineProperty(window, 'dew', { value: dew, writable: false, enumerable: false, configurable: false });
    Object.defineProperty(window, '__dewFieldHooks', { value: Object.create(null), writable: false, enumerable: false, configurable: false });
  })();
  """

  /// A prelude in Dew's world: only where the bridge went in.
  static func guarded(_ source: String) -> String {
    "(function () {\nif (!window.__dewFieldHooks) return;\n\(source)\n})();"
  }

  /// A field script in Dew's world: only where the bridge went in, and its returned hooks kept under its name. The
  /// dispatches reach a script only through those hooks, so one that isn't a single function expression doesn't run
  /// at all (nil; `testEveryBuildOfTheFieldScriptsKeepsItsHooks` keeps Dew's two from that).
  static func wrapped(_ script: UserScript) -> String? {
    guard let expression = expression(script.source),
          let name = String(data: (try? JSONEncoder().encode(script.name)) ?? Data(), encoding: .utf8) else {
      assertionFailure("\(script.name) isn't one function expression: its hooks can't be kept on WebKit pages")
      return nil
    }
    return "(function () {\nvar hooks = window.__dewFieldHooks;\nif (!hooks) return;\nvar r = (\n\(expression)\n);\n"
      + "if (r && typeof r === 'object') hooks[\(name)] = r;\n})();"
  }

  /// `(function () { … })()` with its trailing semicolon dropped; nil for anything else.
  static func expression(_ source: String) -> String? {
    var s = source.trimmingCharacters(in: .whitespacesAndNewlines)
    while s.hasSuffix(";") { s = String(s.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines) }
    guard s.hasPrefix("(function"), s.hasSuffix(")") else { return nil }
    return s
  }

  // MARK: Answers to the page (`callAsyncJavaScript` bodies, in Dew's world, the target frame)

  /// The JS helpers both dispatches share: the payload (`json`) read as JSON, its fields by type alone.
  private static let payloadReader = """
  let p = null;
  try { p = JSON.parse(json); } catch (e) { p = null; }
  if (!p || typeof p !== 'object' || Array.isArray(p)) return 'n';
  const has = k => Object.prototype.hasOwnProperty.call(p, k);
  const str = k => has(k) && typeof p[k] === 'string' ? p[k] : null;
  const bool = k => has(k) && typeof p[k] === 'boolean' ? p[k] : null;
  const int = k => has(k) && Number.isInteger(p[k]) ? p[k] : null;
  const end = performance.now() + ms;
  const notExpired = () => performance.now() <= end;
  const action = str('action'), target = str('targetOrigin');
  if (!action || target === null) return 'n';
  """

  /// A password payload (arguments `json`, `token`, `ms`, `wait`) to the login script's dispatcher. Answers its reply's
  /// JSON (Chromium's keys and types only), 'n' when nothing was dispatched, '' when unanswered (no reply, or a delayed
  /// submit that never said whether it ran).
  public static let passwordDispatch = """
  const hooks = window.__dewFieldHooks, h = hooks && hooks['\(PasswordsPageScript.scriptName)'];
  \(payloadReader)
  let r;
  if (h && typeof h[3] === 'function') {
    if (action === 'fill' && typeof h[4] === 'function' && !h[4]()) {
      if (typeof h[1] === 'function') { try { h[1](); } catch (e) {} }
      return 'n';
    }
    let early = null, wake = null;
    const done = (clicked, changed) => {
      const v = [clicked === true, changed === true || clicked !== true];
      if (wake) wake(v); else if (!early) early = v;
    };
    r = h[3](action, target, str('pageOrigin'), token, str('streamToken'), str('username'), str('password'), str('code'),
             bool('showing'), bool('highlighted'), int('seq'), bool('agent'), bool('codeOnly'), int('expectedFieldId'),
             bool('fromFocus'), notExpired, action === 'fill' ? done : null);
    if (r && typeof r === 'object' && r.submitPending === true && action === 'fill') {
      const v = early || await new Promise(res => { wake = res; setTimeout(() => res(null), wait); });
      if (!v) return '';
      r = Object.assign({}, r, { submitted: v[0] });
      if (v[1]) { r.incomplete = true; delete r.button; }
    }
  } else {
    return 'n';
  }
  if (r === undefined) return '';
  if (r === null || typeof r !== 'object') return 'null';
  const out = {};
  for (const k of ['user', 'pass', 'submitted', 'notLogin', 'needsAllow', 'cantSend', 'code', 'partialCode', 'incomplete']) {
    if (typeof r[k] === 'boolean') out[k] = r[k];
  }
  for (const k of ['button', 'codeKind']) { if (typeof r[k] === 'string') out[k] = r[k]; }
  return JSON.stringify(out);
  """

  /// An address / card payload (arguments `json`, `token`, `ms`) to the address script's dispatcher. Answers
  /// `{"a":…,"w":…}` (accepted, wrote), 'n' when nothing was dispatched, 'u' when unanswered.
  public static let autofillDispatch = """
  const hooks = window.__dewFieldHooks, h = hooks && hooks['\(AutofillPageScript.scriptName)'];
  \(payloadReader)
  let r;
  if (h && typeof h[3] === 'function') {
    if (action === 'fill' && typeof h[4] === 'function' && !h[4]()) {
      if (typeof h[1] === 'function') { try { h[1](); } catch (e) {} }
      return 'n';
    }
    let allowed = null;
    const values = [];
    if (action === 'fill') {
      if (Array.isArray(p.allowedTypes)) {
        allowed = p.allowedTypes.slice(0, 64).filter(t => typeof t === 'string' && t && t.indexOf(',') < 0).join(',');
      }
      const v = p.values;
      if (v && typeof v === 'object' && !Array.isArray(v)) {
        for (const k of Object.keys(v)) {
          if (!Array.isArray(v[k])) continue;
          for (const s of v[k].slice(0, 4)) { if (typeof s === 'string') values.push(k, s); }
        }
      }
    }
    r = h[3](action, target, str('pageOrigin'), token, str('kind'), bool('showing'), int('seq'), int('expectedFieldId'),
             bool('companion'), notExpired, allowed, ...values);
  } else {
    return 'n';
  }
  if (typeof r === 'boolean') return JSON.stringify({ a: r, w: r });
  if (r && typeof r === 'object' && typeof r.accepted === 'boolean' && (r.wrote === undefined || typeof r.wrote === 'boolean')) {
    return JSON.stringify({ a: r.accepted, w: r.wrote === true });
  }
  return 'u';
  """

  /// The main frame's document-stream nonce for Dew Agent's fill of a form no field reported ('' when the login script
  /// isn't there, or its document was rewritten).
  public static let agentStream = """
  const hooks = window.__dewFieldHooks, h = hooks && hooks['\(PasswordsPageScript.scriptName)'];
  if (!h || typeof h[5] !== 'function' || typeof h[4] !== 'function' || !h[4]()) return '';
  const s = h[5]();
  return typeof s === 'string' ? s : '';
  """

  /// An origin as the field scripts' messages and payloads say it (`https://host[:port]`); nil but for http(s).
  /// (`PasswordsController.originString`'s rule.)
  public static func origin(of url: URL?) -> String? {
    guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", let rawHost = url.host?.lowercased() else { return nil }
    let host = (rawHost.contains(":") && !rawHost.hasPrefix("[")) ? "[\(rawHost)]" : rawHost
    if let port = url.port, port != (scheme == "https" ? 443 : 80) { return "\(scheme)://\(host):\(port)" }
    return "\(scheme)://\(host)"
  }

  /// A focus message's `dpr` with the page's zoom (⌘+) in it, as Chromium's says it: the app places the list at the
  /// field's CSS rect × dpr ÷ the backing scale. WebKit's `devicePixelRatio` leaves its page zoom out, so a dpr equal to
  /// the backing scale on a zoomed page gets the zoom; one that already has it, and every other message, stay as they are.
  public static func withPageZoom(_ body: String, pageZoom: Double, backingScale: Double) -> String {
    guard abs(pageZoom - 1) > 0.001, pageZoom.isFinite, pageZoom > 0, body.contains("\"dpr\""), let data = body.data(using: .utf8),
          var o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], o["type"] as? String == "focus",
          let dpr = (o["dpr"] as? NSNumber)?.doubleValue, abs(dpr - backingScale) < 0.001 else { return body }
    let zoomed = dpr * pageZoom
    guard (0.25...16).contains(zoomed) else { return body }
    o["dpr"] = zoomed
    guard let out = try? JSONSerialization.data(withJSONObject: o), let string = String(data: out, encoding: .utf8) else { return body }
    return string
  }

  /// The password dispatch's answer as the app takes it (`BrowserHandle.dispatchPasswordPayloadJSON`).
  public static func passwordAnswer(_ raw: Any?) -> String? {
    guard let raw = raw as? String else { return PasswordsPageScript.notDispatchedJSON }
    switch raw {
    case "n": return PasswordsPageScript.notDispatchedJSON
    case "": return nil
    default: return raw
    }
  }

  /// The address / card dispatch's answer as the app takes it (`BrowserHandle.dispatchAutofillPayloadConfirmingJSON`).
  public static func autofillAnswer(_ raw: Any?) -> AutofillPageScript.DispatchResult {
    guard let raw = raw as? String, raw != "n" else { return AutofillPageScript.DispatchResult(accepted: false, wrote: false) }
    guard let data = raw.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let a = o["a"] as? Bool, let w = o["w"] as? Bool else {
      return AutofillPageScript.DispatchResult(accepted: false, wrote: false, unanswered: true)
    }
    return AutofillPageScript.DispatchResult(accepted: a, wrote: w)
  }
}

/// Which frame each field-script token belongs to, on one WebKit page, as Chromium's engine keeps it: a message is
/// passed on only when it fits (a token is one frame's, from one origin; a list or key message only from the frame its
/// token is bound to), a frame's new token retires its old one, and at most `capacity` tokens are kept per script.
/// Retired tokens come back as `reset`s for the app, sent before the message.
public struct FieldTokenBindings<Frame> {
  public enum Channel: Hashable, Sendable {
    case passwords, autofill
    public init?(messageName: String) {
      switch messageName {
      case PasswordsPageScript.messageName: self = .passwords
      case AutofillPageScript.messageName: self = .autofill
      default: return nil
      }
    }
    public var messageName: String { self == .passwords ? PasswordsPageScript.messageName : AutofillPageScript.messageName }
  }

  public struct Binding {
    public var frame: Frame
    public var frameKey: String
    public var origin: String
    public var isMainFrame: Bool
  }

  /// A retired token: the app hears `{"type":"reset"}` for it on `channel`.
  public struct Reset: Equatable, Sendable {
    public var channel: Channel
    public var token: String
    public var origin: String
    public var isMainFrame: Bool
    public var body: String { #"{"type":"reset","token":"\#(token)"}"# }
  }

  public let capacity: Int
  private var bindings: [Channel: [String: Binding]] = [:]
  private var frameTokens: [Channel: [String: String]] = [:]
  /// Tokens in the order they were bound, per channel (the oldest goes first when full).
  private var order: [Channel: [String]] = [:]

  public init(capacity: Int = 512) { self.capacity = capacity }

  public func binding(_ channel: Channel, token: String) -> Binding? { bindings[channel]?[token] }
  public func count(_ channel: Channel) -> Int { bindings[channel]?.count ?? 0 }

  /// A message from a frame: whether to pass it on, and the resets to send first. `frameKey`: the frame's own id (nil
  /// where WebKit doesn't give one: each token is then its own frame's). `origin`: the frame's, as WebKit says it.
  public mutating func admit(_ channel: Channel, body: String, frame: Frame, frameKey: String?, origin: String,
                             isMainFrame: Bool) -> (forward: Bool, resets: [Reset]) {
    let valid: Bool
    switch channel {
    case .passwords: valid = PasswordsPageMessage.decode(body) != nil
    case .autofill: valid = AutofillPageMessage.decode(body) != nil
    }
    guard valid, let data = body.data(using: .utf8), let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let type = o["type"] as? String, let token = o["token"] as? String else { return (false, []) }
    let key = frameKey ?? "token:" + token
    let bound = bindings[channel]?[token]
    func fits(_ b: Binding) -> Bool { b.frameKey == key && b.origin == origin }
    let registering: Bool
    switch channel {
    case .passwords: registering = type == "fields" || type == "focus"
    case .autofill: registering = type == "focus" || (type == "cardFrame" && !((o["types"] as? [Any]) ?? []).isEmpty)
    }
    switch type {
    case "offset":
      return (isMainFrame, [])
    case "reset":
      guard let bound, bound.frameKey == key else { return (false, []) }
      remove(channel, token: token)
      return (true, [])
    case "blur", "hide", "key":
      guard let bound, fits(bound) else { return (false, []) }
      return (true, [])
    default:
      if !registering {
        if let bound, !fits(bound) { return (false, []) }
        return (true, [])
      }
    }
    if let bound { return (fits(bound), []) }
    var resets: [Reset] = []
    if let previous = frameTokens[channel]?[key], let old = remove(channel, token: previous) {
      resets.append(Reset(channel: channel, token: previous, origin: old.origin, isMainFrame: old.isMainFrame))
    }
    // Full: only the main frame makes room (the oldest token of another frame goes), so a page's flood of frames
    // can't push the main frame's out.
    if count(channel) >= capacity, isMainFrame,
       let victim = order[channel]?.first(where: { bindings[channel]?[$0].map { !$0.isMainFrame && $0.frameKey != key } ?? false }),
       let old = remove(channel, token: victim) {
      resets.append(Reset(channel: channel, token: victim, origin: old.origin, isMainFrame: old.isMainFrame))
    }
    guard count(channel) < capacity else { return (false, resets) }
    bindings[channel, default: [:]][token] = Binding(frame: frame, frameKey: key, origin: origin, isMainFrame: isMainFrame)
    frameTokens[channel, default: [:]][key] = token
    order[channel, default: []].append(token)
    return (true, resets)
  }

  /// Forgets `token` (its frame is gone); returns what it was bound to.
  @discardableResult
  public mutating func remove(_ channel: Channel, token: String) -> Binding? {
    guard let old = bindings[channel]?.removeValue(forKey: token) else { return nil }
    if frameTokens[channel]?[old.frameKey] == token { frameTokens[channel]?[old.frameKey] = nil }
    order[channel]?.removeAll { $0 == token }
    return old
  }

  /// A new main document, or the page's content process ended: every frame's document went.
  public mutating func removeAll() {
    bindings.removeAll()
    frameTokens.removeAll()
    order.removeAll()
  }
}
