// Mock of Dew's server for E2E runs and dev instances. Mounted by
// scripts/fixture-server.mjs under /mock-api (the API) and /mock-files (the "S3" the app uploads snapshots to and
// downloads them from); the app is pointed at it with `--dew-api=<fixtures>/mock-api` (scripts/run-e2e.sh and
// scripts/dev-app.sh always pass it, so E2E runs never reach a real server).
//
// Wire format as the real server speaks it: `Authorization: Bearer dew_…`, JSON, 2xx = success,
// `{"error": {"code", "message"}}` otherwise (401 `unauthorized` for a missing or unknown token).
//
// Areas (one module each, so changes don't collide): account.mjs (sign-in, /v1/me, app status), sync.mjs (live sync's records),
// reports.mjs (problems and ideas from Help, with their threads), fixes.mjs (fix links: following a fix, getting it early), rates.mjs (the day's currency rates), google.mjs (the Google suggestion and S2 favicon endpoints the iOS app calls natively, at /mock-api/__google/…).
// More areas come from the repository's Private/scripts/mock-dew when it's there (`optionalAreas`); without them, their
// routes answer 404 like any unknown one.
// presets.mjs builds deterministic desktop sessions for the iOS app's runs: `POST /__mock/records {email, preset:
// "baseline"|"large"|"heavy", options?}` plants one as the Mac's records (sync.mjs documents it).
//
// Test controls (all under /mock-api/__mock):
//   GET    /__mock/state                 users (tokens included — mock data only), counters
//   DELETE /__mock/state                 reset everything
//   GET    /__mock/requests?path=P       last requests to P (method, headers incl. authorization and user-agent, body
//                                        excerpt)
//   GET    /__mock/magic-link?email=E    the last sign-in email to E ({code, linkToken, url})
//   POST   /__mock/user                  create/update a user {email, name?, withToken?, setupFinished?,
//                                         serverWithoutSetupFlag?, flags?, …an optional area's fields} (→ {user,
//                                         token?}); `flags`: the test cohorts' flags /v1/me answers (none unless given)
import crypto from 'node:crypto';
import {existsSync} from 'node:fs';

import {createAccountRoutes} from './account.mjs';
import {createSyncRoutes} from './sync.mjs';
import {createGoogleRoutes, newGoogleState} from './google.mjs';
import {createReportsRoutes} from './reports.mjs';
import {createFixesRoutes} from './fixes.mjs';
import {createRatesRoutes} from './rates.mjs';
import {createAppRoutes} from './app.mjs';

/// The areas Dew's own build adds (Private/scripts/mock-dew/areas.mjs: its `create…Routes(ctx)` functions, in the order
/// they answer). A checkout without it has none.
const areasURL = new URL('../../Private/scripts/mock-dew/areas.mjs', import.meta.url);
const optionalAreas = existsSync(areasURL) ? (await import(areasURL.href)).default : [];

