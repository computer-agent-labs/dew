import CoreGraphics
import Foundation

/// The login-form content script and its message
/// protocol. Injected at document start in every frame; posts `window.dew.postMessage("dew.passwords", json)`:
///
/// | type | when | fields |
/// |---|---|---|
/// | `fields` | a login field was found (title-bar key button) | `hasPassword` |
/// | `focus` | a username or current-password field is focused / emptied / the page scrolled | `field`, `rect` (CSS px, frame viewport), `dpr`, `empty`, `typed` |
/// | `hide` / `blur` | the field got text / lost focus | |
/// | `key` | ↑ ↓ ⏎ ⎋ in the field while the suggestions show | `key` |
/// | `submit` | a form with a password was submitted / the page is left / the form disappeared (a sign-up or change-password form's new password) | `username`, `password` |
/// | `username` | a username-only step was submitted (two-step logins) | `username` |
/// | `offset` | (top frame) position of a sub-frame's field in the page | `x`, `y` |
///
/// Every message carries the frame's random `token`. The app answers through `dispatchScript` (evaluated in the main
/// frame): the top frame handles its own token, otherwise relays the payload with `postMessage(payload, targetOrigin)`
/// to the frame tree — the browser only delivers it to frames of exactly that origin, and frames only accept it from
/// the top window. No DOM is added to pages (the old in-page 🔑 button is gone; suggestions are a Dew popover).
///
/// Which field is the username and which password is current, new or a confirmation comes from the shared
/// `FieldDetector` (this script's prelude): suggestions show on a username (also alone, on a two-step login's first
/// step) and a current password, never on a new or confirm password, a name, a newsletter box or a card's security code.
public enum PasswordsPageScript {
  public static let messageName = "dew.passwords"
  public static let scriptName = "dew-passwords"

  public static var userScript: UserScript { userScript(fieldsClick: FieldsClick.current) }

  /// The script as `DEW_FIELDS_CLICK` (`FieldsClick`) builds it; `always` is `loginSource` itself.
  public static func userScript(fieldsClick: FieldsClick) -> UserScript {
    UserScript(name: scriptName, source: FieldsClick.loginSource(fieldsClick, loginSource), injectionTime: .documentStart, allFrames: true,
               prelude: FieldDetector.prelude)
  }

  /// The shared field detector, then the login script that uses it, as one script (`userScript` carries the detector
  /// as its prelude instead, which a frame running the address / card script too evaluates once for both).
  public static let source: String = userScript.fullSource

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
    /// Dew Agent's sign-in (`PasswordsController.agentFill`): the form is sent after the fill, and a first step with only a
    /// username (no field reported yet: `token` "", the top frame only) is found and filled too.
    public var agent: Bool?

    public static func fill(origin: String, pageOrigin: String, token: String, username: String, password: String) -> Self {
      Self(action: .fill, targetOrigin: origin, pageOrigin: pageOrigin, token: token, username: username, password: password)
    }

    public static func agentFill(origin: String, pageOrigin: String, token: String, username: String, password: String) -> Self {
      Self(action: .fill, targetOrigin: origin, pageOrigin: pageOrigin, token: token, username: username, password: password, agent: true)
    }

