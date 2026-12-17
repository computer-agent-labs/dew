// Mock of the server's fix links: a link the Dew team
// sends someone, which they follow (told when the fix reaches their usual updates) or get early (Nightly until the fix is
// on stable). Kept small: no rate limits, no forgetting; a test sets a link's state directly.
//
// Controls (under /mock-api), standing in for the Dew team's own tools:
//   POST /__mock/fix {token?, title?, note?, version?, build?, state?, reports?, revoked?}
//                                                     make or change a link (state: waiting | nightly | stable); → the link
//   GET  /__mock/fixes                                every link with its followers ({email: mode})

const ALPHABET = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
const STATES = ['waiting', 'nightly', 'stable'];

// As the server reads a token: Crockford's base32, I/L read as 1 and O as 0.
function normalizeToken(raw) {
  const token = String(raw || '').trim().toUpperCase().replace(/[IL]/g, '1').replace(/O/g, '0');
  return token.length === 10 && [...token].every((c) => ALPHABET.includes(c)) ? token : null;
}

export function createFixesRoutes(ctx) {
  const {sendJSON, state, sendError} = ctx;

  const site = () => process.env.DEW_WEBSITE_URL || 'https://dewbrowser.com';
  const view = (f) => ({
    token: f.token, url: `${site()}/fix/${f.token}`, title: f.title ?? null, note: f.state === 'waiting' ? null : f.note ?? null,
    version: f.state === 'waiting' ? null : f.version ?? null, build: f.state === 'waiting' ? null : f.build ?? null, state: f.state,
  });
  const live = (token) => {
    const t = normalizeToken(token);
    return state.fixes.find((f) => f.token === t && !f.revoked) || null;
  };
  // The same rules as the server: getting it early is done once stable has it, and asking for it then follows.
  const followsOf = (f) => (f.state === 'stable'
    ? Object.fromEntries(Object.entries(f.follows).filter(([, mode]) => mode === 'follow')) : f.follows);

  // `/v1/me`'s `user.fixes` and a report's `fix` (account.mjs / reports.mjs).
  ctx.fixesFor = (user) => state.fixes.filter((f) => !f.revoked && followsOf(f)[user.email])
    .map((f) => ({...view(f), mode: f.follows[user.email]}));
  ctx.fixForReport = (code) => {
    const f = state.fixes.find((x) => !x.revoked && x.reports.includes(code));
    return f ? view(f) : null;
  };

  const tokenUser = (req) => {
    const token = (/^Bearer\s+(\S+)$/i.exec(req.headers.authorization || '') || [])[1];
    return token ? [...state.users.values()].find((u) => u.tokens.includes(token)) || null : null;
  };

  return async function route(r) {
    const {req, res, path, mount} = r;
    if (mount !== 'api') return false;
    const m = req.method;

    if (path === '/__mock/fixes' && m === 'GET') return sendJSON(res, 200, state.fixes);
    if (path === '/__mock/fix' && m === 'POST') {
      const b = r.json() || {};
      const token = b.token ? normalizeToken(b.token) : Array.from({length: 10}, () => ALPHABET[Math.floor(Math.random() * 32)]).join('');
      if (!token || (b.state && !STATES.includes(b.state))) return sendError(res, 400, 'bad_request', 'mock: bad token or state');
      let f = state.fixes.find((x) => x.token === token);
      if (!f) { f = {token, state: 'waiting', reports: [], follows: {}}; state.fixes.push(f); }
      for (const key of ['title', 'note', 'version', 'build', 'state', 'revoked']) if (b[key] !== undefined) f[key] = b[key];
      if (b.reports) f.reports = b.reports.map((c) => String(c).toUpperCase());
      if (f.state === 'stable') f.follows = followsOf(f);
      return sendJSON(res, 200, {...view(f), revoked: !!f.revoked, follows: f.follows});
    }

    if (!path.startsWith('/v1/fixes/')) return false;
    const [rawToken, rest = ''] = path.slice('/v1/fixes/'.length).split(/(?=\/)/);
    const f = live(decodeURIComponent(rawToken));
    if (!f || (rest && rest !== '/follow')) return sendError(res, 404, 'not_found', 'This link doesn\'t work any more.');
    if (!rest && m === 'GET') {
      const user = tokenUser(req);
      return sendJSON(res, 200, {fix: view(f), following: (user && followsOf(f)[user.email]) || null});
    }
    if (rest === '/follow' && (m === 'POST' || m === 'DELETE')) {
      const user = ctx.requireUser(req, res); if (!user) return;
      if (m === 'DELETE') {
        delete f.follows[user.email];
        return sendJSON(res, 200, {fix: view(f), following: null});
      }
      const mode = (r.json() || {}).mode;
      if (mode !== 'follow' && mode !== 'early') return sendError(res, 400, 'bad_request', '`mode` is "follow" or "early".');
      f.follows[user.email] = mode === 'early' && f.state === 'stable' ? 'follow' : mode;
      return sendJSON(res, 200, {fix: view(f), following: f.follows[user.email]});
    }
    return sendError(res, 404, 'not_found', 'No such fix.');
  };
}
