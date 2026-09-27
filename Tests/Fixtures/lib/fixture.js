// Shared helpers for Dew E2E fixture pages.
//
// Conventions every fixture follows (the in-app runner and CDP validators rely on them):
//   window.__result   plain object with the page's observable results (JSON-serialisable)
//   window.__events   ordered log of {t, type, detail}
//   window.__ready    true once the page finished its own setup
//   window.__loadId   random per document load (detects reloads: must stay stable across UI moves)
//   document.title    pages that have a pass/fail outcome set "<name>: PASS|FAIL" so title-only
//                     observers (sidebar model, state callbacks) can assert without JS evaluation.
(function () {
  if (window.F) return;
  const F = (window.F = {});
  const params = new URLSearchParams(location.search);
  F.params = params;
  F.config = window.FIXTURE || {origin: location.origin, altOrigin: location.origin};
  F.page = (document.documentElement && document.documentElement.dataset.fixture) || location.pathname;
  window.__result = window.__result || {};
  window.__events = window.__events || [];
  window.__loadId = Math.random().toString(36).slice(2, 10) + '-' + Date.now().toString(36);
  window.__ready = false;

  F.now = () => Math.round(performance.now());
  F.epochNow = () => performance.timeOrigin + performance.now();
  F.sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  F.errorString = (e) => (e && e.name ? e.name + ': ' + e.message : String(e));

  F.log = function (type, detail) {
    const e = {t: F.now(), type: type, detail: detail === undefined ? null : detail};
    window.__events.push(e);
    if (window.__events.length > 5000) window.__events.shift();
    const el = document.getElementById('log');
    if (el) {
      const line = document.createElement('div');
      line.textContent = e.t + 'ms ' + type + (detail === undefined ? '' : ' ' + safeJSON(detail));
      el.prepend(line);
      while (el.childNodes.length > 200) el.lastChild.remove();
    }
    return e;
  };

  function safeJSON(v) {
    try { return JSON.stringify(v); } catch (e) { return String(v); }
  }

  // Record a result. opts.post → also send to the fixture server (/__report?key=<page>.<key>).
  F.report = function (key, value, opts) {
    window.__result[key] = value;
    F.log('result', {key: key, value: value});
    if (opts && opts.post) F.post(key, value);
    return value;
  };

  F.post = function (key, value) {
    const base = (F.config && F.config.origin) || location.origin;
    const url = base + '/__report?key=' + encodeURIComponent(F.page + '.' + key);
    try {
      return fetch(url, {method: 'POST', body: JSON.stringify(value), keepalive: true, mode: 'no-cors'}).catch(function () {});
    } catch (e) {
      return Promise.resolve();
    }
  };

  // Notify the embedding app through Dew's injected bridge, when present.
  F.notify = function (name, body) {
    try {
      if (window.dew && typeof window.dew.postMessage === 'function') {
        window.dew.postMessage(name, typeof body === 'string' ? body : JSON.stringify(body));
      }
    } catch (e) {}
  };

  F.ready = function () {
    window.__ready = true;
    F.log('ready');
    F.notify('fixture-ready', F.page);
  };

  F.pass = function (name, ok, detail) {
    F.report('pass', !!ok);
    if (detail !== undefined) F.report('detail', detail);
    document.title = name + ': ' + (ok ? 'PASS' : 'FAIL');
    F.notify('fixture-result', {page: F.page, pass: !!ok});
    return ok;
  };

  F.waitFor = async function (fn, timeout, interval) {
    const until = performance.now() + (timeout || 5000);
    while (performance.now() < until) {
      try {
        const v = await fn();
        if (v) return v;
      } catch (e) {}
      await F.sleep(interval || 50);
    }
    throw new Error('timeout');
  };

  // Rect of an element in CSS px relative to the top-left of the viewport (for synthetic clicks).
  F.rect = function (selector) {
    const el = typeof selector === 'string' ? document.querySelector(selector) : selector;
    if (!el) return null;
    const r = el.getBoundingClientRect();
    return {x: r.x, y: r.y, width: r.width, height: r.height, cx: r.x + r.width / 2, cy: r.y + r.height / 2, dpr: window.devicePixelRatio, zoom: window.visualViewport ? window.visualViewport.scale : 1};
  };

  // Counts frames delivered to a <video> element (requestVideoFrameCallback when available).
  F.countVideoFrames = function (video, key) {
    let n = 0;
    if (video.requestVideoFrameCallback) {
      const cb = function () { n++; F.report(key, n); video.requestVideoFrameCallback(cb); };
      video.requestVideoFrameCallback(cb);
    } else {
      let last = -1;
      setInterval(function () { if (video.currentTime !== last) { last = video.currentTime; n++; F.report(key, n); } }, 33);
    }
    return function () { return n; };
  };

  // Animated canvas used as a camera-free video source (VP9-safe, no proprietary codecs needed).
  F.animatedCanvas = function (canvas, label) {
    const ctx = canvas.getContext('2d');
    let frame = 0;
    function draw() {
      frame++;
      const w = canvas.width, h = canvas.height;
      ctx.fillStyle = 'hsl(' + (frame * 3) % 360 + ' 60% 45%)';
      ctx.fillRect(0, 0, w, h);
      ctx.fillStyle = '#fff';
      ctx.fillRect((frame * 4) % w, h / 2 - 20, 40, 40);
      ctx.font = '20px system-ui';
      ctx.fillText((label || 'frame') + ' ' + frame, 12, 28);
      requestAnimationFrame(draw);
    }
    draw();
    return function () { return frame; };
  };

  // Last trusted pointer events (lets the E2E runner verify that a synthetic click reached the page).
  function describeTarget(t) {
    if (!t || !t.tagName) return String(t);
    return t.tagName.toLowerCase() + (t.id ? '#' + t.id : '');
  }
  ['mousedown', 'click'].forEach(function (type) {
    document.addEventListener(type, function (e) {
      window['__last_' + type] = {x: Math.round(e.clientX), y: Math.round(e.clientY), target: describeTarget(e.target),
        trusted: e.isTrusted, button: e.button, meta: e.metaKey, shift: e.shiftKey, t: performance.now()};
    }, true);
  });
  window.addEventListener('error', function (e) { F.log('error', String(e.message)); });
  window.addEventListener('unhandledrejection', function (e) { F.log('unhandledrejection', F.errorString(e.reason)); });
  document.addEventListener('visibilitychange', function () { F.log('visibility', document.visibilityState); });
})();
