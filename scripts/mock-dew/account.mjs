// Mock Dew account API: sign-in (email link, Apple, Google), users, plans, limits, version gates.
// See index.mjs for the conventions.

export function createAccountRoutes(ctx) {
  const {sendJSON, sendHTML, state} = ctx;
  let nextApple = {email: 'apple-user@example.com', sub: '001234.apple-sub.0001', name: 'Apple Tester', autoSubmitMs: 400};

  const accountRecord = (u) => ({
    id: 'rec' + u.id.slice(0, 8), fields: {
      email: u.email, name: u.name, status: u.status, plan: u.plan, paid: u.paid, student: u.student,
      cohorts: [], firstLogin: u.firstLogin, customerId: 'cus_mock',
    },
  });
  const apiUser = (u) => ({id: u.id, name: u.name, email: u.email, profileUrl: u.profileUrl, lastDump: u.lastDump});
  const origin = () => ctx.origin();
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const claims = (jwt) => { try { return JSON.parse(Buffer.from(String(jwt).split('.')[1], 'base64url').toString('utf8')); } catch { return null; } };

  // The session a sign-in answers with; an identity finds its account, else the account with its email, else a new one.
  function signIn(res, {provider, subject, email, name}) {
    const linked = [...state.users.values()].find((u) => u.identities[`${provider}:${subject}`]);
    const user = linked || ctx.ensureUser(email);
    const isNew = !linked && user.isNew;
    user.identities[`${provider}:${subject}`] = true;
    if (!user.providers.includes(provider)) user.providers.push(provider);
    if (!user.name && name) user.name = name;
    return sendJSON(res, 200, {token: ctx.newToken(user), user: ctx.apiUser(user), isNew});
  }

  return async function route(r) {
    const {req, res, path, mount} = r;
    if (mount !== 'api') return false;
    const m = req.method;
    const body = () => r.json() || {};

    // --- Email: a 6-digit code and a link -------------------------------------------------------------------------
    if (m === 'POST' && path === '/v1/auth/email/start') {
      const email = String(body().email || '').trim().toLowerCase();
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) return ctx.sendError(res, 400, 'bad_request', 'Enter a valid email address.');
      const code = String(randomInt(0, 1_000_000)).padStart(6, '0');
      const linkToken = crypto.randomUUID().replace(/-/g, '') + crypto.randomUUID().replace(/-/g, '');
      state.magicLinks.set(email, {email, code, linkToken, url: `${origin()}/mock-api/auth/link#${linkToken}`, used: false, attempts: 0});
      return ctx.send(res, 202, '');
    }
    if (m === 'POST' && path === '/v1/auth/email/verify') {
      const b = body();
      let link;
      if (b.linkToken) {
        link = [...state.magicLinks.values()].find((l) => l.linkToken === b.linkToken);
      } else {
        link = state.magicLinks.get(String(b.email || '').trim().toLowerCase());
        if (link && !link.used && link.code !== String(b.code || '').replace(/\D/g, '')) {
          if (++link.attempts >= 5) link.used = true;
          return ctx.sendError(res, 401, 'invalid_code', 'That code isn\'t right, or it has expired. Check the email or ask for a new one.');
        }
      }
      if (!link || link.used) {
        return ctx.sendError(res, 401, 'invalid_code', b.linkToken ? 'This sign-in link has expired or was already used. Ask for a new one.'
          : 'That code isn\'t right, or it has expired. Check the email or ask for a new one.');
      }
      link.used = true;
      return signIn(res, {provider: 'email', subject: link.email, email: link.email});
    }
    if (m === 'POST' && path === '/v1/auth/email/link-info') {
      const link = [...state.magicLinks.values()].find((l) => l.linkToken === body().linkToken);
      if (!link || link.used) return ctx.sendError(res, 401, 'invalid_code', 'This sign-in link has expired or was already used. Ask for a new one.');
      return sendJSON(res, 200, {email: link.email});
    }
    if (m === 'GET' && path === '/auth/link') {
      return sendHTML(res, 200, '<!doctype html><title>Sign in to Dew</title><h1>Open this link in Dew</h1>');
    }

    // --- Apple and Google: the app sends the provider's ID token (unsigned in the mock) ----------------------------
    if (m === 'POST' && (path === '/v1/auth/apple' || path === '/v1/auth/google')) {
      const b = body();
      const c = claims(b.idToken);
      const apple = path === '/v1/auth/apple';
      if (!c || !c.sub) return ctx.sendError(res, 401, 'invalid_token', 'That sign-in didn\'t work. Try again.');
      if (apple && c.nonce !== createHash('sha256').update(String(b.nonce || '')).digest('hex')) {
        return ctx.sendError(res, 401, 'invalid_token', 'That sign-in didn\'t work. Try again.');
      }
      if (!c.email && ![...state.users.values()].some((u) => u.identities[`${apple ? 'apple' : 'google'}:${c.sub}`])) {
        return ctx.sendError(res, 422, 'no_email', `${apple ? 'Apple' : 'Google'} didn't share an email address. Sign in with email instead.`);
      }
      return signIn(res, {provider: apple ? 'apple' : 'google', subject: c.sub, email: String(c.email || '').toLowerCase(), name: b.name || c.name});
    }
    if (m === 'POST' && path === '/v1/auth/logout') {
      const user = ctx.requireUser(req, res); if (!user) return;
      const token = req.headers.authorization.split(/\s+/)[1];
      user.tokens = user.tokens.filter((t) => t !== token);
      return ctx.send(res, 204, '');
    }

    // --- The account ----------------------------------------------------------------------------------------------
    if (path === '/v1/me') {
      const user = ctx.requireUser(req, res); if (!user) return;
      if (m === 'GET') return sendJSON(res, 200, {user: ctx.apiUser(user), sync: {head: ctx.headView(user)}, ai: user.ai});
      if (m === 'PATCH') {
        const b = body();
        if (b.name === undefined && b.pictureUrl === undefined) return ctx.sendError(res, 400, 'bad_request', 'Nothing to change.');
        if (typeof b.name === 'string') user.name = b.name.trim();
        if (b.pictureUrl !== undefined) user.pictureUrl = b.pictureUrl;
        return sendJSON(res, 200, {user: ctx.apiUser(user)});
      }
      if (m === 'DELETE') {
        state.users.delete(user.email);
        return ctx.send(res, 204, '');
      }
    }
    // Apple web sign-in: the authorize page posts the identity to the redirect URI (the app intercepts that post).
    if (m === 'POST' && path === '/__mock/apple') { nextApple = {...nextApple, ...(r.json() || {})}; return sendJSON(res, 200, nextApple); }
    if (m === 'GET' && path === '/__apple/auth/authorize') {
      const redirect = r.q.get('redirect_uri');
      const idToken = `${b64({alg: 'none'})}.${b64({email: nextApple.email, sub: nextApple.sub, iss: 'https://appleid.apple.com', nonce: r.q.get('nonce')})}.sig`;
      const user = nextApple.name ? JSON.stringify({name: {firstName: nextApple.name.split(' ')[0], lastName: nextApple.name.split(' ').slice(1).join(' ')}}) : '';
      const esc = (s) => String(s).replace(/"/g, '&quot;');
      return sendHTML(res, 200, `<!doctype html><title>Sign in with Apple (mock)</title><h1>Sign in with Apple (mock)</h1>
        <form id="f" method="POST" action="${esc(redirect)}"><input type="hidden" name="code" value="mock-code">
        <input type="hidden" name="id_token" value="${esc(idToken)}">${user ? `<input type="hidden" name="user" value="${esc(user)}">` : ''}
        <button id="continue" type="submit">Continue</button></form><script>setTimeout(()=>document.getElementById('f').submit(), ${Number(nextApple.autoSubmitMs) || 400})</script>`);
    }
    if (m === 'POST' && path === '/apple-sign-in') {
      // Reached only if the app failed to intercept the post (it must never let it through).
      state.counters.appleSignInLeaked = (state.counters.appleSignInLeaked || 0) + 1;
      return sendHTML(res, 200, '<h1>apple-sign-in reached the server</h1>');
    }
    return false;
  };
}
