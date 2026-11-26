import Foundation

/// Measurement only: how the login and the address /
/// card scripts listen for clicks on a form's button, read once at launch from `DEW_FIELDS_CLICK`. Unset (or any other
/// value) is `always`, the default scripts byte for byte (`PasswordsPageScript.loginSource`,
/// `AutofillPageScript.script`).
///
/// - `always`: both scripts' `click` capture listeners on `document`, at document start (the default). - `flag`: the
/// same listeners, registered where `always` has them, return at once unless the script is armed. - `gated`: each
/// listener is registered on `window` capture (before every `document` listener) only while its script is armed, and
/// removed when it isn't; `addEventListener` / `removeEventListener` are taken at document start. - `absent`:
/// diagnostic, no `click` listener in either script (the native form signal stays on). - `narrow`: `gated`, with the
/// address / card script armed by a form only when the form holds a control the detector can read as a field: a
/// select, a textarea, or an input whose type it doesn't skip, other than a search box (`type=search`) with no
/// `autocomplete` token. The detector reads such a box as a search, never an address or a card, so a form holding only
/// search boxes (Speedometer's Complex-DOM sidebar) can't be saved by a click and doesn't arm it. The login script arms
/// as in `gated`.
///
/// Armed (conservative): - login: the document is loading, or `nativeEager()` (a password box on the page, or a
/// watched username, current or new password); looked at again at DOMContentLoaded, on `focusin` and `pointerdown`,
/// when a field is watched, and on every tick of the shared watch (the engine's wakes, the observer's records, K1's
/// type flips), so it lets go only after a form taken away was captured and its references cleared, with no password
/// box left. - address / card: a focused field is retained (`current`), or a form on the page has an input, select or
/// textarea (its controls, not the detector's cached classification); looked at again at DOMContentLoaded, at each card
/// scan, on `focusin` and `pointerdown`, on a field's focus and on every tick of the shared watch.
///
/// What `flag` and `gated` can't see (`FieldsClickDOMTests` pins each case per mode): a click sent by page script
/// in the same task that drew its form (or turned a box into a password box), before any wake. A person's click comes
/// after `pointerdown` (or a focused button's `focusin`, for keys), which looks again first.
///
/// The variant sources are built here, in the app, so the renderer evaluates what it is sent and the default sources
/// stay exactly as they are; the engine logs the switch at launch (DewEngineCore.mm, `engine: measurement switch`).
public enum FieldsClick: String, CaseIterable, Sendable {
  case always, flag, gated, absent, narrow

  public static let environmentKey = "DEW_FIELDS_CLICK"

  /// The switch as this process was launched with it.
  public static let current: FieldsClick = parse(ProcessInfo.processInfo.environment[environmentKey])

  /// `narrow` for nil, empty or an unknown value (the engine's launch log says the same).
  public static func parse(_ value: String?) -> FieldsClick { value.flatMap(FieldsClick.init(rawValue:)) ?? .narrow }

  /// `source` with each anchor replaced, every anchor found exactly once (a script edited under these anchors stops
  /// the build of the variant at once, in the unit tests, rather than measuring the wrong thing).
  static func replacing(_ source: String, _ edits: [(anchor: String, with: String)]) -> String {
    var out = source
    for edit in edits {
      let found = out.components(separatedBy: edit.anchor).count - 1
      precondition(found == 1, "DEW_FIELDS_CLICK: anchor found \(found) times: \(edit.anchor.prefix(80))")
      out = out.replacingOccurrences(of: edit.anchor, with: edit.with)
    }
    return out
  }

  // MARK: Login (PasswordsPageScript.loginSource)

