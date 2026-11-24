import DewCore
import WebKit

/// What Dew runs in a WebKit page, in its own content world (`WebKitPageScripts.world`): the page's scripts never see it
/// and can't post to its message handlers. DOM events reach every world, so it hears the page's media elements:
/// - protected playback's failures (`ProtectedPlaybackReport`, judged by `ProtectedPlaybackClassifier`), only on an
///   element proven FairPlay for its current source: its own `encrypted` event had FairPlay's init data (`sinf` / `skd`;
///   `cenc`, `keyids`, `webm` and others prove nothing), or it fired the legacy `webkitneedkey`; `emptied` / `loadstart`
///   (another source) undo it. The page's `requestMediaKeySystemAccess`,
///   `generateRequest` and key statuses aren't seen from here (they're the page's own objects; Chromium's watcher sees
///   them). On such an element: its `error` while it has media keys (with whether it still had a source), WebKit's
///   legacy `webkitkeyerror`, and a stall: a key wait (`waitingforkey`, or the FairPlay proof itself: encrypted media
///   with no key yet), then for `ProtectedPlaybackClassifier.webKitKeyWaitSeconds` no `playing` / `canplay` /
///   `loadeddata`, no `readyState` of HAVE_FUTURE_DATA or more and no progress, per source; only time the page is visible
///   and the element asked to play counts (paused, the clock stops and `play` goes on from there; hidden, it stops and
///   coming back starts the whole wait again); a seek, another source or the element leaving the document ends it. Only the browser's own events (`isTrusted`);
/// - what the page plays (`media`): a video, a protected video (one with media keys: no snapshot is taken of the page
///   then), and sound;
/// - the first edit typed into a field of the document (`edit`): the funnel's unsaved-input check; said again when the
///   document comes back from the back/forward cache (its commit is a new one for the app);
/// - the first paint (`painted`): two animation frames after its document committed, so the view shows once there's
///   something in it.
@MainActor
enum WebKitPageScripts {
  static let world = WKContentWorld.world(name: "dew")
  /// Message handlers in `world`.
  static let drmHandler = "dewDRM"
  static let mediaHandler = "dewMedia"
  static let editHandler = "dewEdit"

  static var userScripts: [WKUserScript] {
    [WKUserScript(source: watcher, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world)]
  }

  /// Resolves after two animation frames (the page drew once), or after 1.5 s.
  static let twoFrames = """
  return await new Promise(r => { const t = setTimeout(() => r(false), 1500); \
  requestAnimationFrame(() => requestAnimationFrame(() => { clearTimeout(t); r(true); })); });
  """