    public static func list(origin: String, token: String, showing: Bool, highlighted: Bool) -> Self {
      Self(action: .list, targetOrigin: origin, token: token, showing: showing, highlighted: highlighted)
    }
  }

  // swiftlint:disable line_length
  static let loginSource = #"""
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
  // What each field is for comes from the shared detector (FieldDetector, run before this script as its prelude).
  var fields = window.__dewFields;
  if (!fields) return;
  // Only for the username-only step's fallback (a submitted form with no field the detector calls a username).
  var USER = 'input[autocomplete~="username" i],input[autocomplete~="email" i],input[name="username" i],input[name="email" i],input[name="login" i],input[name="user" i],input[id="username" i],input[id="email" i],input[id="login" i],input[type="email"]';
  var TEXT_TYPES = { '': 1, text: 1, email: 1, tel: 1 };
  var SKIP_TYPES = { hidden: 1, submit: 1, button: 1, image: 1, reset: 1, checkbox: 1, radio: 1, file: 1, range: 1, color: 1,
                     date: 1, 'datetime-local': 1, time: 1, week: 1 };
  // Non-text inputs that never flip into a password box (keep `hidden` watched for K1 hidden -> password transitions).
  var TYPE_WATCH_SKIP = { checkbox: 1, radio: 1, button: 1, submit: 1, reset: 1, image: 1, file: 1, range: 1, color: 1 };
  var watchedUser = null, watchedPass = null, watchedNew = null, announced = false;
  var listShowing = false, highlighted = false, lastPosted = null;
  // Patch 0026's native path (FieldDetector): the engine wakes the shared watch, which then observes the page only while
  // this script is eager. `watchHandle` is the watch's { wake() }.
  var NATIVE = fields.native === true, watchHandle = null;
  var TypeObserver = window.MutationObserver, uncall = Function.prototype.bind.bind(Function.prototype.call);
  var observeType = TypeObserver && uncall(TypeObserver.prototype.observe);
  var disconnectType = TypeObserver && uncall(TypeObserver.prototype.disconnect);
  var attrOf = Element.prototype.getAttribute && uncall(Element.prototype.getAttribute);
  // K1's record of which boxes it observes, this script's own (a box moved in from another frame keeps no mark from it).
  var TypeSeen = window.WeakMap, typeSeen = TypeSeen && new TypeSeen();
  var seenRound = TypeSeen && uncall(TypeSeen.prototype.get), markSeen = TypeSeen && uncall(TypeSeen.prototype.set);

  function visible(el) {
    return !!el && el.isConnected !== false && (el.offsetWidth > 0 || el.offsetHeight > 0 || el.getClientRects().length > 0);
  }
  function isPass(el) { return el && el.tagName === 'INPUT' && (el.type || '').toLowerCase() === 'password'; }
  function isText(el) { return el && el.tagName === 'INPUT' && TEXT_TYPES[(el.type || '').toLowerCase()] === 1; }
  function ofType(list, type, needValue) {
    var hidden = null;
    for (var i = 0; i < list.length; i++) {
      var el = list[i].element;
      if (list[i].type !== type || (needValue && !el.value)) continue;
      if (visible(el)) return el;
      hidden = hidden || el;
    }
    return type === 'username' ? hidden : null;
  }
  function typeOf(el) { var info = fields.field(el); return info ? info.type : null; }
  // A field's login role: suggestions show on usernames and current passwords, but not on a sign-up form's username
  // (a new password and no current one); new / confirm passwords are only watched, so their value is saved when the
  // form is sent.
  function classify(el) {
    if (!el || el.tagName !== 'INPUT' || el.disabled || el.readOnly) return null;
    if (SKIP_TYPES[String((attrOf ? attrOf(el, 'type') : el.getAttribute('type')) || '').toLowerCase()] === 1) return null;
    if (!visible(el)) return null;
    var list = fields.formFields(el), type = null;
    for (var i = 0; i < list.length; i++) if (list[i].element === el) type = list[i].type;
    var user = ofType(list, 'username');
    if (user && !visible(user)) user = null;
    if (type === 'current-password') return { user: user, pass: el, field: 'password', list: true };
    if (type === 'username') {
      var current = ofType(list, 'current-password'), fresh = ofType(list, 'new-password');
      return { user: el, pass: current, fresh: fresh, field: 'username', list: !(fresh && !current) };
    }
    if (type === 'new-password' || type === 'confirm-password') {
      return { user: user, pass: null, fresh: type === 'new-password' ? el : ofType(list, 'new-password'), field: 'password', list: false };
    }
    return null;
  }
  function rectOf(el) {
    var r = el.getBoundingClientRect();
    return { x: r.left, y: r.top, width: r.width, height: r.height };
  }
  function announce() {
    if (announced) return;
    announced = true;
    post({ type: 'fields', token: token, hasPassword: !!(watchedPass || watchedNew) });
  }
  function postFocus(el) {
    post({ type: 'focus', token: token, field: isPass(el) ? 'password' : 'username', rect: rectOf(el), dpr: window.devicePixelRatio || 1,
           empty: el.value === '', typed: watchedUser && watchedUser !== el ? String(watchedUser.value || '').slice(0, 256) : '' });
    if (!isTop) { try { window.parent.postMessage({ __dewPwOffset: { token: token, x: 0, y: 0 } }, '*'); } catch (e) {} }
  }
  function watch(c) {
    [c.user, c.pass, c.fresh].forEach(function (el) {
      if (!el || el.__dewPwWatched) return;
      el.__dewPwWatched = true;
      el.addEventListener('input', function () {
        if (document.activeElement !== el) return;
        if (el === watchedNew) return;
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
    if (c.fresh) watchedNew = c.fresh;
    announce();
    if (NATIVE) { settleTypeWatch(); if (watchHandle) watchHandle.wake(); }
  }
  function capture(form) {
    var pass = watchedNew && watchedNew.value ? watchedNew : watchedPass, user = watchedUser;
    if (form && form.querySelectorAll) {
      var inputs = Array.prototype.slice.call(form.querySelectorAll('input'));
      var list = inputs.length ? fields.formFields(inputs[0]) : [];
      // A sign-up or change-password form saves its new password; a login its current one.
      var p = ofType(list, 'new-password', true) || ofType(list, 'current-password', true);
      if (!p) p = inputs.filter(function (i) { return isPass(i) && i.value && !typeOf(i); })[0] || null; // unknown password box
      if (p) { pass = p; user = ofType(list, 'username') || user; }
      else if (!inputs.some(isPass)) {
        // Username-only step of a two-step login.
        pass = null;
        var named = ofType(list, 'username', true) || (watchedUser && watchedUser.value && form.contains(watchedUser) ? watchedUser : null);
        user = named ||
               inputs.filter(function (i) { return isText(i) && visible(i) && i.value && i.matches(USER); })[0] ||
               inputs.filter(function (i) { return isText(i) && visible(i) && i.value && !typeOf(i); })[0] || null;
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
  function fill(username, password, agent) {
    var user = watchedUser, pass = watchedPass;
    if (!user && !pass) {
      var c = null, all = Array.prototype.slice.call(document.querySelectorAll('input'));
      for (var i = 0; i < all.length && !c; i++) { var k = isPass(all[i]) && classify(all[i]); if (k && k.list) c = k; }
      // Dew Agent's sign-in on a first step with only a username (an email, then Next): nothing is watched until a field is
      // focused, so the step is looked for here. Never a sign-up form's username (a new password and no current one).
      for (var j = 0; agent && j < all.length && !c; j++) { var u = isText(all[j]) && classify(all[j]); if (u && u.field === 'username' && u.list) c = u; }
      if (c) { pass = c.pass; user = c.user; }
    }
    if (user && !pass) {
      // No current password next to the username: the form's only password box, as Dew's old script filled (a login
      // the detector read as a sign-up still fills). Never a card's security code, and for Dew Agent never a new password.
      var boxes = Array.prototype.slice.call((user.form || document).querySelectorAll('input[type=password]')).filter(function (b) {
        var info = fields.field(b), type = typeOf(b);
        return visible(b) && !(info && info.group === 'card') && (user.form || !b.form) &&
          !(agent && (type === 'new-password' || type === 'confirm-password'));
      });
      if (boxes.length === 1) pass = boxes[0];
    }
    // Dew Agent fills only a form that does nothing but sign in.
    if (agent && (user || pass) && !loginOnly(user, pass)) return { user: false, pass: false, submitted: false, notLogin: true };
    function set(el, value) {
      valueSetter.call(el, value);
      el.dispatchEvent(new Event('input', { bubbles: true }));
      el.dispatchEvent(new Event('change', { bubbles: true }));
    }
    var filledUser = !!(user && typeof username === 'string'), filledPass = !!(pass && typeof password === 'string');
    if (filledUser) set(user, username);
    if (filledPass) { set(pass, password); pass.focus(); } else if (user) { user.focus(); }
    listShowing = false; highlighted = false;
    var sent = agent && (filledUser || filledPass) ? send(pass || user) : { sent: false, button: null };
    return { user: filledUser, pass: filledPass, submitted: sent.sent, button: sent.button };
  }
  // A sign-in form for Dew Agent: no field but the username and password a person would fill (a remember-me box, hidden
  // ones). Any other field with a part in what the form does (a new email, a new or confirm password, a name) makes it
  // something else, which is the person's to send. A form-less sign-in is never sent (`send`).
  function loginOnly(user, pass) {
    // A field named for a new value ("New email", "confirm_password") sets something, whatever the detector took it for.
    if ((user && setsNew(user)) || (pass && setsNew(pass))) return false;
    var el = pass || user, form = el.form || (el.closest && el.closest('form'));
    if (!form) return true;
    var inputs = form.querySelectorAll('input,select,textarea');
    for (var i = 0; i < inputs.length; i++) {
      var x = inputs[i], kind = (x.type || '').toLowerCase();
      if (x === user || x === pass || x.disabled || BOXES[kind] === 1) continue;
      // Fields a person doesn't see (a password step keeps its username in one) don't change what the form visibly
      // does, unless one is named for a new value ("new_email") and would set it.
      if (kind === 'hidden' || !visible(x)) { if (setsNew(x)) return false; continue; }
      return false;
    }
    return true;
  }
  var BOXES = { checkbox: 1, radio: 1, submit: 1, button: 1, image: 1, reset: 1 };
  var NEW_VALUE = /(^|[^a-z])(new|confirm|change|update|repeat|retype)([^a-z]|$)/i;
  function setsNew(el) {
    var label = el.labels && el.labels.length ? el.labels[0].textContent : '';
    return NEW_VALUE.test([el.name, el.id, el.getAttribute('placeholder'), el.getAttribute('aria-label'), el.getAttribute('autocomplete'), label].join(' '));
  }
  // What a button reads as, as a person sees it.
  function nameOf(b) {
    var name = b.getAttribute('aria-label') || (b.tagName === 'INPUT' ? (b.value || b.getAttribute('alt')) : b.textContent) || '';
    return String(name).replace(/\s+/g, ' ').trim().slice(0, 80);
  }
  // A button that only signs in or moves to the next step: Dew presses it for Dew Agent. Any other ("Delete my account",
  // "Update email", "Create account") is left to Dew Agent's own click, which Dew's checks see first.
  // "Sign in to delete your account" is a sign-in that does more.
  var NOT_ONLY_SIGN_IN = /\b(delete|close|remove|deactivate|cancel|pay|buy|purchase|order|transfer|send|change|update|reset|disable|turn off|unsubscribe|confirm)\b/i;
  var SIGN_IN_BUTTON = /^(?:(?:sign|log)\s?(?:in|on)(?: (?:to|with) [^,.;:!?]{1,30})?|login|continue(?: with (?:email|password))?|next|submit|verify|go|ok|enter|→|›)$/i;
  // Dew Agent's sign-in sends the form it filled, as its own submit button would (a click, so a page listening for the
  // button's click hears it too), a moment after the fill so the page's own handlers have taken the values in. Not
  // sent: no form, no enabled submit button, or one that does more than sign in (`button` says which).
  function send(el) {
    var form = el && (el.form || (el.closest && el.closest('form')));
    if (!form) return { sent: false, button: null };
    var buttons = form.querySelectorAll('button,input[type=submit],input[type=image]'), button = null;
    for (var i = 0; i < buttons.length && !button; i++) {
      var b = buttons[i], kind = (b.getAttribute('type') || (b.tagName === 'BUTTON' ? 'submit' : '')).toLowerCase();
      if ((kind === 'submit' || kind === 'image') && !b.disabled && visible(b)) button = b;
    }
    if (!button) return { sent: false, button: null };
    var name = nameOf(button);
    if (!SIGN_IN_BUTTON.test(name) || NOT_ONLY_SIGN_IN.test(name)) return { sent: false, button: name };
    setTimeout(function () { try { button.click(); } catch (e) {} }, 120);
    return { sent: true, button: name };
  }
  function handle(p, topAgent) {
    if (!p || (p.token !== token && !topAgent)) return;
    if (p.action === 'fill') return fill(p.username, p.password, p.agent === true);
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
    if (!c.list) { if (listShowing) post({ type: 'hide', token: token }); return; }
    if (e.target.value === '') postFocus(e.target); else post({ type: 'hide', token: token });
  }, true);
  // A click on a login field shows the list too: the field may already be focused (list dismissed with ⎋), or the
  // page may not have focus yet so focus events come late / never.
  document.addEventListener('pointerdown', function (e) {
    var c = classify(e.target);
    if (!c) return;
    watch(c);
    if (!c.list) return;
    var el = e.target;
    setTimeout(function () { if (el.value === '') postFocus(el); }, 0);
  }, true);
  document.addEventListener('submit', function (e) { capture(e.target); }, true);
  document.addEventListener('click', function (e) {
    var b = e.target && e.target.closest ? e.target.closest('button,input[type=submit],input[type=image],[role=button]') : null;
    if (!b) return;
    var form = b.form || b.closest('form');
    // A username-only step is sent by a button in the username's own form (or, form-less, outside any form): another
    // form's button (a search) must not record its text as the username.
    var userStep = watchedUser && watchedUser.value && !watchedPass && !watchedNew &&
      (form ? form.contains(watchedUser) : !(watchedUser.form || watchedUser.closest('form')));
    if ((form && form.querySelector('input[type=password]')) || (watchedPass && watchedPass.value) || (watchedNew && watchedNew.value) ||
        userStep) setTimeout(function () { capture(form); }, 0);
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
  // A password box that isn't a login's (a card's security code) is looked at again at most every 2 s, so a page that
  // keeps changing its DOM doesn't re-run the detector on every mutation.
  var notLogin = new WeakMap();
  function firstLoginPassword() {
    var all = Array.prototype.slice.call(document.querySelectorAll('input[type=password]')).filter(visible), now = Date.now();
    for (var i = 0; i < all.length; i++) {
      if (notLogin.has(all[i]) && now - notLogin.get(all[i]) < 2000) continue;
      var c = classify(all[i]);
      if (c) return c;
      notLogin.set(all[i], now);
    }
    return null;
  }
  // The page's changes come from the detector's shared watch (one for this script and the address / card one).
  // Without the native path (design B), this script is always eager: the watch hands it every change at once, with no
  // rest, as its own observer did. A sign-in drawn late lights the key button as soon as it appears, even for a moment,
  // and a form taken away counts as sent straight away, whether the person or the page filled it in. On the native path
  // it is eager only as `nativeEager` says, with K1 and K2 below; the engine's wakes find the rest, except the two
  // accepted misses in docs/engine-cef-patches/pending/0026-COVERAGE.md (a sign-in the page fills and takes away
  // before the wake runs).
  function changed(records) {
    var gone = (watchedPass && !watchedPass.isConnected) || (watchedNew && !watchedNew.isConnected) ||
               (watchedUser && !watchedUser.isConnected && !watchedPass && !watchedNew);
    if (gone) {
      capture();
      if (watchedPass && !watchedPass.isConnected) watchedPass = null;
      if (watchedNew && !watchedNew.isConnected) watchedNew = null;
      if (watchedUser && !watchedUser.isConnected) watchedUser = null;
    }
    if (!watchedPass && !watchedNew && document.querySelector('input[type=password]')) {
      var c = firstLoginPassword();
      if (c) watch(c);
    }
    if (NATIVE) settleTypeWatch(mayHaveNewInputs(records));
  }
  // Records with nothing added can't hold a new input box (the K1 watch's boxes are only looked up again otherwise).
  function mayHaveNewInputs(records) {
    if (!records || typeof records.length !== 'number' || typeof records === 'string') return true;
    for (var i = 0; i < records.length; i++) if (records[i] && records[i].addedNodes && records[i].addedNodes.length) return true;
    return false;
  }
  // Native path. Eager while a field is watched (a form taken away after typing is saved at once) or while the frame
  // has a password box this script doesn't watch: a sign-in hidden now and shown later by style or class, or a box not
  // a login's yet, which Blink's signal never reports, is found at the page's next change. A page with no password box
  // never has the page-wide observer.
  function nativeEager() {
    return !!(watchedPass || watchedNew || watchedUser) || !!document.querySelector('input[type=password]');
  }
  // K1: a box that becomes a password box (no box added, so no signal), while no password is watched: looked at when
  // its type changes, not at the next change as before.
  // Each <input> is observed on its own, not the page with `subtree`: a subtree registration of any kind, even one
  // filtered to `type`, makes Blink put a transient registration on every node removed anywhere in the document
  // (MutationObserverRegistration::ObservedSubtreeNodeWillDetach), which costs a page that churns its DOM as much as the
  // page-wide childList observer the native path takes away. An input added
  // later comes with the engine's wake (or the eager observer's records), whose tick looks the inputs up again here.
  var typeObserver = null, typeObserving = false, typeRound = 0, TYPE_OPTIONS = { attributes: true, attributeFilter: ['type'] };
  // Use a static snapshot query instead of a live HTMLCollection (`getElementsByTagName('input')`), which forces Blink
  // to invalidate its LiveNodeList cache on every DOM insertion/removal in the document.
  var queryInputs = document.querySelectorAll && uncall(document.querySelectorAll);
  function settleTypeWatch(lookAgain) {
    var want = !watchedPass && !watchedNew && document.readyState !== 'loading';
    if (!TypeObserver || !queryInputs || !typeSeen) return;
    if (want === typeObserving && (!want || lookAgain === false)) return;
    try {
      if (!typeObserver) typeObserver = new TypeObserver(function () { changed(); if (watchHandle) watchHandle.wake(); });
      if (!want) { disconnectType(typeObserver); typeObserving = false; typeRound++; return; }
      var inputs = queryInputs(document, 'input');
      for (var i = 0; i < inputs.length; i++) {
        var el = inputs[i];
        if (seenRound(typeSeen, el) === typeRound) continue;
        markSeen(typeSeen, el, typeRound);
        if (TYPE_WATCH_SKIP[String((attrOf ? attrOf(el, 'type') : el.getAttribute('type')) || '').toLowerCase()] === 1) continue;
        observeType(typeObserver, el, TYPE_OPTIONS);
      }
      typeObserving = true;
    } catch (e) {}
  }
  if (typeof fields.watch === 'function') {
    watchHandle = fields.watch({ tick: changed, eager: NATIVE ? nativeEager : function () { return true; } });
  }
  var scanFirst = function () { var first = firstLoginPassword(); if (first) watch(first); if (NATIVE) settleTypeWatch(); };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', scanFirst, { once: true });
  else if (window.__dewFieldsLateReason === 'focusin' || window.__dewFieldsLateReason === 'pointerdown') setTimeout(scanFirst, 0);
  else scanFirst();

  Object.defineProperty(window, '__dewPasswords', {
    value: Object.freeze({
      dispatch: function (p) {
        if (!isTop || !p || typeof p.targetOrigin !== 'string') return;
        if (p.action === 'fill' && p.pageOrigin !== location.origin) return;
        // Dew Agent's sign-in on a page that reported no field yet: the top frame's own form ("" names no frame's token).
        var topAgent = p.action === 'fill' && p.agent === true && p.token === '' && p.targetOrigin === location.origin;
        if (p.targetOrigin === location.origin && (p.token === token || topAgent)) return handle(p, topAgent) || null;
        if (p.token === '') return null;
        relay(p);
        return 'relayed';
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
