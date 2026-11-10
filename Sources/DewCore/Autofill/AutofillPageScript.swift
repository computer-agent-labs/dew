import CoreGraphics
import Foundation

/// The address-form content script, a sibling of the login-form one (`PasswordsPageScript`) on the same bridge, built
/// the same way: injected at document start in every frame, no DOM added, every message carries the frame's random
/// `token`, and the app answers through `dispatchScript` (evaluated in the main frame), which the top frame handles for
/// its own token or relays with `postMessage(payload, exactOrigin)` to the frame tree. Posts
/// `window.dew.postMessage("dew.autofill", json)`:
///
/// | type | when | fields |
/// |---|---|---|
/// | `focus` | an address or contact field of an address form is focused / emptied / the page scrolled | `kind`, `field`, `rect` (CSS px, frame viewport), `dpr`, `empty` |
/// | `hide` / `blur` | the field got text / lost focus | |
/// | `key` | ↑ ↓ ⏎ ⎋ in the field while the suggestions show | `key` |
/// | `submit` | a form with an address was submitted (submit, or a click on its button) | `kind`, `address` |
/// | `offset` | (top frame) position of a sub-frame's field in the page | `x`, `y` |
///
/// What each field is comes from the shared detector (`FieldDetector`, Chromium's public autofill patterns;
/// 2026-11-09), prepended to this script: this script has no field rules of its own. It is the one place that turns the
/// detector's answer into an address form (`analyze`): two or more kinds of address / contact field in the focused
/// field's form, and no login field (a sign-up form is the password manager's). Fills go to the focused field's section
/// only (shipping or billing), and set only empty fields (and the focused one).
public enum AutofillPageScript {
  public static let messageName = "dew.autofill"
  public static let scriptName = "dew-autofill"

  public static var userScript: UserScript {
    UserScript(name: scriptName, source: source, injectionTime: .documentStart, allFrames: true)
  }

  /// JS evaluated in the main frame to deliver `payload` to the frame `targetOrigin` / `token`.
  public static func dispatchScript(_ payload: DispatchPayload) -> String {
    let json = (try? String(data: JSONEncoder().encode(payload), encoding: .utf8)) ?? "{}"
    return "window.__dewAutofill && window.__dewAutofill.dispatch(\(json));"
  }

  public struct DispatchPayload: Encodable, Equatable, Sendable {
    public enum Action: String, Encodable, Sendable { case fill, list }
    public var action: Action
    public var targetOrigin: String
    /// Fills only: the main-frame origin the app validated; refused when the top document has changed origin since.
    public var pageOrigin: String?
    public var token: String
    public var kind: AutofillKind?
    /// Fills only: per field type, the values to try (`AutofillValues`).
    public var values: [String: [String]]?
    public var showing: Bool?
    public var highlighted: Bool?

    public static func fill(origin: String, pageOrigin: String, token: String, kind: AutofillKind, values: [String: [String]]) -> Self {
      Self(action: .fill, targetOrigin: origin, pageOrigin: pageOrigin, token: token, kind: kind, values: values)
    }

    public static func list(origin: String, token: String, showing: Bool, highlighted: Bool) -> Self {
      Self(action: .list, targetOrigin: origin, token: token, showing: showing, highlighted: highlighted)
    }
  }

  /// The kind of entry a detected field takes (address and contact fields both take addresses).
  public static func kind(of type: FieldType) -> AutofillKind? {
    switch type.group {
    case .contact, .address: return .address
    default: return nil
    }
  }

  /// The shared detector, then this script.
  public static let source = FieldDetector.source + ";\n" + script