  static func loginSource(_ mode: FieldsClick, _ source: String) -> String {
    if mode == .always { return source }
    let open = "  document.addEventListener('click', function (e) {\n    var b = e.target && e.target.closest"
    let close = "        userStep) setTimeout(function () { capture(form); }, 0);\n  }, true);\n"
    let closeBody = "        userStep) setTimeout(function () { capture(form); }, 0);\n"
    // Declared before anything here can arm (a `var` with a value further down would reset it when reached).
    let head = "  var disconnectType = TypeObserver && uncall(TypeObserver.prototype.disconnect);\n"
    let arm = "document.readyState === 'loading' || nativeEager()"
    return replacing(source, [(head, head + armBlock(mode, arm, uncall: "uncall"))] + listenerEdits(mode, open: open, close: close, closeBody: closeBody) + [
      // A field watched (focus, pointerdown, a sign-in found by a scan or a tick).
      ("    announce();\n    if (NATIVE) { settleTypeWatch(); if (watchHandle) watchHandle.wake(); }\n  }\n",
       "    announce();\n    if (NATIVE) { settleTypeWatch(); if (watchHandle) watchHandle.wake(); }\n    armClick();\n  }\n"),
      // Every tick of the shared watch and K1's type flips, after a form taken away was captured and let go of.
      ("    if (NATIVE) settleTypeWatch(mayHaveNewInputs(records));\n  }\n",
       "    if (NATIVE) settleTypeWatch(mayHaveNewInputs(records));\n    armClick();\n  }\n"),
      ("  document.addEventListener('focusin', function (e) {\n",
       "  document.addEventListener('focusin', function (e) {\n    armClick();\n"),
      ("  document.addEventListener('pointerdown', function (e) {\n",
       "  document.addEventListener('pointerdown', function (e) {\n    armClick();\n"),
      // DOMContentLoaded (the end of loading), and now: the document is loading at document start.
      ("  var scanFirst = function () { var first = firstLoginPassword(); if (first) watch(first); if (NATIVE) settleTypeWatch(); };\n",
       "  var scanFirst = function () { var first = firstLoginPassword(); if (first) watch(first); if (NATIVE) settleTypeWatch(); armClick(); };\n" +
       "  armClick();\n"),
    ])
  }

  // MARK: Address / card (AutofillPageScript.script)

