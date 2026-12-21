// Mock of the server's reports: problems and ideas from
// Help, each account's own, with a thread. Limits and wording as the server's, kept small: no rate limits beyond the
// daily count, no file storage (each file's text, or base64 for a crash dump, is kept on the report).
//
// Controls (under /mock-api), standing in for the server's developer controls:
//   POST /__mock/report-status {code, status, closedReason?, fixedInBuild?, fixedInVersion?, fixedNote?}
//                                                                                a status change (fixed, with a version and note)
//   POST /__mock/report-reply {code, text, internal?, show?, unchecked?}        the Dew team's message, with Show me buttons
//                                                                                checked as the server does (`unchecked`: sent as
//                                                                                a newer server would, an id this app may not know)
//   POST /__mock/hold-report-thread {ms}                                        GET /v1/tickets/<code> (a report's thread) answers `ms`
//                                                                                later, as the real server's round trip (0: at once)
//   GET  /__mock/reports                                                        every report, its files included
//                                                                                (`attachments`; `crash` is the crash report's;
//                                                                                a picture's or recording's `sha256`, `contentType`
//                                                                                and `head`, its first bytes in base64)
//   POST /__mock/upload/<id>                                                    the upload URL `POST /v1/tickets/uploads` gives (the
//                                                                                storage's stand-in): the file, kept in memory → {storageId}

import {readFileSync} from 'node:fs';

// What a reply's `show` may name: the same list the server checks, written from the app by ReportShowTests.
const SHOW_TARGETS = JSON.parse(readFileSync(new URL('./showTargets.json', import.meta.url), 'utf8'));
const SHOW_ANCHORS = new Map(SHOW_TARGETS.anchors.map((a) => [a.id, a.name]));
const SHOW_GUIDES = new Map(SHOW_TARGETS.guides.map((g) => [g.id, g.title]));
const SHOW_LIMITS = {perMessage: 3, note: 140};
// A button's title in points, as the server's `titleWidth` measures it (the app's advances).
const titleWidth = (title) => {
  const {advances, otherAdvance} = SHOW_TARGETS.titleFit;
  let sum = 0;
  for (const c of title) { const i = c.codePointAt(0) - 32; sum += i >= 0 && i < advances.length ? advances[i] : otherAdvance; }
  return Math.round(sum * 10) / 10;
};

// A reply's buttons, as the server's `checkShow` (lib/showTargets.ts): an error's words, or the buttons.
function checkShow(items, unchecked) {
  if (!Array.isArray(items)) return {error: '`show` is a list'};
  if (items.length > SHOW_LIMITS.perMessage) return {error: `A message has ${SHOW_LIMITS.perMessage} buttons at most.`};
  // The team's words, spaces folded, refused as the server's `words` refuses them.
  const words = (text, what, limit) => {
    if (text === undefined) return {};
    const folded = String(text).replace(/\s+/g, ' ').trim();
    if (!folded) return {error: `A button's \`${what}\` is empty: leave it out instead.`};
    if (limit !== undefined && folded.length > limit) return {error: `A button's \`${what}\` is ${folded.length} characters (${limit} at most).`};
    if (folded.includes('://') || /\bwww\./i.test(folded)) return {error: `A button's \`${what}\` has a link: it only points in Dew.`};
    return {value: folded};
  };
  const out = [];
  for (const item of items) {
    const anchor = item.anchor?.trim(), guide = item.guide?.trim();
    if ((anchor === undefined) === (guide === undefined)) return {error: 'Each button names one `anchor` or one `guide`.'};
    if (!unchecked && anchor !== undefined && !SHOW_ANCHORS.has(anchor)) return {error: `No control called ${anchor}.`};
    if (!unchecked && guide !== undefined && !SHOW_GUIDES.has(guide)) return {error: `No guide called ${guide}.`};
    const label = words(item.label, 'label'), note = words(item.note, 'note', SHOW_LIMITS.note);
    const refused = label.error || note.error;
    if (refused) return {error: refused};
    // Update Dew (the file's `update`) shows no card, and says its name alone too.
    const update = anchor !== undefined && anchor === SHOW_TARGETS.update;
    if (update && note.value !== undefined) return {error: 'Update Dew shows no card, so it takes no `note`: say it in the reply.'};
    // Its title fits at three buttons side by side, as the server checks (`unchecked`: as a newer server sends it).
    const name = anchor !== undefined ? SHOW_ANCHORS.get(anchor) : SHOW_GUIDES.get(guide);
    const title = label.value ?? (items.length > 1 || update ? name : 'Show me');
    const room = SHOW_TARGETS.titleFit.room;
    if (!unchecked && title !== undefined && titleWidth(title) > room) {
      return {error: label.value !== undefined
        ? `A button's \`label\` "${label.value}" is ${titleWidth(title)} pt wide: a title fits in ${room} pt (about 16 letters). Shorten it.`
        : `With more than one button, each says its name, and "${name}" is ${titleWidth(title)} pt wide: a title fits in ${room} pt (about 16 letters). Give it a shorter \`label\`.`};
    }
    out.push({...(anchor !== undefined ? {anchor} : {guide}), ...(label.value ? {label: label.value} : {}), ...(note.value ? {note: note.value} : {})});
  }
  return {show: out};
}