  // swiftlint:disable line_length
  static let script = #"""
(function () {
  'use strict';
  if (window.__dewAutofill) return;
  var bridge = window.dew, D = window.__dewFields;
  if (!bridge || typeof bridge.postMessage !== 'function' || !D || D.version !== 1) return;
  var NAME = 'dew.autofill';
  // As in the login script: extensions' isolated worlds stay silent (fills only reach the page's main world).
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
  var setInput = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
  var setTextarea = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set;
  var setSelectIndex = Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, 'selectedIndex').set;
  var slice = Array.prototype.slice;
  // Which kind of saved entry a detector group takes.
  var KIND_OF_GROUP = { contact: 'address', address: 'address' };
  var current = null, listShowing = false, highlighted = false, lastPosted = null;

  function visible(el) {
    return !!el && el.isConnected !== false && (el.offsetWidth > 0 || el.offsetHeight > 0 || el.getClientRects().length > 0);
  }
  function usable(el) { return !!el && !el.disabled && !el.readOnly && visible(el); }

  // --- The one place the detector's answer becomes a form to fill ----------------------------------------------------
  // The detector's fields of `el`'s form, by section: { sections: {name: {type: [elements]}}, address: bool }.
  // Sections stay apart only when they are two addresses (a type in more than one of them): a form whose name says
  // "shipping" and whose street doesn't is one address.
  function analyze(el) {
    var list = D.formFields(el), kinds = {}, login = false, fields = [];
    list.forEach(function (f) {
      if (f.group === 'login') { login = true; return; }
      if (!KIND_OF_GROUP[f.group] || !usable(f.element)) return;
      fields.push(f);
      (kinds[f.type] = kinds[f.type] || {})[f.section || ''] = 1;
    });
    var split = Object.keys(kinds).some(function (t) { return Object.keys(kinds[t]).length > 1; });
    var sections = {}, sectionOf = function (f) { return split ? (f.section || '') : ''; };
    fields.forEach(function (f) {
      var s = sections[sectionOf(f)] = sections[sectionOf(f)] || {};
      (s[f.type] = s[f.type] || []).push(f.element);
    });
    var sectionByElement = new Map(fields.map(function (f) { return [f.element, sectionOf(f)]; }));
    return { sections: sections, sectionOf: function (e) { return sectionByElement.has(e) ? sectionByElement.get(e) : null; },
             address: !login && Object.keys(kinds).length >= 2 };
  }
  function classify(el) {
    if (!el || el.tagName === 'SELECT' || !usable(el)) return null;
    var f = D.field(el);
    if (!f || KIND_OF_GROUP[f.group] !== 'address') return null;
    var info = analyze(el);
    return info.address ? { el: el, type: f.type, kind: 'address' } : null;
  }

  function isEmpty(el) {
    if (el.tagName === 'SELECT') return el.selectedIndex <= 0 || el.value === '';
    return el.value === '';
  }
  function rectOf(el) {
    var r = el.getBoundingClientRect();
    return { x: r.left, y: r.top, width: r.width, height: r.height };
  }
  function postFocus(c) {
    post({ type: 'focus', token: token, kind: c.kind, field: c.type, rect: rectOf(c.el), dpr: window.devicePixelRatio || 1, empty: isEmpty(c.el) });
    if (!isTop) { try { window.parent.postMessage({ __dewAfOffset: { token: token, x: 0, y: 0 } }, '*'); } catch (e) {} }
  }
  function watch(el) {
    if (el.__dewAfWatched) return;
    el.__dewAfWatched = true;
    el.addEventListener('input', function () {
      if (document.activeElement !== el || !current || current.el !== el) return;
      if (el.value === '') postFocus(current); else post({ type: 'hide', token: token });
    });
    el.addEventListener('focusout', function () { post({ type: 'blur', token: token }); });
    el.addEventListener('keydown', function (e) {
      // The user's own keys only: page script must not drive the list (a synthetic Enter would ask for a fill).
      if (!e.isTrusted) return;
      var key = { ArrowUp: 'up', ArrowDown: 'down', Enter: 'enter', Escape: 'escape' }[e.key];
      if (key && listShowing && (key !== 'enter' || highlighted)) {
        e.preventDefault(); e.stopPropagation();
        post({ type: 'key', token: token, key: key });
      }
    }, true);
  }
  function onFocus(el, later) {
    if (!el || el.nodeType !== 1 || !/^(INPUT|TEXTAREA)$/.test(el.tagName)) return;
    var c = classify(el);
    if (!c) return;
    watch(el);
    current = c;
    if (later) { setTimeout(function () { if (isEmpty(el)) postFocus(c); }, 0); return; }
    if (isEmpty(el)) postFocus(c); else post({ type: 'hide', token: token });
  }

  // --- Submits: what was typed, as an address ------------------------------------------------------------------------
  function text(el) {
    if (!el) return '';
    if (el.tagName === 'SELECT') {
      // A placeholder option ("Select…", no value) is no answer.
      var o = el.options[el.selectedIndex];
      if (!o || !o.value) return '';
      return String(o.text || o.value).trim();
    }
    return String(el.value || '').trim();
  }
  function first(byType, type) {
    var list = byType[type] || [];
    for (var i = 0; i < list.length; i++) { var v = text(list[i]); if (v) return v.slice(0, 256); }
    return '';
  }
  function join(parts, sep) { return parts.filter(Boolean).join(sep); }
  function collectAddress(t) {
    var name = first(t, 'name') || join([first(t, 'given-name'), first(t, 'additional-name'), first(t, 'family-name')], ' ');
    var line1 = first(t, 'address-line1') || join([first(t, 'house-number'), first(t, 'street-name')], ' ');
    var street = first(t, 'street-address') || join([line1, first(t, 'address-line2'), first(t, 'apartment'), first(t, 'address-line3')], '\n');
    var phone = first(t, 'tel') || join([first(t, 'tel-country-code'), first(t, 'tel-national') ||
      join([first(t, 'tel-area-code'), first(t, 'tel-local') || join([first(t, 'tel-local-prefix'), first(t, 'tel-local-suffix')], '')], ' ')], ' ');
    var a = { name: name.slice(0, 256), company: first(t, 'organization'), street: street.slice(0, 512), city: first(t, 'address-level2'),
              region: first(t, 'address-level1'), postcode: first(t, 'postal-code'), country: first(t, 'country'),
              phone: phone.slice(0, 64), email: first(t, 'email') };
    return Object.keys(a).some(function (k) { return a[k]; }) ? a : null;
  }
  function capture(el) {
    if (!el || !el.querySelectorAll && el.nodeType !== 1) return;
    // A field of the form: the detector groups by form.
    var probe = el.tagName === 'FORM' ? el.querySelector('input,select,textarea') : el;
    if (!probe) return;
    var info = analyze(probe);
    if (!info.address) return;
    // The focused field's section first, then the rest in order: the first with something in it.
    var names = Object.keys(info.sections), mine = current && info.sectionOf(current.el);
    if (mine !== null && mine !== undefined && names.indexOf(mine) > 0) { names.splice(names.indexOf(mine), 1); names.unshift(mine); }
    for (var i = 0; i < names.length; i++) {
      var a = collectAddress(info.sections[names[i]]);
      if (!a) continue;
      var key = JSON.stringify(a);
      if (key === lastPosted) return;
      lastPosted = key;
      post({ type: 'submit', token: token, kind: 'address', address: a });
      return;
    }
  }

  // --- Fills ---------------------------------------------------------------------------------------------------------
  function norm(s) { return String(s || '').toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[^a-z0-9]/g, ''); }
  function setSelect(el, candidates) {
    var wanted = candidates.map(norm).filter(Boolean), options = slice.call(el.options), i, j;
    var pick = -1;
    for (j = 0; j < wanted.length && pick < 0; j++) {
      for (i = 0; i < options.length; i++) { if (norm(options[i].value) === wanted[j] || norm(options[i].text) === wanted[j]) { pick = i; break; } }
    }
    for (j = 0; j < wanted.length && pick < 0; j++) {
      if (wanted[j].length < 4) continue;
      for (i = 0; i < options.length; i++) { if (norm(options[i].text).indexOf(wanted[j]) === 0) { pick = i; break; } }
    }
    if (pick < 0 || pick === el.selectedIndex) return pick >= 0;
    setSelectIndex.call(el, pick);
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
    return true;
  }
  // Which candidate a text field takes: a short field (≤ 3 characters) takes the short one ("US", not "United States").
  function pickText(el, type, candidates) {
    var max = el.maxLength;
    if (max > 0 && max <= 3) { for (var i = 0; i < candidates.length; i++) if (candidates[i].length <= max) return candidates[i]; }
    return candidates[0];
  }
  function setText(el, value) {
    if (el.tagName === 'INPUT') value = value.replace(/\s*\n\s*/g, ', ');
    var max = el.maxLength;
    if (max > 0 && value.length > max) value = value.slice(0, max);
    (el.tagName === 'TEXTAREA' ? setTextarea : setInput).call(el, value);
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  }
  // Candidates for a field: the ones sent, or derived from them (names, street lines, a house number, phone parts) for
  // the fields this form has.
  function candidatesFor(type, values, t) {
    if (values[type]) return values[type];
    var name = (values.name || [])[0], street = (values['street-address'] || [])[0], national = (values['tel-national'] || [])[0];
    if (name && /^(given|additional|family)-name$/.test(type)) {
      var parts = name.split(/\s+/).filter(Boolean);
      if (parts.length < 2) return type === 'given-name' ? [name] : null;
      var middle = !!t['additional-name'];
      if (type === 'family-name') return [parts[parts.length - 1]];
      if (type === 'given-name') return [middle ? parts[0] : parts.slice(0, -1).join(' ')];
      return middle && parts.length > 2 ? [parts.slice(1, -1).join(' ')] : null;
    }
    if (street) {
      var lines = street.split('\n').filter(Boolean);
      if (/^address-line[123]$/.test(type)) {
        var n = +type.slice(-1);
        var last = !t['address-line' + (n + 1)] && !(n === 1 && t.apartment);
        var picked = last ? lines.slice(n - 1).join(', ') : lines[n - 1];
        return picked ? [picked] : null;
      }
      if (type === 'apartment') return lines.length > 1 ? [lines.slice(1).join(', ')] : null;
      if (type === 'house-number' || type === 'street-name') {
        // "12 Main St" or "Hauptstraße 5".
        var m = lines[0].match(/^(\d+[a-z]?)\s+(.+)$/i) || lines[0].match(/^(.+?)\s+(\d+[a-z]?)$/i);
        if (!m) return type === 'street-name' ? [lines[0]] : null;
        var numberFirst = /^\d/.test(m[1]);
        return [type === 'house-number' ? (numberFirst ? m[1] : m[2]) : (numberFirst ? m[2] : m[1])];
      }
    }
    if (national && /^tel-(area-code|local|local-prefix|local-suffix)$/.test(type)) {
      // A ten-digit (North American) number: 415 · 555 · 0100.
      var d = national.replace(/\D/g, '');
      if (d.length !== 10) return null;
      return [{ 'tel-area-code': d.slice(0, 3), 'tel-local': d.slice(3), 'tel-local-prefix': d.slice(3, 6), 'tel-local-suffix': d.slice(6) }[type]];
    }
    return null;
  }
  function fill(kind, values) {
    if (!current || !current.el.isConnected || current.kind !== kind || !values || typeof values !== 'object') return;
    var info = analyze(current.el), focused = current.el;
    var t = info.sections[info.sectionOf(focused)] || {};
    Object.keys(t).forEach(function (type) {
      var candidates = candidatesFor(type, values, t);
      if (!candidates || !candidates.length) return;
      candidates = candidates.filter(function (v) { return typeof v === 'string' && v; }).slice(0, 4);
      if (!candidates.length) return;
      t[type].forEach(function (el) {
        if (el !== focused && !isEmpty(el)) return;
        if (el.tagName === 'SELECT') setSelect(el, candidates); else setText(el, pickText(el, type, candidates));
      });
    });
    listShowing = false; highlighted = false;
  }
  function handle(p) {
    if (!p || p.token !== token) return;
    if (p.action === 'fill') fill(p.kind, p.values);
    else if (p.action === 'list') { listShowing = !!p.showing; highlighted = !!p.highlighted; }
  }
  function relay(p) {
    var count = 0;
    (function walk(w, depth) {
      if (depth > 6) return;
      for (var i = 0; i < w.length && count < 64; i++) {
        var f = w[i];
        count++;
        try { f.postMessage({ __dewAfDispatch: p }, p.targetOrigin); } catch (e) {}
        try { walk(f, depth + 1); } catch (e) {}
      }
    })(window, 0);
  }