  static func autofillSource(_ mode: FieldsClick, _ source: String) -> String {
    if mode == .always { return source }
    let open = "  document.addEventListener('click', function (e) {\n    var b = e.target && e.target.closest"
    let close = "    if (root) setTimeout(function () { capture(root); }, 0);\n  }, true);\n"
    let closeBody = "    if (root) setTimeout(function () { capture(root); }, 0);\n"
    let head = "  var current = null, listShowing = false, lastPosted = null;\n"
    // A form with a control, through the prototypes' own getters taken now: a control named "elements", or a form
    // named "forms", can't hide one.
    let forms = """
        var uncallClick = Function.prototype.bind.bind(Function.prototype.call), formsOf = null, elementsOf = null;
        try {
          formsOf = uncallClick(Object.getOwnPropertyDescriptor(Document.prototype, 'forms').get);
          elementsOf = uncallClick(Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, 'elements').get);
        } catch (e) {}
        function formWithControl() {
          var forms = formsOf ? formsOf(document) : document.forms;
          for (var i = 0; i < forms.length; i++) {
            var els = elementsOf ? elementsOf(forms[i]) : forms[i].elements;
            for (var j = 0; j < els.length; j++) if (/^(INPUT|SELECT|TEXTAREA)$/.test(els[j].tagName)) return true;
          }
          return false;
        }

      """
    // `narrow`: only a control the detector can read as a field (FieldDetector's `controlOf`; its skipped input types
    // stay out), and a search box only with an `autocomplete` token, which the detector honours before calling the box
    // a search. Attributes read through `getAttribute` taken now.
    let fields = """
        var attributeOf = uncallClick(Element.prototype.getAttribute);
        var NOT_FIELDS = { hidden: 1, submit: 1, button: 1, image: 1, reset: 1, checkbox: 1, radio: 1, file: 1, range: 1, color: 1,
                           date: 1, 'datetime-local': 1, time: 1, week: 1 };
        function mayBeField(el) {
          if (el.tagName === 'SELECT' || el.tagName === 'TEXTAREA') return true;
          if (el.tagName !== 'INPUT') return false;
          var t = String(attributeOf(el, 'type') || '').toLowerCase();
          if (NOT_FIELDS[t] === 1) return false;
          if (t !== 'search') return true;
          var ac = String(attributeOf(el, 'autocomplete') || '').trim().toLowerCase();
          return ac !== '' && ac !== 'on' && ac !== 'off';
        }
        function formWithField() {
          var forms = formsOf ? formsOf(document) : document.forms;
          for (var i = 0; i < forms.length; i++) {
            var els = elementsOf ? elementsOf(forms[i]) : forms[i].elements;
            for (var j = 0; j < els.length; j++) if (mayBeField(els[j])) return true;
          }
          return false;
        }

      """
    let arm = mode == .narrow ? "!!current || formWithField()" : "!!current || formWithControl()"
    return replacing(source, [(head, head + forms + (mode == .narrow ? fields : "") + armBlock(mode, arm, uncall: "uncallClick"))] +
                     listenerEdits(mode, open: open, close: close, closeBody: closeBody) + [
      // A field focused: `current`, kept from then on.
      ("    watch(el);\n    current = c;\n", "    watch(el);\n    current = c;\n    armClick();\n"),
      // DOMContentLoaded and each card scan.
      ("  function announceCardFields() {\n", "  function announceCardFields() {\n    armClick();\n"),
      // Every tick of the shared watch (the engine's wakes, the observer's records, a look after a rest).
      ("  if (typeof D.watch === 'function') D.watch({ tick: changed });\n",
       "  if (typeof D.watch === 'function') D.watch({ tick: function (m) { changed(m); armClick(); } });\n"),
      ("  document.addEventListener('focusin', function (e) { onFocus(e.target, false); }, true);\n",
       "  document.addEventListener('focusin', function (e) { armClick(); onFocus(e.target, false); }, true);\n"),
      ("  document.addEventListener('pointerdown', function (e) { onFocus(e.target, true); }, true);\n",
       "  document.addEventListener('pointerdown', function (e) { armClick(); onFocus(e.target, true); }, true);\n" +
       "  armClick();\n"),
    ])
  }

  // MARK: Shared

  /// The arming state and `armClick()`, for a script whose condition is `arm`.
  private static func armBlock(_ mode: FieldsClick, _ arm: String, uncall: String) -> String {
    switch mode {
    case .always:
      return ""
    case .flag:
      return """
          // DEW_FIELDS_CLICK=flag (FieldsClick): the click listener stays where it is and returns at once unless armed.
          var clickArmed = true;
          function armClick() { clickArmed = \(arm); }

        """
    case .gated, .narrow:
      return """
          // DEW_FIELDS_CLICK=\(mode.rawValue) (FieldsClick): the click listener is on window capture only while armed.
          var clickOn = false, addListener = \(uncall)(EventTarget.prototype.addEventListener);
          var removeListener = \(uncall)(EventTarget.prototype.removeEventListener);
          function armClick() {
            var want = \(arm);
            if (want === clickOn) return;
            clickOn = want;
            try { (want ? addListener : removeListener)(window, 'click', onFieldClick, true); } catch (e) {}
          }

        """
    case .absent:
      return """
          // DEW_FIELDS_CLICK=absent (FieldsClick): diagnostic, no click listener at all.
          function armClick() {}

        """
    }
  }

  /// The click listener: `flag` adds the early return; `gated` and `absent` make it a function nobody registers here.
  private static func listenerEdits(_ mode: FieldsClick, open: String, close: String, closeBody: String) -> [(anchor: String, with: String)] {
    let opened = "  document.addEventListener('click', function (e) {\n"
    let body = String(open.dropFirst(opened.count))
    switch mode {
    case .always:
      return []
    case .flag:
      return [(open, opened + "    if (!clickArmed) return;\n" + body)]
    case .gated, .absent, .narrow:
      return [(open, "  function onFieldClick(e) {\n" + body), (close, closeBody + "  }\n")]
    }
  }
}
