import CoreGraphics
import Foundation

/// The address- and card-form content script, a sibling of the login-form one (`PasswordsPageScript`) on the same bridge:
/// injected at document start in every frame, no DOM added, every message carries the frame's random `token`. The app
/// answers with `dispatchScript`, which the engine runs in the frames of the target origin alone
/// (`BrowserHandle.runScript(_:inFramesWhere:)`, straight from the browser process): each frame takes a payload for its
/// own origin and token only, and nothing is relayed through another frame (a card number for a payment provider's frame
/// never passes through the shop's page). The list's keys (↑ ↓ ⏎ ⎋) are the app's, from the person's own key presses:
/// page script can't choose a row. Posts `window.dew.postMessage("dew.autofill", json)`:
///
/// | type | when | fields |
/// |---|---|---|
/// | `focus` | an address or contact field of an address form, or a card field of a card form, is focused / emptied / the page scrolled / the field moved while the list shows | `kind`, `field`, `types` (the field types of its form section), `rect` (CSS px, frame viewport), `dpr`, `empty` |
/// | `hide` / `blur` | the field got text / lost focus | |
/// | `cardFrame` | the frame's card fields changed (it has some, or no longer has any): one card fill can reach several frames | `types` |
/// | `submit` | a form with an address or a card was submitted (submit, or a click on its button) | `kind`, `address` or `card` (number, name, expiry: never the security code) |
/// | `offset` | (top frame) position of a sub-frame's field in the page | `x`, `y` |
///
/// What each field is comes from the shared detector (`FieldDetector`, Chromium's public autofill patterns), this
/// script's prelude (run before it): this script has no field rules of its own. It is the one place
/// that turns the detector's answer into an address form (`analyze`): two or more kinds of address / contact field in the focused
/// field's form, and no login field (a sign-up form is the password manager's). Fills go to the focused field's section
/// only (shipping or billing), and set only empty fields (and the focused one). A card form is one with a card-number
/// field, or, in a sub-frame, any card field (the app still refuses fills into frames of another site); a card fill writes the expiry in the detector's `format` and never touches the security code (it gets the
/// focus).
public enum AutofillPageScript {
  public static let messageName = "dew.autofill"
  public static let scriptName = "dew-autofill"

  public static var userScript: UserScript { userScript(fieldsClick: FieldsClick.current) }

  /// The script as `DEW_FIELDS_CLICK` (`FieldsClick`) builds it; `always` is `script` itself.
  public static func userScript(fieldsClick: FieldsClick) -> UserScript {
    UserScript(name: scriptName, source: FieldsClick.autofillSource(fieldsClick, script), injectionTime: .documentStart, allFrames: true,
               prelude: FieldDetector.prelude)
  }

  /// JS the engine runs in the frames of `payload.targetOrigin` (only those) for the frame with `token`.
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

    public static func fill(origin: String, pageOrigin: String, token: String, kind: AutofillKind, values: [String: [String]]) -> Self {
      Self(action: .fill, targetOrigin: origin, pageOrigin: pageOrigin, token: token, kind: kind, values: values)
    }

