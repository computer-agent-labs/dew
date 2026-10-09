// Renderer-side CefApp for Dew helper processes. Everything below is installed in each frame's main world only
// (never in extensions' isolated worlds).
//
// - window.dew.postMessage(name, body) → "dew.msg" process message → BrowserHandleDelegate.didReceiveScriptMessage
// - Dew user scripts (document start / end, all frames, Chrome match patterns) from the browser process
//   (extra_info at creation, "dew.scripts" updates later)
// - editable-focus tracking via CefRenderProcessHandler::OnFocusedNodeChanged (unspoofable) → "dew.focus"
// - media (audible / video / PiP) and page colours (theme-color, background, MIME type) → "dew.media" / "dew.colors".
//   The reporting functions are captured in closures and never exposed on window.
#include "helper_app.h"

#include <map>
#include <string>
#include <vector>

#include "include/cef_render_process_handler.h"
#include "include/cef_v8.h"

namespace dew {
namespace {

constexpr char kMsgScript[] = "dew.msg";
constexpr char kMsgFocus[] = "dew.focus";
constexpr char kMsgMedia[] = "dew.media";
constexpr char kMsgColors[] = "dew.colors";
constexpr char kMsgScripts[] = "dew.scripts";
constexpr char kMsgPopupTarget[] = "dew.popuptarget";

struct UserScript {
  std::string name;
  std::string source;
  bool start = false;
  bool all_frames = false;
  std::vector<std::string> matches;
};

struct BrowserData {
  int version = -1;
  std::vector<UserScript> scripts;
  int popup_target_tab = 0;  // hosted extension popup: chrome.tabs shims resolve to this tab
  int popup_target_window = 0;
  // The target is a private page (an off-the-record profile of its own, invisible to Chrome's tabs API): its URL and
  // title stand in for it.
  bool popup_target_private = false;
  std::string popup_target_url;
  std::string popup_target_title;
};

std::vector<UserScript> ParseScripts(CefRefPtr<CefListValue> list) {
  std::vector<UserScript> out;
  if (!list) {
    return out;
  }
  for (size_t i = 0; i < list->GetSize(); ++i) {
    CefRefPtr<CefDictionaryValue> d = list->GetDictionary(i);
    if (!d) {
      continue;
    }
    UserScript s;
    s.name = d->GetString("name");
    s.source = d->GetString("source");
    s.start = d->GetBool("start");
    s.all_frames = d->GetBool("allFrames");
    if (CefRefPtr<CefListValue> m = d->GetList("matches")) {
      for (size_t j = 0; j < m->GetSize(); ++j) {
        s.matches.push_back(m->GetString(j));
      }
    }
    out.push_back(std::move(s));
  }
  return out;
}

bool GlobMatch(const std::string& pattern, const std::string& text) {
  size_t p = 0, t = 0, star = std::string::npos, mark = 0;
  while (t < text.size()) {
    if (p < pattern.size() && pattern[p] == text[t]) {
      ++p;
      ++t;
    } else if (p < pattern.size() && pattern[p] == '*') {
      star = p++;
      mark = t;
    } else if (star != std::string::npos) {
      p = star + 1;
      t = ++mark;
    } else {
      return false;
    }
  }
  while (p < pattern.size() && pattern[p] == '*') {
    ++p;
  }
  return p == pattern.size();
}

// Chrome extension match patterns: "<all_urls>", "scheme://host/path" with '*' wildcards.
bool MatchesPattern(const std::string& pattern, const std::string& url) {
  size_t se = url.find("://");
  if (se == std::string::npos) {
    return false;
  }
  std::string scheme = url.substr(0, se);
  std::string rest = url.substr(se + 3);
  size_t slash = rest.find('/');
  std::string host = rest.substr(0, slash);
  std::string path = slash == std::string::npos ? "/" : rest.substr(slash);
  size_t at = host.find('@');
  if (at != std::string::npos) {
    host = host.substr(at + 1);
  }
  size_t colon = host.find(':');
  if (colon != std::string::npos) {
    host = host.substr(0, colon);
  }
  if (pattern == "<all_urls>") {
    return scheme == "http" || scheme == "https" || scheme == "file";
  }
  size_t pse = pattern.find("://");
  if (pse == std::string::npos) {
    return false;
  }
  std::string ps = pattern.substr(0, pse);
  std::string prest = pattern.substr(pse + 3);
  size_t pslash = prest.find('/');
  std::string phost = prest.substr(0, pslash);
  std::string ppath = pslash == std::string::npos ? "/*" : prest.substr(pslash);
  if (ps == "*") {
    if (scheme != "http" && scheme != "https") {
      return false;
    }
  } else if (ps != scheme) {
    return false;
  }
  if (phost != "*") {
    if (phost.rfind("*.", 0) == 0) {
      std::string base = phost.substr(2);
      bool sub = host.size() > base.size() + 1 && host.compare(host.size() - base.size() - 1, base.size() + 1, "." + base) == 0;
      if (host != base && !sub) {
        return false;
      }
    } else if (phost != host) {
      return false;
    }
  }
  return GlobMatch(ppath, path);
}

bool ScriptApplies(const UserScript& s, const std::string& url, bool is_main) {
  if (!is_main && !s.all_frames) {
    return false;
  }
  if (s.matches.empty()) {
    return url.rfind("http://", 0) == 0 || url.rfind("https://", 0) == 0;
  }
  for (const auto& m : s.matches) {
    if (MatchesPattern(m, url)) {
      return true;
    }
  }
  return false;
}

// Native functions backing the page bridges.
class Bridge : public CefV8Handler {
 public:
  bool Execute(const CefString& name,
               CefRefPtr<CefV8Value> object,
               const CefV8ValueList& arguments,
               CefRefPtr<CefV8Value>& retval,
               CefString& exception) override {
    CefRefPtr<CefV8Context> ctx = CefV8Context::GetCurrentContext();
    CefRefPtr<CefFrame> frame = ctx ? ctx->GetFrame() : nullptr;
    retval = CefV8Value::CreateUndefined();
    if (!frame) {
      return true;
    }
    auto str = [&](size_t i) -> std::string {
      if (arguments.size() <= i || !arguments[i]) {
        return std::string();
      }
      CefRefPtr<CefV8Value> v = arguments[i];
      if (v->IsString()) {
        return v->GetStringValue();
      }
      if (v->IsUndefined() || v->IsNull()) {
        return std::string();
      }
      if (v->IsBool()) {
        return v->GetBoolValue() ? "true" : "false";
      }
      // Objects / numbers: JSON.stringify in the page context.
      CefRefPtr<CefV8Value> json = ctx->GetGlobal()->GetValue("JSON");
      CefRefPtr<CefV8Value> stringify = json ? json->GetValue("stringify") : nullptr;
      if (stringify && stringify->IsFunction()) {
        CefRefPtr<CefV8Value> r = stringify->ExecuteFunction(json, {v});
        if (r && r->IsString()) {
          return r->GetStringValue();
        }
      }
      return std::string();
    };
    const std::string n = name.ToString();
    if (n == "postMessage") {
      CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(kMsgScript);
      msg->GetArgumentList()->SetString(0, str(0));
      msg->GetArgumentList()->SetString(1, str(1));
      frame->SendProcessMessage(PID_BROWSER, msg);
    } else if (n == "media") {
      std::string bits = str(0);
      CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(kMsgMedia);
      msg->GetArgumentList()->SetBool(0, bits.size() > 0 && bits[0] == '1');
      msg->GetArgumentList()->SetBool(1, bits.size() > 1 && bits[1] == '1');
      msg->GetArgumentList()->SetBool(2, bits.size() > 2 && bits[2] == '1');
      frame->SendProcessMessage(PID_BROWSER, msg);
    } else if (n == "colors") {
      CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(kMsgColors);
      msg->GetArgumentList()->SetString(0, str(0));
      msg->GetArgumentList()->SetString(1, str(1));
      msg->GetArgumentList()->SetString(2, str(2));
      msg->GetArgumentList()->SetString(3, str(3));
      msg->GetArgumentList()->SetString(4, str(4));
      frame->SendProcessMessage(PID_BROWSER, msg);
    }
    return true;
  }

