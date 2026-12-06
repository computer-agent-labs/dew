import AppKit
import DewCore
import WebKit

/// `dew snapshot`'s other-site frames on a WebKit page (`AnnotatedPageReading`): what Chromium's Annotated Page Content
/// gives a Chromium page (patch 0012), made from the frames themselves. Each frame of the page says it's there
/// (`WebKitDevTools.frames`), so Dew has its `WKFrameInfo`; the page lists its frames' boxes (through
/// its same-site frames too); each other-site frame is walked in Dew's `dewx-content` world (headings, text, links,
/// controls with their state and boxes, landmarks), and the frame matched to its box by address. Boxes are the viewport's
/// device pixels, as Chromium's. Nothing typed leaves the frame: a text field says only whether it's set, a password
/// is marked left out, as Chromium does.
@MainActor
final class WebKitPageContent: NSObject {
  private weak var webView: WKWebView?
  /// Its frames, as they said they're there (`WebKitDevTools.frames`).
  private weak var devTools: WebKitDevTools?
  static let contentWorld = WebKitDevTools.internalWorld("content")

  init(webView: WKWebView, devTools: WebKitDevTools) {
    self.webView = webView
    self.devTools = devTools
    super.init()
  }

  /// The page with its other-site frames' content (`AnnotatedPage`): a root holding one iframe node per such frame, in
  /// the page's order, read where Dew could. Frames with no area aren't read, nor ones outside the viewport unless
  /// `all`; the rest are read at once, so one slow frame (an ad's) doesn't hold the others past `dew`'s wait.
  func annotatedPage(all: Bool) async throws -> AnnotatedPage {
    guard let webView else { throw PageContentUnavailable() }
    let listed = try await webView.callAsyncJavaScript(Self.listFrames, arguments: [:], in: nil, contentWorld: Self.contentWorld)
    guard let list = listed as? [String: Any], let found = list["f"] as? [[String: Any]] else { throw PageContentUnavailable() }
    let ratio = (list["r"] as? NSNumber)?.doubleValue ?? 1
    let viewport = CGRect(x: 0, y: 0, width: (list["w"] as? NSNumber)?.doubleValue ?? 0, height: (list["h"] as? NSNumber)?.doubleValue ?? 0)
    var page = AnnotatedPage()
    page.mainFrame.origin = list["o"] as? String ?? ""
    page.mainFrame.url = webView.url?.absoluteString ?? ""
    var root = AnnotatedPage.Node()
    root.kind = .root
    // Several frames at one address: which `WKFrameInfo` is which box can't be told, so those are listed unread.
    var atAddress: [String: Int] = [:]
    for entry in found { if let src = entry["s"] as? String { atAddress[src, default: 0] += 1 } }
    let entries = found.compactMap { entry -> (src: String, box: CGRect)? in
      guard let src = entry["s"] as? String, let box = Self.rect(entry["b"]) else { return nil }
      return (src, box)
    }
    // Each frame to read, read at once (its JSON: a string crosses tasks).
    let reads: [Task<String?, Never>?] = entries.map { entry in
      let shown = entry.box.intersection(viewport)
      guard atAddress[entry.src] == 1, entry.box.width > 0, entry.box.height > 0, all || (!shown.isNull && !shown.isEmpty),
            let info = devTools?.frames[entry.src]?.last else { return nil }
      return Task { @MainActor [weak webView] in
        try? await webView?.callAsyncJavaScript(Self.readFrameJSON, arguments: [:], in: info, contentWorld: Self.contentWorld) as? String
      }
    }
    for (index, entry) in entries.enumerated() {
      let (src, box) = entry
      var node = AnnotatedPage.Node()
      node.kind = .iframe
      node.outerBox = Self.device(box, ratio)
      node.visibleBox = Self.device(box.intersection(viewport), ratio)
      if let json = await reads[index]?.value, let data = json.data(using: .utf8),
         let read = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
        var frame = AnnotatedPage.Frame()
        frame.origin = read["o"] as? String ?? ""
        frame.opaqueOrigin = frame.origin == "null"
        frame.url = read["u"] as? String ?? src
        frame.focusedNode = (read["f"] as? NSNumber)?.intValue
        node.frame = frame
        if let tree = read["n"] as? [String: Any] {
          // The frame's viewport inside the page's: what of it shows is what of the box is in the page's viewport.
          let shown = box.intersection(viewport)
          node.children = [Self.node(tree, offset: box.origin, clip: shown, ratio: ratio)]
        }
      }
      root.children.append(node)
    }
    page.root = root
    return page
  }

  // MARK: Conversion

  private static func rect(_ value: Any?) -> CGRect? {
    guard let n = (value as? [NSNumber])?.map(\.doubleValue), n.count == 4 else { return nil }
    return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
  }

  private static func device(_ rect: CGRect, _ ratio: Double) -> AnnotatedPage.Rect? {
    guard !rect.isNull, rect.width > 0, rect.height > 0 else { return nil }
    return AnnotatedPage.Rect(x: Int((rect.minX * ratio).rounded()), y: Int((rect.minY * ratio).rounded()),
                              width: Int((rect.width * ratio).rounded()), height: Int((rect.height * ratio).rounded()))
  }

  private static func node(_ json: [String: Any], offset: CGPoint, clip: CGRect, ratio: Double) -> AnnotatedPage.Node {
    var node = AnnotatedPage.Node()
    node.kind = AnnotatedPage.Kind(rawValue: (json["k"] as? NSNumber)?.intValue ?? 2) ?? .container
    node.text = json["t"] as? String
    node.url = json["u"] as? String
    node.caption = json["cap"] as? String
    node.label = json["l"] as? String
    node.domNode = (json["id"] as? NSNumber)?.intValue
    node.labelFor = (json["lf"] as? NSNumber)?.intValue
    node.ariaRole = (json["a"] as? NSNumber)?.intValue
    node.roles = (json["r"] as? [NSNumber])?.map(\.intValue) ?? []
    node.disabled = json["d"] as? Bool == true
    node.textSize = (json["ts"] as? NSNumber)?.intValue ?? 2
    node.redaction = (json["rd"] as? NSNumber)?.intValue ?? 0
    node.position = (json["p"] as? NSNumber)?.intValue ?? 0
    if let box = rect(json["b"]) {
      let inPage = box.offsetBy(dx: offset.x, dy: offset.y)
      node.outerBox = device(inPage, ratio)
      node.visibleBox = device(inPage.intersection(clip), ratio)
      node.interactive = json["c"] != nil
    }
    if let c = json["c"] as? [String: Any] {
      var control = AnnotatedPage.Control()
      control.type = (c["type"] as? NSNumber)?.intValue ?? 31
      control.name = c["name"] as? String ?? ""
      control.value = c["value"] as? String
      control.placeholder = c["ph"] as? String ?? ""
      control.checked = c["checked"] as? Bool == true
      control.required = c["req"] as? Bool == true
      control.readOnly = c["ro"] as? Bool == true
      control.options = (c["opts"] as? [[String: Any]] ?? []).map { option in
        var o = AnnotatedPage.Control.Option()
        o.text = option["t"] as? String ?? ""
        o.selected = option["s"] as? Bool == true
        return o
      }
      node.control = control
    }
    node.children = (json["ch"] as? [[String: Any]] ?? []).map { self.node($0, offset: offset, clip: clip, ratio: ratio) }
    return node
  }

  // MARK: Page scripts (Dew's `dewx-content` world)

  /// The page's frames (its own and its same-site frames', with their offsets): each one's address and content box in
  /// the page's viewport (CSS pixels); the page's origin, viewport and device pixel ratio.
  static let listFrames = """
    const out = [];
    const walk = (doc, dx, dy) => {
      for (const f of doc.querySelectorAll('iframe, frame')) {
        const r = f.getBoundingClientRect(), s = getComputedStyle(f);
        const x = dx + r.left + f.clientLeft + (parseFloat(s.paddingLeft) || 0), y = dy + r.top + f.clientTop + (parseFloat(s.paddingTop) || 0);
        const w = f.clientWidth - (parseFloat(s.paddingLeft) || 0) - (parseFloat(s.paddingRight) || 0);
        const h = f.clientHeight - (parseFloat(s.paddingTop) || 0) - (parseFloat(s.paddingBottom) || 0);
        let inner = null;
        try { inner = f.contentDocument; } catch (e) {}
        if (inner) { walk(inner, x, y); continue; }
        if (f.src) out.push({ s: f.src, b: [x, y, Math.max(0, w), Math.max(0, h)] });
      }
    };
    walk(document, 0, 0);
    return { f: out, o: location.origin, w: innerWidth, h: innerHeight, r: devicePixelRatio || 1 };
    """

  /// One frame's content, walked as Chromium's page content has it: kinds, text, links, controls (a text field's value
  /// only as set or not, a password's left out), landmarks, labels; each element's box in the frame's viewport.
  static let readFrame = """
    const ids = new Map(); let next = 1, count = 0;
    const idOf = e => { if (!ids.has(e)) ids.set(e, next++); return ids.get(e); };
    const kinds = { H1: 5, H2: 5, H3: 5, H4: 5, H5: 5, H6: 5, P: 4, UL: 7, OL: 6, LI: 23, FORM: 8, TABLE: 10, TR: 21, TD: 11, TH: 11,
                    IMG: 9, A: 22, CANVAS: 26, VIDEO: 27, DIALOG: 29 };
    const sizes = { H1: 4, H2: 3, H3: 2, H4: 1, H5: 0, H6: 0 };
    const landmarks = { HEADER: 5, NAV: 6, MAIN: 8, ASIDE: 11, FOOTER: 12 };
    const landmarkRoles = { banner: 5, navigation: 6, search: 7, main: 8, complementary: 11, contentinfo: 12 };
    const aria = { button: 9, link: 110, checkbox: 14, radio: 141, tab: 164, menuitem: 124, menuitemcheckbox: 125, menuitemradio: 126,
                   option: 113, switch: 163, combobox: 209, listbox: 112, textbox: 170, searchbox: 153, slider: 155, spinbutton: 156,
                   treeitem: 180, region: 143 };
    const inline = new Set(['SPAN', 'B', 'I', 'EM', 'STRONG', 'SMALL', 'CODE', 'MARK', 'U', 'S', 'SUB', 'SUP', 'ABBR', 'TIME', 'FONT']);
    const skip = new Set(['SCRIPT', 'STYLE', 'NOSCRIPT', 'TEMPLATE', 'HEAD', 'META', 'LINK']);
    const clean = t => t.replace(/\\s+/g, ' ').trim();
    const box = e => { const r = e.getBoundingClientRect(); return [r.left, r.top, r.width, r.height]; };
    const typeOf = e => {
      if (e.tagName === 'SELECT') return e.multiple ? 13 : 12;
      if (e.tagName === 'TEXTAREA') return 32;
      if (e.tagName === 'BUTTON') return ({ submit: 17, reset: 18 })[e.type] || 16;
      const t = (e.type || 'text').toLowerCase();
      return ({ checkbox: 2, radio: 7, search: 8, number: 5, range: 28, button: 16, submit: 17, reset: 18, image: 19, hidden: 20,
                file: 21, color: 22 })[t] ?? 31;
    };
    const labelOf = e => {
      const by = e.getAttribute('aria-labelledby');
      if (by) { const t = clean(by.split(/\\s+/).map(id => (document.getElementById(id) || {}).textContent || '').join(' ')); if (t) return t; }
      const a = e.getAttribute('aria-label');
      return a ? clean(a) : null;
    };
    const control = e => {
      const type = typeOf(e), c = { type, name: e.name || '' };
      if (e.tagName === 'SELECT') {
        c.opts = Array.from(e.options).filter(o => !o.hidden).slice(0, 200).map(o => ({ t: clean(o.label || o.textContent || ''), s: o.selected }));
      } else if ([16, 17, 18].includes(type) && e.tagName === 'INPUT') {
        c.value = e.value || '';
      } else if (![2, 7, 16, 17, 18, 19, 21, 22].includes(type)) {
        c.value = e.value ? 'set' : '';
      }
      if (e.placeholder) c.ph = clean(e.placeholder);
      if (e.checked) c.checked = true;
      if (e.required) c.req = true;
      if (e.readOnly) c.ro = true;
      return c;
    };
    // An open shadow root's nodes are its host's children, and a slot's what's put in it, as Dew's page script walks them.
    const kids = e => {
      if (e.shadowRoot) return e.shadowRoot.childNodes;
      if (e.tagName === 'SLOT') { const a = e.assignedNodes({ flatten: true }); if (a.length) return a; }
      return e.childNodes;
    };
    const walk = (e, out) => {
      if (count > 5000) return;
      for (const child of kids(e)) {
        if (child.nodeType === 3) {
          const t = clean(child.textContent || '');
          if (t) { out.push({ k: 20, t }); count++; }
          continue;
        }
        if (child.nodeType !== 1 || skip.has(child.tagName)) continue;
        const s = getComputedStyle(child);
        if (child.hidden || s.display === 'none' || s.visibility === 'hidden') continue;
        const role = child.getAttribute('role');
        if (inline.has(child.tagName) && !role && !child.getAttribute('aria-label')) { walk(child, out); continue; }
        const n = { id: idOf(child), b: box(child) };
        count++;
        n.k = kinds[child.tagName] || 2;
        if (child.tagName in sizes) n.ts = sizes[child.tagName];
        if (child.tagName === 'A' && child.href) n.u = child.href;
        if (child.tagName === 'IMG') n.cap = clean(child.alt || '');
        if (['INPUT', 'SELECT', 'TEXTAREA', 'BUTTON'].includes(child.tagName) && child.type !== 'hidden') {
          n.k = 24;
          n.c = control(child);
          // A password set is left out, as Chromium does; an empty one reads as empty.
          if (child.type === 'password' && child.value) n.rd = 2;
          if (child.disabled) n.d = true;
        }
        if (child.tagName === 'LABEL' && child.control) n.lf = idOf(child.control);
        if (role && aria[role]) n.a = aria[role];
        // A role=checkbox / switch's state, as a checkbox's.
        if ((role === 'checkbox' || role === 'switch') && !n.c) n.c = { type: 2, name: '', checked: child.getAttribute('aria-checked') === 'true' };
        if (child.getAttribute('aria-disabled') === 'true') n.d = true;
        const landmark = landmarkRoles[role] || landmarks[child.tagName];
        if (landmark) n.r = [landmark];
        if (child.tagName === 'DIALOG' && child.open) n.k = 28;
        const label = labelOf(child);
        if (label) n.l = label;
        if (s.position === 'fixed') n.p = 3; else if (s.position === 'sticky') n.p = 4;
        const ch = [];
        if (n.k !== 24 || child.tagName === 'BUTTON') walk(child, ch);
        if (ch.length) n.ch = ch;
        out.push(n);
      }
    };
    const body = document.body || document.documentElement, ch = [];
    if (body) walk(body, ch);
    const active = document.activeElement && document.activeElement !== document.body ? idOf(document.activeElement) : null;
    return { o: location.origin, u: location.href, f: active, n: { k: 1, ch } };
    """

  /// `readFrame`, as JSON.
  static let readFrameJSON = "return JSON.stringify((() => {\n" + readFrame + "\n})());"
}
