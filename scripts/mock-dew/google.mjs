// Mock Google endpoints the iOS app calls natively, so E2E runs stay hermetic. The app's RoutedLoader rewrites
// https://suggestqueries.google.com/complete/search (and DuckDuckGo's, Bing's and Ecosia's suggestion services) and
// https://www.google.com/s2/favicons (and /favicon.ico) to <fixtures>/mock-api/__google/…. See index.mjs for the
// conventions.
//
//   GET /__google/complete/search?output=firefox&q=Q   Firefox-format suggestions: ["Q", ["Q", "Q meaning",
//                                                      "Q definition", "Q examples"]] (or the canned list for Q)
//   GET /__google/s2/favicons?sz=64&domain=D           a 16×16 PNG whose colour derives from D; 404 for a domain
//                                                      containing "missing" or listed in `missingFavicons`
//   GET /__google/favicon.ico                          the Google-properties icon (a blue 16×16 PNG)
//
// Controls (under /mock-api):
//   POST /__mock/google {suggestions?: {Q: [..]}, delayMs?, missingFavicons?: [D]}   merged into the current settings
//   GET  /__mock/google                                {settings, counts: {suggestions, favicons}}
import zlib from 'node:zlib';

// The Google area's settings and counters as `DELETE /__mock/state` leaves them (index.mjs `newState()`).
export function newGoogleState() {
  return {suggestions: {}, delayMs: 0, missingFavicons: [], counts: {suggestions: 0, favicons: 0}};
}

export function createGoogleRoutes(ctx) {
  const {sendJSON, send, state} = ctx;
  const google = () => (state.google ??= newGoogleState());

  return async function route(r) {
    const {req, res, path, mount, q} = r;
    if (mount !== 'api') return false;
    const m = req.method;
    if (path === '/__mock/google') {
      const g = google();
      if (m === 'POST') {
        const b = r.json() || {};
        if (b.suggestions) Object.assign(g.suggestions, b.suggestions);
        if (b.delayMs !== undefined) g.delayMs = Number(b.delayMs) || 0;
        if (Array.isArray(b.missingFavicons)) g.missingFavicons = b.missingFavicons;
        return sendJSON(res, 200, {ok: true});
      }
      return sendJSON(res, 200, {settings: {suggestions: g.suggestions, delayMs: g.delayMs, missingFavicons: g.missingFavicons}, counts: g.counts});
    }
    if (m !== 'GET') return false;
    if (path === '/__google/complete/search') {
      const g = google();
      g.counts.suggestions += 1;
      const query = q.get('q') || q.get('query') || ''; // Bing's service names it `query`
      if (g.delayMs) await new Promise((resolve) => setTimeout(resolve, g.delayMs));
      const list = g.suggestions[query] ?? (query ? [query, `${query} meaning`, `${query} definition`, `${query} examples`] : []);
      return send(res, 200, JSON.stringify([query, list]), {'Content-Type': 'text/javascript; charset=UTF-8'});
    }
    if (path === '/__google/s2/favicons') {
      const g = google();
      g.counts.favicons += 1;
      const domain = (q.get('domain') || '').toLowerCase();
      if (!domain || domain.includes('missing') || g.missingFavicons.includes(domain)) return send(res, 404, 'not found');
      return send(res, 200, png(colourFor(domain)), {'Content-Type': 'image/png'});
    }
    if (path === '/__google/favicon.ico') {
      google().counts.favicons += 1;
      return send(res, 200, png([66, 133, 244]), {'Content-Type': 'image/png'});
    }
    return false;
  };
}

function colourFor(text) {
  let h = 2166136261;
  for (const c of text) h = Math.imul(h ^ c.codePointAt(0), 16777619) >>> 0;
  return [h & 0xff, (h >>> 8) & 0xff, (h >>> 16) & 0xff];
}

/// A solid 16×16 RGB PNG.
function png([red, green, blue], size = 16) {
  const row = Buffer.alloc(1 + size * 3);
  for (let x = 0; x < size; x++) row.set([red, green, blue], 1 + x * 3);
  const raw = Buffer.concat(Array.from({length: size}, () => row));
  const header = Buffer.alloc(13);
  header.writeUInt32BE(size, 0);
  header.writeUInt32BE(size, 4);
  header.set([8, 2, 0, 0, 0], 8); // 8-bit RGB, no interlace
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', header),
                        chunk('IDAT', zlib.deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]);
}

function chunk(type, data) {
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length);
  const body = Buffer.concat([Buffer.from(type, 'ascii'), data]);
  const crc = Buffer.alloc(4);
  crc.writeUInt32BE(crc32(body));
  return Buffer.concat([length, body, crc]);
}

const CRC_TABLE = Array.from({length: 256}, (_, n) => {
  let c = n;
  for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
  return c >>> 0;
});

function crc32(buffer) {
  let c = 0xffffffff;
  for (const byte of buffer) c = CRC_TABLE[(c ^ byte) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}
