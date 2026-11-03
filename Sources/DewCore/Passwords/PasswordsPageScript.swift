import CoreGraphics
import Foundation

/// The login-form content script and its message
/// protocol. Injected at document start in every frame; posts `window.dew.postMessage("dew.passwords", json)`:
///
/// | type | when | fields |
/// |---|---|---|
/// | `fields` | a login field was found (title-bar key button) | `hasPassword` |
/// | `focus` | a login field is focused / emptied / the page scrolled | `field`, `rect` (CSS px, frame viewport), `dpr`, `empty`, `typed` |
/// | `hide` / `blur` | the field got text / lost focus | |
/// | `key` | ↑ ↓ ⏎ ⎋ in the field while the suggestions show | `key` |
/// | `submit` | a form with a password was submitted / the page is left / the form disappeared | `username`, `password` |
/// | `username` | a username-only step was submitted (two-step logins) | `username` |
/// | `offset` | (top frame) position of a sub-frame's field in the page | `x`, `y` |
///
/// Every message carries the frame's random `token`. The app answers through `dispatchScript` (evaluated in the main
/// frame): the top frame handles its own token, otherwise relays the payload with `postMessage(payload, targetOrigin)`
/// to the frame tree — the browser only delivers it to frames of exactly that origin, and frames only accept it from
/// the top window. No DOM is added to pages (the old in-page 🔑 button is gone; suggestions are a Dew popover).
public enum PasswordsPageScript {
  public static let messageName = "dew.passwords"
  public static let scriptName = "dew-passwords"

  public static var userScript: UserScript {
    UserScript(name: scriptName, source: source, injectionTime: .documentStart, allFrames: true)
  }

  /// JS evaluated in the main frame to deliver `payload` to the frame `targetOrigin` / `token`.
  public static func dispatchScript(_ payload: DispatchPayload) -> String {
    let json = (try? String(data: JSONEncoder().encode(payload), encoding: .utf8)) ?? "{}"
    return "window.__dewPasswords && window.__dewPasswords.dispatch(\(json));"
  }

  public struct DispatchPayload: Encodable, Equatable, Sendable {
    public enum Action: String, Encodable, Sendable { case fill, list }
    public var action: Action
    public var targetOrigin: String
    /// Fills only: the main-frame origin the app validated; the page's dispatcher refuses a fill when the top document
    /// has changed origin since (navigation during the Touch ID prompt).
    public var pageOrigin: String?
    public var token: String
    public var username: String?
    public var password: String?
    public var showing: Bool?
    public var highlighted: Bool?

    public static func fill(origin: String, pageOrigin: String, token: String, username: String, password: String) -> Self {
      Self(action: .fill, targetOrigin: origin, pageOrigin: pageOrigin, token: token, username: username, password: password)
    }

    public static func list(origin: String, token: String, showing: Bool, highlighted: Bool) -> Self {
      Self(action: .list, targetOrigin: origin, token: token, showing: showing, highlighted: highlighted)
    }
  }

