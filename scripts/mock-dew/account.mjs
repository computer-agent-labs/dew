// Mock Dew account API: sign-in (emailed code + link, Apple, Google through the server), /v1/me, sessions, app
// status, and stand-ins for Apple's and Google's pages. See index.mjs for the conventions; the real routes are
// the server's.
//
// Controls (under /mock-api):
//   POST /__mock/apple   {email, sub, name, autoSubmitMs}: what the next Apple sign-in page answers
//   POST /__mock/hold-me {ms}: PATCH /v1/me answers (and changes the account) `ms` later, as a slow network (0: at once)
import crypto, {createHash, randomInt} from 'node:crypto';

export function createAccountRoutes(ctx) {
  const {sendJSON, sendHTML, state} = ctx;
  let nextApple = {email: 'apple-user@example.com', sub: '001234.apple-sub.0001', name: 'Apple Tester', autoSubmitMs: 400};
  const googleCodes = new Map();
  const origin = () => ctx.origin();
  // Where the stand-in Google page sends the browser back (the real server's DEW_SITE_URL + /auth/google/return).
  const googleReturnURI = () => `${origin()}/mock-api/auth/google/return`;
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
      const {email: raw, app} = body();
      const email = String(raw || '').trim().toLowerCase();
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(email)) return ctx.sendError(res, 400, 'bad_request', 'Enter a valid email address.');
      if (app !== undefined && app !== 'anor') return ctx.sendError(res, 400, 'bad_request', '`app` must be "anor" or left out.');
      const code = String(randomInt(0, 1_000_000)).padStart(6, '0');
      const linkToken = crypto.randomUUID().replace(/-/g, '') + crypto.randomUUID().replace(/-/g, '');
      state.magicLinks.set(email, {email, code, linkToken, url: `${origin()}/mock-api/auth/link${app ? '?app=anor' : ''}#${linkToken}`, used: false, attempts: 0});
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
      if (c.nonce !== createHash('sha256').update(String(b.nonce || '')).digest('hex')) {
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
      if (m === 'GET') {
        // `billing` only while it's on for the account (the billing area, when the mock has it), as the server.
        const billing = ctx.billingView?.(user);
        const ai = billing ? {...user.ai, ...ctx.billingAI(user)} : user.ai;
        return sendJSON(res, 200, {user: ctx.apiUser(user), sync: {head: ctx.headView(user)}, ai, ...(billing ? {billing} : {})});
      }
      if (m === 'PATCH') {
        const b = body();
        if (state.holdMeMs > 0) await new Promise((resolve) => setTimeout(resolve, state.holdMeMs));
        if (b.setupFinished === false) return ctx.sendError(res, 400, 'bad_request', '`setupFinished` can only be true.');
        // A server from before the flag doesn't know it: "Nothing to change." as the real one did.
        const setup = b.setupFinished === true && !user.serverWithoutSetupFlag;
        if (b.name === undefined && b.pictureUrl === undefined && !setup) return ctx.sendError(res, 400, 'bad_request', 'Nothing to change.');
        if (typeof b.name === 'string') user.name = b.name.trim();
        if (b.pictureUrl !== undefined) user.pictureUrl = b.pictureUrl;
        if (setup) user.setupFinished = true;
        return sendJSON(res, 200, {user: ctx.apiUser(user)});
      }
      if (m === 'DELETE') {
        state.users.delete(user.email);
        return ctx.send(res, 204, '');
      }
    }
    if (m === 'POST' && path === '/__mock/hold-me') {
      state.holdMeMs = Number(body().ms) || 0;
      return sendJSON(res, 200, {ok: true});
    }
    // --- Google through Dew's server (its `googleStart`, `googleReturn`, `googleCodeSignIn`): the
    // start goes on to the stand-in authorize page below, which comes back to the return, which goes on to the app's
    // listener; the app then hands the code, its PKCE verifier and the nonce to the server, which exchanges the code.
    if (m === 'GET' && path === '/auth/google/start') {
      const q = r.q;
      const state = q.get('state') || '';
      const port = /^(\d{4,5})\.[A-Za-z0-9_-]{43}$/.exec(state)?.[1];
      if (!port) return sendHTML(res, 400, '<h1>Sign-in didn\'t finish</h1>');
      if (!/^[A-Za-z0-9_-]{22,128}$/.test(q.get('nonce') || '') || !/^[A-Za-z0-9_-]{43}$/.test(q.get('code_challenge') || '')
          || (q.get('code_challenge_method') || 'S256') !== 'S256') {
        // The app is waiting on its listener: it hears at once.
        const back = new URL(`http://127.0.0.1:${port}/google-return`);
        back.searchParams.set('state', state);
        back.searchParams.set('error', 'failed');
        res.writeHead(303, {Location: back.href, 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer'});
        res.end();
        return true;
      }
      const target = new URL(`${origin()}/mock-api/__google/auth`);
      for (const [key, value] of Object.entries({client_id: 'mock-web-client', redirect_uri: googleReturnURI(), response_type: 'code',
        scope: 'openid email profile', prompt: 'select_account', state, nonce: q.get('nonce'), code_challenge: q.get('code_challenge'),
        code_challenge_method: 'S256'})) target.searchParams.set(key, value);
      res.writeHead(302, {Location: target.href, 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer'});
      res.end();
      return true;
    }
    if (m === 'GET' && path === '/auth/google/return') {
      const port = /^(\d{4,5})\.[A-Za-z0-9_-]{43}$/.exec(r.q.get('state') || '')?.[1];
      if (!port) return sendHTML(res, 400, '<h1>Sign-in didn\'t finish</h1>');
      const target = new URL(`http://127.0.0.1:${port}/google-return`);
      target.searchParams.set('state', r.q.get('state'));
      if (r.q.get('code') && !r.q.get('error')) target.searchParams.set('code', r.q.get('code'));
      else target.searchParams.set('error', r.q.get('error') === 'access_denied' ? 'cancelled' : 'failed');
      res.writeHead(303, {Location: target.href, 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer'});
      res.end();
      return true;
    }
    if (m === 'POST' && path === '/v1/auth/google/code') {
      const b = body();
      const grant = googleCodes.get(String(b.code || ''));
      const challenge = createHash('sha256').update(String(b.codeVerifier || '')).digest('base64url');
      if (!grant || grant.redirect !== googleReturnURI() || grant.challenge !== challenge) {
        return ctx.sendError(res, 401, 'invalid_grant', 'That sign-in didn\'t work. Try again.');
      }
      googleCodes.delete(String(b.code));
      if (grant.nonce !== createHash('sha256').update(String(b.nonce || '')).digest('hex')) {
        return ctx.sendError(res, 401, 'invalid_token', 'That sign-in didn\'t work. Try again.');
      }
      return signIn(res, {provider: 'google', subject: 'mock-google-sub', email: 'google-user@example.com', name: 'Google Tester'});
    }

    // --- Google's stand-in authorize page and token endpoint (the iOS app exchanges the code itself, against these) -
    if (m === 'GET' && path === '/__google/auth') {
      if (r.q.get('response_type') !== 'code' || r.q.get('code_challenge_method') !== 'S256') return sendJSON(res, 400, {error: 'invalid_request'});
      const redirect = new URL(r.q.get('redirect_uri'));
      const code = crypto.randomUUID();
      googleCodes.set(code, {redirect: redirect.href, challenge: r.q.get('code_challenge'), nonce: r.q.get('nonce')});
      redirect.searchParams.set('state', r.q.get('state'));
      redirect.searchParams.set('code', code);
      return sendHTML(res, 200, `<!doctype html><title>Sign in with Google (mock)</title><h1>Google authorization</h1>
        <script>setTimeout(() => location.href = ${JSON.stringify(redirect.href)}, 200)</script>`);
    }
    if (m === 'POST' && path === '/__google/token') {
      const form = new URLSearchParams(r.body.toString('utf8'));
      const grant = googleCodes.get(form.get('code'));
      const challenge = createHash('sha256').update(form.get('code_verifier') || '').digest('base64url');
      if (!grant || grant.redirect !== form.get('redirect_uri') || grant.challenge !== challenge || form.get('grant_type') !== 'authorization_code') {
        return sendJSON(res, 400, {error: 'invalid_grant'});
      }
      googleCodes.delete(form.get('code'));
      const idToken = `${b64({alg: 'none'})}.${b64({iss: 'https://accounts.google.com', sub: 'mock-google-sub', email: 'google-user@example.com', email_verified: true, name: 'Google Tester', nonce: grant.nonce})}.sig`;
      return sendJSON(res, 200, {access_token: 'mock-google-access-token', id_token: idToken});
    }

    // --- Apple web sign-in: the page posts its answer to the redirect URI (the app intercepts that post) -----------
    if (m === 'POST' && path === '/__mock/apple') { nextApple = {...nextApple, ...body()}; return sendJSON(res, 200, nextApple); }
    if (m === 'GET' && path === '/__apple/auth/authorize') {
      const redirect = r.q.get('redirect_uri');
      const idToken = `${b64({alg: 'none'})}.${b64({email: nextApple.email, sub: nextApple.sub, iss: 'https://appleid.apple.com', nonce: r.q.get('nonce')})}.sig`;
      const user = nextApple.name ? JSON.stringify({name: {firstName: nextApple.name.split(' ')[0], lastName: nextApple.name.split(' ').slice(1).join(' ')}}) : '';
      const esc = (s) => String(s).replace(/"/g, '&quot;');
      return sendHTML(res, 200, `<!doctype html><title>Sign in with Apple (mock)</title><h1>Sign in with Apple (mock)</h1>
        <form id="f" method="POST" action="${esc(redirect)}"><input type="hidden" name="code" value="mock-code"><input type="hidden" name="state" value="${esc(r.q.get('state') || '')}">
        <input type="hidden" name="id_token" value="${esc(idToken)}">${user ? `<input type="hidden" name="user" value="${esc(user)}">` : ''}
        <button id="continue" type="submit">Continue</button></form><script>setTimeout(()=>document.getElementById('f').submit(), ${Number(nextApple.autoSubmitMs) || 400})</script>`);
    }
    // Apple in a browser: the post goes on to the app listening on this Mac (the server's `appleReturn`).
    if (m === 'POST' && path === '/auth/apple/return') {
      const form = new URLSearchParams(r.text());
      const port = /^(\d+)\./.exec(form.get('state') || '')?.[1];
      if (!port) return sendHTML(res, 400, '<h1>Sign-in didn\'t finish</h1>');
      const target = new URL(`http://127.0.0.1:${port}/apple-return`);
      for (const key of ['state', 'id_token', 'user']) if (form.get(key)) target.searchParams.set(key, form.get(key));
      res.writeHead(303, {Location: target.href, 'Cache-Control': 'no-store'});
      res.end();
      return true;
    }
    if (m === 'POST' && path === '/apple-sign-in') {
      // Reached only if the app failed to intercept the post (it must never let it through).
      state.counters.appleSignInLeaked = (state.counters.appleSignInLeaked || 0) + 1;
      return sendHTML(res, 200, '<h1>apple-sign-in reached the server</h1>');
    }
    return false;
  };
}
