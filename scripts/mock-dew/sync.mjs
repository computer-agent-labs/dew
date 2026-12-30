// Mock Dew sync: live sync's records. See index.mjs.
//
// Test controls (under /mock-api):
//   GET  /__mock/records?email=E       live sync's records: {epoch, seq, pushes, records: [row…]}, each row with when the
//                                      mock last wrote it (`writtenAt`, ms; only here, not in the app's pages)
//   POST /__mock/records               {email, deviceId?, changes, format?}: push as another Mac would, on the account's
//                                      format unless `format` is given (→ the push's answer)
//                                      Or {email, preset: "baseline"|"large"|"heavy", options?} or {email, dump}: a Mac
//                                      session (presets.mjs) as the records that Mac pushes (`recordsOf`); what the
//                                      account had and the session hasn't becomes a tombstone (→ {seq, records, tabs})
//   GET  /__mock/planted?email=E       {dump (the session planted last, or null), downloads (pulls that brought records)}
//   POST /__mock/hold-pushes           {email, ms}: this Mac's pushes are merged at once and answered `ms` later (0: at
//                                      once again), as a slow network leaves a push on its way while the person goes on
//   POST /__mock/versions              {email, at?, kind?}: a full version copy of the account's sidebar and Shelves now,
//                                      dated `at` (ms; default now) (→ {id}). The mock has no cron and no deltas.
//   GET  /__mock/versions?email=E      the versions: {versions: [{id, at, kind, workspaces, pages, hash}]}
//   POST /__mock/sync-format           {email, format}: the account's sync format; a push or pull
//                                      below it is refused with 426 `update_required` (→ {format})
//   POST /__mock/sync-formats          {email, formats}: the highest sync format the server knows (default 2; its
//                                      pages say it, with the account's `format`). 0: a server from
//                                      before format 1, whose pages say neither
//   POST /__mock/encrypted-sync        {email, on}: the per-account switch: answers say `seal: true`
//   POST /__mock/keyjoin/expire        {email, id}: a join request runs out now, as the server's expiry after 15 minutes
//   POST /__mock/encrypted-sync-rollout {stage}: `manual` (the default), `new` or `nudge`: how far the
//                                      server's rollout has gone. New accounts start on from `new` (index.mjs), and
//                                      `GET /v1/sync/encryption` offers Turn on, and from `nudge` the sidebar's card
//   POST /__mock/sync-device           {email, deviceId, sealing, seenAt?}: a Mac of the account as its last push left it
//                                      (`sealing: false`: an older Dew), for `/v1/sync/encryption`'s `olderMacs`
//
// Version history: `GET /v1/sync/versions` and `POST /v1/sync/versions/restore {id}`, with
// the server's answers and the same restore (an exact rewind of the sidebar and Shelves but profiles made since and
// private workspaces, a "Before restore" copy first), from full copies only. `DELETE /v1/sync` keeps a "reset" copy.
//
// `/v1/sync/records` merges like the server: per field the later time wins (equal: the larger device id), tombstones,
// a whole record made after its delete comes back, epochs bumped by DELETE /v1/sync. A change that's too large (16 KB, a
// `cookies` or `tweak` record 64 KB), a tweak field the server doesn't know, or not a change at all is left out and listed in the push's `rejected`, as is a cookie set
// whose `base` is older than the mock's, or a push emptying 5 or more sites that have cookies, a wipe (`stale`). Visits in a
// cleared range sent later are kept, as on the server. Once a `synckey/account` is set the account is sealed, Reset account
// included: a readable value in a sealed collection is refused, and its `migrated` takes the readable ones off, as on the
// server. Join requests (`keyjoin`) follow the server's rules (`mergeJoin`): who writes which field, the first answer
// wins, 15 minutes, 5 an hour. No WebSocket doorbell: the app polls the mock.

import crypto from 'node:crypto';

import {buildPreset, PRESETS, recordsOf} from './presets.mjs';

// As the server does it.
const RESTORABLE = new Set(['workspace', 'page', 'folder', 'divider', 'applet', 'favorite', 'profile', 'bookmark']);
const RECENT_MINUTES = [5, 15, 30];

function canonical(value) {
  if (Array.isArray(value)) return value.map(canonical);
  if (value && typeof value === 'object') return Object.fromEntries(Object.keys(value).sort().map((k) => [k, canonical(value[k])]));
  return value;
}

// A version's state: `collection/id` → {c, id, fields}.
function versionInfo(state) {
  let workspaces = 0, pages = 0;
  for (const r of state.values()) {
    if (r.c === 'workspace' && r.fields.incognito !== true) workspaces += 1;
    else if (r.c === 'page') pages += 1;
  }
  const rows = [...state.values()].sort((a, b) => (a.c === b.c ? (a.id < b.id ? -1 : a.id > b.id ? 1 : 0) : a.c < b.c ? -1 : 1));
  // A workspace's `theme: null` hashes as a workspace without the field, as the server's.
  const fieldsOf = (r) => r.c === 'workspace' && r.fields.theme === null ? Object.fromEntries(Object.entries(r.fields).filter(([f]) => f !== 'theme')) : r.fields;
  const hash = crypto.createHash('sha256').update(JSON.stringify(rows.map((r) => [r.c, r.id, canonical(fieldsOf(r))]))).digest('hex').slice(0, 32);
  return {workspaces, pages, hash};
}