const LIMITS = {title: 120, text: 4000, reply: 4000, attachment: 2 * 1024 * 1024, attachments: 8 * 1024 * 1024, attachmentCount: 12,
                account: 100 * 1024 * 1024, perDay: 10, open: 20};
const KINDS = ['crash', 'health', 'journal', 'log', 'sample', 'metrickit', 'minidump'];
// The person's own pictures and recordings (`POST /v1/tickets/uploads`), as the server's.
const MEDIA = {picture: 20 * 1024 * 1024, recording: 100 * 1024 * 1024, together: 200 * 1024 * 1024, count: 5, account: 500 * 1024 * 1024,
               accountAll: 2 * 1024 * 1024 * 1024};
const MEDIA_TYPES = {'image/png': 'picture', 'image/jpeg': 'picture', 'image/heic': 'picture', 'image/heif': 'picture', 'image/gif': 'picture',
                     'image/webp': 'picture', 'image/tiff': 'picture', 'video/quicktime': 'recording', 'video/mp4': 'recording', 'video/x-m4v': 'recording'};
const mediaType = (type) => { const t = String(type || '').split(';')[0].trim().toLowerCase(); return Object.hasOwn(MEDIA_TYPES, t) ? t : null; };
const STATUSES = ['received', 'investigating', 'needs_info', 'planned', 'fixing', 'fixed', 'closed'];
const ENDED = new Set(['fixed', 'closed']);
// A report's code, as the server's (`lib/tickets.ts`): DEW- and 4 random characters of Crockford's base32.
const CODE_ALPHABET = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';
const codeNumber = (code) => [...code.slice(4)].reduce((n, c) => n * 32 + CODE_ALPHABET.indexOf(c), 0);

function titleFrom(given, text) {
  const source = ((given || '').trim() || text.split('\n').find((l) => l.trim())?.trim() || '').replace(/\s+/g, ' ');
  if (source.length <= LIMITS.title) return source;
  const cut = source.slice(0, LIMITS.title - 1);
  return (cut.includes(' ') ? cut.slice(0, cut.lastIndexOf(' ')) : cut).replace(/[\s,;:.–-]+$/, '') + '…';
}

