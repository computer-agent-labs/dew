// Mock Dew sync: live sync's records. See index.mjs.
//
// Test controls (under /mock-api):
//   GET  /__mock/dump?email=E          {head, dump (the head's session, parsed), violations, uploads, commits}
//   POST /__mock/dump                  {email, dump (object or JSON text), deviceId?, deviceName?, appVersion?, format?}:
//                                      make a session the head, as another device would (→ {head, violations})
//                                      Or {email, preset: "baseline"|"large"|"heavy", options?, ...}: the same with a
//                                      generated desktop session (presets.mjs; the user's id, time = now, options e.g.
//                                      {pages: 5000, origin}) → {head, violations, preset, tabs}
//   GET  /__mock/presets               the preset names
import crypto, {createHash} from 'node:crypto';
import {deflateRawSync, inflateRawSync} from 'node:zlib';
import {buildPreset, PRESETS} from './presets.mjs';

export function createSyncRoutes(ctx) {
  const {sendJSON, state} = ctx;
  // `GET /v1/me` (account.mjs) still answers a sync head: there's none any more.
  ctx.headView = () => null;

  const live = (user) => (user.live ||= {epoch: 0, seq: 0, rows: new Map(), pushes: 0});
  const rowView = (row) => ({...row, deleted: row.deletedAt !== undefined});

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

  function livePush(user, b) {
    const l = live(user);
    if (b.epoch !== undefined && b.epoch !== null && b.epoch !== l.epoch) return {status: 409, body: {error: {code: 'epoch_changed', message: 'The synced data was reset. Sync starts over.', epoch: l.epoch}}};
    if (!Array.isArray(b.changes) || b.changes.length > 500) return {status: 400, body: {error: {code: 'bad_request', message: '`changes` must be a list of at most 500.'}}};
    l.pushes += 1;
    for (const change of b.changes) liveMerge(user, String(b.deviceId || ''), change);
    return {status: 200, body: livePage(user, Number(b.after) || 0)};
  }

  return async function route(r) {
    const {req, res, path} = r;
    const m = req.method;
    const body = () => r.json() || {};

    if (m === 'POST' && path === '/v1/sync/records') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const out = livePush(user, body());
      return sendJSON(res, out.status, out.body);
    }
    if (m === 'GET' && path === '/v1/sync/records') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const b = body();
      if (!/^[0-9a-f]{64}$/.test(b.sha256 || '')) return ctx.sendError(res, 400, 'bad_request', '`sha256` must be 64 hex characters.');
      if (user.blobs.has(b.sha256) && user.snapshots.some((s) => s.sha256 === b.sha256)) return sendJSON(res, 200, {exists: true});
      return sendJSON(res, 200, {exists: false, method: 'PUT', url: blobURL(user, b.sha256),
        headers: {'x-amz-checksum-sha256': Buffer.from(b.sha256, 'hex').toString('base64'), 'x-amz-sdk-checksum-algorithm': 'SHA256'}});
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
        const user = state.users.get(String(b.email || '').toLowerCase());
        if (!user) return sendJSON(res, 404, {error: 'no such user'});
        let preset = null;
        if (b.preset !== undefined) {
          preset = buildPreset(String(b.preset), {...(b.options || {}), userId: user.id, time: Date.now() / 1000});
          if (!preset) return sendJSON(res, 400, {error: `unknown preset; known: ${PRESETS.join(', ')}`});
        }
        const text = preset ? JSON.stringify(preset.dump) : typeof b.dump === 'string' ? b.dump : JSON.stringify(b.dump);
        let properties = {};
        try { properties = JSON.parse(text).properties || {}; } catch { properties = {}; }
        const blob = deflateRawSync(Buffer.from(text, 'utf8'));
        const sha256 = createHash('sha256').update(blob).digest('hex');
        user.blobs.set(sha256, blob);
        const head = commit(user, {
          sha256, size: blob.length, encoding: 'deflate', format: b.format || 'dew-session', formatVersion: b.formatVersion ?? 1,
          appVersion: b.appVersion || properties.appBuild || '0.0.0', deviceId: b.deviceId || 'mock-other-device',
          deviceName: b.deviceName || properties.deviceName || 'Another Mac', includesCookies: !!properties.options?.includeCookies,
          includesPrivate: !!properties.options?.includePrivate, clientTime: properties.time ?? Date.now() / 1000,
        });
        return sendJSON(res, 200, {ok: true, head, violations: user.dumpViolations,
                                   ...(preset ? {preset: b.preset, tabs: preset.dump.tabs.length} : {})});
      }
    }
    if (m === 'DELETE' && path === '/v1/sync') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const l = live(user); l.epoch += 1; l.rows.clear();
      return ctx.send(res, 204, '');
    }
    return false;
  };
}
