// Mock of the server's minimum build (`GET /v1/app`, server `lib/minBuild.ts`): none until a test sets one.
//
// Controls (under /mock-api):
//   POST /__mock/min-build {minBuild, refuse?}   sets the minimum `/v1/app` answers (null: none). With `refuse`, every
//                                                route but those that answer every build is refused with 426
//                                                `app_update_required` and `X-Dew-Min-Build`, whatever the request's
//                                                build (the app's own builds say `mac/dev`, which the server never refuses)

const EVERY_BUILD = new Set(['/health', '/v1/app', '/v1/rates', '/v1/auth/logout', '/v1/billing/portal']);

export function createAppRoutes(ctx) {
  const {sendJSON, state} = ctx;
  return async function route(r) {
    const {req, res, path, mount} = r;
    if (mount !== 'api') return false;
    if (path === '/__mock/min-build' && req.method === 'POST') {
      const b = r.json() || {};
      state.minBuild = Number.isInteger(b.minBuild) ? b.minBuild : null;
      state.refuseBelowMin = !!b.refuse && state.minBuild !== null;
      return sendJSON(res, 200, {minBuild: state.minBuild, refuse: state.refuseBelowMin});
    }
    if (path === '/v1/app' && req.method === 'GET') return sendJSON(res, 200, {minBuild: state.minBuild ?? null});
    if (state.refuseBelowMin && path.startsWith('/v1/') && !EVERY_BUILD.has(path) && !path.startsWith('/v1/tickets')
        && !(req.method === 'DELETE' && path === '/v1/me')) {
      res.setHeader('X-Dew-Min-Build', String(state.minBuild));
      return sendJSON(res, 426, {error: {code: 'app_update_required', minBuild: state.minBuild,
                                         message: 'This version of Dew is too old. Update Dew to keep using it.'}});
    }
    return false;
  };
}
