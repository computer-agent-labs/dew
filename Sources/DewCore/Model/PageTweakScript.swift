import Foundation

/// The one script that carries out page tweaks, Dew's own and the same for every tweak: it
/// reads the plan (`PageTweakPlan`, data) and acts on the page's DOM from Dew's isolated world (`PageTweaks.world`), so
/// the page can't see it, call it or change what it does. It only sets inline style properties through the CSSOM
/// (`setProperty`, which takes a value or ignores it, so nothing in a value can reach past it), finds elements with
/// `querySelectorAll`, and adds one stylesheet of its own for `dark` and `font`. It never fetches, never reads what the
/// page shows to send it anywhere, and puts back every property it set when the plan changes or the tweak goes.
///
/// It runs when a document starts (and again whenever the tweaks change): what's already there is changed at once, and
/// what the page adds later is watched for, a scan at most every quarter second (a second on a page where a scan is slow).
public enum PageTweakScript {
  /// `__dewTweaks.apply(plan)`, creating `__dewTweaks` in this world's document the first time.
  public static func apply(_ planJSON: String) -> String {
    "(\(source)).apply(\(planJSON)), true"
  }

  /// What each of this page's tweaks found: `{id: {found: n, targeted: bool, errors: n}}` (`found`: elements its targeted
  /// steps matched; a tweak with only page-wide steps isn't `targeted`).
  public static let report = "self.__dewTweaks ? self.__dewTweaks.report() : {}"

  static let source = #"""
  self.__dewTweaks || (self.__dewTweaks = (() => {
    const touched = new Map();
    let plan = [], sheet = null, observer = null, timer = null, wait = 250, found = {}, errors = {};
    const host = () => location.hostname.replace(/^www\./, '').toLowerCase();
    const here = () => plan.filter(t => host() === t.site || host().endsWith('.' + t.site));
    const norm = s => (s || '').replace(/\s+/g, ' ').trim().toLowerCase();
    const TAGS = { link: 'a[href]', button: 'button,input[type=button],input[type=submit],input[type=reset]',
      navigation: 'nav', main: 'main', complementary: 'aside', banner: 'header', contentinfo: 'footer', form: 'form',
      region: 'section', article: 'article', dialog: 'dialog', list: 'ul,ol', listitem: 'li', img: 'img',
      heading: 'h1,h2,h3,h4,h5,h6', textbox: 'input:not([type]),input[type=text],input[type=search],textarea' };
    const roleOf = el => {
      const r = el.getAttribute('role');
      if (r) return r.trim().split(/\s+/)[0].toLowerCase();
      const t = el.localName;
      if (/^h[1-6]$/.test(t)) return 'heading';
      for (const [role, sel] of Object.entries(TAGS)) if (el.matches(sel)) return role;
      return '';
    };
    const textOf = el => norm(el.innerText !== undefined ? el.innerText : el.textContent);
    const nameOf = (el, role) => {
      const label = el.getAttribute('aria-label');
      if (label) return norm(label);
      const by = el.getAttribute('aria-labelledby');
      if (by) return norm(by.split(/\s+/).map(id => { const n = document.getElementById(id); return n ? n.textContent : ''; }).join(' '));
      if (el.getAttribute('alt')) return norm(el.getAttribute('alt'));
      if (['link', 'button', 'heading', 'listitem', 'tab', 'menuitem', 'option', 'cell'].includes(role)) return textOf(el);
      // A section is known by its heading.
      const h = el.querySelector('h1,h2,h3,h4,h5,h6,[role=heading],#title');
      if (h) return textOf(h);
      return el.getAttribute('title') ? norm(el.getAttribute('title')) : '';
    };
    const find = target => {
      const out = new Set();
      if (target.role && target.name) {
        const want = norm(target.name);
        const sel = '[role~="' + target.role + '"]' + (TAGS[target.role] ? ',' + TAGS[target.role] : '');
        for (const el of document.querySelectorAll(sel)) if (roleOf(el) === target.role && nameOf(el, target.role) === want) out.add(el);
      }
      if (!out.size && target.selector) document.querySelectorAll(target.selector).forEach(el => out.add(el));
      return [...out];
    };
    const set = (el, prop, value) => {
      let saved = touched.get(el);
      if (!saved) touched.set(el, saved = {});
      if (!(prop in saved)) saved[prop] = [el.style.getPropertyValue(prop), el.style.getPropertyPriority(prop)];
      if (el.style.getPropertyValue(prop) !== value || el.style.getPropertyPriority(prop) !== 'important') el.style.setProperty(prop, value, 'important');
    };
    const revert = () => {
      for (const [el, saved] of touched) for (const [prop, [value, priority]] of Object.entries(saved)) {
        if (value) el.style.setProperty(prop, value, priority); else el.style.removeProperty(prop);
      }
      touched.clear();
      if (sheet) { sheet.remove(); sheet = null; }
    };
    const rule = (selector, props) => {
      if (!sheet || !sheet.isConnected) {
        sheet = document.createElement('style');
        sheet.setAttribute('data-dew-tweaks', '');
        (document.head || document.documentElement).appendChild(sheet);
      }
      const s = sheet.sheet;
      const r = s.cssRules[s.insertRule(selector + '{}', s.cssRules.length)];
      for (const [p, v] of Object.entries(props)) r.style.setProperty(p, v, 'important');
    };
    const scan = () => {
      timer = null;
      const started = performance.now();
      const wide = [];
      for (const t of here()) {
        let n = 0, targeted = false;
        for (const step of t.steps) {
          try {
            if (step.op === 'hide' || step.op === 'style') {
              targeted = true;
              for (const el of find(step.target)) {
                n++;
                if (step.op === 'hide') set(el, 'display', 'none');
                else for (const [p, v] of Object.entries(step.set)) set(el, p, v);
              }
            } else if (step.op === 'zoom') {
              set(document.documentElement, 'zoom', String(step.level));
            } else {
              wide.push(step);
            }
          } catch (e) { errors[t.id] = (errors[t.id] || 0) + 1; }
        }
        found[t.id] = { found: n, targeted, errors: errors[t.id] || 0 };
      }
      if (wide.length && (!sheet || !sheet.isConnected || sheet.sheet.cssRules.length === 0)) {
        for (const step of wide) {
          if (step.op === 'dark') {
            rule('html', { filter: 'invert(1) hue-rotate(180deg)', 'background-color': '#fff' });
            rule('img, video, picture, canvas, iframe, embed, object, svg image', { filter: 'invert(1) hue-rotate(180deg)' });
          } else if (step.op === 'font') {
            rule('body, body *:not(code):not(pre):not(kbd):not(samp):not(i):not([class*=icon]):not([class*=Icon])', { 'font-family': step.family });
          }
        }
      }
      wait = performance.now() - started > 30 ? 1000 : 250;
    };
    const later = () => { if (!timer) timer = setTimeout(scan, wait); };
    const watch = () => {
      if (observer) return;
      observer = new MutationObserver(later);
      observer.observe(document.documentElement || document, { childList: true, subtree: true });
    };
    return {
      apply(next) {
        revert();
        plan = Array.isArray(next) ? next : [];
        found = {}; errors = {};
        if (here().length) { scan(); watch(); } else if (observer) { observer.disconnect(); observer = null; }
        return true;
      },
      report() { if (timer) { clearTimeout(timer); scan(); } return found; },
    };
  })())
  """#
}