// As `planRestore`: the version's records back, what's been made since deleted, but profiles made since and workspaces
// private (a stub) then or now, which stay as they are; `addBack` is the version's pages, folders and dividers of
// workspaces private now and normal then.
function planRestore(version, now) {
  const stub = (r) => r.c === 'workspace' && r.fields.incognito === true;
  const stubsThen = new Set([...version.values()].filter(stub).map((r) => r.id));
  const stubsNow = new Set([...now.values()].filter(stub).map((r) => r.id));
  const kept = new Set([...stubsThen, ...stubsNow]);
  const folderWorkspace = new Map();
  for (const state of [version, now]) for (const r of state.values()) if (r.c === 'folder' && !folderWorkspace.has(r.id)) folderWorkspace.set(r.id, r.fields.workspace);
  const workspaceOf = (r) => r.c === 'workspace' ? r.id : r.c === 'page' || r.c === 'folder' ? r.fields.workspace
    : r.c === 'divider' ? folderWorkspace.get(String(r.fields.folder)) : undefined;
  const inKept = (r) => !!r && typeof workspaceOf(r) === 'string' && kept.has(workspaceOf(r));
  const writes = [], deletes = [], addBack = [];
  // A workspace from before workspaces had colours of their own goes back on the app's theme, as the server's.
  for (const [k, then] of version) {
    if (inKept(then) || inKept(now.get(k))) continue;
    writes.push(then.c === 'workspace' && !('theme' in then.fields) ? {...then, fields: {...then.fields, theme: null}} : then);
  }
  for (const [k, today] of now) if (!version.has(k) && today.c !== 'profile' && !inKept(today)) deletes.push(today);
  for (const then of version.values()) {
    if (!['page', 'folder', 'divider'].includes(then.c)) continue;
    const w = workspaceOf(then);
    if (typeof w === 'string' && stubsNow.has(w) && !stubsThen.has(w) && version.has(`workspace/${w}`)) addBack.push({collection: then.c, id: then.id, fields: then.fields});
  }
  return {writes, deletes, addBack};
}

// A tweak's fields, as the server allows them.
const TWEAK_FIELDS = new Set(['recipe', 'on', 'version', 'versions', 'source', 'created', 'updated', 'order']);
// End-to-end encrypted history's key records, as the server allows them.
const SYNCKEY_FIELDS = new Set(['keyId', 'wrapped', 'made', 'migrated']);
const SYNCKEY_IDS = new Set(['account', 'recovery']);
// Join requests (the server's `mergeJoin`).
const JOIN_ASKER_CREATE = new Set(['name', 'commit', 'made']);
const JOIN_ASKER_REVEAL = new Set(['pub', 'nonce']);
const JOIN_ANSWERER = new Set(['answer', 'by', 'byName', 'sealed', 'refused']);
const JOIN_TTL = 15 * 60 * 1000;
const VISIT_FIELDS = new Set(['url', 'title', 'time']);
const COOKIE_FIELDS = new Set(['cookies', 'empty']);
// As the server's `SEALED`: the fields sealed once an epoch is, and the
// collections whose ids must be opaque.
const OPAQUE = /^s\/[A-Za-z0-9_-]{16,64}$/;
const fieldsOf = (...f) => ({fields: new Set(f)});
const SEALED = {
  profile: fieldsOf('name'), bookmark: fieldsOf('title', 'url', 'icon', 'keepsTitle', 'source', 'sourceId'), workspace: fieldsOf('title', 'icon', 'iconUrl', 'iconImage', 'pinnedExtensions', 'theme'), folder: fieldsOf('name', 'icon'),
  divider: fieldsOf('name', 'icon'), page: fieldsOf('url', 'title', 'overriddenTitle', 'favicon', 'pinnedUrl', 'lockedUrl'),
  favorite: fieldsOf('url', 'title', 'overriddenTitle', 'favicon', 'pinnedUrl'),
  applet: fieldsOf('url', 'title', 'overriddenTitle', 'favicon', 'lockedUrl'),
  site: {...fieldsOf('camera', 'microphone', 'location', 'notifications', 'autoPlay', 'adBlock', 'popOuts', 'zoom', 'userAgent', 'openIn'), opaqueIds: OPAQUE},
  rule: fieldsOf('match', 'text'), tweak: fieldsOf('recipe', 'versions', 'source'),
  settings: fieldsOf('pinnedExtensions', 'customTheme', 'translationLanguage', 'notTranslated', 'tone', 'role', 'savedPrompts', 'instructions', 'tidyInstructions', 'buttons'),
  visit: {...fieldsOf('url', 'title'), opaqueIds: OPAQUE}, cookies: {...fieldsOf('cookies'), opaqueIds: OPAQUE},
  commandsettings: fieldsOf('searchEngine', 'researchEngine'), sitesearch: {...fieldsOf('address'), opaqueIds: OPAQUE},
  sitesearchoff: {...fieldsOf('off'), opaqueIds: OPAQUE},
  webext: {...fieldsOf('name'), opaqueIds: OPAQUE},
  extdefaults: fieldsOf('passwordManager', 'adBlocker'), agentthread: fieldsOf('title', 'execution', 'executionMacName'),
  agentevent: fieldsOf('text', 'deliveryNote'), symbol: fieldsOf('name', 'svg'),
};
// As the server: what an older build's incognito stub leaves on a workspace's row.
const leftOnStub = (collection, fields) => collection === 'workspace' && fields.incognito === true ? ['theme', 'iconImage'].filter((f) => fields[f] != null) : [];
const SEALED_VALUE = /^e1\.([A-Za-z0-9_-]{16})\.[A-Za-z0-9+/]+={0,2}$/;
const isSealedValue = (v, keyId) => { const m = typeof v === 'string' ? SEALED_VALUE.exec(v) : null; return m !== null && (keyId === undefined || m[1] === keyId); };
const sealable = (c, keyId) => {
  const rule = SEALED[c.collection];
  if (!rule) return true;
  if (rule.opaqueIds && !rule.opaqueIds.test(c.id)) return false;
  if (!c.set) return true;
  return Object.entries(c.set).every(([f, [v]]) => !rule.fields.has(f) || v === null || isSealedValue(v, keyId ?? undefined));
};
// A drawn symbol's fields, as the server allows them.
const SYMBOL_FIELDS = new Set(['name', 'svg', 'format', 'by', 'created']);