    public static func list(origin: String, token: String, showing: Bool) -> Self {
      Self(action: .list, targetOrigin: origin, token: token, showing: showing)
    }
  }

  /// The kind of entry a detected field takes (address and contact fields both take addresses).
  public static func kind(of type: FieldType) -> AutofillKind? {
    switch type.group {
    case .contact, .address: return .address
    case .card: return type == .ccCsc ? nil : .card
    default: return nil
    }
  }

  /// The shared detector, then this script, as one script (`userScript` carries the detector as its prelude instead,
  /// which a frame running the login script too evaluates once for both).
  public static let source = userScript.fullSource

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
  // Taken before any page script runs, and each body copied to an object without a prototype: a page replacing
  // JSON.stringify, or adding toJSON to Object.prototype, never sees a message (or this frame's token).
  var stringify = JSON.stringify, createObject = Object.create, ownKeys = Object.keys;
  var post = function (body) {
    if (inOtherWorld()) return;
    try {
      var out = createObject(null), keys = ownKeys(body);
      for (var i = 0; i < keys.length; i++) out[keys[i]] = body[keys[i]];
      bridge.postMessage(NAME, stringify(out));
    } catch (e) {}
  };
  var token = (function () {
    var bytes = new Uint8Array(12); crypto.getRandomValues(bytes);
    return Array.prototype.map.call(bytes, function (b) { return (b % 36).toString(36); }).join('');
  })();
  var isTop = window.top === window;
  // This frame's origin as the app knows it (its URL's), taken before any page script runs; a frame without one
  // (about:srcdoc) has its document's.
  var ORIGIN = location.origin !== 'null' ? location.origin : String(window.origin);
  var ancestors = location.ancestorOrigins;
  // The top document's origin, as this frame sees it now (a fill is refused once it has changed).
  function topOrigin() {
    if (isTop) return location.origin;
    return ancestors && ancestors.length ? ancestors[ancestors.length - 1] : null;
  }
  var setInput = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set;
  var setTextarea = Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set;
  var setSelectIndex = Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, 'selectedIndex').set;
  var slice = Array.prototype.slice;
  // Which kind of saved entry a detector group takes.
  var KIND_OF_GROUP = { contact: 'address', address: 'address', card: 'card' };
  var SKIP_TYPES = { hidden: 1, submit: 1, button: 1, image: 1, reset: 1, checkbox: 1, radio: 1, file: 1, range: 1, color: 1,
                     date: 1, 'datetime-local': 1, time: 1, week: 1 };
  var attrOf = Element.prototype.getAttribute && Function.prototype.bind.bind(Function.prototype.call)(Element.prototype.getAttribute);
  var current = null, listShowing = false, lastPosted = null;

  function visible(el) {
    return !!el && el.isConnected !== false && (el.offsetWidth > 0 || el.offsetHeight > 0 || el.getClientRects().length > 0);
  }
  function usable(el) { return !!el && !el.disabled && !el.readOnly && visible(el); }

  // --- The one place the detector's answer becomes a form to fill ----------------------------------------------------
  // The detector's fields of `el`'s form, by section: { sections: {name: {type: [elements]}}, address: bool }.
  // Sections stay apart only when they are two addresses (a type in more than one of them): a form whose name says
  // "shipping" and whose street doesn't is one address.
  function analyze(el) { return analyzeList(D.formFields(el)); }
  // Every classified field of this frame's document (the card fields a fill can reach here, and this frame's report).
  function analyzeDocument() { return analyzeList(D.classify(document)); }
  function analyzeList(list) {
    var kinds = {}, login = false, fields = [], card = false, formats = new Map();
    list.forEach(function (f) {
      if (f.group === 'login') { login = true; return; }
      if (!KIND_OF_GROUP[f.group] || !usable(f.element)) return;
      fields.push(f);
      if (f.format) formats.set(f.element, f.format);
      // A card form has a card number; in a sub-frame (a payment provider's field frames) any card field is one.
      if (f.group === 'card') { if (f.type === 'cc-number' || (!isTop && f.type !== 'cc-csc')) card = true; return; }
      (kinds[f.type] = kinds[f.type] || {})[f.section || ''] = 1;
    });
    var split = Object.keys(kinds).some(function (t) { return Object.keys(kinds[t]).length > 1; });
    // Card fields are one section of their own.
    var sections = {}, sectionOf = function (f) { return f.group === 'card' ? 'card' : split ? (f.section || '') : ''; };
    fields.forEach(function (f) {
      var s = sections[sectionOf(f)] = sections[sectionOf(f)] || {};
      (s[f.type] = s[f.type] || []).push(f.element);
    });
    var sectionByElement = new Map(fields.map(function (f) { return [f.element, sectionOf(f)]; }));
    return { sections: sections, sectionOf: function (e) { return sectionByElement.has(e) ? sectionByElement.get(e) : null; },
             formatOf: function (e) { return formats.get(e) || ''; }, address: !login && Object.keys(kinds).length >= 2, card: card,
             cardTypes: Object.keys(sections.card || {}).filter(function (t) { return t !== 'cc-csc'; }) };
  }
  function classify(el) {
    if (!el || el.tagName === 'SELECT') return null;
    if (el.tagName === 'INPUT' && SKIP_TYPES[String((attrOf ? attrOf(el, 'type') : el.getAttribute('type')) || '').toLowerCase()] === 1) return null;
    if (!usable(el)) return null;
    var list = D.formFields(el), f = null;
    for (var i = 0; i < list.length; i++) if (list[i].element === el) { f = list[i]; break; }
    var kind = f && f.type !== 'cc-csc' && KIND_OF_GROUP[f.group];
    if (!kind) return null;
    var info = analyzeList(list);
    return info[kind] ? { el: el, type: f.type, kind: kind, info: info } : null;
  }

  function isEmpty(el) {
    if (el.tagName === 'SELECT') return el.selectedIndex <= 0 || el.value === '';
    return el.value === '';
  }
  function rectOf(el) {
    var r = el.getBoundingClientRect();
    return { x: r.left, y: r.top, width: r.width, height: r.height };
  }
  // The field types of the focused field's form section: a fill is sent the values those take, no others.
  function sectionTypes(el, kind, info) {
    var a = info || analyze(el), t = kind === 'card' ? a.sections.card : a.sections[a.sectionOf(el)];
    return Object.keys(t || {}).filter(function (k) { return k !== 'cc-csc'; }).slice(0, 40);
  }
  var focusedOffset = false, posted = null, placeWatch = null;
  function postFocus(c, info) {
    focusedOffset = true;
    posted = { el: c.el, rect: rectOf(c.el) };
    post({ type: 'focus', token: token, kind: c.kind, field: c.type, types: sectionTypes(c.el, c.kind, info), rect: posted.rect,
           dpr: window.devicePixelRatio || 1, empty: isEmpty(c.el) });
    if (!isTop) { try { window.parent.postMessage({ __dewAfOffset: { token: token, x: 0, y: 0 } }, '*'); } catch (e) {} }
  }
  function watch(el) {
    if (el.__dewAfWatched) return;
    el.__dewAfWatched = true;
    el.addEventListener('input', function () {
      if (document.activeElement !== el || !current || current.el !== el) return;
      if (el.value === '') postFocus(current); else post({ type: 'hide', token: token });
    });
    el.addEventListener('focusout', function () { if (current && current.el === el) { focusedOffset = false; unfollow(); } post({ type: 'blur', token: token }); });
  }
  function onFocus(el, later) {
    if (!el || el.nodeType !== 1 || !/^(INPUT|TEXTAREA)$/.test(el.tagName)) return;
    var c = classify(el);
    if (!c) return;
    var info = c.info;
    c = { el: c.el, type: c.type, kind: c.kind };
    watch(el);
    current = c;
    if (later) { setTimeout(function () { if (isEmpty(el)) postFocus(c); }, 0); return; }
    if (isEmpty(el)) postFocus(c, info); else post({ type: 'hide', token: token });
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
  var MONTHS = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  function monthOf(v) {
    var n = parseInt(String(v).replace(/\D/g, ''), 10);
    if (n >= 1 && n <= 12) return n;
    var i = MONTHS.indexOf(String(v).trim().toLowerCase().slice(0, 3));
    return i >= 0 ? i + 1 : 0;
  }
  function yearOf(v) {
    var d = String(v).replace(/\D/g, '');
    if (d.length === 2) return 2000 + parseInt(d, 10);
    return d.length === 4 ? parseInt(d, 10) : 0;
  }
  // The card typed in a form: number, name, expiry. Never the security code.
  var lastPostedCard = null;
  function captureCard(t) {
    var number = (t['cc-number'] || []).map(text).join('').replace(/[\s\-]/g, '');
    if (!/^\d{12,19}$/.test(number)) return;
    var name = first(t, 'cc-name') || join([first(t, 'cc-given-name'), first(t, 'cc-family-name')], ' ');
    var month = 0, year = 0, exp = first(t, 'cc-exp');
    var m0 = (t['cc-exp-month'] || [])[0], y0 = (t['cc-exp-year'] || [])[0];
    if (m0) month = monthOf(m0.tagName === 'SELECT' ? (m0.value || text(m0)) : text(m0));
    if (y0) year = yearOf(y0.tagName === 'SELECT' ? (y0.value || text(y0)) : text(y0));
    if (exp && (!month || !year)) {
      var e = exp.replace(/\s/g, ''), m = e.match(/^(\d{4})-(\d{1,2})$/);
      if (m) { year = yearOf(m[1]); month = monthOf(m[2]); }
      else if ((m = e.match(/^(\d{1,2})[\/\-.]?(\d{2}|\d{4})$/))) { month = monthOf(m[1]); year = yearOf(m[2]); }
    }
    var c = { number: number, name: name.slice(0, 128), expMonth: month, expYear: year }, key = JSON.stringify(c);
    if (key === lastPostedCard) return;
    lastPostedCard = key;
    post({ type: 'submit', token: token, kind: 'card', card: c });
  }
  function capture(el) {
    if (!el || !el.querySelectorAll && el.nodeType !== 1) return;
    // A field of the form: the detector groups by form.
    var probe = el.tagName === 'FORM' ? el.querySelector('input,select,textarea') : el;
    if (!probe) return;
    var info = analyze(probe);
    if (info.card) captureCard(info.sections.card || {});
    if (!info.address) return;
    // The focused field's section first, then the rest in order: the first with something in it.
    var names = Object.keys(info.sections).filter(function (n) { return n !== 'card'; }), mine = current && info.sectionOf(current.el);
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
  // Which candidate a text field takes: a card expiry in the detector's format; a short field (≤ 3 characters) the short
  // one ("US", not "United States").
  function pickText(el, type, candidates, values, format) {
    var mm = ((values['cc-exp-month'] || [])[0] || ''), yyyy = ((values['cc-exp-year'] || [])[0] || ''), yy = yyyy.slice(-2);
    if (type === 'cc-exp' && mm && yyyy) {
      return { 'MM/YYYY': mm + '/' + yyyy, 'MMYY': mm + yy, 'YYYY-MM': yyyy + '-' + mm }[format] || (mm + '/' + yy);
    }
    if (type === 'cc-exp-year' && yyyy) return format === 'YY' ? yy : yyyy;
    if (type === 'cc-exp-month' && mm) return mm;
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
    if (/^cc-(given|family)-name$/.test(type)) { name = (values['cc-name'] || [])[0]; type = type.slice(3); }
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
  // A fill goes to the focused field's form; a card fill also reaches the card fields of frames nobody focused (the
  // app sends each frame only the values Chromium's cross-frame rule lets it have), which keep what is typed.
  function fill(kind, values) {
    if (!values || typeof values !== 'object') return;
    var focusedHere = current && current.el.isConnected && current.kind === kind;
    if (!focusedHere && kind !== 'card') return;
    // Focused here: the focused field's form and section. Not: every card field of this frame's document.
    var info = focusedHere ? analyze(current.el) : analyzeDocument(), focused = focusedHere ? current.el : null;
    var t = (focusedHere ? info.sections[info.sectionOf(focused)] : info.sections.card) || {};
    Object.keys(t).forEach(function (type) {
      if (type === 'cc-csc') return; // never: the person types it
      var candidates = candidatesFor(type, values, t);
      if (!candidates || !candidates.length) return;
      candidates = candidates.filter(function (v) { return typeof v === 'string' && v; }).slice(0, 4);
      if (!candidates.length) return;
      // A number split across boxes: each takes the next digits, as many as it holds (Chromium's split fill). Only
      // boxes too short for the whole number are parts: two full-length boxes (a "confirm card number") each get it.
      var digits = candidates[0].replace(/\D/g, ''), at = 0;
      if (type === 'cc-number' && t[type].length > 1 &&
          t[type].every(function (el) { return el.maxLength > 0 && el.maxLength < digits.length; })) {
        t[type].forEach(function (el) {
          var part = digits.slice(at, at + el.maxLength);
          at += part.length;
          if (part && (el === focused || isEmpty(el))) setText(el, part);
        });
        return;
      }
      t[type].forEach(function (el) {
        if (el !== focused && !isEmpty(el)) return;
        if (el.tagName === 'SELECT') setSelect(el, candidates); else setText(el, pickText(el, type, candidates, values, info.formatOf(el)));
      });
    });
    listShowing = false; unfollow();
    // The security code is the person's to type: it gets the focus (in the frame they were typing in).
    if (focusedHere && kind === 'card') {
      var csc = D.formFields(focused).filter(function (f) { return f.type === 'cc-csc' && usable(f.element) && f.element.value === ''; })[0];
      if (csc) { try { csc.element.focus(); } catch (e) {} }
    }
  }
  function handle(p) {
    if (p.action === 'fill') fill(p.kind, p.values);
    else if (p.action === 'list') { listShowing = !!p.showing; follow(); }
  }
  // As the login script's: while the list shows, the field's place is looked at again at once and then whenever it moves
  // or changes size (the detector's `follow`), and posted when the page moved it; a field no longer drawn hides the list.
  function follow() {
    unfollow();
    if (!listShowing || !current || !posted || posted.el !== current.el || !followField() || typeof D.follow !== 'function') return;
    placeWatch = D.follow(current.el, followField);
  }
  function unfollow() {
    if (placeWatch) placeWatch.stop();
    placeWatch = null;
  }
  function followField() {
    var c = current;
    if (!listShowing || !c || !posted || posted.el !== c.el || document.activeElement !== c.el) return false;
    var r = rectOf(c.el), was = posted.rect;
    if (!c.el.isConnected || (r.width === 0 && r.height === 0)) {
      listShowing = false; unfollow();
      post({ type: 'hide', token: token });
      return false;
    }
    if ((Math.abs(r.x - was.x) >= 1 || Math.abs(r.y - was.y) >= 1 || Math.abs(r.width - was.width) >= 1 || Math.abs(r.height - was.height) >= 1) &&
        isEmpty(c.el)) postFocus(c);
    return true;
  }

  // Which card fields this frame has, when that changes (after load, and as the page adds fields).
  var announcedCard = '', scanTimer = null;
  function announceCardFields() {
    var types = analyzeDocument().cardTypes.sort(), key = types.join(',');
    if (key === announcedCard) return;
    announcedCard = key;
    post({ type: 'cardFrame', token: token, types: types });
  }
  var scanAgainAt = 0;
  function scheduleScan(wait) {
    clearTimeout(scanTimer);
    scanTimer = setTimeout(function () {
      scanTimer = null;
      announceCardFields();
      if (scanAgainAt) { var later = Math.max(0, scanAgainAt - Date.now()); scanAgainAt = 0; scheduleScan(later); }
    }, wait === undefined ? 400 : wait);
  }
  // The page's changes come from the detector's shared watch (one for this script and the login one). With the
  // changes' records: an added input or select, or an added element holding one (moved ones too), as before. Without
  // (the watch looking again after letting go of the page for a moment): it can't tell what was added or moved, so any
  // input or select on the page asks for a scan 400 ms on. It never puts off a scan already due: it asks for one more,
  // 400 ms after itself, once that one has run.
  function changed(mutations) {
    // Patch 0026's native path: the engine's wake means a form, input or select was added, moved or taken away. Like
    // the look again, it can't tell which, so it never puts off a scan already due (fields taken away every few hundred
    // ms would otherwise keep putting off the announcement of card fields added once).
    if (!mutations || mutations === D.ENGINE) {
      if (!document.querySelector('input,select')) return;
      if (scanTimer === null) scheduleScan(); else scanAgainAt = Date.now() + 400;
      return;
    }
    for (var i = 0; i < mutations.length; i++) {
      var added = mutations[i].addedNodes;
      for (var j = 0; j < added.length; j++) {
        var n = added[j];
        if (n.nodeType === 1 && (/^(INPUT|SELECT)$/.test(n.tagName) || (n.querySelector && n.querySelector('input,select')))) { scanAgainAt = 0; scheduleScan(); return; }
      }
    }
  }
  if (typeof D.watch === 'function') D.watch({ tick: changed });
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', announceCardFields, { once: true });
  else if (window.__dewFieldsLateReason !== 'focusin' && window.__dewFieldsLateReason !== 'pointerdown' && window.__dewFieldsLateReason !== 'keydown') announceCardFields();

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
    // Hidden while the page scrolls: not followed meanwhile (`follow`), shown again where the field ends up.
    listShowing = false; unfollow();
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
      // Run by the engine in this frame alone; this frame's own origin and token only, never passed on.
      dispatch: function (p) {
        if (!p || p.token !== token || p.targetOrigin !== ORIGIN) return;
        if (p.action === 'fill' && (typeof p.pageOrigin !== 'string' || p.pageOrigin !== topOrigin())) return;
        handle(p);
      },
      repostOffset: function () {
        if (isTop || !focusedOffset || !current || document.activeElement !== current.el) return;
        try { window.parent.postMessage({ __dewAfOffset: { token: token, x: 0, y: 0 } }, '*'); } catch (e) {}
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
  case address, card
}

/// A validated message from the address script. Bodies come from page main worlds and are untrusted: unknown types,
/// malformed tokens, oversized strings and non-finite numbers are rejected.
public enum AutofillPageMessage: Equatable, Sendable {
  /// `types`: the field types of the focused field's form section (what a fill there is sent values for).
  case focus(token: String, kind: AutofillKind, field: String, types: [String], rect: CGRect, devicePixelRatio: Double, empty: Bool)
  case hide(token: String)
  case blur(token: String)
  case submitAddress(token: String, address: SavedAddress)
  /// A card the page submitted: its number and name, and the card as lists show it (no security code, ever).
  case submitCard(token: String, card: SavedCard, secret: CardSecret)
  /// The frame's card fields (types, no values); empty: none any more.
  case cardFrame(token: String, types: [String])
  case offset(token: String, x: Double, y: Double)

  public var token: String {
    switch self {
    case .focus(let t, _, _, _, _, _, _), .hide(let t), .blur(let t), .submitAddress(let t, _), .submitCard(let t, _, _),
         .cardFrame(let t, _), .offset(let t, _, _):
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
      // The section's field types, of the focused field's kind; the focused field's own type at least.
      let listed = (object["types"] as? [String] ?? []).prefix(40).filter { FieldType(rawValue: $0).flatMap(AutofillPageScript.kind(of:)) == kind }
      var types: [String] = []
      for t in [field] + listed where !types.contains(t) { types.append(t) }
      return .focus(token: token, kind: kind, field: field, types: types, rect: CGRect(x: x, y: y, width: width, height: height),
                    devicePixelRatio: dpr, empty: object["empty"] as? Bool ?? true)
    case "cardFrame":
      // Card field types (the detector's), the security code aside.
      guard let types = object["types"] as? [String], types.count <= 16,
            types.allSatisfy({ FieldType(rawValue: $0).map { AutofillPageScript.kind(of: $0) == .card } ?? false }) else { return nil }
      return .cardFrame(token: token, types: types)
    case "hide":
      return .hide(token: token)
    case "blur":
      return .blur(token: token)
    case "submit" where object["kind"] as? String == AutofillKind.card.rawValue:
      guard let fields = object["card"] as? [String: Any], let number = fields["number"] as? String, number.count <= 19,
            CardNumber.isValid(number) else { return nil }
      let name = fields["name"] as? String ?? ""
      let month = (fields["expMonth"] as? NSNumber)?.intValue ?? 0, year = (fields["expYear"] as? NSNumber)?.intValue ?? 0
      guard name.count <= 128 else { return nil }
      let secret = CardSecret(number: number, nameOnCard: name)
      let card = SavedCard(number: secret.number, expMonth: (1...12).contains(month) ? month : 0,
                           expYear: (2000...2100).contains(year) ? year : 0)
      return .submitCard(token: token, card: card, secret: secret)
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