 private:
  IMPLEMENT_REFCOUNTING(Bridge);
};

// Tracks media elements through capture-phase listeners (no prototype patching). Reports
// "<audible><hasVideo><inPiP>" when it changes. WebAudio-only sound is not detected (documented gap).
const char kMediaObserver[] = R"JS((function (report) {
  let last = '', pending = false;
  const known = new Set();
  const compute = () => {
    pending = false;
    let audible = false, video = false;
    const els = new Set(known);
    document.querySelectorAll('video,audio').forEach(e => els.add(e));
    for (const el of els) {
      if (!el.isConnected) { known.delete(el); continue; }
      const playing = !el.paused && !el.ended && el.readyState > 1;
      if (playing && !el.muted && el.volume > 0) audible = true;
      if (el.tagName === 'VIDEO' && el.readyState > 0 && playing && !el.disablePictureInPicture) video = true;
    }
    if (webAudioAudible) audible = true;
    const pip = !!document.pictureInPictureElement;
    const bits = (audible ? '1' : '0') + (video ? '1' : '0') + (pip ? '1' : '0');
    if (bits !== last) { last = bits; report(bits); }
  };
  const schedule = () => { if (!pending) { pending = true; setTimeout(compute, 50); } };
  // Web Audio: tap every node connected to a context's destination with an analyser (not connected onward, so it
  // changes nothing audible) and poll the output level while a context runs — like Chrome's audible indicator,
  // which follows actual output power, not merely a running context.
  let webAudioAudible = false, poll = 0;
  const taps = [];  // {ctx, analyser}: WeakRefs
  const buf = new Float32Array(256);
  const measure = () => {
    let any = false, live = 0;
    for (let i = taps.length - 1; i >= 0; i--) {
      const t = taps[i], ctx = t.ctx.deref(), analyser = t.analyser.deref();
      if (!ctx || !analyser || ctx.state === 'closed') { taps.splice(i, 1); continue; }
      live++;
      if (ctx.state !== 'running') continue;
      analyser.getFloatTimeDomainData(buf);
      let peak = 0;
      for (let j = 0; j < buf.length; j++) { const v = Math.abs(buf[j]); if (v > peak) peak = v; }
      if (peak > 0.001) any = true;
    }
    if (any !== webAudioAudible) { webAudioAudible = any; schedule(); }
    if (!live) { clearInterval(poll); poll = 0; }
  };
  try {
    const AN = window.AudioNode, AD = window.AudioDestinationNode;
    if (AN && AD && !AN.prototype.connect.__dewTap) {
      const connect = AN.prototype.connect;
      const tapped = new WeakMap();
      const wrapped = function (dest, ...rest) {
        const r = connect.call(this, dest, ...rest);
        try {
          if (dest instanceof AD && dest.context && dest.context.createAnalyser) {
            const ctx = dest.context;
            let a = tapped.get(ctx);
            if (!a) {
              a = ctx.createAnalyser(); a.fftSize = 256;
              tapped.set(ctx, a);
              taps.push({ ctx: new WeakRef(ctx), analyser: new WeakRef(a) });  // never keeps a context alive
              if (!poll) poll = setInterval(measure, 400);
            }
            connect.call(this, a);
          }
        } catch (e) {}
        return r;
      };
      wrapped.__dewTap = true;
      Object.defineProperty(AN.prototype, 'connect', { value: wrapped, configurable: true, writable: true });
    }
  } catch (e) {}
  const onEvent = e => { if (e.target instanceof HTMLMediaElement) known.add(e.target); schedule(); };
  for (const t of ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied', 'loadeddata',
                   'enterpictureinpicture', 'leavepictureinpicture']) {
    document.addEventListener(t, onEvent, true);
  }
  window.addEventListener('pagehide', () => { if (last && last !== '000') { last = '000'; report('000'); } });
}))JS";