  static var watcher: String {
    """
    (() => {
      const STALL_MS = \(Int(ProtectedPlaybackClassifier.webKitKeyWaitSeconds * 1000));
      const handlers = (window.webkit && window.webkit.messageHandlers) || {};
      const post = (name, o) => { try { handlers[name] && handlers[name].postMessage(JSON.stringify(o)); } catch (e) {} };
      let told = 0;
      const tell = o => { if (told++ < 20) { o.trusted = true; post('\(drmHandler)', o); } };
      const isMedia = el => el instanceof HTMLMediaElement;
      const keysOf = el => !!(el.mediaKeys || el.webkitKeys);
      // A player emptying its element (`src = ''`) fails with code 4 and no source left.
      const hasSource = el => el.getAttribute('src') !== '' && !!(el.currentSrc || el.srcObject);
      // Elements proven FairPlay, and how: 'sinf' / 'skd' (their own `encrypted` event), 'legacy' (`webkitneedkey`).
      const fairPlay = new WeakMap();
      const keySystem = el => fairPlay.get(el) === 'legacy' ? ((el.webkitKeys && el.webkitKeys.keySystem) || 'com.apple.fps.1_0') : 'com.apple.fps';
      document.addEventListener('encrypted', e => {
        const t = String((e.isTrusted && e.initDataType) || '').toLowerCase();
        if (isMedia(e.target) && (t === 'sinf' || t === 'skd')) fairPlay.set(e.target, t);
      }, true);
      document.addEventListener('webkitneedkey', e => { if (e.isTrusted && isMedia(e.target)) fairPlay.set(e.target, 'legacy'); }, true);
      // The proof is the source's: a player that empties its element or loads another source proves FairPlay again.
      for (const t of ['emptied', 'loadstart']) document.addEventListener(t, e => { if (isMedia(e.target)) fairPlay.delete(e.target); }, true);
      document.addEventListener('webkitkeyerror', e => {
        if (e.isTrusted && fairPlay.has(e.target)) tell({ kind: 'legacy-key-error', keySystem: keySystem(e.target) });
      }, true);
      const once = new WeakSet();
      document.addEventListener('error', e => {
        const el = e.target;
        if (!e.isTrusted || !isMedia(el) || !el.error || once.has(el.error) || !fairPlay.has(el)) return;
        once.add(el.error);
        tell({ kind: 'media-error', code: el.error.code, keys: keysOf(el), source: hasSource(el), keySystem: keySystem(el) });
      }, true);
      // A stall is counted per source from its key wait (the FairPlay proof, `waitingforkey`); what says the key came
      // (or the wait is over) ends it.
      const ends = ['playing', 'canplay', 'loadeddata', 'timeupdate', 'seeking', 'emptied', 'loadstart'];
      const stalls = new WeakMap();
      // The watched players, held weakly: one taken out of the document while paused (no timer then) can go at once,
      // without waiting for the next visibilitychange.
      const watched = new Set();
      document.addEventListener('visibilitychange', e => {
        for (const ref of watched) { const el = ref.deref(), w = el && stalls.get(el); if (w) w.arm(e); else watched.delete(ref); }
      }, true);
      const watchStall = el => {
        if (stalls.has(el) || !fairPlay.has(el)) return;
        const src = el.currentSrc, ref = new WeakRef(el);
        let since = 0, counted = 0, at = el.currentTime, timer = 0;
        // The clock runs only while the page shows and the element is asked to play. A pause keeps what was counted
        // (play goes on from there); hiding the page or coming back starts the whole wait again. An element taken
        // out of the document lets the watch go.
        const arm = e => {
          if (timer) counted += performance.now() - since;
          clearTimeout(timer);
          timer = 0;
          if (!el.isConnected) return end();
          if (e && e.type === 'visibilitychange') counted = 0;
          if (document.hidden || el.paused) return;
          since = performance.now(); at = el.currentTime;
          timer = setTimeout(check, Math.max(0, STALL_MS - counted) + 50);
        };
        const on = e => { if (e.type !== 'timeupdate' || el.currentTime > at + 0.1) end(); };
        const end = () => {
          clearTimeout(timer);
          for (const t of ends) el.removeEventListener(t, on, true);
          for (const t of ['play', 'pause']) el.removeEventListener(t, arm, true);
          watched.delete(ref);
          stalls.delete(el);
        };
        const check = () => {
          if (!el.isConnected || el.currentSrc !== src || el.readyState >= 3 || el.currentTime > at + 0.1) return end();
          if (document.hidden || el.paused) return arm();
          const ms = Math.round(counted + performance.now() - since);
          if (ms < STALL_MS) { timer = setTimeout(check, STALL_MS - ms + 50); return; }
          tell({ kind: 'stall', stalledMs: ms, advanced: false, paused: el.paused, hidden: document.hidden, keySystem: keySystem(el) });
          end();
        };
        for (const t of ends) el.addEventListener(t, on, true);
        for (const t of ['play', 'pause']) el.addEventListener(t, arm, true);
        watched.add(ref);
        stalls.set(el, { arm, end });
        arm();
      };
      // Encrypted media with no key yet waits from its proof (a refused licence often never reaches `waitingforkey`).
      for (const t of ['encrypted', 'webkitneedkey', 'waitingforkey'])
        document.addEventListener(t, e => { if (e.isTrusted && isMedia(e.target)) watchStall(e.target); }, true);
      // The first edit (the funnel's unsaved-input check): typed, pasted, cut or dropped by the person. Conservative: any
      // trusted `input` / `beforeinput` counts, whatever its target (`composedPath()[0]`: inside an open shadow root;
      // a closed root's field shows as its host, any element), unless that target is plainly no field: a slider (a
      // player's seek or volume). Counting too much only shows the bar instead of switching by itself.
      let edited = false;
      const plainlyNoField = t => t instanceof HTMLInputElement && t.type === 'range';
      const onEdit = e => {
        if (edited || !e.isTrusted) return;
        if (plainlyNoField(e.composedPath()[0] || e.target)) return;
        edited = true;
        post('\(editHandler)', {});
      };
      for (const t of ['beforeinput', 'input']) document.addEventListener(t, onEdit, true);
      // Back from the back/forward cache: the app's commit for it starts clean, so what was typed is said again.
      window.addEventListener('pageshow', e => { if (e.persisted && edited) post('\(editHandler)', {}); }, true);
      // What plays: reported when it changes.
      let last = '', pending = false;
      const compute = () => {
        pending = false;
        let video = false, prot = false, audible = false;
        document.querySelectorAll('video,audio').forEach(el => {
          const playing = !el.paused && !el.ended && el.readyState > 1;
          if (el.tagName === 'VIDEO' && playing) video = true;
          if (el.tagName === 'VIDEO' && keysOf(el)) prot = true;
          if (playing && !el.muted && el.volume > 0) audible = true;
        });
        const now = (video ? '1' : '0') + (prot ? '1' : '0') + (audible ? '1' : '0');
        if (now !== last) { last = now; post('\(mediaHandler)', { v: video, p: prot, a: audible }); }
      };
      const schedule = () => { if (!pending) { pending = true; setTimeout(compute, 50); } };
      for (const t of ['play', 'playing', 'pause', 'ended', 'emptied', 'volumechange', 'loadeddata', 'encrypted', 'waitingforkey'])
        document.addEventListener(t, schedule, true);
      setInterval(() => { if (last !== '' && last !== '000') schedule(); }, 2000);
    })();
    """
  }
}
