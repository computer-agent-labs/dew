import Foundation

/// The page side of one extension, Chromium's, on a WebKit page. First in every content-script list of the copy WebKit
/// loads (`WebKitExtensionClone`), in the extension's content-script world: `chrome` and `browser` become an object of
/// Dew's (an attribute such as `chrome.storage` can't be reassigned on WebKit's), whose messaging and storage go to
/// Chromium's copy through Dew (`dewExtension`, a reply handler in that world; `WebKitExtensionBridge`), and whose
/// `id`, `getURL`, `getManifest`, `i18n` and `dom` stay WebKit's (the same folder, the same id). Each document names
/// itself with a token (`frame`), which Dew maps to the frame and document ids Chromium's copy sees.
///
/// What Dew sends the page comes in through `__dewBridge.dispatch` (`connect`, `message`, `disconnect`, `storage`).
enum WebKitExtensionShim {
  static let fileName = "dew-extension-bridge.js"

  static let source = #"""
(() => {
  if (globalThis.__dewBridge) return;
  const real = globalThis.chrome || globalThis.browser;
  const handler = globalThis.webkit && globalThis.webkit.messageHandlers && globalThis.webkit.messageHandlers.dewExtension;
  if (!real || !real.runtime || !handler) return;
  const hex = () => Array.from(crypto.getRandomValues(new Uint8Array(16)), b => b.toString(16).padStart(2, '0')).join('').toUpperCase();
  const frame = hex();
  const top = (() => { try { return window === window.top; } catch (e) { return false; } })();
  const parentTop = (() => { try { return !top && window.parent === window.top; } catch (e) { return false; } })();
  const call = (op, args) => handler.postMessage(Object.assign({ op, frame, top, parentTop, url: location.href, origin: location.origin }, args || {}));
  const encode = (value) => JSON.stringify(value === undefined ? null : value);
  const decode = (text) => (text === null || text === undefined) ? undefined : JSON.parse(text);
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
  const onMessage = event(), onConnect = event(), onChanged = event();
  const areaChanged = { local: event(), sync: event(), session: event(), managed: event() };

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
    // From Dew: what Chromium's copy sends this page.
    dispatch(json) {
      const d = JSON.parse(json);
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
  globalThis.chrome = shim;
  globalThis.browser = shim;
  // Dew learns this document's frame (and its world's existence) as it starts.
  call('hello', {});
})();
"""#
}