  document.addEventListener('focusin', function (e) { onFocus(e.target, false); }, true);
  // A click on a field shows the list too: it may already be focused (list dismissed with ⎋).
  document.addEventListener('pointerdown', function (e) { onFocus(e.target, true); }, true);
  document.addEventListener('submit', function (e) { capture(e.target); }, true);
  document.addEventListener('click', function (e) {
    var b = e.target && e.target.closest ? e.target.closest('button,input[type=submit],input[type=image],[role=button]') : null;
    if (!b) return;
    var root = b.form || b.closest('form') || (current && current.el);
    if (root) setTimeout(function () { capture(root); }, 0);
  }, true);
  var scrollTimer = null;
  function reposition() {
    if (!listShowing) return;
    post({ type: 'hide', token: token });
    clearTimeout(scrollTimer);
    scrollTimer = setTimeout(function () {
      if (current && document.activeElement === current.el && isEmpty(current.el)) postFocus(current);
    }, 300);
  }
  window.addEventListener('scroll', reposition, true);
  window.addEventListener('resize', reposition);
  window.addEventListener('message', function (e) {
    var d = e.data;
    if (!d || typeof d !== 'object') return;
    if (d.__dewAfDispatch && !isTop && e.source === window.top) {
      var q = d.__dewAfDispatch;
      if (q.action !== 'fill' || q.pageOrigin === e.origin) handle(q);
      return;
    }
    var o = d.__dewAfOffset;
    if (!o || typeof o.token !== 'string' || !/^[a-z0-9]{8,32}$/.test(o.token) || !isFinite(o.x) || !isFinite(o.y)) return;
    var frames = document.querySelectorAll('iframe,frame');
    for (var i = 0; i < frames.length; i++) {
      if (frames[i].contentWindow !== e.source) continue;
      var r = frames[i].getBoundingClientRect();
      var next = { token: o.token, x: o.x + r.left + frames[i].clientLeft, y: o.y + r.top + frames[i].clientTop };
      if (isTop) post({ type: 'offset', token: o.token, x: next.x, y: next.y });
      else { try { window.parent.postMessage({ __dewAfOffset: next }, '*'); } catch (err) {} }
      break;
    }
  });