export function createReportsRoutes(ctx) {
  const {sendJSON, state, sendError} = ctx;
  if (!state.reports) state.reports = [];
  if (!state.reportUploads) state.reportUploads = new Map();
  if (!state.reportFiles) state.reportFiles = new Map();

  const view = (t) => ({
    id: t.id, code: t.code, number: codeNumber(t.code), kind: t.kind, title: t.title, text: t.text, status: t.status, closedReason: t.closedReason ?? null,
    fixedInBuild: t.fixedInBuild ?? null, fixedInVersion: t.fixedInVersion ?? null, fixedNote: t.fixedNote ?? null, createdAt: t.createdAt, updatedAt: t.updatedForPersonAt,
    unread: t.updatedForPersonAt > t.personSeenAt, app: t.app, mac: t.mac,
    attachments: t.attachments.map(({kind, name, bytes, reply}) => ({kind, name, bytes, ...(reply ? {reply: true} : {})})),
    fix: ctx.fixForReport ? ctx.fixForReport(t.code) : null,
  });
  const messages = (t) => t.messages.filter((m) => m.visibility === 'person').map(({author, text, at, show, files}) => ({author, text, at, ...(show?.length ? {show} : {}), ...(files?.length ? {files} : {})}));
  // Only reports still `received` count toward the account's 500 MB and 100 MB, as the server's `heldByReceived`.
  const received = (email) => state.reports.filter((t) => t.email === email && t.status === 'received').flatMap((t) => t.attachments);
  const pending = (email) => [...state.reportUploads.values()].filter((u) => u.email === email && !u.taken && u.expiresAt > Date.now()).reduce((n, u) => n + u.bytes, 0);
  const mediaBytes = (attachments) => attachments.filter((a) => MEDIA_TYPES[a.contentType]).reduce((n, a) => n + a.bytes, 0);
  const mediaHeld = (email) => mediaBytes(received(email)) + pending(email);
  // The 2 GB ceiling: all the account's reports, whatever their status, as the server's `mediaHeldAll`.
  const mediaHeldAll = (email) => mediaBytes(state.reports.filter((t) => t.email === email).flatMap((t) => t.attachments)) + pending(email);
  // `media: [{upload, storageId}]` → the attachments they become and `take()` (once the report or reply is saved), or an
  // error to send (checks as the server's `takeMedia`).
  const takeMedia = (email, list) => {
    if (list === undefined || list === null) return {files: [], take() {}};
    if (!Array.isArray(list)) return {error: [400, 'bad_request', '`media` must be a list.']};
    if (list.length > MEDIA.count) return {error: [413, 'too_large', `That's more than ${MEDIA.count} pictures and recordings. Send the rest in another answer.`]};
    const gone = {error: [410, 'upload_gone', 'A picture or recording didn\'t finish uploading. Add it again.']};
    const files = [];
    let total = 0;
    for (const item of list) {
      const u = state.reportUploads.get(String(item?.upload));
      const f = state.reportFiles.get(String(item?.storageId));
      if (!u || u.email !== email || u.taken || u.expiresAt <= Date.now() || !f || f.uploadId !== u.id || f.bytes !== u.bytes || f.sha256 !== u.sha256
          || mediaType(f.contentType) !== u.contentType || f.taken) return gone;
      total += u.bytes;
      if (total > MEDIA.together) return {error: [413, 'too_large', 'The pictures and recordings are over 200 MB together. Send some in another answer.']};
      files.push({u, f});
    }
    return {take() { for (const {u, f} of files) { u.taken = true; f.taken = true; } }, files: files.map(({u, f}) => ({kind: MEDIA_TYPES[u.contentType], name: u.name, bytes: u.bytes, contentType: u.contentType, sha256: f.sha256,
                                          head: f.data.subarray(0, 64).toString('base64'), storageId: f.id}))};
  };
  // A later write than the last one, even within the same millisecond (the app compares these times).
  const now = () => { state.reportClock = Math.max(Date.now(), (state.reportClock || 0) + 1); return state.reportClock; };
  const byCode = (code) => state.reports.find((t) => t.code === String(code || '').toUpperCase());
  const freshCode = () => {
    for (;;) {
      const code = 'DEW-' + Array.from({length: 4}, () => CODE_ALPHABET[Math.floor(Math.random() * 32)]).join('');
      if (!byCode(code)) return code;
    }
  };

  return async function route(r) {
    const {req, res, path, mount} = r;
    if (mount !== 'api') return false;
    const m = req.method;

    if (path === '/__mock/reports' && m === 'GET') return sendJSON(res, 200, state.reports.map((t) => ({...view(t), email: t.email, crash: t.crash, attachments: t.attachments, messages: t.messages})));
    if (path === '/__mock/report-status' && m === 'POST') {
      const b = r.json() || {};
      const t = byCode(b.code);
      if (!t || !STATUSES.includes(b.status)) return sendError(res, 400, 'bad_request', 'mock: unknown report or status');
      Object.assign(t, {status: b.status, closedReason: b.status === 'closed' ? b.closedReason : undefined,
                        fixedInBuild: b.status === 'fixed' ? b.fixedInBuild : undefined,
                        fixedInVersion: b.status === 'fixed' ? b.fixedInVersion : undefined,
                        fixedNote: b.status === 'fixed' ? b.fixedNote : undefined, updatedForPersonAt: now()});
      return sendJSON(res, 200, view(t));
    }
    if (path === '/__mock/report-reply' && m === 'POST') {
      const b = r.json() || {};
      const t = byCode(b.code);
      if (!t || !b.text) return sendError(res, 400, 'bad_request', 'mock: unknown report or empty text');
      let show;
      if (b.show?.length) {
        if (b.internal) return sendError(res, 400, 'bad_request', 'An internal note never reaches the person: Show me goes on a reply to them.');
        const checked = checkShow(b.show, b.unchecked);
        if (checked.error) return sendError(res, 400, 'bad_request', checked.error);
        show = checked.show;
      }
      t.messages.push({author: 'dew', visibility: b.internal ? 'internal' : 'person', text: b.text, at: now(), ...(show ? {show} : {})});
      if (!b.internal) t.updatedForPersonAt = now();
      return sendJSON(res, 200, view(t));
    }

    if (path === '/__mock/hold-report-thread' && m === 'POST') {
      state.holdReportThreadMs = Number((r.json() || {}).ms) || 0;
      return sendJSON(res, 200, {ms: state.holdReportThreadMs});
    }

    if (path.startsWith('/__mock/upload/') && m === 'POST') {
      const u = state.reportUploads.get(path.slice('/__mock/upload/'.length));
      if (!u || u.expiresAt <= Date.now()) return sendError(res, 404, 'not_found', 'mock: no such upload URL');
      const data = r.body || Buffer.alloc(0);
      const id = `kg_${state.reportFiles.size + 1}`;
      const sha256 = (await import('node:crypto')).createHash('sha256').update(data).digest('hex');
      state.reportFiles.set(id, {id, uploadId: u.id, bytes: data.length, sha256, contentType: req.headers['content-type'] || '', data});
      return sendJSON(res, 200, {storageId: id});
    }

    if (path !== '/v1/tickets' && !path.startsWith('/v1/tickets/')) return false;
    const user = ctx.requireUser(req, res);
    if (!user) return;

    if (path === '/v1/tickets/uploads' && m === 'POST') {
      const b = r.json() || {};
      const name = String(b.name || '').trim();
      if (!name || name.length > 200) return sendError(res, 400, 'bad_request', '`name` is required.');
      const contentType = mediaType(b.contentType);
      if (!contentType) return sendError(res, 415, 'unsupported', `${name} isn't a picture or a video. Add a screenshot or a screen recording instead.`);
      if (typeof b.bytes !== 'number' || b.bytes < 1) return sendError(res, 400, 'bad_request', '`bytes` must be a number.');
      if (!/^[0-9a-f]{64}$/i.test(String(b.sha256 || ''))) return sendError(res, 400, 'bad_request', '`sha256` must be the file\'s SHA-256 in hex.');
      const kind = MEDIA_TYPES[contentType];
      if (b.bytes > MEDIA[kind]) {
        return sendError(res, 413, 'too_large', kind === 'picture' ? `${name} is over 20 MB. Save a smaller copy (Preview › Tools › Adjust Size) and add that.` : `${name} is over 100 MB. Trim it in QuickTime (Edit › Trim) and add it again.`);
      }
      if (mediaHeld(user.email) + b.bytes > MEDIA.account) {
        return sendError(res, 413, 'storage_full', 'Your reports marked as Received hold 500 MB of pictures and recordings. Delete the files of one of them before trying again.');
      }
      if (mediaHeldAll(user.email) + b.bytes > MEDIA.accountAll) {
        return sendError(res, 413, 'storage_full', 'Your reports hold 2 GB of pictures and recordings. Delete the files of an older report before trying again.');
      }
      const id = `up_${state.reportUploads.size + 1}`;
      const expiresAt = Date.now() + 65 * 60_000;
      state.reportUploads.set(id, {id, email: user.email, name, contentType, bytes: b.bytes, sha256: b.sha256.toLowerCase(), expiresAt});
      return sendJSON(res, 201, {upload: {id, url: `${ctx.origin()}/mock-api/__mock/upload/${id}`, expiresAt}});
    }
    if (path === '/v1/tickets' && m === 'POST') {
      const b = r.json();
      if (!b || (b.kind !== 'problem' && b.kind !== 'idea')) return sendError(res, 400, 'bad_request', '`kind` must be "problem" or "idea".');
      const text = String(b.text || '').trim();
      if (!text) return sendError(res, 400, 'bad_request', '`text` can\'t be empty.');
      if (text.length > LIMITS.text) return sendError(res, 413, 'too_large', `Keep it under ${LIMITS.text} characters.`);
      if (!b.app || typeof b.app.build !== 'number' || !b.mac?.model || !b.mac?.macOS) return sendError(res, 400, 'bad_request', '`app` and `mac` are required.');
      const raw = [...(Array.isArray(b.attachments) ? b.attachments : []), ...(b.crashReport ? [{...b.crashReport, kind: 'crash'}] : [])];
      if (raw.length && b.kind !== 'problem') return sendError(res, 400, 'bad_request', 'Only a problem can carry files.');
      if (raw.length > LIMITS.attachmentCount) return sendError(res, 413, 'too_large', `A report carries ${LIMITS.attachmentCount} files at most.`);
      const attachments = [];
      for (const a of raw) {
        if (!KINDS.includes(a.kind) || !a.name) return sendError(res, 400, 'bad_request', 'Unknown attachment kind.');
        const binary = a.kind === 'minidump';
        if (binary ? typeof a.base64 !== 'string' : typeof a.text !== 'string') return sendError(res, 400, 'bad_request', '`text` is required.');
        const bytes = binary ? Buffer.from(a.base64, 'base64').length : Buffer.byteLength(a.text);
        if (bytes > LIMITS.attachment) return sendError(res, 413, 'too_large', a.kind === 'crash' ? 'The crash report is too large to send.' : `${a.name} is too large to send.`);
        attachments.push({kind: a.kind, name: String(a.name), bytes, ...(binary ? {base64: a.base64} : {text: a.text})});
      }
      if (attachments.reduce((n, a) => n + a.bytes, 0) > LIMITS.attachments) return sendError(res, 413, 'too_large', 'The files are too large to send together.');
      const own = state.reports.filter((t) => t.email === user.email);
      const media = takeMedia(user.email, b.media);
      if (media.error) return sendError(res, ...media.error);
      if (own.filter((t) => t.createdAt > Date.now() - 86_400_000).length >= LIMITS.perDay) {
        return sendError(res, 429, 'rate_limited', `That's ${LIMITS.perDay} reports today. Send more tomorrow, or add to one you've sent.`);
      }
      if (own.filter((t) => !ENDED.has(t.status)).length >= LIMITS.open) {
        return sendError(res, 429, 'too_many_open', `You have ${LIMITS.open} open reports. Add to one of them, or wait for an answer.`);
      }
      const bytes = attachments.reduce((n, a) => n + a.bytes, 0);
      if (bytes > 0 && received(user.email).filter((a) => !MEDIA_TYPES[a.contentType]).reduce((n, a) => n + a.bytes, 0) + bytes > LIMITS.account) {
        return sendError(res, 413, 'storage_full', 'Your reports marked as Received hold 100 MB of Dew\'s files. Delete the files of one of them before trying again.');
      }
      const at = now();
      media.take();
      const t = {id: `tk_${state.reports.length + 1}`, code: freshCode(), email: user.email, kind: b.kind, title: titleFrom(b.title, text), text, status: 'received',
                 app: b.app, mac: b.mac, attachments: [...attachments, ...media.files], crash: attachments.find((a) => a.kind === 'crash') || null, createdAt: at, updatedForPersonAt: at, personSeenAt: at, messages: []};
      state.reports.push(t);
      return sendJSON(res, 201, {ticket: view(t)});
    }
    if (path === '/v1/tickets' && m === 'GET') {
      const tickets = state.reports.filter((t) => t.email === user.email).sort((a, b) => b.updatedForPersonAt - a.updatedForPersonAt).slice(0, 100).map(view);
      return sendJSON(res, 200, {tickets, unread: tickets.filter((t) => t.unread).length});
    }
    // `DEW-7K2M`, or an app before codes' number.
    const match = /^\/v1\/tickets\/(DEW-[0-9A-Z]{4}|\d+)(\/[a-z]+)?$/i.exec(path);
    const t = match && (/^\d+$/.test(match[1]) ? state.reports.find((x) => codeNumber(x.code) === Number(match[1])) : byCode(match[1]));
    if (!t || t.email !== user.email) return sendError(res, 404, 'not_found', 'No such report.');
    const rest = match[2] || '';
    if (m === 'GET' && !rest) {
      if (state.holdReportThreadMs > 0) await new Promise((resolve) => setTimeout(resolve, state.holdReportThreadMs));
      return sendJSON(res, 200, {ticket: view(t), messages: messages(t)});
    }
    if (m === 'POST' && rest === '/messages') {
      const b = r.json() || {};
      const text = String(b.text || '').trim();
      const media = takeMedia(user.email, b.media);
      if (media.error) return sendError(res, ...media.error);
      if (!text && !media.files.length) return sendError(res, 400, 'bad_request', '`text` can\'t be empty.');
      if (text.length > LIMITS.reply) return sendError(res, 413, 'too_large', `Keep it under ${LIMITS.reply} characters.`);
      media.take();
      const files = media.files.map((f) => ({...f, reply: true}));
      t.attachments.push(...files);
      t.messages.push({author: 'person', visibility: 'person', text, at: now(), files: files.map(({kind, name, bytes}) => ({kind, name, bytes}))});
      // An answer to "needs info", or "still broken" on a fixed or closed report, goes back to the team.
      if (t.status === 'needs_info' || ENDED.has(t.status)) Object.assign(t, {status: 'investigating', closedReason: undefined, fixedInBuild: undefined, fixedInVersion: undefined, fixedNote: undefined});
      t.personSeenAt = Math.max(t.personSeenAt, t.updatedForPersonAt);
      return sendJSON(res, 200, {ticket: view(t), messages: messages(t)});
    }
    if (m === 'POST' && rest === '/seen') {
      t.personSeenAt = Math.max(t.personSeenAt, t.updatedForPersonAt);
      return sendJSON(res, 200, {ticket: view(t)});
    }
    if (m === 'DELETE' && rest === '/attachments') {
      t.crash = null;
      for (const a of t.attachments) if (a.storageId) state.reportFiles.delete(a.storageId);
      t.attachments = [];
      for (const msg of t.messages) delete msg.files;
      return sendJSON(res, 200, {ticket: view(t)});
    }
    return sendError(res, 404, 'not_found', 'No such report.');
  };
}