  // swiftlint:disable line_length
  public static let source = #"""
(function () {
  'use strict';
  if (window.__dewPasswords) return;
  var bridge = window.dew;
  if (!bridge || typeof bridge.postMessage !== 'function') return;
  var NAME = 'dew.passwords';
  // The engine may also run this script in extensions' isolated worlds (same DOM, own globals). Only the page's main
  // world can be reached by fills, so other worlds stay silent; their extension bindings exist by the first event.
  var otherWorld = null;
  function inOtherWorld() {
    if (otherWorld === null) {
      try { otherWorld = !!(window.chrome && chrome.runtime && chrome.runtime.id); } catch (e) { otherWorld = false; }
    }
    return otherWorld;
  }
  var post = function (body) { if (inOtherWorld()) return; try { bridge.postMessage(NAME, JSON.stringify(body)); } catch (e) {} };
  var token = (function () {
    var bytes = new Uint8Array(12); crypto.getRandomValues(bytes);
    return Array.prototype.map.call(bytes, function (b) { return (b % 36).toString(36); }).join('');
  })();
  var isTop = window.top === window;
  var valueSetter = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
  var USER = 'input[autocomplete~="username" i],input[autocomplete~="email" i],input[name="username" i],input[name="email" i],input[name="login" i],input[name="user" i],input[id="username" i],input[id="email" i],input[id="login" i],input[type="email"]';
  var TEXT_TYPES = { '': 1, text: 1, email: 1, tel: 1 };
  var watchedUser = null, watchedPass = null, announced = false;
  var listShowing = false, highlighted = false, lastPosted = null;

  function visible(el) {
    return !!el && el.isConnected !== false && (el.offsetWidth > 0 || el.offsetHeight > 0 || el.getClientRects().length > 0);
  }
  function isPass(el) { return el && el.tagName === 'INPUT' && (el.type || '').toLowerCase() === 'password'; }
  function isText(el) { return el && el.tagName === 'INPUT' && TEXT_TYPES[(el.type || '').toLowerCase()] === 1; }
  function scope(el) { return el.form || el.getRootNode() || document; }
  function inputs(root) { return Array.prototype.slice.call(root.querySelectorAll('input')).filter(visible); }
  function userFor(pass) {
    var all = inputs(scope(pass)), i = all.indexOf(pass);
    if (i <= 0) return null;
    var before = all.slice(0, i).filter(isText);
    for (var j = before.length - 1; j >= 0; j--) { if (before[j].matches(USER)) return before[j]; }
    return before.length ? before[before.length - 1] : null;
  }
  function passFor(user) {
    var all = inputs(scope(user)), i = all.indexOf(user);
    for (var j = i + 1; j < all.length; j++) { if (isPass(all[j])) return all[j]; }
    return null;
  }
  function classify(el) {
    if (!el || el.tagName !== 'INPUT' || !visible(el) || el.disabled || el.readOnly) return null;
    if (isPass(el)) return { user: userFor(el), pass: el, field: 'password' };
    if (!isText(el)) return null;
    var pass = passFor(el);
    if (el.matches(USER) || pass) return { user: el, pass: pass, field: 'username' };
    return null;
  }
  function rectOf(el) {
    var r = el.getBoundingClientRect();
    return { x: r.left, y: r.top, width: r.width, height: r.height };
  }
  function announce() {
    if (announced) return;
    announced = true;
    post({ type: 'fields', token: token, hasPassword: !!watchedPass });
  }
  function postFocus(el) {
    post({ type: 'focus', token: token, field: isPass(el) ? 'password' : 'username', rect: rectOf(el), dpr: window.devicePixelRatio || 1,
           empty: el.value === '', typed: watchedUser && watchedUser !== el ? String(watchedUser.value || '').slice(0, 256) : '' });
    if (!isTop) { try { window.parent.postMessage({ __dewPwOffset: { token: token, x: 0, y: 0 } }, '*'); } catch (e) {} }
  }
  function watch(c) {
    [c.user, c.pass].forEach(function (el) {
      if (!el || el.__dewPwWatched) return;
      el.__dewPwWatched = true;
      el.addEventListener('input', function () {
        if (document.activeElement !== el) return;
        if (el.value === '') postFocus(el); else post({ type: 'hide', token: token });
      });
      el.addEventListener('focusout', function () { post({ type: 'blur', token: token }); });
      el.addEventListener('keydown', function (e) {
        // The user's own keys only: page script must not drive the list (a synthetic Enter would ask for a fill).
        if (!e.isTrusted) return;
        var key = { ArrowUp: 'up', ArrowDown: 'down', Enter: 'enter', Escape: 'escape' }[e.key];
        if (key && listShowing && (key !== 'enter' || highlighted)) {
          e.preventDefault(); e.stopPropagation();
          post({ type: 'key', token: token, key: key });
          return;
        }
        if (e.key === 'Enter' && isPass(el)) setTimeout(capture, 0);
      }, true);
    });
    if (c.user) watchedUser = c.user;
    if (c.pass) watchedPass = c.pass;
    announce();
  }
  function capture(form) {
    var pass = watchedPass, user = watchedUser;
    if (form && form.querySelectorAll) {
      var fields = Array.prototype.slice.call(form.querySelectorAll('input'));
      var p = fields.filter(function (i) { return isPass(i) && i.value; })[0];
      if (p) { pass = p; user = userFor(p) || user; }
      else if (!fields.some(isPass)) {
        // Username-only step of a two-step login.
        pass = null;
        user = fields.filter(function (i) { return isText(i) && visible(i) && i.value && i.matches(USER); })[0] ||
               fields.filter(function (i) { return isText(i) && visible(i) && i.value; })[0] || null;
      }
    }
    var password = pass ? String(pass.value || '') : '';
    var username = user ? String(user.value || '').trim() : '';
    if (password) {
      var key = username + '\u0001' + password;
      if (key === lastPosted) return;
      lastPosted = key;
      post({ type: 'submit', token: token, username: username.slice(0, 512), password: password.slice(0, 1024) });
    } else if (username && !(pass && document.contains(pass))) {
      var ukey = username + '\u0001';
      if (ukey === lastPosted) return;
      lastPosted = ukey;
      post({ type: 'username', token: token, username: username.slice(0, 512) });
    }
  }
  function fill(username, password) {
    var user = watchedUser, pass = watchedPass;
    if (!user && !pass) {
      var p = Array.prototype.slice.call(document.querySelectorAll('input')).filter(function (i) { return isPass(i) && visible(i); })[0];
      if (p) { pass = p; user = userFor(p); }
    }
    function set(el, value) {
      valueSetter.call(el, value);
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    }
    if (user && typeof username === 'string') set(user, username);
    if (pass && typeof password === 'string') { set(pass, password); pass.focus(); } else if (user) { user.focus(); }
    listShowing = false; highlighted = false;
  }
  function handle(p) {
    if (!p || p.token !== token) return;
    if (p.action === 'fill') fill(p.username, p.password);
    else if (p.action === 'list') { listShowing = !!p.showing; highlighted = !!p.highlighted; }
  }
  function relay(p) {
    var count = 0;
    (function walk(w, depth) {
      if (depth > 6) return;
      for (var i = 0; i < w.length && count < 64; i++) {
        var f = w[i];
        count++;
        try { f.postMessage({ __dewPwDispatch: p }, p.targetOrigin); } catch (e) {}
        try { walk(f, depth + 1); } catch (e) {}
      }
    })(window, 0);
  }

  document.addEventListener('focusin', function (e) {
    var c = classify(e.target);
    if (!c) return;
    watch(c);
    if (e.target.value === '') postFocus(e.target); else post({ type: 'hide', token: token });
  }, true);
  // A click on a login field shows the list too: the field may already be focused (list dismissed with ⎋), or the
  // page may not have focus yet so focus events come late / never.
  document.addEventListener('pointerdown', function (e) {
    var c = classify(e.target);
    if (!c) return;
    watch(c);
    var el = e.target;
    setTimeout(function () { if (el.value === '') postFocus(el); }, 0);
  }, true);
  document.addEventListener('submit', function (e) { capture(e.target); }, true);
  document.addEventListener('click', function (e) {
    var b = e.target && e.target.closest ? e.target.closest('button,input[type=submit],input[type=image],[role=button]') : null;
    if (!b) return;
    var form = b.form || b.closest('form');
    if ((form && form.querySelector('input[type=password]')) || (watchedPass && watchedPass.value)) setTimeout(function () { capture(form); }, 0);
  }, true);
  window.addEventListener('pagehide', function () { capture(); });
  var scrollTimer = null;
  function reposition() {
    if (!listShowing) return;
    post({ type: 'hide', token: token });
    clearTimeout(scrollTimer);
    scrollTimer = setTimeout(function () {
      var el = document.activeElement;
      if ((el === watchedUser || el === watchedPass) && el.value === '') postFocus(el);
    }, 300);
  }
  window.addEventListener('scroll', reposition, true);
  window.addEventListener('resize', reposition);
  window.addEventListener('message', function (e) {
    var d = e.data;
    if (!d || typeof d !== 'object') return;
    if (d.__dewPwDispatch && !isTop && e.source === window.top) {
      var q = d.__dewPwDispatch;
      if (q.action !== 'fill' || q.pageOrigin === e.origin) handle(q);
      return;
    }
    var o = d.__dewPwOffset;
    if (!o || typeof o.token !== 'string' || !/^[a-z0-9]{8,32}$/.test(o.token) || !isFinite(o.x) || !isFinite(o.y)) return;
    var frames = document.querySelectorAll('iframe,frame');
    for (var i = 0; i < frames.length; i++) {
      if (frames[i].contentWindow !== e.source) continue;
      var r = frames[i].getBoundingClientRect();
      var next = { token: o.token, x: o.x + r.left + frames[i].clientLeft, y: o.y + r.top + frames[i].clientTop };
      if (isTop) post({ type: 'offset', token: o.token, x: next.x, y: next.y });
      else { try { window.parent.postMessage({ __dewPwOffset: next }, '*'); } catch (err) {} }
      break;
    }
  });
  var observe = function () {
    try {
      new MutationObserver(function (mutations) {
        var gone = (watchedPass && !watchedPass.isConnected) || (watchedUser && !watchedUser.isConnected && !watchedPass);
        if (gone) { capture(); if (watchedPass && !watchedPass.isConnected) watchedPass = null; if (watchedUser && !watchedUser.isConnected) watchedUser = null; }
        if (!watchedPass) {
          var p = Array.prototype.slice.call(document.querySelectorAll('input[type=password]')).filter(visible)[0];
          if (p) watch({ user: userFor(p), pass: p });
        }
      }).observe(document.documentElement, { childList: true, subtree: true });
    } catch (e) {}
    var first = Array.prototype.slice.call(document.querySelectorAll('input[type=password]')).filter(visible)[0];
    if (first) watch({ user: userFor(first), pass: first });
  };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', observe, { once: true }); else observe();

  Object.defineProperty(window, '__dewPasswords', {
    value: Object.freeze({
      dispatch: function (p) {
        if (!isTop || !p || typeof p.targetOrigin !== 'string') return;
        if (p.action === 'fill' && p.pageOrigin !== location.origin) return;
        if (p.targetOrigin === location.origin && p.token === token) handle(p); else relay(p);
      }
    }),
    writable: false, enumerable: false, configurable: false
  });
})();
"""#
  // swiftlint:enable line_length
}

/// A validated message from the content script. Bodies come from page main worlds and are untrusted: unknown types,
/// malformed tokens, oversized strings and non-finite numbers are rejected.
public enum PasswordsPageMessage: Equatable, Sendable {
  public enum Field: String, Sendable { case username, password }
  public enum Key: String, Sendable { case up, down, enter, escape }

  case fields(token: String, hasPassword: Bool)
  case focus(token: String, field: Field, rect: CGRect, devicePixelRatio: Double, empty: Bool, typedUsername: String)
  case hide(token: String)
  case blur(token: String)
  case key(token: String, key: Key)
  case submit(token: String, username: String, password: String)
  case username(token: String, username: String)
  case offset(token: String, x: Double, y: Double)

  public var token: String {
    switch self {
    case .fields(let t, _), .focus(let t, _, _, _, _, _), .hide(let t), .blur(let t), .key(let t, _), .submit(let t, _, _),
         .username(let t, _), .offset(let t, _, _):
      return t
    }
  }

  static let maxBodyLength = 8192

  public static func decode(_ body: String) -> PasswordsPageMessage? {
    guard body.utf8.count <= maxBodyLength, let data = body.data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let type = object["type"] as? String, let token = object["token"] as? String, isToken(token) else { return nil }
    func string(_ key: String, max: Int) -> String? {
      guard let value = object[key] as? String, value.count <= max else { return nil }
      return value
    }
    func number(_ key: String, in range: ClosedRange<Double> = -100_000...100_000) -> Double? {
      guard let value = (object[key] as? NSNumber)?.doubleValue, value.isFinite, range.contains(value) else { return nil }
      return value
    }
    switch type {
    case "fields":
      return .fields(token: token, hasPassword: object["hasPassword"] as? Bool ?? false)
    case "focus":
      guard let field = (object["field"] as? String).flatMap(Field.init(rawValue:)),
            let rect = object["rect"] as? [String: Any],
            let x = (rect["x"] as? NSNumber)?.doubleValue, let y = (rect["y"] as? NSNumber)?.doubleValue,
            let width = (rect["width"] as? NSNumber)?.doubleValue, let height = (rect["height"] as? NSNumber)?.doubleValue,
            [x, y, width, height].allSatisfy({ $0.isFinite && abs($0) <= 100_000 }), width >= 0, height >= 0,
            let dpr = number("dpr", in: 0.25...16) else { return nil }
      return .focus(token: token, field: field, rect: CGRect(x: x, y: y, width: width, height: height), devicePixelRatio: dpr,
                    empty: object["empty"] as? Bool ?? true, typedUsername: string("typed", max: 256) ?? "")
    case "hide":
      return .hide(token: token)
    case "blur":
      return .blur(token: token)
    case "key":
      guard let key = (object["key"] as? String).flatMap(Key.init(rawValue:)) else { return nil }
      return .key(token: token, key: key)
    case "submit":
      guard let username = string("username", max: 512), let password = string("password", max: 1024), !password.isEmpty else { return nil }
      return .submit(token: token, username: username, password: password)
    case "username":
      guard let username = string("username", max: 512), !username.isEmpty else { return nil }
      return .username(token: token, username: username)
    case "offset":
      guard let x = number("x"), let y = number("y") else { return nil }
      return .offset(token: token, x: x, y: y)
    default:
      return nil
    }
  }

  static func isToken(_ value: String) -> Bool {
    (8...32).contains(value.count) && value.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
  }
}