  Object.defineProperty(window, '__dewAutofill', {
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

/// What an entry is.
public enum AutofillKind: String, Codable, Sendable {
  case address
}

/// A validated message from the address script. Bodies come from page main worlds and are untrusted: unknown types,
/// malformed tokens, oversized strings and non-finite numbers are rejected.
public enum AutofillPageMessage: Equatable, Sendable {
  public enum Key: String, Sendable { case up, down, enter, escape }

  case focus(token: String, kind: AutofillKind, field: String, rect: CGRect, devicePixelRatio: Double, empty: Bool)
  case hide(token: String)
  case blur(token: String)
  case key(token: String, key: Key)
  case submitAddress(token: String, address: SavedAddress)
  case offset(token: String, x: Double, y: Double)

  public var token: String {
    switch self {
    case .focus(let t, _, _, _, _, _), .hide(let t), .blur(let t), .key(let t, _), .submitAddress(let t, _), .offset(let t, _, _):
      return t
    }
  }

  static let maxBodyLength = 8192

  public static func decode(_ body: String) -> AutofillPageMessage? {
    guard body.utf8.count <= maxBodyLength, let data = body.data(using: .utf8),
          let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let type = object["type"] as? String, let token = object["token"] as? String, PasswordsPageMessage.isToken(token) else { return nil }
    func number(_ key: String, in range: ClosedRange<Double> = -100_000...100_000) -> Double? {
      guard let value = (object[key] as? NSNumber)?.doubleValue, value.isFinite, range.contains(value) else { return nil }
      return value
    }
    switch type {
    case "focus":
      guard let kind = (object["kind"] as? String).flatMap(AutofillKind.init(rawValue:)),
            let field = object["field"] as? String, let type = FieldType(rawValue: field), AutofillPageScript.kind(of: type) == kind,
            let rect = object["rect"] as? [String: Any],
            let x = (rect["x"] as? NSNumber)?.doubleValue, let y = (rect["y"] as? NSNumber)?.doubleValue,
            let width = (rect["width"] as? NSNumber)?.doubleValue, let height = (rect["height"] as? NSNumber)?.doubleValue,
            [x, y, width, height].allSatisfy({ $0.isFinite && abs($0) <= 100_000 }), width >= 0, height >= 0,
            let dpr = number("dpr", in: 0.25...16) else { return nil }
      return .focus(token: token, kind: kind, field: field, rect: CGRect(x: x, y: y, width: width, height: height), devicePixelRatio: dpr,
                    empty: object["empty"] as? Bool ?? true)
    case "hide":
      return .hide(token: token)
    case "blur":
      return .blur(token: token)
    case "key":
      guard let key = (object["key"] as? String).flatMap(Key.init(rawValue:)) else { return nil }
      return .key(token: token, key: key)
    case "submit":
      guard object["kind"] as? String == AutofillKind.address.rawValue, let fields = object["address"] as? [String: Any] else { return nil }
      func field(_ key: String, max: Int = 256) -> String? {
        guard let value = fields[key] else { return "" }
        guard let string = value as? String, string.count <= max else { return nil }
        return string
      }
      guard let name = field("name"), let company = field("company"), let street = field("street", max: 512), let city = field("city"),
            let region = field("region"), let postcode = field("postcode"), let country = field("country"), let phone = field("phone", max: 64),
            let email = field("email") else { return nil }
      let address = SavedAddress(fullName: name, company: company, street: street, city: city, region: region, postcode: postcode,
                                 country: country, phone: phone, email: email).trimmed
      guard !address.isEmpty else { return nil }
      return .submitAddress(token: token, address: address)
    case "offset":
      guard let x = number("x"), let y = number("y") else { return nil }
      return .offset(token: token, x: x, y: y)
    default:
      return nil
    }
  }
}
