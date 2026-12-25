import DewCore
import Foundation
import WebKit

/// The page side of one extension, Chromium's, on a WebKit page. First in every content-script list of the copy WebKit
/// loads (`WebKitExtensionClone`), in the extension's content-script world: `chrome` and `browser` become an object of
/// Dew's (an attribute such as `chrome.storage` can't be reassigned on WebKit's), whose messaging and storage go to
/// Chromium's copy through Dew (`dewExtension`, a reply handler in that world; `WebKitExtensionBridge`), and whose
/// `id`, `getURL`, `getManifest`, `i18n` and `dom` stay WebKit's (the same folder, the same id). Each document names
/// itself with a token (`frame`), which Dew maps to the frame and document ids Chromium's copy sees.
///
/// What Dew sends the page comes in through `__dewBridge.dispatch` (`connect`, `message`, `disconnect`, `storage`).
///
/// The same file runs in the extension's own pages that a page frames (an inline menu at `chrome-extension://<id>/`):
/// the clone loads it first in each web-accessible page (`WebKitExtensionClone.withFrameShim`). There it reaches Dew by
/// the page-world handler (`WebKitExtensionBridge.frameHandlerName`), which answers into the frame (a `reply`), and only
/// messaging, storage and `tabs.getCurrent` are Dew's: the rest of `chrome` stays WebKit's, without native messaging.
enum WebKitExtensionShim {
  static let fileName = "dew-extension-bridge.js"

