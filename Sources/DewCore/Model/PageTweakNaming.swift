import Foundation

/// How page tweaks know an element by role and name: one function for the page script that
/// finds what a tweak acts on (`PageTweakScript`) and for Hide This, which names what the person pointed at
/// (`AgentPicker`), so the name a tweak is kept with is the name it finds things by. Close to the accessibility tree, not
/// the same: a section is known by its own heading (not one nested in a section inside it), and a name is at most
/// `PageTweakCheck.maxName` characters, cut the same way on both sides.
///
/// JavaScript, defining `tweakRoleOf(el)`, `tweakNameOf(el, role)` and `tweakCandidates(role)` (a selector for every
/// element that can have that role).
public enum PageTweakNaming {
  public static let source = #"""
  const TWEAK_IMPLICIT = { button: 'button', select: 'combobox', textarea: 'textbox', img: 'img', nav: 'navigation',
    main: 'main', header: 'banner', footer: 'contentinfo', aside: 'complementary', form: 'form', ul: 'list', ol: 'list',
    li: 'listitem', table: 'table', dialog: 'dialog', summary: 'button', h1: 'heading', h2: 'heading', h3: 'heading',
    h4: 'heading', h5: 'heading', h6: 'heading', section: 'region', article: 'article', video: 'video' };
  const TWEAK_TEXT_NAMED = new Set(['link', 'button', 'heading', 'listitem', 'tab', 'menuitem', 'option', 'cell', 'checkbox',
    'radio', 'switch', 'treeitem']);
  const TWEAK_SECTION = 'section,article,aside,nav,main,header,footer,form,dialog,[role=region],[role=article],[role=complementary],[role=navigation],[role=main],[role=banner],[role=contentinfo],[role=dialog],[role=group]';
  const tweakFlat = s => { s = String(s == null ? '' : s).replace(/\s+/g, ' ').trim(); return s.length > 120 ? s.slice(0, 120) : s; };
  const tweakRoleOf = el => {
    const explicit = (el.getAttribute('role') || '').trim().split(/\s+/)[0].toLowerCase();
    if (explicit) return explicit;
    const tag = el.localName;
    if (tag === 'a') return el.hasAttribute('href') ? 'link' : '';
    if (tag === 'input') {
      const type = (el.getAttribute('type') || 'text').toLowerCase();
      return ({ button: 'button', submit: 'button', reset: 'button', image: 'button', checkbox: 'checkbox', radio: 'radio',
        search: 'searchbox', range: 'slider' })[type] || 'textbox';
    }
    return TWEAK_IMPLICIT[tag] || '';
  };
  // A section's own heading: the first heading in it that isn't inside a section of its own within it.
  const tweakOwnHeading = el => {
    for (const h of el.querySelectorAll('h1,h2,h3,h4,h5,h6,[role=heading]')) {
      const owner = h.parentElement && h.parentElement.closest(TWEAK_SECTION);
      if (owner === el) return h;
    }
    return null;
  };
  const tweakNameOf = (el, role) => {
    const by = el.getAttribute('aria-labelledby');
    if (by) {
      const text = by.split(/\s+/).map(id => { const t = document.getElementById(id); return t ? t.textContent : ''; }).join(' ');
      if (tweakFlat(text)) return tweakFlat(text);
    }
    const label = el.getAttribute('aria-label');
    if (label && tweakFlat(label)) return tweakFlat(label);
    if (el.getAttribute('alt')) return tweakFlat(el.getAttribute('alt'));
    if (TWEAK_TEXT_NAMED.has(role)) return tweakFlat(el.innerText !== undefined ? el.innerText : el.textContent);
    const h = tweakOwnHeading(el);
    if (h) return tweakFlat(h.innerText !== undefined ? h.innerText : h.textContent);
    return tweakFlat(el.getAttribute('title') || '');
  };
  const tweakCandidates = role => {
    const tags = Object.entries(TWEAK_IMPLICIT).filter(([, r]) => r === role).map(([t]) => t);
    if (role === 'link') tags.push('a[href]');
    if (role === 'button') tags.push('input[type=button]', 'input[type=submit]', 'input[type=reset]', 'input[type=image]');
    return ['[role~="' + role + '"]'].concat(tags).join(',');
  };
  """#

  /// What Hide This keeps for the element `selector` finds (the one the picker checked): its role and name by
  /// `source`, and the selector itself only when it's anchored (no `:nth-` steps, which would find other things on
  /// other pages of the site). `{role, name, selector}`; `null` when the selector finds nothing.
  public static func describe(selector: String) -> String {
    let quoted = (try? JSONSerialization.data(withJSONObject: [selector], options: [])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
    return """
    (() => {
      \(source)
      const sel = \(quoted)[0];
      let el = null;
      try { el = document.querySelector(sel); } catch (e) { return null; }
      if (!el) return null;
      const role = tweakRoleOf(el);
      const name = role ? tweakNameOf(el, role) : '';
      let found = 0;
      if (role && name) for (const c of document.querySelectorAll(tweakCandidates(role))) if (tweakRoleOf(c) === role && tweakNameOf(c, role) === name) found++;
      return { role, name, found, selector: /:nth-|:has\\(/.test(sel) ? '' : sel };
    })()
    """
  }
}
