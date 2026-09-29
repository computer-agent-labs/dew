// Mock of Dew's server for E2E runs and dev instances. Mounted by
// scripts/fixture-server.mjs under /mock-api (the API) and /mock-files (the "S3" the app uploads snapshots to and
// downloads them from); the app is pointed at it with `--dew-api=<fixtures>/mock-api` (scripts/run-e2e.sh and
// scripts/dev-app.sh always pass it, so E2E runs never reach a real server).
//
// Wire format as the real server speaks it: `Authorization: Bearer dew_…`, JSON, 2xx = success,
// `{"error": {"code", "message"}}` otherwise (401 `unauthorized` for a missing or unknown token).
//
// Areas (one module each, so tracks don't collide): account.mjs (sign-in, users, plans, limits), sync.mjs (dumps).
//
// Test controls (all under /mock-api/__mock):
//   GET    /__mock/state                 users (tokens included — mock data only), counters
//   DELETE /__mock/state                 reset everything
//   GET    /__mock/requests?path=P       last requests to P (method, headers incl. authorization, body excerpt)
//   GET    /__mock/magic-link?email=E    the last sign-in link mailed to E ({url, deepLink, userId, token})
//   POST   /__mock/user                  create/update a user {email, name?, plan?, limits?, status?}
import {createAccountRoutes} from './account.mjs';
import {createSyncRoutes} from './sync.mjs';

export function createDewMock(helpers) {
  const {sendJSON} = helpers;
  const state = newState();
  const requests = new Map();

  const ctx = {
    ...helpers,
    state,
    /// Dew's error shape.
    sendError(res, status, code, message) { sendJSON(res, status, {error: {code, message}}); },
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
      return {id: u.id, email: u.email, name: u.name, pictureUrl: u.pictureUrl, createdAt: u.createdAt, providers: [...u.providers].sort(),
              ...(u.marks ?? {})};
    },
  };

  const areas = [createAccountRoutes(ctx), createSyncRoutes(ctx)];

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
    if (req.method === 'POST' || req.method === 'PUT' || req.method === 'PATCH') body = await helpers.readBody(req, 64 * 1024 * 1024, true);
    const entry = {method: req.method, path, time: Date.now(), headers: {
      authorization: req.headers.authorization || null, contentType: req.headers['content-type'] || null,
      appVersion: req.headers['app-version'] || null, appBuild: req.headers['app-build'] || null, accept: req.headers.accept || null,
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
  return {users: new Map(), magicLinks: new Map(), counters: {}};
}
