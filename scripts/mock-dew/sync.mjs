// Mock Dew sync: live sync's records. See index.mjs.
//
// Test controls (under /mock-api):
//   GET  /__mock/dump?email=E          {properties, dump (parsed), violations, multipart (structure issues), uploads}
//   POST /__mock/dump                  {email, dump (object or JSON text), properties?}: plant a dump (a real one or
//                                      anything) and its lastDump (default: the dump's own properties) → {violations}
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
    if (m === 'POST' && path === '/v1/sync/snapshots') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const b = body();
      const blob = user.blobs.get(b.sha256);
      if (!blob) return ctx.sendError(res, 409, 'not_uploaded', 'The session wasn\'t uploaded yet.');
      if (blob.length !== b.size) return ctx.sendError(res, 409, 'upload_mismatch', 'The uploaded session doesn\'t match. Upload it again.');
      if (!b.force && (user.head?.version || 0) !== b.baseVersion) {
        return sendJSON(res, 409, {error: {code: 'conflict', message: 'Another device saved a newer session.', head: ctx.headView(user)}});
      }
      const {baseVersion, force, ...meta} = b;
      return sendJSON(res, 201, {head: commit(user, meta)});
    }
    if (m === 'GET' && (match = path.match(/^\/v1\/sync\/snapshots\/([^/]+)$/))) {
      const user = ctx.requireUser(req, res); if (!user) return;
      const snapshot = user.snapshots.find((s) => s.id === match[1]);
      if (!snapshot) return ctx.sendError(res, 404, 'not_found', 'No such cloud session.');
      return sendJSON(res, 200, {url: blobURL(user, snapshot.sha256)});
    }
    if (m === 'DELETE' && path === '/v1/sync') {
      const user = ctx.requireUser(req, res); if (!user) return;
      user.head = null; user.snapshots = []; user.blobs.clear(); user.dump = null;
      return ctx.send(res, 204, '');
    }

    if (mount === 'api' && path === '/__mock/dump') {
      if (m === 'GET') {
        const l = live(user);
        return sendJSON(res, 200, {epoch: l.epoch, seq: l.seq, pushes: l.pushes, records: [...l.rows.values()].sort((a, b) => a.seq - b.seq).map(rowView)});
      }
      if (m === 'POST') {
        const b = body();
        const user = state.users.get(String(b.email || '').toLowerCase());
        if (!user) return sendJSON(res, 404, {error: 'no such user'});
        const text = typeof b.dump === 'string' ? b.dump : JSON.stringify(b.dump);
        let parsed = null;
        try { parsed = JSON.parse(text); } catch { parsed = null; }
        user.dump = text;
        user.lastDump = b.properties !== undefined ? b.properties : (parsed && parsed.properties) || null;
        user.dumpViolations = validateDump(text, user.lastDump, user.id);
        user.multipartIssues = [];
        return sendJSON(res, 200, {ok: true, violations: user.dumpViolations});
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
