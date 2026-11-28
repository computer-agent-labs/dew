// Mock Dew sync: live sync's records. See index.mjs.
//
// Test controls (under /mock-api):
//   GET  /__mock/records?email=E       live sync's records: {epoch, seq, pushes, records: [row…]}
//   POST /__mock/records               {email, deviceId?, changes}: push as another Mac would (→ the push's answer)
//                                      Or {email, preset: "baseline"|"large"|"heavy", options?} or {email, dump}: a Mac
//                                      session (presets.mjs) as the records that Mac pushes (`recordsOf`); what the
//                                      account had and the session hasn't becomes a tombstone (→ {seq, records, tabs})
//   GET  /__mock/planted?email=E       {dump (the session planted last, or null), downloads (pulls that brought records)}
//   GET  /__mock/presets               the preset names
//   POST /__mock/hold-pushes           {email, ms}: this Mac's pushes are merged at once and answered `ms` later (0: at
//                                      once again), as a slow network leaves a push on its way while the person goes on
//
// `/v1/sync/records` merges like the server: per field the later time wins (equal: the larger device id), tombstones,
// a whole record made after its delete comes back, epochs bumped by DELETE /v1/sync. A change that's too large (16 KB, a
// `cookies` or `tweak` record 64 KB), a tweak field the server doesn't know, or not a change at all is left out and listed in the push's `rejected`, as is a cookie set
// whose `base` is older than the mock's, or a push emptying 5 or more sites that have cookies, a wipe (`stale`). Visits in a cleared range sent later are kept, as on the server. No
// WebSocket doorbell: the app polls the mock.

import {buildPreset, PRESETS, recordsOf} from './presets.mjs';

// A tweak's fields, as the server allows them.
const TWEAK_FIELDS = new Set(['recipe', 'on', 'version', 'versions', 'source', 'created', 'updated', 'order']);