// theme-color (media-aware), computed page background and MIME type for the "Magic" theme, the width of a scrollbar in
// CSS px (left out of the top bar band's measurement; negative when it's on the left; fixed under a resize, so resizing
// alone reports nothing), and whether the page is scrolled to its top ("1" / "0"): the page's top colour is
// the top of the document (WebKit), so the engine samples only there.
const char kColorObserver[] = R"JS((function (report) {
  let ctx = null, last = null, timer = 0, atTop = true;
  // The document scrolls in the viewport, or in a viewport-sized body (html overflow hidden). Cheap: run on every scroll.
  const isAtTop = () => scrollY <= 0.5 && (!document.body || document.body.scrollTop <= 0.5);
  const norm = c => {
    if (!c) return '';
    ctx = ctx || document.createElement('canvas').getContext('2d');
    if (!ctx) return '';
    ctx.fillStyle = '#000000'; ctx.fillStyle = c; return String(ctx.fillStyle);
  };
  const theme = () => {
    for (const m of document.querySelectorAll('meta[name="theme-color" i]')) {
      const media = m.getAttribute('media');
      if (!media || matchMedia(media).matches) return norm(m.getAttribute('content'));
    }
    return '';
  };
  const bg = () => {
    for (const el of [document.body, document.documentElement]) {
      if (!el) continue;
      const c = getComputedStyle(el).backgroundColor;
      if (c && c !== 'rgba(0, 0, 0, 0)' && c !== 'transparent') return norm(c);
    }
    // No background of its own: the default canvas (white; Chromium's dark canvas for a dark-scheme page), like
    // WebKit's underPageBackgroundColor, rather than none (the Magic theme then kept the previous page's colour).
    const dark = matchMedia('(prefers-color-scheme: dark)').matches &&
      /dark/.test(getComputedStyle(document.documentElement).colorScheme || '');
    return dark ? '#121212' : '#ffffff';
  };
  // The document can scroll with a scrollbar along the page's edge: the viewport (not hidden), or a viewport-wide body.
  const overlayScrollbar = () => {
    const root = document.documentElement, body = document.body;
    const rs = getComputedStyle(root);
    if (rs.scrollbarWidth === 'none') return false;
    if (!/hidden|clip/.test(rs.overflowY) && (document.scrollingElement || root).scrollHeight > innerHeight + 1) return true;
    if (!body) return false;
    const bs = getComputedStyle(body);
    return bs.scrollbarWidth !== 'none' && /auto|scroll|overlay/.test(bs.overflowY) && body.scrollHeight > body.clientHeight + 1 &&
      body.clientWidth >= innerWidth - 20;
  };
  const gutter = () => {
    const root = document.documentElement;
    if (!root || !innerWidth) return 0;
    let g = Math.max(0, innerWidth - root.clientWidth);
    // An overlay scrollbar takes no room but shows over the page's edge for a moment after each scroll (also at the top,
    // when the page is sampled again): left out too where one can show.
    if (!g && overlayScrollbar()) g = 16;
    return getComputedStyle(root).direction === 'rtl' ? -g : g;
  };
  const send = () => {
    if (timer) { clearTimeout(timer); timer = 0; }
    atTop = isAtTop();
    const v = [theme(), bg(), document.contentType || '', String(gutter()), atTop ? '1' : '0'];
    // Header-only theme changes need a new native top-strip sample even when body/theme-color stay the same.
    // Compare visible styles instead of sending every DOM mutation (feeds and clocks can change continuously).
    // Scrolled away from the top, what's under the top edge isn't the page's top: nothing to compare.
    const top = [];
    if (atTop) for (const fraction of [0.05, 0.25, 0.5, 0.75, 0.95]) {
      let el = document.elementFromPoint(innerWidth * fraction, 1);
      while (el) {
        const s = getComputedStyle(el);
        top.push(el.tagName, el.getAttribute('src') || '', el.complete, el.naturalWidth, s.backgroundColor, s.backgroundImage,
          s.color, s.opacity, s.borderTopColor, s.borderTopWidth, s.filter, s.transform);
        el = el.parentElement;
      }
    }
    const k = v.join('|') + '|' + top.join('|');
    if (k !== last) { last = k; report(v[0], v[1], v[2], v[3], v[4]); }
  };
  const later = () => { if (!timer) timer = setTimeout(send, 250); };
  const start = () => {
    send();
    try {
      new MutationObserver(later).observe(document.documentElement,
        // Sites also switch themes through custom attributes, e.g. data-theme / data-color-mode.
        { subtree: true, childList: true, characterData: true, attributes: true });
    } catch (e) {}
    matchMedia('(prefers-color-scheme: dark)').addEventListener('change', later);
    document.addEventListener('load', later, true);
    document.addEventListener('transitionend', later, true);
    document.addEventListener('animationend', later, true);
    // Leaving or reaching the top is reported at once (a capture already under way must not be taken for the top);
    // other scrolls only compare a boolean.
    // Captured on the document: also a scrolling body's events, which don't reach the window.
    document.addEventListener('scroll', () => { if (isAtTop() !== atTop) send(); }, { passive: true, capture: true });
    // Back / forward from the back-forward cache shows this page again without a load: report it afresh.
    window.addEventListener('pageshow', e => { if (e.persisted) { last = null; send(); } });
    window.addEventListener('resize', later);
  };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', start, { once: true });
  else start();
  window.addEventListener('load', later, { once: true });
}))JS";