  static let source = #"""
(() => {
  if (globalThis.__dewBridge) return;
  // WebKit's namespace in this world; in one WebKit never set up (a page open before the extension loaded, which Dew
  // injects into for scripting.executeScript), what it would have given, from Dew: the id, the base address, the
  // manifest, the locale's messages and whether the page is private (`__dewNamespace`, an argument of Dew's call).
  const standInNamespace = (n) => {
    const getURL = (path) => new URL(String(path == null ? '' : path), n.base).href;
    const getMessage = (name, substitutions) => {
      const key = String(name);
      if (key === '@@extension_id') return n.id;
      if (key === '@@ui_locale') return n.uiLocale;
      if (key === '@@bidi_dir') return 'ltr';
      if (key === '@@bidi_reversed_dir') return 'rtl';
      if (key === '@@bidi_start_edge') return 'left';
      if (key === '@@bidi_end_edge') return 'right';
      const entry = n.messages[key.toLowerCase()];
      if (!entry || typeof entry.message !== 'string') return '';
      const values = substitutions == null ? [] : (Array.isArray(substitutions) ? substitutions : [substitutions]).map(String);
      const fill = (text) => text.replace(/\$(\d)/g, (all, d) => values[Number(d) - 1] ?? '');
      const placeholders = {};
      for (const [k, v] of Object.entries(entry.placeholders || {})) placeholders[k.toLowerCase()] = v;
      return entry.message
        .replace(/\$([A-Za-z0-9_@]+)\$/g, (all, k) => placeholders[k.toLowerCase()] ? fill(String(placeholders[k.toLowerCase()].content || '')) : all)
        .replace(/\$(\d)/g, (all, d) => values[Number(d) - 1] ?? '')
        .replace(/\$\$/g, '$');
    };
    return {
      runtime: { id: n.id, getURL, getManifest: () => JSON.parse(JSON.stringify(n.manifest)) },
      i18n: { getMessage, getUILanguage: () => n.uiLocale.replace(/_/g, '-') },
      extension: { inIncognitoContext: !!n.incognito },
    };
  };
  const given = typeof __dewNamespace === 'string' ? JSON.parse(__dewNamespace) : null;
  const real = globalThis.chrome || globalThis.browser || (given && standInNamespace(given));
  if (!real || !real.runtime) return;
  // The extension's own page in a frame (content scripts never run at its address). One at the top of a WebKit page is
  // Chromium's (Dew opens it there), so this does nothing for it.
  const ownFrame = location.protocol === 'chrome-extension:';
  if (ownFrame && window === window.top) return;
  // WebKit has `requestIdleCallback`, but released versions leave it off, and an extension written for Chromium calls it
  // without a check: a timer's, with the 50 ms an idle period has at most. In a content script's own world the page
  // never sees it.
  if (typeof globalThis.requestIdleCallback !== 'function') {
    globalThis.requestIdleCallback = (callback) => setTimeout(() => {
      const start = performance.now();
      callback({ didTimeout: false, timeRemaining: () => Math.max(0, 50 - (performance.now() - start)) });
    }, 1);
    globalThis.cancelIdleCallback = (id) => clearTimeout(id);
  }
  // An extension frame's handler: each call names itself, and its answer comes back as a `reply` (the handler has no
  // reply of its own). Kept once found: the extension's own scripts run after, whatever they do to `webkit`.
  const replies = new Map();
  let calls = 0;
  let frameReplying = null;
  const frameHandlerNow = () => {
    if (frameReplying) return frameReplying;
    const found = globalThis.webkit && globalThis.webkit.messageHandlers && globalThis.webkit.messageHandlers.dewExtensionFrame;
    if (!found) return null;
    frameReplying = { postMessage: (message) => new Promise((resolve, reject) => {
      const id = String(++calls);
      replies.set(id, { resolve, reject });
      found.postMessage(Object.assign({}, message, { call: id }));
    }) };
    return frameReplying;
  };
  if (ownFrame) frameHandlerNow();
  // Dew's handler, looked up at each call: WebKit runs an extension's content scripts and frames only where Dew serves
  // it, but can start them a moment before Dew's handler is there (a page the extension opens as it installs, a frame in
  // a page's first moments). Calls wait for it, up to 5 s, in order; never WebKit's own runtime, which has no tabs.
  const handlerNow = () => ownFrame ? frameHandlerNow()
    : globalThis.webkit && globalThis.webkit.messageHandlers && globalThis.webkit.messageHandlers.dewExtension;
  // A held call's promise is the reply's (Dew's handler answers each call), settled once the call goes.
  const waiting = [];
  let waitingSince = 0;
  const flush = () => {
    const now = handlerNow();
    if (now) {
      while (waiting.length) { const held = waiting.shift(); held.resolve(now.postMessage(held.message)); }
      return;
    }
    if (Date.now() - waitingSince > 5000) {
      while (waiting.length) waiting.shift().reject(new Error("This page isn't connected to its extensions."));
      return;
    }
    setTimeout(flush, 50);
  };
  const handler = { postMessage: (message) => {
    const now = handlerNow();
    if (now && !waiting.length) return now.postMessage(message);
    return new Promise((resolve, reject) => {
      if (!waiting.length) { waitingSince = Date.now(); setTimeout(flush, 50); }
      waiting.push({ message, resolve, reject });
    });
  } };
  const hex = () => Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, '0')).join('').toUpperCase();
  const frame = hex();
  const top = (() => { try { return window === window.top; } catch (e) { return false; } })();
  const parentTop = (() => { try { return !top && window.parent === window.top; } catch (e) { return false; } })();
  const call = (op, args) => handler.postMessage(Object.assign({ op, frame, top, parentTop, url: location.href, origin: location.origin }, args || {}));
  // What arrives from Chromium's copy, with its dynamic addresses made this copy's. Chrome serves a resource the manifest
  // marks `use_dynamic_url` at a per-session GUID host (`runtime.getURL` gives it there); WebKit's copy answers only at
  // the extension's id. A GUID host is taken as this extension's once it comes with the path of one of those resources;
  // from then on a string that is, or starts with, an address at that host (its origin alone too) names the copy's.
  // Anything else passes untouched.
  const ownOrigin = 'chrome-extension://' + real.runtime.id;
  const dynamicResources = (() => {
    try {
      const glob = (g) => new RegExp('^' + String(g).replace(/^\//, '').split('*').map((s) => s.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('.*') + '$');
      return (real.runtime.getManifest().web_accessible_resources || [])
        .filter((e) => e && typeof e === 'object' && e.use_dynamic_url === true).flatMap((e) => e.resources || []).map(glob);
    } catch (e) { return []; }
  })();
  const knownHosts = new Set();
  let lastKnownHost = null;
  const guidAddress = /chrome-extension:\/\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\/([^"?#\\]*)/gi;
  const leading = /^chrome-extension:\/\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})(?=$|[\/?#])/i;
  let rewrites = 0;
  const decode = (text) => {
    if (text === null || text === undefined) return undefined;
    if (dynamicResources.length && text.includes('chrome-extension://')) {
      for (const m of text.matchAll(guidAddress)) {
        if (dynamicResources.some((r) => r.test(m[2]))) { knownHosts.add(m[1].toLowerCase()); lastKnownHost = m[1].toLowerCase(); }
      }
    }
    if (!knownHosts.size) return JSON.parse(text);
    return JSON.parse(text, (key, value) => {
      if (typeof value !== 'string') return value;
      const m = value.match(leading);
      if (!m || !knownHosts.has(m[1].toLowerCase())) return value;
      rewrites += 1;
      return ownOrigin + value.slice(m[0].length);
    });
  };
  // What goes to Chromium's copy, the other way: an address of one of those resources at this copy's id goes at the
  // dynamic host last seen (Chrome serves it only there), and the bare own origin with it when the same payload holds one.
  const isDynamicAddress = (s) => {
    if (!s.startsWith(ownOrigin + '/')) return false;
    const path = s.slice(ownOrigin.length + 1).split(/[?#]/)[0];
    return dynamicResources.some((r) => r.test(path));
  };
  let reverseRewrites = 0;
  const encode = (value) => {
    const plain = value === undefined ? null : value;
    if (!lastKnownHost) return JSON.stringify(plain);
    let paired = false;
    JSON.stringify(plain, (key, v) => { if (typeof v === 'string' && isDynamicAddress(v)) paired = true; return v; });
    if (!paired) return JSON.stringify(plain);
    return JSON.stringify(plain, (key, v) => {
      if (typeof v !== 'string' || !(isDynamicAddress(v) || v === ownOrigin || v === ownOrigin + '/')) return v;
      reverseRewrites += 1;
      return 'chrome-extension://' + lastKnownHost + v.slice(ownOrigin.length);
    });
  };
  let lastError;
  const withLastError = (error, fn) => { lastError = error; try { fn(); } finally { lastError = undefined; } };
  const settle = (promise, callback) => {
    if (typeof callback !== 'function') return promise;
    promise.then((value) => withLastError(undefined, () => callback(value)),
                 (error) => withLastError({ message: String((error && error.message) || error) }, () => callback()));
  };
  const event = () => {
    const fs = new Set();
    return { fs, addListener: (f) => { fs.add(f); }, removeListener: (f) => { fs.delete(f); }, hasListener: (f) => fs.has(f),
             hasListeners: () => fs.size > 0 };
  };
  const fire = (target, ...args) => { for (const f of [...target.fs]) { try { f(...args); } catch (e) { console.error(e); } } };
  // Storage changes: Dew sends them only to documents that listen (a change can be megabytes), so this document says
  // when its first listener comes (on `storage.onChanged` or an area's) and when its last goes.
  let storageListeners = 0;
  // Said at once (before any call the script makes next), with when: changes Dew got from then on reach the listener,
  // as in Chrome a listener hears every change made after addListener returns.
  const tellStorage = (on) => { try { Promise.resolve(call('storageListen', { on, since: Date.now() })).catch(() => {}); } catch (e) {} };
  const storageEvent = () => {
    const e = event();
    e.addListener = (f) => {
      if (typeof f !== 'function' || e.fs.has(f)) return;
      e.fs.add(f);
      if (storageListeners++ === 0) tellStorage(true);
    };
    e.removeListener = (f) => {
      if (e.fs.delete(f) && --storageListeners === 0) tellStorage(false);
    };
    return e;
  };
  // What Dew sent this document, by kind (a test's look).
  const received = {};
  const onMessage = event(), onConnect = event(), onChanged = storageEvent();
  const areaChanged = { local: storageEvent(), sync: storageEvent(), session: storageEvent(), managed: storageEvent() };

  // Ports: this page's ends, by key (a key the page makes for its own, Dew's for one the extension opened).
  const ports = new Map();
  const makePort = (key, name, sender) => {
    const port = {
      name, sender, onMessage: event(), onDisconnect: event(),
      postMessage(message) {
        if (!ports.has(key)) throw new Error('Attempting to use a disconnected port object');
        call('portPost', { port: key, data: encode(message) });
      },
      disconnect() { if (ports.delete(key)) call('portClose', { port: key }); },
    };
    ports.set(key, port);
    return port;
  };
  // One-time messages the extension sent this page (tabs.sendMessage), waiting for their message; then, those a listener
  // will answer later.
  const oneTime = new Map();
  const answering = new Set();

  const runtime = {
    get id() { return real.runtime.id; },
    getURL: (path) => real.runtime.getURL(path),
    getManifest: () => real.runtime.getManifest(),
    get lastError() { return lastError; },
    sendMessage(...args) {
      const callback = typeof args[args.length - 1] === 'function' ? args.pop() : undefined;
      let extensionId, message;
      if (args.length >= 2 && typeof args[0] === 'string') { [extensionId, message] = args; } else { [message] = args; }
      const reply = (extensionId && extensionId !== real.runtime.id)
        ? Promise.reject(new Error('Messages to other extensions are not supported on this page.'))
        : call('send', { data: encode(message) }).then(decode);
      return settle(reply, callback);
    },
    connect(...args) {
      let extensionId, info;
      if (typeof args[0] === 'string') { [extensionId, info] = args; } else { [info] = args; }
      const key = hex();
      const port = makePort(key, (info && info.name) || '', undefined);
      if (extensionId && extensionId !== real.runtime.id) {
        queueMicrotask(() => { ports.delete(key); withLastError({ message: 'Could not establish connection. Receiving end does not exist.' }, () => fire(port.onDisconnect, port)); });
      } else {
        call('connect', { port: key, name: port.name });
      }
      return port;
    },
    onMessage,
    onConnect,
  };

  const area = (name) => ({
    get: (keys, callback) => {
      if (typeof keys === 'function') { callback = keys; keys = null; }
      return settle(call('storage', { area: name, method: 'get', args: encode(keys === undefined ? null : keys) }).then(decode), callback);
    },
    getKeys: (callback) => settle(call('storage', { area: name, method: 'getKeys', args: 'null' }).then(decode), callback),
    getBytesInUse: (keys, callback) => {
      if (typeof keys === 'function') { callback = keys; keys = null; }
      return settle(call('storage', { area: name, method: 'getBytesInUse', args: encode(keys === undefined ? null : keys) }).then(decode), callback);
    },
    set: (items, callback) => settle(call('storage', { area: name, method: 'set', args: encode(items) }).then(() => undefined), callback),
    remove: (keys, callback) => settle(call('storage', { area: name, method: 'remove', args: encode(keys) }).then(() => undefined), callback),
    clear: (callback) => settle(call('storage', { area: name, method: 'clear', args: 'null' }).then(() => undefined), callback),
    onChanged: areaChanged[name],
  });
  const storage = { local: area('local'), sync: area('sync'), session: area('session'), managed: area('managed'), onChanged };

  const shim = { runtime, storage, i18n: real.i18n, dom: real.dom,
                 extension: { getURL: (path) => real.runtime.getURL(path), get inIncognitoContext() { return !!(real.extension && real.extension.inIncognitoContext); } } };

  globalThis.__dewBridge = {
    frame,
    // Dynamic addresses made the copy's so far (a count only).
    get dynamicRewrites() { return rewrites; },
    get dynamicRewritesBack() { return reverseRewrites; },
    // From Dew: what Chromium's copy sends this page.
    received,
    dispatch(json) {
      const d = JSON.parse(json);
      if (d.kind === 'reply') {
        const waiting = replies.get(d.call);
        replies.delete(d.call);
        if (waiting) { if (d.error !== null && d.error !== undefined) waiting.reject(new Error(d.error)); else waiting.resolve(d.value); }
        return {};
      }
      received[d.kind] = (received[d.kind] || 0) + 1;
      if (d.kind === 'connect') {
        const sender = d.sender || {};
        if (d.channelType === 'sendMessage') {
          oneTime.set(d.port, sender);
          return { listeners: onMessage.fs.size };
        }
        const port = makePort(d.port, d.name || '', sender);
        fire(onConnect, port);
        return { listeners: onConnect.fs.size };
      }
      if (d.kind === 'message') {
        if (oneTime.has(d.port)) {
          const sender = oneTime.get(d.port);
          oneTime.delete(d.port);
          let answered = false, keep = false;
          const sendResponse = (response) => {
            if (answered) return;
            answered = true;
            answering.delete(d.port);
            call('portPost', { port: d.port, data: encode(response) });
            call('portClose', { port: d.port });
          };
          const message = decode(d.data);
          for (const f of [...onMessage.fs]) {
            try {
              const returned = f(message, sender, sendResponse);
              if (returned === true) keep = true;
              else if (returned && typeof returned.then === 'function') { keep = true; returned.then(sendResponse, () => sendResponse(undefined)); }
            } catch (e) { console.error(e); }
          }
          if (!keep && !answered) call('portClose', { port: d.port });
          else if (keep && !answered) answering.add(d.port);
          return { listeners: onMessage.fs.size };
        }
        const port = ports.get(d.port);
        if (port) fire(port.onMessage, decode(d.data), port);
        return {};
      }
      if (d.kind === 'disconnect') {
        oneTime.delete(d.port);
        answering.delete(d.port);
        const port = ports.get(d.port);
        if (port) {
          ports.delete(d.port);
          // Quiet: this document wasn't on the channel (no listener when it opened).
          if (!d.quiet) withLastError(d.error ? { message: d.error } : undefined, () => fire(port.onDisconnect, port));
        }
        return {};
      }
      if (d.kind === 'storage') {
        fire(onChanged, d.changes, d.area);
        if (areaChanged[d.area]) fire(areaChanged[d.area], d.changes);
        return {};
      }
      return {};
    },
  };
  // A document that goes (or into the back-forward cache) is done with its channels, as in Chrome.
  addEventListener('pagehide', () => {
    for (const key of [...ports.keys(), ...oneTime.keys(), ...answering]) call('portClose', { port: key });
    ports.clear();
    oneTime.clear();
    answering.clear();
  }, true);
  if (ownFrame) {
    // WebKit's for everything else, read through (its functions bound to it); native messaging is the relay's alone.
    const bound = (object) => new Proxy(object, {
      get: (target, key) => { const value = target[key]; return typeof value === 'function' ? value.bind(target) : value; },
    });
    const through = (base, own, nested = false) => new Proxy(own, {
      get: (target, key) => {
        if (key in target) return target[key];
        const value = base ? base[key] : undefined;
        if (value && typeof value === 'object' && !nested) return bound(value);
        return typeof value === 'function' ? value.bind(base) : value;
      },
      has: (target, key) => key in target || (!!base && key in base),
    });
    runtime.connectNative = undefined;
    runtime.sendNativeMessage = undefined;
    const tabs = { getCurrent: (callback) => settle(call('currentTab', {}).then(decode), callback) };
    const own = through(real, { runtime: through(real.runtime, runtime, true), storage: bound(storage), tabs: through(real.tabs, tabs, true) });
    globalThis.chrome = own;
    globalThis.browser = own;
  } else {
    globalThis.chrome = shim;
    globalThis.browser = shim;
  }
  // Dew learns this document's frame (and its world's existence) as it starts; a subframe's document also as it loads and
  // goes (its extension's webNavigation sees it).
  call('hello', {});
  if (!top) {
    const frameEvent = (event) => { try { call('frameEvent', { event }); } catch (e) {} };
    if (document.readyState !== 'loading') frameEvent('domContentLoaded');
    else addEventListener('DOMContentLoaded', () => frameEvent('domContentLoaded'), { once: true });
    if (document.readyState === 'complete') frameEvent('completed');
    else addEventListener('load', () => frameEvent('completed'), { once: true });
    addEventListener('pagehide', () => frameEvent('removed'), true);
  }
})();
"""#

  static let relayFileName = "dew-extension-relay.js"

  /// The relay WebKit's copy of an extension gets as its background when the extension can set up rules or content
  /// scripts at run time (`WebKitExtensionClone.rewritten`): its own background is Chromium's copy's, so what that sets
  /// up (rulesets turned on, dynamic and session rules, registered content scripts) comes over a native port from Dew
  /// (`WebKitExtensionHost`) and is set up here as it changes. Rules this copy refuses are left out, one by one, and
  /// counted in its answer.
  /// The name the relay's `connectNative` asks for (`WebKitExtensionHost` takes only its port).
  static let relayApplication = "dew"

  /// This WebKit's build (its framework's version, which a macOS update changes): what Dew's and the relay's records of
  /// WebKit's answers are kept for.
  nonisolated static let webKitBuild: String = Bundle(for: WKWebView.self).object(forInfoDictionaryKey: "CFBundleVersion") as? String
    ?? ProcessInfo.processInfo.operatingSystemVersionString

  /// The WebKit build the relay's memories are kept for, as a JavaScript string: its user agent stays the same across
  /// macOS updates, and an update can take what the one before refused.
  static let webKitBuildLiteral: String = {
    let data = (try? JSONSerialization.data(withJSONObject: [webKitBuild])) ?? Data("[\"\"]".utf8)
    return String(String(decoding: data, as: UTF8.self).dropFirst().dropLast())
  }()

  static let relaySource = #"""
(() => {
\#(WebKitRuleGuard.source)
  const shim = 'dew-extension-bridge.js';
  let calls = 0;
  // Calls WebKit refused naming a rule (each one rule found the slow way), for the relay's answer.
  let refusedCalls = 0;
  let refusedIds = [];
  let refusals = [];
  let refusalKinds = {};
  let tabPauses = [];
  let notes = [];
  // Rules WebKit refused, by their whole content (a rule that changes is tried again), with WebKit's reason: left out up
  // front next time, as each refusal costs a call (uBlock Origin Lite has some 240, 20 s of calls on every change). Kept
  // in the WebKit copy's own storage, which nothing else uses (the extension's storage is its Chromium copy's), so a
  // relaunch doesn't pay them again (Dew gives the copy storage with the relay). Kept for this WebKit only (its build
  // and user agent): a newer one may take a rule this one refused.
  const refusedKey = '__dewRelayRefusedRules';
  const webkit = \#(webKitBuildLiteral) + ' ' + String(globalThis.navigator && navigator.userAgent || '');
  const known = new Map();
  const knownStore = globalThis.chrome && chrome.storage && chrome.storage.local;
  // WebKit's answers to `isRegexSupported`, by the regex and its flags, for this WebKit only (`webkit`: an update asks
  // again): every apply checks each of the extension's regexes, some 250 asks for uBlock Origin Lite, each compiling
  // the regex in the extension's process. Kept with the refusal memory; an ask that failed isn't kept.
  const regexKey = '__dewRelayRegexAnswers';
  const regexAnswers = new Map();
  let regexChanged = false;
  const regexState = { asked: 0, remembered: 0, failed: 0 };
  const knownReady = knownStore
    ? knownStore.get([refusedKey, regexKey]).then((r) => {
      const saved = r && r[refusedKey];
      if (saved && saved.webkit === webkit && saved.keys === 'sorted') for (const [k, why] of saved.rules || []) known.set(k, why);
      knownState.loaded = known.size;
      const regexes = r && r[regexKey];
      if (regexes && regexes.webkit === webkit) for (const [k, supported] of regexes.answers || []) regexAnswers.set(k, supported === true);
    }, () => {})
    : Promise.resolve();
  // Whether WebKit takes `regex` with these flags: remembered, else asked. `undefined` when the ask failed: not known,
  // so the rule stays in and WebKit's own call judges it (a refusal costs a call; leaving it out would drop its
  // blocking), and nothing is remembered. A test makes every ask fail (`state.failRegexAsks`).
  let failRegexAsks = false;
  const regexSupported = async (regex, isCaseSensitive, requireCapturing) => {
    const key = JSON.stringify([String(regex), !!isCaseSensitive, !!requireCapturing]);
    if (regexAnswers.has(key)) { regexState.remembered += 1; return regexAnswers.get(key); }
    regexState.asked += 1;
    try {
      if (failRegexAsks) throw new Error('a test\'s failed ask');
      const options = { regex };
      if (isCaseSensitive) options.isCaseSensitive = true;
      if (requireCapturing) options.requireCapturing = true;
      const answer = await chrome.declarativeNetRequest.isRegexSupported(options);
      const supported = !answer || answer.isSupported !== false;
      regexAnswers.set(key, supported);
      regexChanged = true;
      return supported;
    } catch (e) { regexState.failed += 1; return undefined; }
  };
  const saveRegexAnswers = async () => {
    if (!regexChanged || !knownStore) return;
    regexChanged = false;
    try { await knownStore.set({ [regexKey]: { webkit, answers: [...regexAnswers.entries()].slice(-20000) } }); } catch (e) {}
  };
  let knownChanged = false;
  // A rule's content as a key: its keys sorted at every level (a rule comes through dictionaries that keep no order).
  const canon = (v) => Array.isArray(v) ? v.map(canon)
    : v && typeof v === 'object' ? Object.keys(v).sort().reduce((o, k) => { o[k] = canon(v[k]); return o; }, {}) : v;
  const ruleKey = (rule) => JSON.stringify(canon(rule));
  // How the memory went, for the relay's answer: how many it loaded, and its last save.
  const knownState = { loaded: 0, saved: '' };
  const remember = (rule, reason) => {
    const key = ruleKey(rule);
    if (!known.has(key)) { known.set(key, String(reason || '')); knownChanged = true; }
  };
  const saveKnown = async () => {
    if (!knownChanged || !knownStore) return;
    knownChanged = false;
    try {
      await knownStore.set({ [refusedKey]: { webkit, keys: 'sorted', rules: [...known.entries()].slice(-5000) } });
      knownState.saved = String(known.size);
    } catch (e) { knownState.saved = 'failed: ' + String((e && e.message) || e).slice(0, 120); }
  };
  // What WebKit holds of each kind as the relay last left it (rule id → a hash of the rule's content), trusted only while
  // WebKit's own ids are exactly these: an apply then sends only the rules that changed. Each call still has WebKit
  // compile all of the extension's rules again, but a few rules go through its checks and conversion in a fraction of the
  // time thousands take (a pause of DuckDuckGo's resent its 2,900 dynamic rules to change one: 6 to 14 s, against 2 to
  // 3 s for a one-rule call). Kept in the copy's storage with the refusal memory (WebKit keeps dynamic rules across a
  // relaunch), saved once per apply, and dropped for a kind whose apply didn't finish (the next one replaces it all).
  const heldKey = '__dewRelayHeldRules';
  const heldRules = { dynamic: null, session: null };
  let heldChanged = false;
  const heldReady = knownStore
    ? knownStore.get(heldKey).then((r) => {
      const saved = r && r[heldKey];
      if (!saved || saved.webkit !== webkit) return;
      for (const kind of ['dynamic', 'session']) if (Array.isArray(saved[kind])) heldRules[kind] = new Map(saved[kind]);
    }, () => {})
    : Promise.resolve();
  let heldSaving = Promise.resolve();
  // Not waited for: the apply's answer doesn't wait on a write (each waits on the one before, so they land in order).
  const saveHeld = () => {
    if (!heldChanged || !knownStore) return;
    heldChanged = false;
    const value = { webkit };
    for (const kind of ['dynamic', 'session']) value[kind] = heldRules[kind] ? [...heldRules[kind]] : null;
    heldSaving = heldSaving.then(() => knownStore.set({ [heldKey]: value })).catch(() => {});
  };
  // A 53-bit hash of a rule's content (cyrb53): the record stays small (some 25 bytes a rule) for a blocker's thousands.
  const ruleHash = (rule) => {
    const text = ruleKey(rule);
    let h1 = 0xdeadbeef, h2 = 0x41c6ce57;
    for (let i = 0; i < text.length; i++) {
      const ch = text.charCodeAt(i);
      h1 = Math.imul(h1 ^ ch, 2654435761);
      h2 = Math.imul(h2 ^ ch, 1597334677);
    }
    h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507) ^ Math.imul(h2 ^ (h2 >>> 13), 3266489909);
    h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507) ^ Math.imul(h1 ^ (h1 >>> 13), 3266489909);
    return (4294967296 * (2097151 & h2) + (h1 >>> 0)).toString(36);
  };
  // Dew's own session rule ids (`reload` below), apart from the extension's.
  const reloadRuleIds = [2147483646, 2147483645];
  // `rules` in place of `remove` (rule ids): when a call refuses them, halves until each refused rule is alone.
  // A rule WebKit refused and why (its own words; ids only, no page's address), for Dew.
  // WebKit's cap on an extension's dynamic and session rules together ("… Maximum number of dynamic and session rules
  // exceeded."), refused for the whole call and naming no rule. WebKit counts the rules it already holds against it
  // as well as those a call adds (measured: a replace of 20,000 by 20,000 is refused, adding 10,000 to 10,001 too), so
  // a call over it is tried once as two (all removed, then all added); a list over it even into an empty store keeps the
  // most it can, highest priority first. Never halved: halving can only find the cap by thousands of compiles.
  const capped = (e) => /Maximum number of dynamic and session rules exceeded/.test(String((e && e.message) || e));
  let capLeftOut = 0;
  // This kind's rules refused or left out for the cap, this apply (by id): WebKit mustn't hold any of them afterwards.
  let leftOutIds = new Set();
  const refuse = (rule, reason) => {
    leftOutIds.add(rule.id);
    if (refusedIds.length < 10) refusedIds.push(rule.id);
    if (refusals.length < 50) refusals.push({ id: rule.id, reason: String(reason || '').slice(0, 200) });
    // Every refusal counted by its reason (ids and numbers taken out).
    const kind = String(reason || '').replace(/\d+/g, 'N').slice(0, 160);
    refusalKinds[kind] = (refusalKinds[kind] || 0) + 1;
  };
  // `rules` in place of `remove` (rule ids). WebKit checks the rules before it compiles them and names the first one it
  // refuses ("rule at index N: Rule with id X is invalid. <why>"): that one is left out and the rest tried again, each
  // refusal costing no compile. Tried at most once per rule sent; a refusal that doesn't name a rule at that index with
  // that id falls back to halving.
  // WebKit turns any rules change away while it's still compiling (an extension's load, the last change): "Failed to
  // apply rules", naming no rule. Not a refusal: the same call again, after 2, 4, 8, 16, 30, 30 and 30 s (about 2
  // minutes, longer than a big blocker's load compile; a turned-away call costs no compile), then the apply fails with
  // nothing remembered and Dew sends the state again (at its next change or compile at the latest).
  const busy = (e) => /Failed to apply rules/i.test(String((e && e.message) || e));
  const busyWaits = [2000, 4000, 8000, 16000, 30000, 30000, 30000];
  // The waits this apply uses: an E2E run can set them in the state (to reach a give-up quickly).
  let waits = busyWaits;
  // An E2E run's calls that come back as WebKit's busy refusal without reaching it (`failCalls` in the state), and how
  // many have.
  let failCalls = 0;
  let failed = 0;
  async function call(update, change) {
    for (let i = 0; ; i++) {
      try {
        if (failed < failCalls) {
          failed++;
          throw new Error('Invalid call to declarativeNetRequest.updateDynamicRules(). Failed to apply rules.');
        }
        return await update(change);
      } catch (e) {
        if (!busy(e) || i >= waits.length) throw e;
        busyRetries++;
        progress('rules call busy, again in ' + (waits[i] / 1000) + ' s');
        await new Promise((r) => setTimeout(r, waits[i]));
      }
    }
  }
  // `whole` (a diff's): the full list and every id WebKit held, for a diff refused for the cap (`fitUnderCap` assumes it
  // has every rule; a diff's untouched ones would be counted twice), its `fellBack` then set.
  async function put(update, rules, remove, whole) {
    let kept = rules.slice();
    let refused = 0;
    const gone = new Set();
    for (let tries = 0; tries <= rules.length; tries++) {
      try {
        calls++;
        progress('rules call ' + calls + ' (' + kept.length + ' rules' + (remove.length ? ', removing ' + remove.length : '') + ')');
        await call(update, { removeRuleIds: remove, addRules: kept });
        return refused;
      } catch (e) {
        if (busy(e)) throw e;
        if (capped(e) && whole) {
          whole.fellBack = 'cap';
          return refused + await fitUnderCap(update, whole.rules.filter((r) => !gone.has(r)), whole.remove);
        }
        if (capped(e)) return refused + await fitUnderCap(update, kept, remove);
        const text = String((e && e.message) || e);
        const named = /rule at index (\d+): Rule with id (-?\d+) is invalid\.?\s*(.*)$/.exec(text);
        const index = named ? Number(named[1]) : -1;
        if (!named || index < 0 || index >= kept.length || kept[index].id !== Number(named[2])) {
          return refused + await halve(update, kept, remove);
        }
        refuse(kept[index], named[3]);
        remember(kept[index], named[3]);
        gone.add(kept[index]);
        kept.splice(index, 1);
        refused++;
        refusedCalls++;
        // Kept as it's learned: a walk cut short (the relay started again, WebKit updated mid-apply) doesn't start over.
        if (refused % 20 === 0) await saveKnown();
      }
    }
    return refused + await halve(update, kept, remove);
  }
  // `rules` in place of `remove`, after WebKit refused that call for its cap: all removed, then all added; if that too is
  // over it, the largest count of them, highest priority first (then the extension's order), found by halving the count
  // (each try into an empty store), and the rest left out (`capLeftOut`). A rule WebKit names as invalid meanwhile is
  // refused as in `put`. About two calls per halving step: some 30 for 30,000 rules.
  async function fitUnderCap(update, rules, remove) {
    const add = async (list, label) => {
      calls++;
      progress('rules call ' + calls + ' (' + list.length + ' rules, ' + label + ')');
      await call(update, { removeRuleIds: [], addRules: list });
    };
    const clear = async (ids) => {
      if (!ids.length) return;
      calls++;
      progress('rules call ' + calls + ' (removing ' + ids.length + ', under the cap)');
      await call(update, { removeRuleIds: ids, addRules: [] });
    };
    await clear(remove);
    let order = rules.slice();
    let invalid = 0;
    const named = (e) => {
      const m = /Rule with id (-?\d+) is invalid\.?\s*(.*)$/.exec(String((e && e.message) || e));
      const i = m ? order.findIndex((r) => r.id === Number(m[1])) : -1;
      if (i < 0) return false;
      refuse(order[i], m[2]);
      remember(order[i], m[2]);
      order.splice(i, 1);
      invalid++;
      return true;
    };
    for (;;) {
      try { await add(order, 'into an empty store'); return invalid; }
      catch (e) { if (busy(e)) throw e; if (named(e)) continue; if (!capped(e)) return invalid + await halve(update, order, []); break; }
    }
    const indexOf = new Map(order.map((r, i) => [r, i]));
    order.sort((a, b) => ((b.priority || 1) - (a.priority || 1)) || (indexOf.get(a) - indexOf.get(b)));
    let lo = 0, hi = order.length, held = [];
    while (hi - lo > 1) {
      const mid = Math.floor((lo + hi) / 2);
      await clear(held.map((r) => r.id));
      held = [];
      try { await add(order.slice(0, mid), 'finding the cap'); held = order.slice(0, mid); lo = mid; }
      catch (e) { if (busy(e)) throw e; if (named(e)) { hi = Math.min(hi, order.length); continue; } hi = mid; }
    }
    if (held.length !== lo) {
      await clear(held.map((r) => r.id));
      if (lo) await add(order.slice(0, lo), 'the most under the cap');
    }
    const left = order.length - lo;
    capLeftOut += left;
    for (const r of order.slice(lo)) leftOutIds.add(r.id);
    return invalid + left;
  }
  // `rules` in place of `remove`: when a call refuses them, halves until each refused rule is alone.
  async function halve(update, rules, remove) {
    try {
      calls++;
      progress('rules call ' + calls + ' (' + rules.length + ' rules, halving)');
      await call(update, { removeRuleIds: remove, addRules: rules });
      return 0;
    } catch (e) {
      if (busy(e)) throw e;
      // Over the cap: halving finds no bad rule there (`fitUnderCap` keeps what fits); these are left out.
      if (capped(e)) { capLeftOut += rules.length; for (const r of rules) leftOutIds.add(r.id); return rules.length; }
      if (remove.length) await call(update, { removeRuleIds: remove, addRules: [] }).catch(() => {});
      if (rules.length <= 1) {
        if (rules.length) {
          const text = String((e && e.message) || e);
          const reason = text.replace(/^.*is invalid\.?\s*/, '');
          refuse(rules[0], reason);
          // Remembered only when WebKit's refusal names this rule (its id): any other failure may not be the rule's.
          if (new RegExp('Rule with id ' + rules[0].id + ' is invalid').test(text)) remember(rules[0], reason);
        }
        return rules.length;
      }
      const half = Math.ceil(rules.length / 2);
      return (await halve(update, rules.slice(0, half), [])) + (await halve(update, rules.slice(half), []));
    }
  }
  // A ruleset change, tried again after 2, 4 and 8 s, then left as an error of this apply (the others still run; Dew
  // sends the state again at the next change or compile). Not the long wait of a rules call: WebKit refuses a ruleset
  // change with the same "Failed to apply rules" whether it's busy or the change is one it won't take (over its limits,
  // as an extension's turning on every ruleset can be), and a change it won't take mustn't hold the rules behind it for
  // minutes. Only while WebKit compiles an extension it's installing (Dew says so, `firstInstall`) is it taken for busy.
  let rulesetTries = 0;
  let firstInstall = false;
  async function rulesets(dnr, change) {
    if (firstInstall) { rulesetTries++; return call((c) => dnr.updateEnabledRulesets(c), change); }
    for (let wait = 2000; ; wait *= 2) {
      rulesetTries++;
      try { return await dnr.updateEnabledRulesets(change); } catch (e) {
        if (wait > 8000) throw e;
        await new Promise((r) => setTimeout(r, wait));
      }
    }
  }
  // Rules calls WebKit turned away while busy and tried again, this apply.
  let busyRetries = 0;
  // Each step as it starts, to Dew (not an answer): where an apply that doesn't end is.
  let progress = () => {};
  // Each step on its own: a step that fails is reported, and the others still run. `report.ms` has each step's time.
  async function apply(state) {
    // The hash Dew gave this state's dynamic rules, sent back with its answer (the record of what WebKit holds is of the
    // state applied, not of the next one waiting), and the state's number, which says which state the answer is for.
    const report = { refused: {}, ms: {}, errors: {}, dynamicHash: state.dynamicHash, seq: state.seq };
    regexState.asked = 0; regexState.remembered = 0; regexState.failed = 0;
    failRegexAsks = state.failRegexAsks === true;
    // Static rules Chromium's copy turned off that Dew couldn't take out of the copy's ruleset files: they still block
    // here, so the apply isn't whole (Dew sends the state again).
    if (state.rewriteError) report.errors.rewrite = String(state.rewriteError);
    const started = Date.now();
    calls = 0;
    refusedCalls = 0;
    capLeftOut = 0;
    refusedIds = [];
    refusals = [];
    refusalKinds = {};
    tabPauses = [];
    notes = [];
    rulesetTries = 0;
    busyRetries = 0;
    waits = Array.isArray(state.busyWaits) ? state.busyWaits : busyWaits;
    failCalls = Number.isInteger(state.failCalls) ? state.failCalls : 0;
    firstInstall = state.firstInstall === true;
    const step = async (name, run) => {
      progress(name);
      const at = Date.now();
      try { await run(); } catch (e) { report.errors[name] = String((e && e.message) || e); }
      report.ms[name] = Date.now() - at;
    };
    // What WebKit holds after a kind's call, as it reports it, next to what was sent (refused rules left out): ids
    // missing or extra, and the rules held that block (or redirect) every address, or that name a local address.
    const held = (kind, sent, now) => {
      const ids = new Set(now.map((r) => r.id));
      const want = new Set(sent.map((r) => r.id));
      const narrowed = (c) => c && (c.urlFilter || c.regexFilter || (c.requestDomains || []).length || (c.initiatorDomains || []).length);
      report.held = report.held || {};
      report.held[kind] = {
        count: now.length,
        missing: [...want].filter((id) => !ids.has(id)).slice(0, 20),
        extra: [...ids].filter((id) => !want.has(id) && !reloadRuleIds.includes(id)).slice(0, 20),
        everywhere: now.filter((r) => r.action && ['block', 'redirect', 'upgradeScheme'].includes(r.action.type) && !narrowed(r.condition))
          .map((r) => r.id).slice(0, 20),
        local: now.filter((r) => /127\.0\.0\.1|localhost/.test(JSON.stringify(r.condition || {}))).map((r) => r.id).slice(0, 20),
      };
    };
    const dnr = chrome.declarativeNetRequest;
    if (dnr) {
      const declared = ((chrome.runtime.getManifest().declarative_net_request || {}).rule_resources || []).map((r) => r.id);
      const want = new Set((state.enabledRulesets || []).filter((id) => declared.includes(id)));
      let have = new Set();
      // WebKit compiles all of an extension's rules again on any rules call, reading its ruleset files again (tens of
      // seconds for a big blocker's lists). A ruleset whose file Dew changed (static rules Chromium's copy turned off)
      // still gets its own call (`reload`, below), whatever else runs, so that WebKit saves it as turned on.
      await step('rulesets', async () => {
        have = new Set(await dnr.getEnabledRulesets());
        const enableRulesetIds = [...want].filter((id) => !have.has(id));
        const disableRulesetIds = [...have].filter((id) => !want.has(id));
        report.rulesetChange = { had: have.size, hadIds: [...have], enable: enableRulesetIds, disable: disableRulesetIds };
        if (enableRulesetIds.length || disableRulesetIds.length) {
          await rulesets(dnr, { enableRulesetIds, disableRulesetIds });
        }
      });
      for (const kind of ['dynamic', 'session']) {
        const get = kind === 'dynamic' ? dnr.getDynamicRules : dnr.getSessionRules;
        const update = kind === 'dynamic' ? dnr.updateDynamicRules : dnr.updateSessionRules;
        if (!get || !update) continue;
        await step(kind, async () => {
          leftOutIds = new Set();
          const rules = state[kind + 'Rules'] || [];
          const current = (await get.call(dnr)).filter((r) => !reloadRuleIds.includes(r.id));
          if (!rules.length && !current.length) {
            await heldReady;
            if (!heldRules[kind] || heldRules[kind].size) { heldRules[kind] = new Map(); heldChanged = true; }
            if (kind === 'dynamic') report.dynamicIds = [];
            return;
          }
          // What WebKit already has (a relaunch: WebKit keeps the dynamic rules) isn't applied again: Dew says when these
          // rules are the ones last applied, with the ids WebKit had then. Each call is a compile, and the first after a
          // load can leave a page unblocked while it runs.
          const ids = current.map((r) => r.id);
          if (kind === 'dynamic' && Array.isArray(state.dynamicApplied) && ids.length === state.dynamicApplied.length
              && ids.every((id) => state.dynamicApplied.includes(id))) {
            report.skipped = (report.skipped || []).concat(kind);
            report.dynamicIds = ids;
            return;
          }
          // A redirect to an address that isn't http(s) (a data: URL, say) WebKit refuses, and each refused call is a
          // compile of every rule: left out first, as WebKit's own check does.
          let kept = rules.filter((r) => !(r.action && r.action.type === 'redirect' && r.action.redirect && r.action.redirect.url
                                          && !/^https?:/i.test(r.action.redirect.url)));
          for (const rule of rules) if (!kept.includes(rule)) refuse(rule, '`redirect` to an address that isn\'t http(s)');
          // Tab conditions: WebKit takes a rule with one and drops the condition, so the rule would apply to every tab.
          // A rule for requests outside any tab ([-1]) never applies to a page's requests; one for named tabs can't be
          // limited to them here: both left out. One for every tab but some is kept (right everywhere but those tabs),
          // and noted when one of those is a WebKit page's.
          const webkitTabs = new Set(state.webkitTabIds || []);
          kept = kept.filter((rule) => {
            const condition = rule.condition || {};
            if (Array.isArray(condition.tabIds)) {
              const outside = condition.tabIds.every((id) => id === -1);
              const onWebKit = condition.tabIds.some((id) => webkitTabs.has(id));
              // A pause on a WebKit page's tab: an allow for the whole tab and nothing narrower (allowAllRequests names
              // the frames it covers). WebKit can't keep one tab's rules apart; Dew tells the person.
              const type = rule.action && rule.action.type;
              const keys = Object.keys(condition).filter((k) => k !== 'tabIds');
              const framesOnly = keys.length === 0 || (type === 'allowAllRequests' && keys.length === 1 && keys[0] === 'resourceTypes'
                && condition.resourceTypes.every((t) => t === 'main_frame' || t === 'sub_frame'));
              if (onWebKit && (type === 'allow' || type === 'allowAllRequests') && framesOnly) {
                tabPauses.push({ id: rule.id, tabIds: condition.tabIds.filter((id) => webkitTabs.has(id)) });
              }
              refuse(rule, outside ? 'applies only to requests outside any tab (none from WebKit pages)'
                : onWebKit ? 'names a WebKit page\'s tab (WebKit can\'t limit a rule to one tab)'
                : 'names tabs that aren\'t WebKit pages');
              return false;
            }
            if (Array.isArray(condition.excludedTabIds) && condition.excludedTabIds.some((id) => webkitTabs.has(id))) {
              if (notes.length < 50) notes.push({ id: rule.id, note: 'excludes a WebKit page\'s tab: applies there too' });
            }
            return true;
          });
          // A regex beside `requestDomains`, which WebKit would read on every site its regex matches
          // (`WebKitRuleGuard`): folded, split or rewritten so the sites hold, else left out; every regex first lowered
          // into WebKit's subset where that's exact. The regexes it wrote are asked of WebKit first: a rule with one it
          // can't take goes the next way instead.
          {
            const caps = { perRule: \#(WebKitRuleGuard.splitPerRule), perList: \#(WebKitRuleGuard.splitPerList) };
            let pass = dewRuleGuard.guard(kept, \#(WebKitRuleGuard.foldLimit), {}, caps);
            if (pass.report.regexes.length && typeof dnr.isRegexSupported === 'function') {
              await knownReady;
              const refused = {};
              const asked = [...new Set(pass.report.regexes)];
              const checkStarted = Date.now();
              const answers = await Promise.all(asked.map((regex) => regexSupported(regex, false, false).then((a) => a !== false)));
              report.regexCheckMs = (report.regexCheckMs || 0) + (Date.now() - checkStarted);
              asked.forEach((regex, i) => { if (!answers[i]) refused[regex] = true; });
              if (Object.keys(refused).length) pass = dewRuleGuard.guard(kept, \#(WebKitRuleGuard.foldLimit), refused, caps);
            }
            const r = pass.report;
            if (r.lowered || r.rewritten || r.folded || r.split || r.leftOut) {
              report.guarded = { lowered: r.lowered, rewritten: r.rewritten, folded: r.folded, split: r.split, splitRules: r.splitRules, leftOut: r.leftOut, overCap: r.overCap };
            }
            // Split ids against the rules they came from, for reading WebKit's answers (a few, for the report).
            if (r.splits.length) report.splitIds = (report.splitIds || []).concat(r.splits.slice(0, 20));
            const out = new Set(r.leftOutIds);
            const whyOf = new Map(r.notes.map((n) => [n.id, n.why]));
            for (const rule of kept) if (out.has(rule.id)) refuse(rule, 'WebKit would apply it on every site: ' + (whyOf.get(rule.id) || 'its sites ignored'));
            kept = pass.rules;
          }
          // Rules WebKit refused before, as they are now: left out without a call each.
          await knownReady;
          kept = kept.filter((rule) => {
            const why = known.get(ruleKey(rule));
            if (why === undefined) return true;
            refuse(rule, why);
            report.knownRefused = (report.knownRefused || 0) + 1;
            return false;
          });
          // Regexes WebKit can't take, asked of it all at once (`isRegexSupported` compiles nothing and agrees with what a
          // call refuses): left out up front and remembered, as each would otherwise cost a refused call of its own
          // (uBlock Origin Lite has some 240: minutes of calls the first time, with pages open).
          if (typeof dnr.isRegexSupported === 'function') {
            const checkStarted = Date.now();
            const supported = await Promise.all(kept.map(async (rule) => {
              const condition = rule.condition;
              if (!condition || typeof condition.regexFilter !== 'string') return true;
              const supported = await regexSupported(condition.regexFilter, condition.isUrlFilterCaseSensitive === true,
                !!(rule.action && rule.action.redirect && rule.action.redirect.regexSubstitution));
              return supported !== false;
            }));
            // Its time in the answer (`regexCheckMs`, the guard's check, dynamic and session together), and how many it
            // asked of WebKit against how many it remembered.
            report.regexCheckMs = (report.regexCheckMs || 0) + (Date.now() - checkStarted);
            report.regexAsks = { asked: regexState.asked, remembered: regexState.remembered, failed: regexState.failed };
            await saveRegexAnswers();
            const why = '`regexFilter` is not a supported regular expression.';
            const before = kept.length;
            kept = kept.filter((rule, i) => {
              if (supported[i]) return true;
              refuse(rule, why);
              remember(rule, why);
              return false;
            });
            if (kept.length < before) { report.regexUnsupported = (report.regexUnsupported || 0) + before - kept.length; await saveKnown(); }
          }
          // Only the rules that changed since the relay last left WebKit, when its record of that holds (WebKit's ids
          // exactly the record's); else, and over WebKit's cap, all of them replaced (`report.full` says why).
          await heldReady;
          const send = (o) => update.call(dnr, o);
          const hashes = new Map(kept.map((r) => [r.id, ruleHash(r)]));
          const record = heldRules[kind];
          // Dropped until this apply ends: one cut short (busy past the tries, the relay restarted) leaves WebKit unknown.
          heldRules[kind] = null;
          heldChanged = true;
          const sameIds = !!record && ids.length === record.size && ids.every((id) => record.has(id));
          let full = !record ? 'no record' : !sameIds ? 'ids differ' : '';
          let refusedNow = 0;
          if (!full) {
            const remove = ids.filter((id) => hashes.get(id) !== record.get(id));
            const add = kept.filter((r) => record.get(r.id) !== hashes.get(r.id));
            report.diff = report.diff || {};
            report.diff[kind] = { add: add.length, remove: remove.length, untouched: kept.length - add.length };
            const whole = { rules: kept, remove: ids };
            if (add.length || remove.length) refusedNow = await put(send, add, remove, whole);
            if (whole.fellBack) full = whole.fellBack;
          } else {
            refusedNow = await put(send, kept, ids);
          }
          await saveKnown();
          let now = await get.call(dnr);
          // What WebKit holds against what was wanted: a rule it holds that wasn't sent, a rule left alone that's gone,
          // or one refused or left out this apply that it still holds (its old version, a removal that didn't go): the
          // diff was wrong, and the rules are replaced once more, whole.
          const wrong = (list) => {
            const have = new Set(list.map((r) => r.id));
            return list.some((r) => !reloadRuleIds.includes(r.id) && (!hashes.has(r.id) || leftOutIds.has(r.id)))
              || (!!record && kept.some((r) => record.get(r.id) === hashes.get(r.id) && !leftOutIds.has(r.id) && !have.has(r.id)));
          };
          if (!full && wrong(now)) {
            full = 'held mismatch';
            refusedNow = await put(send, kept.filter((r) => !known.has(ruleKey(r))), now.map((r) => r.id).filter((id) => !reloadRuleIds.includes(id)));
            await saveKnown();
            now = await get.call(dnr);
          }
          if (full) { report.full = report.full || {}; report.full[kind] = full; }
          report.refused[kind] = (rules.length - kept.length) + refusedNow;
          held(kind, kept, now);
          // The record: what WebKit now holds of what was sent. Anything else there (a rule not sent, or one refused that
          // it still holds) and there's none: the next apply replaces them all.
          const nowIds = now.map((r) => r.id).filter((id) => !reloadRuleIds.includes(id));
          heldRules[kind] = nowIds.every((id) => hashes.has(id) && !leftOutIds.has(id))
            ? new Map(nowIds.map((id) => [id, hashes.get(id)])) : null;
          if (kind === 'dynamic') report.dynamicIds = now.map((r) => r.id);
        });
      }
      // A ruleset whose file Dew rewrote, turned on by a call (already on): WebKit reads the files again as it does, and
      // saves it as turned on. WebKit saves only what a call turned on or off, and doesn't bring back on its own a
      // ruleset that was on by default once its file changed: a relaunch would turn it on again (a compile, while pages
      // run without it).
      const reload = (state.rulesetsToReload || []).filter((id) => want.has(id));
      if (reload.length) {
        await step('reload', () => rulesets(dnr, { enableRulesetIds: reload }));
      }
    }
    const scripting = chrome.scripting;
    if (scripting && scripting.registerContentScripts) {
      await step('scripts', async () => {
        const scripts = (state.contentScripts || []).map((s) => {
          const script = { id: s.id, matches: s.matches, excludeMatches: s.excludeMatches, js: s.js, css: s.css,
                           allFrames: s.allFrames, matchOriginAsFallback: s.matchOriginAsFallback, runAt: s.runAt,
                           world: s.world, persistAcrossSessions: false };
          if (script.world !== 'MAIN' && script.js && script.js.length && !script.js.includes(shim)) script.js = [shim, ...script.js];
          for (const key of Object.keys(script)) if (script[key] === undefined || script[key] === null) delete script[key];
          return script;
        });
        // Left alone when WebKit has them already: WebKit puts a newly registered script into the pages already open
        // (Chrome doesn't), so registering the same ones again would run them twice there.
        const registered = await scripting.getRegisteredContentScripts();
        // Compared as WebKit gives them back: its own case for `world` and `runAt` ("isolated" for Chrome's "ISOLATED"),
        // and a default it leaves out the same as one given (before, no registration ever matched: every apply registered
        // them all again, into every open page).
        const norm = (script) => ({
          id: script.id, matches: script.matches || [], excludeMatches: script.excludeMatches || [], js: script.js || [],
          css: script.css || [], allFrames: !!script.allFrames, matchOriginAsFallback: !!script.matchOriginAsFallback,
          runAt: String(script.runAt || 'document_idle').toLowerCase(), world: String(script.world || 'ISOLATED').toLowerCase(),
        });
        const same = registered.length === scripts.length && scripts.every((script) => {
          const now = registered.find((r) => r.id === script.id);
          return now && JSON.stringify(norm(now)) === JSON.stringify(norm(script));
        });
        if (same) { report.skipped = (report.skipped || []).concat('scripts'); return; }
        const clear = async () => { if ((await scripting.getRegisteredContentScripts()).length) await scripting.unregisterContentScripts(); };
        await clear();
        if (!scripts.length) return;
        // A call registers all or none: on a refusal, one at a time, leaving out each refused script alone.
        try {
          await scripting.registerContentScripts(scripts);
        } catch (e) {
          await clear();
          let refused = 0;
          for (const script of scripts) {
            try { await scripting.registerContentScripts([script]); } catch (e) { refused++; }
          }
          report.refused.scripts = refused;
        }
      });
    }
    report.ms.all = Date.now() - started;
    // The record of what WebKit holds, written once per apply (after its checks), the answer not waiting on it.
    saveHeld();
    report.ruleCalls = calls;
    report.refusedCalls = refusedCalls;
    if (capLeftOut) {
      report.refused.cap = capLeftOut;
      // One summary for them (not one per rule, and not remembered: a rule over the cap isn't a bad rule).
      refusals.push({ id: -1, reason: 'over WebKit\'s limit on dynamic and session rules: ' + capLeftOut + ' left out' });
    }
    report.refusedMemory = Object.assign({ known: known.size, webkit: \#(webKitBuildLiteral) }, knownState);
    report.rulesetTries = rulesetTries;
    report.busyRetries = busyRetries;
    report.refusedIds = refusedIds;
    report.refusals = refusals;
    report.refusalKinds = refusalKinds;
    report.tabPauses = tabPauses;
    report.notes = notes;
    report.dynamicRules = (state.dynamicRules || []).length;
    report.sessionRules = (state.sessionRules || []).length;
    report.reloaded = (state.rulesetsToReload || []).length;
    report.ok = Object.keys(report.errors).length === 0;
    return report;
  }
  // Connected again when Dew lets the port go while this copy runs (every 2 s at first, then less often).
  let wait = 2000;
  function connect() {
    const port = chrome.runtime.connectNative('dew');
    progress = (name) => { try { port.postMessage({ progress: name }); } catch (e) {} };
    // Said at once, in the turn it connects: Dew lets go only of a port that never says anything (not the relay's).
    progress('connected');
    // A word every minute: WebKit unloads a background whose ports it hasn't posted on for 2 minutes (checked every 30 s),
    // and Dew would start it again at once, a new process each time. Whether or not a state is being applied.
    const alive = setInterval(() => { try { port.postMessage({ alive: true }); } catch (e) {} }, 60000);
    // Dew sends whole states: only the newest waiting one is applied (each apply can be a compile of tens of seconds,
    // and a burst of changes needs only its end). A state a newer one replaced is answered as such, not applied.
    let next = null;
    let busy = false;
    const run = async () => {
      busy = true;
      while (next) {
        const state = next;
        next = null;
        try {
          const report = await apply(state);
          port.postMessage({ applied: report.ok, report });
        } catch (e) {
          port.postMessage({ applied: false, error: String((e && e.message) || e), seq: state.seq });
        }
      }
      busy = false;
    };
    port.onMessage.addListener((state) => {
      wait = 2000;
      // When a state reached this page (Dew's "sent" to here is the delivery; from here to its first step, this page's
      // own work ahead of it).
      progress('received');
      if (next) port.postMessage({ applied: true, report: { superseded: true } });
      next = state;
      if (!busy) run();
    });
    port.onDisconnect.addListener(() => {
      clearInterval(alive);
      setTimeout(connect, wait);
      wait = Math.min(wait * 2, 60000);
    });
  }
  connect();
})();
"""#
}