export function createSyncRoutes(ctx) {
  const {sendJSON, state} = ctx;
  // `GET /v1/me` (account.mjs) still answers a sync head: there's none any more.
  ctx.headView = () => null;

  const live = (user) => (user.live ||= {epoch: 0, seq: 0, rows: new Map(), pushes: 0});
  const rowView = (row) => ({...row, deleted: row.deletedAt !== undefined});

  // Returns 'stale' for a cookie set based on an older one than the mock's.
  function liveMerge(user, device, change) {
    const l = live(user);
    const key = `${change.collection}/${change.id}`;
    const row = l.rows.get(key);
    const cap = (t) => Math.min(t, Date.now() + 5 * 60 * 1000);
    const write = (fields, times, deletedAt) => {
      l.seq += 1;
      const next = {collection: change.collection, id: change.id, seq: l.seq, device, fields, times};
      if (deletedAt !== undefined) next.deletedAt = deletedAt;
      l.rows.set(key, next);
    };
    if (change.delete !== undefined) {
      const at = cap(change.delete);
      if (!row) return write({}, {}, at);
      if (row.deletedAt !== undefined) return;
      if (at >= Math.max(0, ...Object.values(row.times))) write({}, {}, at);
      return;
    }
    const set = Object.entries(change.set || {}).map(([f, [value, t]]) => [f, value, cap(t)]);
    if (change.collection === 'cookies' && typeof change.base === 'number' && row && row.deletedAt === undefined
      && (row.times.cookies ?? 0) > change.base) return 'stale';
    const whole = () => write(Object.fromEntries(set.map(([f, v]) => [f, v])), Object.fromEntries(set.map(([f, , t]) => [f, t])));
    // Only a whole record makes one (a patch of a pruned one is dropped).
    if (!row) { if (change.create) whole(); return; }
    if (row.deletedAt !== undefined) {
      if (change.create && Math.max(...set.map(([, , t]) => t)) > row.deletedAt) whole();
      return;
    }
    const fields = {...row.fields}, times = {...row.times};
    let changed = false;
    for (const [f, value, t] of set) {
      const known = times[f];
      if (known === undefined || t > known || (t === known && device > row.device && JSON.stringify(fields[f]) !== JSON.stringify(value))) {
        fields[f] = value; times[f] = t; changed = true;
      }
    }
    if (changed) write(fields, times);
  }

  function livePage(user, after, limit = 500) {
    const l = live(user);
    const rows = [...l.rows.values()].filter((r) => r.seq > after).sort((a, b) => a.seq - b.seq);
    const kept = rows.slice(0, limit);
    const more = rows.length > limit;
    // A whole page ends at the last sequence number, as the server's does.
    return {epoch: l.epoch, seq: l.seq, records: kept.map(rowView), more, cursor: more ? kept.at(-1).seq : Math.max(l.seq, after), doorbell: null};
  }

  // Why a change is left out ('invalid', 'too_large'), or null. Only the shape and the size, not every server check.
  function refusal(c) {
    if (!c || typeof c !== 'object' || Array.isArray(c) || typeof c.collection !== 'string' || typeof c.id !== 'string' || !c.id) return 'invalid';
    if (c.base !== undefined && (typeof c.base !== 'number' || !(c.base >= 0))) return 'invalid';
    if (c.cleared !== undefined && typeof c.cleared !== 'boolean') return 'invalid';
    if (c.delete !== undefined) return typeof c.delete === 'number' && c.set === undefined ? null : 'invalid';
    if (!c.set || typeof c.set !== 'object' || Array.isArray(c.set) || Object.keys(c.set).length === 0) return 'invalid';
    if (Object.values(c.set).some((pair) => !Array.isArray(pair) || pair.length !== 2 || typeof pair[1] !== 'number')) return 'invalid';
    if (c.collection === 'tweak' && Object.keys(c.set).some((f) => !TWEAK_FIELDS.has(f))) return 'invalid';
    if (c.collection === 'tweaksettings' && Object.keys(c.set).some((f) => f !== 'off')) return 'invalid';
    return JSON.stringify(c.set).length > (c.collection === 'cookies' || c.collection === 'tweak' ? 64 : 16) * 1024 ? 'too_large' : null;
  }
  const given = (c) => {
    const o = c && typeof c === 'object' && !Array.isArray(c) ? c : {};
    return {collection: typeof o.collection === 'string' ? o.collection : null, id: typeof o.id === 'string' ? o.id : null};
  };

  // As live.ts's `cookieWipe`: a push emptying 5 or more sites that have cookies is a wipe, refused with its other sets
  // over sites with cookies, and that device's empty sets over sites with cookies are refused for 15 minutes after. An
  // empty set marked `cleared` (Clear data) never counts.
  function cookieWipe(l, device, changes) {
    const over = changes.filter((c) => {
      if (c.collection !== 'cookies' || c.delete !== undefined) return false;
      if (c.cleared === true && Array.isArray(c.set?.cookies?.[0]) && c.set.cookies[0].length === 0) return false;
      const row = l.rows.get(`cookies/${c.id}`);
      return row && row.deletedAt === undefined && Array.isArray(row.fields.cookies) && row.fields.cookies.length > 0;
    });
    const emptied = over.filter((c) => Array.isArray(c.set?.cookies?.[0]) && c.set.cookies[0].length === 0);
    const now = Date.now();
    l.cookieWipes ||= new Map();
    const wipe = emptied.length >= 5;
    if (!emptied.length || (!wipe && !(l.cookieWipes.get(device) > now))) return new Set();
    l.cookieWipes.set(device, now + 15 * 60 * 1000);
    return new Set(wipe ? over : emptied);
  }

  function livePush(user, b) {
    const l = live(user);
    if (b.epoch !== undefined && b.epoch !== null && b.epoch !== l.epoch) return {status: 409, body: {error: {code: 'epoch_changed', message: 'The synced data was reset. Sync starts over.', epoch: l.epoch}}};
    if (!Array.isArray(b.changes) || b.changes.length > 500) return {status: 400, body: {error: {code: 'bad_request', message: '`changes` must be a list of at most 500.'}}};
    l.pushes += 1;
    const rejected = [];
    const wiped = cookieWipe(l, String(b.deviceId || ''), b.changes.filter((c) => !refusal(c)));
    for (const change of b.changes) {
      const bad = refusal(change);
      if (bad) { rejected.push({...given(change), reason: bad}); continue; }
      if (wiped.has(change)) { rejected.push({collection: change.collection, id: change.id, reason: 'stale'}); continue; }
      if (liveMerge(user, String(b.deviceId || ''), change) === 'stale') rejected.push({collection: change.collection, id: change.id, reason: 'stale'});
    }
    return {status: 200, body: {...livePage(user, Number(b.after) || 0), rejected}};
  }

  return async function route(r) {
    const {req, res, path} = r;
    const m = req.method;
    const body = () => r.json() || {};

    if (m === 'POST' && path === '/v1/sync/records') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const out = livePush(user, body());
      const hold = live(user).holdPushesMs || 0;
      if (hold > 0) await new Promise((resolve) => setTimeout(resolve, hold));
      return sendJSON(res, out.status, out.body);
    }
    if (m === 'GET' && path === '/v1/sync/records') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const page = livePage(user, Number(r.q.get('after')) || 0, Math.min(500, Number(r.q.get('limit')) || 500));
      if (page.records.length) live(user).downloads = (live(user).downloads || 0) + 1;
      return sendJSON(res, 200, page);
    }
    if (path === '/__mock/records') {
      const email = m === 'GET' ? r.q.get('email') : body().email;
      const user = state.users.get(String(email || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      if (m === 'GET') {
        const l = live(user);
        return sendJSON(res, 200, {epoch: l.epoch, seq: l.seq, pushes: l.pushes, records: [...l.rows.values()].sort((a, b) => a.seq - b.seq).map(rowView)});
      }
      if (m === 'POST') {
        const b = body();
        if (b.preset !== undefined || b.dump !== undefined) {
          const preset = b.preset !== undefined ? buildPreset(String(b.preset), {...(b.options || {}), time: Date.now() / 1000}) : null;
          if (b.preset !== undefined && !preset) return sendJSON(res, 400, {error: `unknown preset; known: ${PRESETS.join(', ')}`});
          const dump = preset ? preset.dump : typeof b.dump === 'string' ? JSON.parse(b.dump) : b.dump;
          const changes = recordsOf(dump);
          const l = live(user), device = b.deviceId || 'mock-other-mac', keep = new Set(changes.map((c) => `${c.collection}/${c.id}`));
          for (const [key, row] of l.rows) if (row.deletedAt === undefined && !keep.has(key)) liveMerge(user, device, {collection: row.collection, id: row.id, delete: Date.now()});
          for (const change of changes) liveMerge(user, device, change);
          l.planted = dump;
          return sendJSON(res, 200, {ok: true, seq: l.seq, records: changes.length, tabs: changes.filter((c) => c.collection === 'page').length,
                                     ...(preset ? {preset: b.preset} : {})});
        }
        const out = livePush(user, {deviceId: b.deviceId || 'mock-other-mac', after: 0, changes: b.changes || []});
        return sendJSON(res, out.status, out.body);
      }
    }
    if (path === '/__mock/hold-pushes' && m === 'POST') {
      const b = body();
      const user = state.users.get(String(b.email || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      live(user).holdPushesMs = Math.max(0, Number(b.ms) || 0);
      return sendJSON(res, 200, {ok: true, ms: live(user).holdPushesMs});
    }
    if (path === '/__mock/presets' && m === 'GET') return sendJSON(res, 200, {presets: PRESETS});
    if (path === '/__mock/planted' && m === 'GET') {
      const user = state.users.get(String(r.q.get('email') || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      return sendJSON(res, 200, {dump: live(user).planted || null, downloads: live(user).downloads || 0});
    }
    if (m === 'DELETE' && path === '/v1/sync') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const l = live(user); l.epoch += 1; l.rows.clear();
      return ctx.send(res, 204, '');
    }
    return false;
  };
}