// Hosted extension action popup: the popup lives in its own (hidden) Chrome window, so "current window" would
// resolve to the popup itself. Resolve currentWindow / lastFocusedWindow queries to the Dew tab the popup
// was opened for (Chrome returns undefined from tabs.getCurrent() in real popups).
const char kPopupShim[] = R"JS((function (T) {
  // Hosted extension popups are not attached to a tab: "current window" would be the popup's own window. The engine
  // makes the target tab's window Chrome's last-focused normal window right before opening the popup, so the target is
  // resolved once, eagerly, through the real APIs (real Chrome tab/window ids).
  // Extension bindings (chrome.tabs) are installed after CEF's OnContextCreated: retry on the next tasks, which
  // still run before the popup's own scripts (they are loaded from the extension package).
  let tries = 0;
  const install = () => {
  if (typeof chrome === 'undefined' || !chrome.tabs) { if (++tries < 200) setTimeout(install, 0); return; }
  if (chrome.tabs.__dewShim) return;
  const tabs = chrome.tabs, wins = chrome.windows;
  const query = tabs.query.bind(tabs);
  // A private page lives in an off-the-record profile of its own: Chrome's tabs / windows APIs only show extensions
  // their profile's primary incognito profile, so the page isn't among the tabs the popup can see. Stand in for it
  // (URL, title, incognito) instead of resolving to another window's tab; APIs that need the real tab (sendMessage,
  // scripting) can't reach it.
  const P = T && T.privatePage ? T.privatePage : null;
  const NONE = typeof tabs.TAB_ID_NONE === 'number' ? tabs.TAB_ID_NONE : -1;
  const NOWIN = wins && typeof wins.WINDOW_ID_NONE === 'number' ? wins.WINDOW_ID_NONE : -1;
  const privateTab = () => ({ id: NONE, index: 0, windowId: NOWIN, openerTabId: undefined, highlighted: true, active: true,
    selected: true, pinned: false, audible: false, discarded: false, autoDiscardable: true, frozen: false, groupId: -1,
    mutedInfo: { muted: false }, incognito: true, url: P.url, pendingUrl: undefined, title: P.title, status: 'complete',
    width: innerWidth, height: innerHeight, lastAccessed: Date.now() });
  const privateWindow = o => Object.assign({ id: NOWIN, focused: true, incognito: true, alwaysOnTop: false, type: 'normal',
    state: 'normal' }, o && o.populate ? { tabs: [privateTab()] } : {});
  const getLastFocused = wins && wins.getLastFocused ? wins.getLastFocused.bind(wins) : null;
  const getWin = wins && wins.get ? wins.get.bind(wins) : null;
  // CEF's toolbar-less Chrome-style windows are Chrome "popup" windows, so both types count; never the popup's own.
  const getCurrent = wins && wins.getCurrent ? wins.getCurrent.bind(wins) : null;
  const target = (async () => {
    if (!getLastFocused || P) return null;
    try {
      const own = getCurrent ? await getCurrent().then(w => w.id, () => null) : null;
      const w = await getLastFocused({ windowTypes: ['normal', 'popup'] });
      return w && w.id !== own ? w.id : null;
    } catch (e) { return null; }
  })();
  const wrap = fn => function (...args) {
    const cb = typeof args[args.length - 1] === 'function' ? args.pop() : null;
    const p = fn.apply(this, args);
    if (cb) { p.then(r => cb(r), () => cb(undefined)); return undefined; }
    return p;
  };
  const define = (obj, name, value) => {
    try { Object.defineProperty(obj, name, { value, configurable: true, writable: true }); }
    catch (e) { try { obj[name] = value; } catch (e2) {} }
  };
  define(tabs, 'query', wrap(async function (q) {
    q = Object.assign({}, q || {});
    if (P && (q.currentWindow === true || q.lastFocusedWindow === true || q.windowId === NOWIN)) {
      return q.active === false || q.incognito === false ? [] : [privateTab()];
    }
    if (q.currentWindow === true || q.lastFocusedWindow === true) {
      const w = await target;
      if (w !== null) { delete q.currentWindow; delete q.lastFocusedWindow; q.windowId = w; }
    }
    return query(q);
  }));
  define(tabs, 'getCurrent', wrap(async function () { return undefined; }));
  if (P && tabs.get) {
    const get = tabs.get.bind(tabs);
    define(tabs, 'get', wrap(async function (id) { return id === NONE ? privateTab() : get(id); }));
  }
  if (getWin) {
    const current = wrap(async function (o) {
      if (P) return privateWindow(o);
      const w = await target;
      return w !== null ? getWin(w, o || {}) : getLastFocused(o || {});
    });
    define(wins, 'getCurrent', current);
    define(wins, 'getLastFocused', current);
  }
  define(tabs, '__dewShim', true);
  };
  install();
}))JS";