export function createSyncRoutes(ctx) {
  const {sendJSON, state} = ctx;
  // `GET /v1/me` (account.mjs) still answers a sync head: there's none any more.
  ctx.headView = () => null;

  const live = (user) => (user.live ||= {epoch: 0, seq: 0, rows: new Map(), pushes: 0});
  // Each Mac that pushed, whether it seals and when (the server's `syncDevices`).
  const noteDevice = (user, device, sealing, seenAt = Date.now()) => {
    const l = live(user);
    (l.devices ||= new Map()).set(String(device || ''), {sealing: sealing === true, seenAt});
  };
  // As the server does it: on, offered, the nudge, and the Macs seen in 30 days that don't seal.
  const encryptionView = (user) => {
    const stage = state.encryptedSyncStage || 'manual';
    const l = live(user), since = Date.now() - 30 * 86_400_000;
    const on = user.encryptedSync === true || l.sealed === true;
    const olderMacs = [...(l.devices || new Map()).values()].filter((d) => d.seenAt >= since && !d.sealing)
      .sort((a, b) => b.seenAt - a.seenAt).map((d) => ({lastSynced: d.seenAt}));
    return {on, sealed: l.sealed === true, offer: stage !== 'manual', nudge: stage === 'nudge' && !on && olderMacs.length === 0, olderMacs};
  };
  const rowView = ({writtenAt, ...row}) => ({...row, deleted: row.deletedAt !== undefined});

  // Returns 'stale' for a cookie set based on an older one than the mock's.
  function liveMerge(user, device, change) {
    const l = live(user);
    const key = `${change.collection}/${change.id}`;
    const row = l.rows.get(key);
    const cap = (t) => Math.min(t, Date.now() + 5 * 60 * 1000);
    const write = (fields, times, deletedAt) => {
      // As the server: an incognito workspace's row keeps no colours or icon picture of its own, on every write.
      const left = deletedAt === undefined ? leftOnStub(change.collection, fields) : [];
      if (left.length > 0) {
        const newest = Math.max(...Object.values(times));
        fields = {...fields, ...Object.fromEntries(left.map((f) => [f, null]))};
        times = {...times, ...Object.fromEntries(left.map((f) => [f, newest]))};
      }
      l.seq += 1;
      const next = {collection: change.collection, id: change.id, seq: l.seq, device, fields, times, writtenAt: Date.now()};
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
    if (change.collection === 'synckey' && change.set) {
      // One key per epoch; a recovery wrap is of the account's key.
      const keyId = change.set.keyId?.[0];
      if (change.id === 'account' && row && row.deletedAt === undefined && typeof row.fields.keyId === 'string' && keyId !== undefined && keyId !== row.fields.keyId) return 'stale';
      if (change.id === 'recovery' && l.rows.get('synckey/account')?.fields.keyId !== keyId) return 'invalid';
    }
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
      // A sealed value replaces a readable one whatever the times.
      const seals = SEALED[change.collection]?.fields.has(f) && isSealedValue(value) && fields[f] != null && !isSealedValue(fields[f]);
      if (seals || known === undefined || t > known || (t === known && device > row.device && JSON.stringify(fields[f]) !== JSON.stringify(value))) {
        fields[f] = value; times[f] = t; changed = true;
      }
    }
    // An incognito workspace's colours and picture are cleared in `write`, this one's too when only they are left (an
    // older stub's).
    if (leftOnStub(change.collection, fields).length > 0) changed = true;
    if (changed) write(fields, times);
  }

  // A join request's change, as the server's `mergeJoin`: 'stale', 'invalid', or undefined (taken or no change).
  function joinMerge(user, device, change) {
    const l = live(user);
    const key = `keyjoin/${change.id}`;
    const row = l.rows.get(key);
    const open = row && row.deletedAt === undefined ? row : null;
    const asker = device === change.id;
    const now = Date.now();
    const write = (fields, times, deletedAt) => {
      l.seq += 1;
      const next = {collection: 'keyjoin', id: change.id, seq: l.seq, device, fields, times};
      if (deletedAt !== undefined) next.deletedAt = deletedAt;
      l.rows.set(key, next);
    };
    if (change.delete !== undefined) {
      if (!open) return;
      if (!asker && open.fields.by !== device) return 'invalid';
      return void write({}, {}, now);
    }
    const set = change.set || {}, named = Object.keys(set), value = (f) => set[f]?.[0];
    if (change.create) {
      if (!asker || named.some((f) => !JOIN_ASKER_CREATE.has(f)) || typeof value('commit') !== 'string') return 'invalid';
      if ((l.joinTimes = (l.joinTimes || []).filter((t) => t > now - 3_600_000)).length >= 5) return 'limited';
      l.joinTimes.push(now);
      const fields = {opened: now}, times = {opened: now};
      for (const f of named) { fields[f] = value(f); times[f] = set[f][1]; }
      return void write(fields, times);
    }
    if (!open || now > open.fields.opened + JOIN_TTL) return 'stale';
    if (asker) {
      if (named.some((f) => !JOIN_ASKER_REVEAL.has(f)) || typeof open.fields.answer !== 'string') return 'invalid';
      if (typeof open.fields.pub === 'string' && named.some((f) => open.fields[f] !== value(f))) return 'invalid';
    } else {
      if (named.some((f) => !JOIN_ANSWERER.has(f))) return 'invalid';
      if (typeof open.fields.answer !== 'string') {
        if (typeof value('answer') !== 'string' || value('by') !== device || named.includes('sealed') || named.includes('refused')) return 'invalid';
      } else {
        if (open.fields.by !== device) return 'stale';
        if (named.some((f) => (f === 'answer' || f === 'by') && open.fields[f] !== value(f))) return 'invalid';
      }
      if (named.includes('sealed') && typeof open.fields.pub !== 'string') return 'invalid';
    }
    const fields = {...open.fields}, times = {...open.times};
    let changed = false;
    for (const f of named) { if (JSON.stringify(fields[f]) !== JSON.stringify(value(f))) { fields[f] = value(f); times[f] = set[f][1]; changed = true; } }
    if (changed) write(fields, times);
  }

  function livePage(user, after, limit = 500) {
    const l = live(user);
    const rows = [...l.rows.values()].filter((r) => r.seq > after).sort((a, b) => a.seq - b.seq);
    const kept = rows.slice(0, limit);
    const more = rows.length > limit;
    // A whole page ends at the last sequence number, as the server's does.
    // `sealed`: the account is sealed, its epoch's key there or not yet (after Reset account), as the server says;
    // `seal`: the account is switched on for encrypted sync (a Mac makes the key if there's none).
    // `format` and `formats`: the account's sync format and the highest the server knows (none from a server before 1).
    const formats = l.formats ?? 2;
    return {epoch: l.epoch, seq: l.seq, records: kept.map(rowView), more, cursor: more ? kept.at(-1).seq : Math.max(l.seq, after), doorbell: null,
            ...(formats >= 1 ? {format: l.format || 0, formats} : {}),
            ...(l.sealed ? {sealed: true} : {}), ...(user.encryptedSync ? {seal: true} : {})};
  }

  // Why a change is left out ('invalid', 'too_large'), or null. Only the shape and the size, not every server check.
  function refusal(c) {
    if (!c || typeof c !== 'object' || Array.isArray(c) || typeof c.collection !== 'string' || typeof c.id !== 'string' || !c.id) return 'invalid';
    if (c.base !== undefined && (typeof c.base !== 'number' || !(c.base >= 0))) return 'invalid';
    if (c.cleared !== undefined && typeof c.cleared !== 'boolean') return 'invalid';
    if (c.collection === 'synckey' && c.delete !== undefined) return 'invalid';
    if (c.delete !== undefined) return typeof c.delete === 'number' && c.set === undefined ? null : 'invalid';
    if (!c.set || typeof c.set !== 'object' || Array.isArray(c.set) || Object.keys(c.set).length === 0) return 'invalid';
    if (Object.values(c.set).some((pair) => !Array.isArray(pair) || pair.length !== 2 || typeof pair[1] !== 'number')) return 'invalid';
    if (c.collection === 'tweak' && Object.keys(c.set).some((f) => !TWEAK_FIELDS.has(f))) return 'invalid';
    if (c.collection === 'tweaksettings' && Object.keys(c.set).some((f) => f !== 'off')) return 'invalid';
    if (c.collection === 'synckey' && (!SYNCKEY_IDS.has(c.id) || Object.keys(c.set).some((f) => !SYNCKEY_FIELDS.has(f)))) return 'invalid';
    if (c.collection === 'synckey' && c.id === 'account' && typeof c.set.keyId?.[0] !== 'string') return 'invalid';
    if (c.collection === 'visit' && Object.keys(c.set).some((f) => !VISIT_FIELDS.has(f))) return 'invalid';
    if (c.collection === 'cookies' && Object.keys(c.set).some((f) => !COOKIE_FIELDS.has(f))) return 'invalid';
    if (c.collection === 'keyjoin' && Object.entries(c.set).some(([f, [v]]) => !JOIN_ASKER_CREATE.has(f) && !JOIN_ASKER_REVEAL.has(f) && !JOIN_ANSWERER.has(f)
      || (v !== null && typeof v !== 'number' && !(typeof v === 'string' && v.length <= (f === 'name' || f === 'byName' ? 64 : 256))))) return 'invalid';
    if (c.collection === 'symbol' && Object.keys(c.set).some((f) => !SYMBOL_FIELDS.has(f))) return 'invalid';
    const kb = c.collection === 'cookies' || c.collection === 'tweak' ? 88 : SEALED[c.collection] ? 24 : 16;
    return JSON.stringify(c.set).length > kb * 1024 ? 'too_large' : null;
  }
  const given = (c) => {
    const o = c && typeof c === 'object' && !Array.isArray(c) ? c : {};
    return {collection: typeof o.collection === 'string' ? o.collection : null, id: typeof o.id === 'string' ? o.id : null};
  };

  // As live.ts's `cookieWipe`: a push emptying 5 or more sites that have cookies is a wipe, refused with its other sets
  // over sites with cookies, and that device's empty sets over sites with cookies are refused for 15 minutes after. An
  // empty set marked `cleared` (Clear data) never counts.
  function cookieWipe(l, device, changes) {
    // An empty set, readable or sealed (a sealed one says so beside it, `empty`), as the server's `isEmptyCookieSet`.
    const emptySet = (c) => (Array.isArray(c.set?.cookies?.[0]) && c.set.cookies[0].length === 0)
      || (isSealedValue(c.set?.cookies?.[0]) && c.set?.empty?.[0] === true);
    const over = changes.filter((c) => {
      if (c.collection !== 'cookies' || c.delete !== undefined) return false;
      if (c.cleared === true && emptySet(c)) return false;
      const row = l.rows.get(`cookies/${c.id}`);
      // A sealed set says whether it's empty beside it (`empty`), as on the server.
      return row && row.deletedAt === undefined && ((Array.isArray(row.fields.cookies) && row.fields.cookies.length > 0)
        || (isSealedValue(row.fields.cookies) && row.fields.empty === false));
    });
    const emptied = over.filter(emptySet);
    const now = Date.now();
    l.cookieWipes ||= new Map();
    const wipe = emptied.length >= 5;
    if (!emptied.length || (!wipe && !(l.cookieWipes.get(device) > now))) return new Set();
    l.cookieWipes.set(device, now + 15 * 60 * 1000);
    return new Set(wipe ? over : emptied);
  }

  // Version history: full copies of the sidebar and Shelves.
  const restorableNow = (user) => new Map([...live(user).rows.values()]
    .filter((r) => RESTORABLE.has(r.collection) && r.deletedAt === undefined)
    .map((r) => [`${r.collection}/${r.id}`, {c: r.collection, id: r.id, fields: structuredClone(r.fields)}]));
  // The account's key as version history sees it (`versions.accountKey`): the epoch's, else the last one it had (just
  // after Reset account, until a Mac sends the key again). A version under another key is never listed or restored.
  const epochKey = (l) => { const r = l.rows.get('synckey/account'); return r && r.deletedAt === undefined && typeof r.fields.keyId === 'string' ? r.fields.keyId : null; };
  const versionKey = (l) => epochKey(l) ?? l.lastKeyId ?? null;
  function takeVersion(user, kind = 'copy', at = Date.now()) {
    const l = live(user);
    const state = restorableNow(user);
    if (!state.size) return null;
    const version = {id: crypto.randomUUID().replace(/-/g, ''), at, kind, epoch: l.epoch, keyId: epochKey(l), state, ...versionInfo(state)};
    (l.versions ||= []).push(version);
    return version;
  }
  const versionView = (v) => ({id: v.id, at: v.at, kind: v.kind, workspaces: v.workspaces, pages: v.pages, hash: v.hash});
  function versionList(user) {
    const key = versionKey(live(user));
    const versions = [...(live(user).versions || [])].filter((v) => v.keyId === key).sort((a, b) => b.at - a.at);
    const now = Date.now();
    const recent = [];
    for (const minutes of RECENT_MINUTES) {
      const pick = versions.find((v) => v.at <= now - minutes * 60 * 1000);
      if (pick) recent.push({minutes, ...versionView(pick)});
    }
    const {workspaces, pages, hash} = versionInfo(restorableNow(user));
    return {now, current: {workspaces, pages, hash}, recent, versions: versions.map(versionView)};
  }
  function versionRestore(user, id) {
    const l = live(user);
    const version = (l.versions || []).find((v) => v.id === id && v.keyId === versionKey(l));
    if (!version) return {status: 404, body: {error: {code: 'not_found', message: 'That version is gone.'}}};
    if (version.keyId !== epochKey(l)) return {status: 409, body: {error: {code: 'key_pending', message: 'Your Macs are still setting up sync. Try again in a minute.'}}};
    const now = restorableNow(user);
    takeVersion(user, 'restore');
    const plan = planRestore(version.state, now);
    const at = Date.now();
    // Nothing readable goes into a sealed field in an epoch with a key (`versions.ts`'s `sealedOnly`): the live record's
    // sealed value, else empty at time 0, as the scrub leaves it.
    const key = epochKey(l);
    for (const r of plan.writes) {
      const fields = structuredClone(r.fields);
      const times = Object.fromEntries(Object.keys(fields).map((f) => [f, at]));
      const live = l.rows.get(`${r.c}/${r.id}`);
      for (const f of Object.keys(fields)) {
        if (!key || !SEALED[r.c]?.fields.has(f) || fields[f] === null || isSealedValue(fields[f], key)) continue;
        const now = live && live.deletedAt === undefined ? live.fields[f] : undefined;
        if (isSealedValue(now, key)) fields[f] = now; else { fields[f] = null; times[f] = 0; }
      }
      l.seq += 1;
      l.rows.set(`${r.c}/${r.id}`, {collection: r.c, id: r.id, seq: l.seq, device: 'dew-restore', fields, times});
    }
    for (const r of plan.deletes) {
      l.seq += 1;
      l.rows.set(`${r.c}/${r.id}`, {collection: r.c, id: r.id, seq: l.seq, device: 'dew-restore', fields: {}, times: {}, deletedAt: at});
    }
    l.restores = (l.restores || 0) + 1;
    return {status: 200, body: {seq: l.seq, at: version.at, workspaces: version.workspaces, pages: version.pages, addBack: plan.addBack,
                                removed: plan.deletes.filter((d) => d.c === 'workspace').map((d) => d.id)}};
  }

  // live.ts "Sync format": a push or pull below the account's format is refused (426); a push above it raises it.
  function formatRefusal(user, format) {
    const l = live(user);
    if ((Number(format) || 0) >= (l.format || 0)) return null;
    return {status: 426, body: {error: {code: 'update_required', message: 'This account syncs with a newer Dew. Update Dew to keep syncing.', format: l.format}}};
  }

  function livePush(user, b) {
    const l = live(user);
    const refused = formatRefusal(user, b.format);
    if (refused) return refused;
    // Not with join requests alone, as live.ts: an older Mac must still be able to let the asking Mac in.
    const joinOnly = Array.isArray(b.changes) && b.changes.length > 0 && b.changes.every((c) => c && c.collection === 'keyjoin');
    if (!joinOnly && (Number(b.format) || 0) > (l.format || 0)) l.format = Number(b.format);
    if (b.epoch !== undefined && b.epoch !== null && b.epoch !== l.epoch) return {status: 409, body: {error: {code: 'epoch_changed', message: 'The synced data was reset. Sync starts over.', epoch: l.epoch}}};
    if (!Array.isArray(b.changes) || b.changes.length > 500) return {status: 400, body: {error: {code: 'bad_request', message: '`changes` must be a list of at most 500.'}}};
    l.pushes += 1;
    const rejected = [];
    const wiped = cookieWipe(l, String(b.deviceId || ''), b.changes.filter((c) => !refusal(c)));
    // Sealed once the epoch has a key, or one comes in this push (a readable record sent ahead of it is refused too).
    // The key records first: the rest is judged by the account's key after them.
    const rank = (c) => c?.collection !== 'synckey' ? 2 : c.id === 'account' ? 0 : 1;
    const ordered = [...b.changes].sort((x, y) => rank(x) - rank(y));
    // A sealed account stays sealed across Reset account: a new epoch waits for its key.
    let sealed = l.sealed === true
      || ordered.some((c) => c && c.collection === 'synckey' && c.id === 'account' && typeof c.set?.keyId?.[0] === 'string');
    for (const change of ordered) {
      const bad = refusal(change);
      if (bad) { rejected.push({...given(change), reason: bad}); continue; }
      if (change.collection === 'keyjoin') {
        const joined = joinMerge(user, String(b.deviceId || ''), change);
        if (joined) rejected.push({collection: change.collection, id: change.id, reason: joined});
        continue;
      }
      if (sealed && !sealable(change, l.rows.get('synckey/account')?.fields.keyId ?? null)) {
        rejected.push({collection: change.collection, id: change.id, reason: 'invalid'}); continue;
      }
      // Under the account's key only (not a losing key's, not an older Dew's).
      if (sealed && SEALED[change.collection] && (!b.keyId || b.keyId !== l.rows.get('synckey/account')?.fields.keyId)) {
        rejected.push({collection: change.collection, id: change.id, reason: 'invalid'}); continue;
      }
      if (wiped.has(change)) { rejected.push({collection: change.collection, id: change.id, reason: 'stale'}); continue; }
      const seqBefore = l.seq;
      const merged = liveMerge(user, String(b.deviceId || ''), change);
      if (merged === 'stale' || merged === 'invalid') { rejected.push({collection: change.collection, id: change.id, reason: merged}); continue; }
      if (l.seq === seqBefore || change.collection !== 'synckey' || change.id !== 'account' || !change.set) continue;
      sealed = true;
      l.sealed = true;
      l.lastKeyId = change.set.keyId?.[0] ?? l.lastKeyId;
      // The first Mac sealed what it had: what's still readable in a sealed collection goes.
      if (typeof change.set.migrated?.[0] === 'number') {
        for (const [key, row] of l.rows) {
          const rule = SEALED[row.collection];
          if (!rule) continue;
          // Readable ids go whole (tombstones too); readable values of sealed fields are emptied, the structure kept.
          if (rule.opaqueIds && !rule.opaqueIds.test(row.id)) { l.rows.delete(key); continue; }
          if (row.deletedAt !== undefined) continue;
          // Emptied at time 0 under the next sequence number, as the server does.
          const readable = Object.keys(row.fields).filter((f) => rule.fields.has(f) && row.fields[f] !== null && !isSealedValue(row.fields[f]));
          if (readable.length === 0) continue;
          for (const f of readable) { row.fields[f] = null; row.times[f] = 0; }
          l.seq += 1; row.seq = l.seq;
        }
      }
    }
    return {status: 200, body: {...livePage(user, Number(b.after) || 0), rejected}};
  }

  return async function route(r) {
    const {req, res, path} = r;
    const m = req.method;
    const body = () => r.json() || {};

    // A sealed account's records only to a build that seals (`X-Dew-Sealing: 1`), as the server's 426.
    const updateRequired = (user) => live(user).sealed === true && req.headers['x-dew-sealing'] !== '1';
    if (m === 'POST' && path === '/v1/sync/records') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const b = body();
      const l = live(user);
      if (!formatRefusal(user, b.format)) noteDevice(user, b.deviceId, req.headers['x-dew-sealing'] === '1');
      // A stale epoch first (409), as the server answers it before anything else.
      if (!(b.epoch !== undefined && b.epoch !== null && b.epoch !== l.epoch) && updateRequired(user)) {
        return sendJSON(res, 426, {error: {code: 'update_required', message: 'Update Dew to keep syncing.'}});
      }
      const out = livePush(user, b);
      const hold = l.holdPushesMs || 0;
      if (hold > 0) await new Promise((resolve) => setTimeout(resolve, hold));
      return sendJSON(res, out.status, out.body);
    }
    if (m === 'GET' && path === '/v1/sync/records') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const refused = formatRefusal(user, r.q.get('format'));
      if (refused) return sendJSON(res, refused.status, refused.body);
      if (updateRequired(user)) return sendJSON(res, 426, {error: {code: 'update_required', message: 'Update Dew to keep syncing.'}});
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
        return sendJSON(res, 200, {epoch: l.epoch, seq: l.seq, format: l.format || 0, pushes: l.pushes, records: [...l.rows.values()].sort((a, b) => a.seq - b.seq).map((row) => ({...rowView(row), writtenAt: row.writtenAt}))});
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
        // Another Mac on the account's format, unless the test names one (a Mac from before: `format`).
        const out = livePush(user, {deviceId: b.deviceId || 'mock-other-mac', after: 0, changes: b.changes || [],
                                    format: b.format ?? live(user).format, keyId: b.keyId});
        return sendJSON(res, out.status, out.body);
      }
    }
    if (path === '/__mock/sync-format' && m === 'POST') {
      const b = body();
      const user = state.users.get(String(b.email || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      live(user).format = Math.max(0, Number(b.format) || 0);
      return sendJSON(res, 200, {format: live(user).format});
    }
    if (path === '/__mock/sync-formats' && m === 'POST') {
      const b = body();
      const user = state.users.get(String(b.email || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      live(user).formats = Math.max(0, Number(b.formats) || 0);
      return sendJSON(res, 200, {formats: live(user).formats});
    }
    if (path === '/__mock/hold-pushes' && m === 'POST') {
      const b = body();
      const user = state.users.get(String(b.email || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      live(user).holdPushesMs = Math.max(0, Number(b.ms) || 0);
      return sendJSON(res, 200, {ok: true, ms: live(user).holdPushesMs});
    }
    if (m === 'GET' && path === '/v1/sync/versions') {
      const user = ctx.requireUser(req, res); if (!user) return;
      // A sealed account's versions only to a build that seals, as the server.
      if (updateRequired(user)) return sendJSON(res, 426, {error: {code: 'update_required', message: 'Update Dew to keep syncing.'}});
      return sendJSON(res, 200, versionList(user));
    }
    if (m === 'POST' && path === '/v1/sync/versions/restore') {
      const user = ctx.requireUser(req, res); if (!user) return;
      // A sealed account's versions only to a build that seals, as the server.
      if (updateRequired(user)) return sendJSON(res, 426, {error: {code: 'update_required', message: 'Update Dew to keep syncing.'}});
      const out = versionRestore(user, String(body().id || ''));
      return sendJSON(res, out.status, out.body);
    }
    if (path === '/__mock/versions') {
      const email = m === 'GET' ? r.q.get('email') : body().email;
      const user = state.users.get(String(email || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      if (m === 'GET') return sendJSON(res, 200, {versions: (live(user).versions || []).map(versionView), restores: live(user).restores || 0});
      if (m === 'POST') {
        const b = body();
        const version = takeVersion(user, b.kind || 'copy', typeof b.at === 'number' ? b.at : Date.now());
        return version ? sendJSON(res, 200, {id: version.id}) : sendJSON(res, 400, {error: 'nothing to copy'});
      }
    }
    if (m === 'GET' && path === '/v1/sync/encryption') {
      const user = ctx.requireUser(req, res); if (!user) return;
      return sendJSON(res, 200, encryptionView(user));
    }
    if (m === 'POST' && path === '/v1/sync/encryption') {
      const user = ctx.requireUser(req, res); if (!user) return;
      if (req.headers['x-dew-sealing'] !== '1') return sendJSON(res, 426, {error: {code: 'update_required', message: 'Update Dew to turn on encryption.'}});
      const view = encryptionView(user);
      if (view.on) return sendJSON(res, 200, view);
      if (!view.offer) return sendJSON(res, 403, {error: {code: 'not_offered', message: "Encryption can't be turned on for this account yet."}});
      user.encryptedSync = true;
      return sendJSON(res, 200, {...view, on: true, nudge: false});
    }
    if (m === 'POST' && path === '/__mock/encrypted-sync-rollout') {
      const stage = String(body().stage || 'manual');
      state.encryptedSyncStage = stage === 'new' || stage === 'nudge' ? stage : 'manual';
      return sendJSON(res, 200, {stage: state.encryptedSyncStage});
    }
    if (m === 'POST' && path === '/__mock/sync-device') {
      const b = body();
      const user = state.users.get(String(b.email || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      noteDevice(user, b.deviceId || 'mock-other-mac', b.sealing === true, typeof b.seenAt === 'number' ? b.seenAt : Date.now());
      return sendJSON(res, 200, encryptionView(user));
    }
    if (path === '/__mock/presets' && m === 'GET') return sendJSON(res, 200, {presets: PRESETS});
    if (m === 'POST' && (path === '/__mock/encrypted-sync' || path === '/__mock/keyjoin/expire')) {
      const b = body();
      const user = state.users.get(String(b.email || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      if (path === '/__mock/encrypted-sync') { user.encryptedSync = b.on === true; return sendJSON(res, 200, {ok: true}); }
      const l = live(user), row = l.rows.get(`keyjoin/${b.id}`);
      if (row && row.deletedAt === undefined) { l.seq += 1; l.rows.set(`keyjoin/${b.id}`, {collection: 'keyjoin', id: b.id, seq: l.seq, device: 'server', fields: {}, times: {}, deletedAt: Date.now()}); }
      return sendJSON(res, 200, {ok: true, seq: l.seq});
    }
    if (path === '/__mock/planted' && m === 'GET') {
      const user = state.users.get(String(r.q.get('email') || '').toLowerCase());
      if (!user) return sendJSON(res, 404, {error: 'no such user'});
      return sendJSON(res, 200, {dump: live(user).planted || null, downloads: live(user).downloads || 0});
    }
    if (m === 'DELETE' && path === '/v1/sync') {
      const user = ctx.requireUser(req, res); if (!user) return;
      // Only a build that seals may reset a sealed account, and it's refused before the copy.
      if (updateRequired(user)) return sendJSON(res, 426, {error: {code: 'update_required', message: 'Update Dew to keep syncing.'}});
      takeVersion(user, 'reset');
      // On a sealed account the key the reset names goes in with it (`sync.ts`'s `carryKey`): the account's key and its
      // recovery wrap when it keeps them (`keep`), or a new key's id (`key`). Naming neither, the epoch waits for a Mac to
      // send its key.
      const b = body();
      const l = live(user), account = l.rows.get('synckey/account'), wrap = l.rows.get('synckey/recovery');
      l.epoch += 1; l.rows.clear();
      if (l.sealed === true) {
        const now = Date.now();
        const put = (id, fields, device) => {
          l.seq += 1;
          l.rows.set(`synckey/${id}`, {collection: 'synckey', id, seq: l.seq, device, fields, times: Object.fromEntries(Object.keys(fields).map((f) => [f, now]))});
          if (id === 'account') l.lastKeyId = fields.keyId;
        };
        if (typeof b.keep === 'string' && account && account.deletedAt === undefined && account.fields.keyId === b.keep) {
          put('account', {keyId: b.keep, made: account.fields.made ?? now, migrated: now}, account.device);
          if (wrap && wrap.deletedAt === undefined && wrap.fields.keyId === b.keep) put('recovery', {...wrap.fields}, wrap.device);
        } else if (b.key && typeof b.key.keyId === 'string') {
          put('account', {keyId: b.key.keyId, made: b.key.made ?? now, migrated: now}, 'dew-reset');
        }
      }
      return ctx.send(res, 204, '');
    }
    return false;
  };
}