export function createDewMock(helpers) {
  const {sendJSON} = helpers;
  const state = newState();
  const requests = new Map();

  const ctx = {
    ...helpers,
    state,
    /// Dew's error shape.
    sendError(res, status, code, message, extra = {}) { sendJSON(res, status, {error: {code, message, ...extra}}); },
    /// The user for the request's `Authorization: Bearer` token, or null after answering 401 like the server.
    requireUser(req, res) {
      const token = (/^Bearer\s+(\S+)$/i.exec(req.headers.authorization || '') || [])[1];
      const user = token && [...state.users.values()].find((u) => u.tokens.includes(token));
      if (!user) { sendJSON(res, 401, {error: {code: 'unauthorized', message: 'Sign in again.'}}); return null; }
      return user;
    },
    /// `isNew` on the returned user says whether this call made it. Ids are UUIDs (the app's account UUID is then the
    /// id itself, which the dump's `userId` check relies on).
    ensureUser(email, fields = {}) {
      const key = String(email).toLowerCase();
      let user = state.users.get(key);
      const isNew = !user;
      if (!user) {
        user = {
          id: crypto.randomUUID().toUpperCase(), email: key, name: '', pictureUrl: null, createdAt: Date.now(), providers: [],
          marks: {}, tokens: [], identities: {}, ai: {requests: 0, tokens: 0, used: 0},
          head: null, snapshots: [], blobs: new Map(), dump: null, dumpViolations: [], uploads: 0,
        };
        // A new account starts with encrypted sync on once the rollout is past `manual`, as
        // `POST /__mock/encrypted-sync-rollout` sets it (sync.mjs).
        if ((state.encryptedSyncStage || 'manual') !== 'manual') user.encryptedSync = true;
        state.users.set(key, user);
      }
      Object.assign(user, fields);
      return Object.assign(user, {isNew});
    },
    newToken(user) {
      const token = 'dew_' + crypto.randomBytes(32).toString('base64url');
      user.tokens.push(token);
      return token;
    },
    apiUser(u) {
      // `flags`: the test cohorts' flags, none unless a test gives the user some (`POST /__mock/user {flags: [...]}`), as
      // the real server always answers them; without the key the app reads a server from before them (switches shown).
      const view = {id: u.id, email: u.email, name: u.name, pictureUrl: u.pictureUrl, createdAt: u.createdAt, providers: [...u.providers].sort(),
                    ...(u.marks ?? {}), flags: u.flags ?? []};
      // The server's `userView`: setup finished on some Mac, and a live workspace record (a synced library).
      // `serverWithoutSetupFlag: true` on the user answers as a server from before the flag (neither key).
      if (u.serverWithoutSetupFlag) return view;
      const rows = u.live ? [...u.live.rows.values()] : [];
      // `fixes`: the fix links the account follows (fixes.mjs).
      return {...view, setupFinished: !!u.setupFinished,
              hasSyncedLibrary: rows.some((r) => r.collection === 'workspace' && r.deletedAt === undefined),
              fixes: ctx.fixesFor ? ctx.fixesFor(u) : []};
    },
  };

  // The minimum build first: with `refuse` it turns other areas' routes away.
  const areas = [createAppRoutes(ctx), createAccountRoutes(ctx), createSyncRoutes(ctx), ...optionalAreas.map((create) => create(ctx)),
                 createGoogleRoutes(ctx), createReportsRoutes(ctx), createFixesRoutes(ctx), createRatesRoutes(ctx)];

  async function control(req, res, path, q, body) {
    if (path === '/__mock/state') {
      if (req.method === 'DELETE') {
        // Every area's state (its mode, canned answers, request log) goes, not only the shared keys.
        for (const key of Object.keys(state)) delete state[key];
        Object.assign(state, newState());
        requests.clear();
        return sendJSON(res, 200, {ok: true});
      }
      const users = Object.fromEntries([...state.users].map(([k, u]) => [k, {...u, blobs: [...u.blobs.keys()]}]));
      return sendJSON(res, 200, {users, counters: state.counters});
    }
    if (path === '/__mock/requests') return sendJSON(res, 200, requests.get(q.get('path') || '') || []);
    if (path === '/__mock/magic-link') {
      const link = state.magicLinks.get(String(q.get('email') || '').toLowerCase());
      return link ? sendJSON(res, 200, link) : sendJSON(res, 404, {error: 'no link'});
    }
    if (path === '/__mock/user' && req.method === 'POST') {
      const fields = JSON.parse(body ? body.toString('utf8') : '{}');
      const user = ctx.ensureUser(fields.email, Object.fromEntries(Object.entries(fields).filter(([k]) => k !== 'email' && k !== 'withToken')));
      if (!user.providers.includes('email')) user.providers.push('email');
      if (fields.withToken) return sendJSON(res, 200, {user: ctx.apiUser(user), token: ctx.newToken(user)});
      return sendJSON(res, 200, {user: ctx.apiUser(user)});
    }
    return false;
  }

  /// Handles `/mock-api/...` and `/mock-files/...`; false for anything else.
  return async function route(req, res, url) {
    const p = url.pathname;
    let mount;
    if (p.startsWith('/mock-api/')) mount = 'api';
    else if (p.startsWith('/mock-files/')) mount = 'files';
    else return false;
    const path = p.slice(mount === 'api' ? '/mock-api'.length : '/mock-files'.length);
    const q = url.searchParams;
    // Bodies are read once here so the request log can show them and handlers get them as `ctx.body`.
    let body = null;
    // A report's recording (`/__mock/upload/…`, the stand-in for Convex's upload URL) can be 100 MB.
    const bodyLimit = path.startsWith('/__mock/upload/') ? 128 * 1024 * 1024 : 64 * 1024 * 1024;
    if (req.method === 'POST' || req.method === 'PUT' || req.method === 'PATCH' || req.method === 'DELETE') body = await helpers.readBody(req, bodyLimit, true);
    const entry = {method: req.method, path, time: Date.now(), headers: {
      authorization: req.headers.authorization || null, contentType: req.headers['content-type'] || null,
      accept: req.headers.accept || null, ifNoneMatch: req.headers['if-none-match'] || null,
      userAgent: req.headers['user-agent'] || null, dewClient: req.headers['x-dew-client'] || null,
    }, bodyExcerpt: body ? body.toString('utf8', 0, Math.min(body.length, 2000)) : null, bodyLength: body ? body.length : 0};
    const list = requests.get(path) || [];
    list.push(entry);
    if (list.length > 50) list.shift();
    requests.set(path, list);
    state.counters[path] = (state.counters[path] || 0) + 1;

    if (mount === 'api' && path.startsWith('/__mock/')) {
      const handled = await control(req, res, path, q, body);
      if (handled !== false) return;
    }
    const request = {req, res, url, q, path, mount, body, text: () => (body ? body.toString('utf8') : ''),
                     json: () => { try { return JSON.parse(body ? body.toString('utf8') : '{}'); } catch { return null; } }};
    for (const area of areas) {
      if ((await area(request)) !== false) return;
    }
    sendJSON(res, 404, {error: {code: 'not_found', message: `mock: no route for ${mount} ${req.method} ${path}`}});
  };
}

function newState() {
  return {users: new Map(), magicLinks: new Map(),
          counters: {}, google: newGoogleState(), reports: [], reportUploads: new Map(), reportFiles: new Map(), fixes: [], holdMeMs: 0,
          holdReportThreadMs: 0};
}