class HelperApp : public CefApp, public CefRenderProcessHandler {
 public:
  CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override { return this; }

  void OnBrowserCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefDictionaryValue> extra_info) override {
    BrowserData& d = browsers_[browser->GetIdentifier()];
    if (extra_info) {
      if (extra_info->HasKey("scriptsVersion")) {
        d.version = extra_info->GetInt("scriptsVersion");
      }
      d.scripts = ParseScripts(extra_info->GetList("scripts"));
      if (extra_info->HasKey("popupTargetTab")) {
        d.popup_target_tab = extra_info->GetInt("popupTargetTab");
        d.popup_target_window = extra_info->GetInt("popupTargetWindow");
      }
      if (extra_info->HasKey("popupTargetPrivate")) {
        d.popup_target_private = extra_info->GetBool("popupTargetPrivate");
        d.popup_target_url = extra_info->GetString("popupTargetURL").ToString();
        d.popup_target_title = extra_info->GetString("popupTargetTitle").ToString();
      }
    }
  }

  void OnBrowserDestroyed(CefRefPtr<CefBrowser> browser) override { browsers_.erase(browser->GetIdentifier()); }

  void OnContextCreated(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) override {
    // CEF calls this for every script context of a frame: the page's main world and each isolated world (extension
    // content scripts, DevTools / CDP worlds), which share the DOM but have their own globals. The bridge, observers
    // and Dew user scripts belong to the page's main world only: an isolated-world copy would expose
    // window.dew to extensions and duplicate every script (e.g. two password scripts on one form).
    if (!IsMainWorld(frame, context)) {
      return;
    }
    CefRefPtr<CefV8Value> global = context->GetGlobal();
    const std::string url = frame->GetURL().ToString();
    const bool is_main = frame->IsMain();
    const bool is_web = url.rfind("http://", 0) == 0 || url.rfind("https://", 0) == 0 || url.rfind("file://", 0) == 0;

    CefRefPtr<Bridge> bridge = new Bridge();
    // window.dew.postMessage(name, body)
    CefRefPtr<CefV8Value> dew = CefV8Value::CreateObject(nullptr, nullptr);
    dew->SetValue("postMessage", CefV8Value::CreateFunction("postMessage", bridge),
                      static_cast<cef_v8_propertyattribute_t>(V8_PROPERTY_ATTRIBUTE_READONLY | V8_PROPERTY_ATTRIBUTE_DONTDELETE));
    global->SetValue("dew", dew,
                     static_cast<cef_v8_propertyattribute_t>(V8_PROPERTY_ATTRIBUTE_READONLY | V8_PROPERTY_ATTRIBUTE_DONTENUM |
                                                             V8_PROPERTY_ATTRIBUTE_DONTDELETE));

    if (is_web) {
      RunWithFunction(context, kMediaObserver, CefV8Value::CreateFunction("media", bridge));
      if (is_main) {
        RunWithFunction(context, kColorObserver, CefV8Value::CreateFunction("colors", bridge));
      }
    }

    auto it = browsers_.find(browser->GetIdentifier());
    if (it == browsers_.end()) {
      return;
    }
    if (it->second.popup_target_tab > 0 && url.rfind("chrome-extension://", 0) == 0) {
      CefRefPtr<CefV8Value> target = CefV8Value::CreateObject(nullptr, nullptr);
      target->SetValue("tab", CefV8Value::CreateInt(it->second.popup_target_tab), V8_PROPERTY_ATTRIBUTE_NONE);
      if (it->second.popup_target_private) {
        CefRefPtr<CefV8Value> page = CefV8Value::CreateObject(nullptr, nullptr);
        page->SetValue("url", CefV8Value::CreateString(it->second.popup_target_url), V8_PROPERTY_ATTRIBUTE_NONE);
        page->SetValue("title", CefV8Value::CreateString(it->second.popup_target_title), V8_PROPERTY_ATTRIBUTE_NONE);
        target->SetValue("privatePage", page, V8_PROPERTY_ATTRIBUTE_NONE);
      }
      RunWithFunction(context, kPopupShim, target);
    }
    for (const auto& s : it->second.scripts) {
      if (!ScriptApplies(s, url, is_main)) {
        continue;
      }
      std::string code = s.start ? s.source
                                 : "(function(){const run=function(){\n" + s.source +
                                       "\n};if(document.readyState==='loading'){document.addEventListener('DOMContentLoaded',run,{once:true});}else{run();}})();";
      CefRefPtr<CefV8Value> ret;
      CefRefPtr<CefV8Exception> exc;
      context->Eval(code, "dew-user-script://" + s.name, 1, ret, exc);
    }
  }

  void OnFocusedNodeChanged(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, CefRefPtr<CefDOMNode> node) override {
    if (!frame) {
      return;
    }
    bool editable = false;
    if (node && node->IsElement()) {
      const std::string id = node->GetElementAttribute("id").ToString();
      if (id != "dew-focus-handler") {
        if (node->IsEditable()) {
          editable = true;
        } else if (node->IsFormControlElement()) {
          switch (node->GetFormControlElementType()) {
            case DOM_FORM_CONTROL_TYPE_SELECT_ONE:
            case DOM_FORM_CONTROL_TYPE_SELECT_MULTIPLE:
            case DOM_FORM_CONTROL_TYPE_TEXT_AREA:
              editable = true;
              break;
            default:
              break;
          }
        }
      }
    }
    const std::string key = frame->GetIdentifier().ToString();
    auto it = focus_.find(key);
    if (it != focus_.end() && it->second == editable) {
      return;
    }
    focus_[key] = editable;
    CefRefPtr<CefProcessMessage> msg = CefProcessMessage::Create(kMsgFocus);
    msg->GetArgumentList()->SetBool(0, editable);
    frame->SendProcessMessage(PID_BROWSER, msg);
  }

  bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser,
                                CefRefPtr<CefFrame> frame,
                                CefProcessId source_process,
                                CefRefPtr<CefProcessMessage> message) override {
    const std::string name = message->GetName().ToString();
    if (name == kMsgScripts) {
      BrowserData& d = browsers_[browser->GetIdentifier()];
      CefRefPtr<CefListValue> args = message->GetArgumentList();
      const int version = args->GetInt(0);
      if (version > d.version) {
        d.version = version;
        d.scripts = ParseScripts(args->GetList(1));
      }
      return true;
    }
    if (name == kMsgPopupTarget) {
      BrowserData& d = browsers_[browser->GetIdentifier()];
      d.popup_target_tab = message->GetArgumentList()->GetInt(0);
      d.popup_target_window = message->GetArgumentList()->GetInt(1);
      return true;
    }
    return false;
  }

 private:
  // CefFrame::GetV8Context() is the frame's main-world context (blink MainWorldScriptContext); CEF exposes no world
  // id, so a context is the main world iff it is that context. During the main world's own creation the context is
  // already registered, so the comparison holds there too.
  static bool IsMainWorld(CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) {
    if (!frame || !context) {
      return false;
    }
    CefRefPtr<CefV8Context> main = frame->GetV8Context();
    return main && main->IsValid() && main->IsSame(context);
  }

  static void RunWithFunction(CefRefPtr<CefV8Context> context, const char* factory, CefRefPtr<CefV8Value> fn) {
    CefRefPtr<CefV8Value> f;
    CefRefPtr<CefV8Exception> exc;
    if (context->Eval(factory, "dew-internal://observer", 1, f, exc) && f && f->IsFunction()) {
      f->ExecuteFunction(nullptr, {fn});
    }
  }

  std::map<int, BrowserData> browsers_;
  std::map<std::string, bool> focus_;
  IMPLEMENT_REFCOUNTING(HelperApp);
};

}  // namespace

CefRefPtr<CefApp> CreateHelperApp() {
  return new HelperApp();
}

}  // namespace dew
