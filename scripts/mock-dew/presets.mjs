// Deterministic Mac sessions in Dew's cloud-session format (`SyncDump`, what the Mac's `SyncDumpBuilder` writes) for the
// iOS app's E2E, perf and unit tests. Pure: no server state.
//
//   buildPreset('baseline', {time, origin})          the session the Lazy Search baseline was captured with (5 workspaces,
//                                                    99 pages: Work 💼 25, Research 4, yc 8, Reading with iconUrl 2,
//                                                    Personal 60), with
//                                                    stable ids instead of random ones
//   buildPreset('heavy', {time})                     a large profile: 2,500 pages, 20,000 history items × 8 visits,
//                                                    3,000 cookies (~30 MB, almost all history the phone skips)
//   buildPreset('large', {time, pages})              a realistic multi-workspace profile, 1,200 pages by default: user
//                                                    order, overridden titles, search-result URLs of several engines,
//                                                    New Pages, a page listed twice, "Shared with me", an archived
//                                                    workspace, a second profile with its own cookies, 240 shared
//                                                    cookies (Dew never uploads private workspaces)
// Both return {properties, dump} with dump.properties === properties. `recordsOf(dump)` is the session as the records the
// Mac's live sync pushes for it (`POST /__mock/records {email, preset}` plants them).
//
// CLI (regenerates the iOS app's committed unit-test fixtures, its dumps folder; options as JSON):
//   node scripts/mock-dew/presets.mjs baseline > baseline-5ws-99.json
//   node scripts/mock-dew/presets.mjs large '{"pages":40,"cookieCount":6}' > dew-large-40.json
import {createHash} from 'node:crypto';
import {fileURLToPath} from 'node:url';

export const PRESETS = ['baseline', 'large', 'heavy'];

/// Dew's fixed ids (`SyncDump.sharedWithMeID`, `BrowserProfile.personalID`) and its New Page.
const SHARED_WITH_ME = '7CE2513D-2C5F-4A49-977C-5FB1382DCEA4';
const PERSONAL = '0F1E5A57-7E25-4D9A-9C1B-5E15E5A1D00D';
const NEW_PAGE = 'dew://newpage';

/// A stable uppercase UUID (v5-style layout) from a name.
export function stableUUID(name) {
  const h = createHash('sha1').update('ios-preset:' + name).digest('hex');
  const v = ((parseInt(h[16], 16) & 0x3) | 0x8).toString(16);
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-5${h.slice(13, 16)}-${v}${h.slice(17, 20)}-${h.slice(20, 32)}`.toUpperCase();
}

// `SyncDump.Tab` and `SyncDump.Workspace` (nil optionals left out, as the Mac writes them).
const tab = (id, title, url, extra = {}) => ({id, displayInSideView: false, title, url, children: [], locked: false,
                                              collapseChildren: false, ...extra});
const workspace = (id, title, icon, tabs, extra = {}) => ({id, title, icon, tabs, primaryTab: tabs[0], pinnedExtensions: [],
                                                          activeExtensions: [], autoClosing: false, ...extra});
const cookie = ({domain, path = '/', name, value, secure = false, expires}) => ({domain, path, name, value, secure, httpOnly: false,
                                                                                 sameSite: 'lax', ...(expires !== undefined ? {expires} : {})});

// `SyncDump.Content` after `properties`. Every workspace is on Personal unless `profiles` says otherwise; `cookies` is the
// shared store (`default`), `profileCookies` the stores of the other profiles, by id.
function envelope(properties, workspaces, tabs, {active, archived = [], cookies = [], historyItems = [], profiles, profileCookies = {}} = {}) {
  const listed = active || workspaces.map((w) => w.id);
  const ids = [...listed, ...archived];
  return {
    properties,
    userData: {workspaces: listed, archivedWorkspaces: archived, currentWorkspace: listed[0], allTags: [], pinnedExtensions: [],
               activeExtensions: []},
    workspaces, tabs, historyItems, tags: [], cookies: {default: cookies.map(cookie), ...Object.fromEntries(
      Object.entries(profileCookies).map(([id, list]) => [id, list.map(cookie)]))}, pagePreferences: [], applets: [],
    profiles: profiles || [{id: PERSONAL, name: 'Personal', color: 'blue', sites: [], isDefault: true, workspaces: ids}],
    deletedProfiles: [], folders: [], linkRules: [], linkPreviewMode: 'always',
  };
}

function baseline({time, origin = 'http://localhost:8765'}) {
  const pages = ['coral', 'lagoon', 'violet', 'citrus'];
  const titles = {
    Work: ['Q3 planning – roadmap draft', 'Weekly sync notes', 'Hiring pipeline', 'Design review: onboarding', 'Sprint 42 board',
           'OKR tracker', 'Customer interview – Acme', 'Pricing experiment results', 'Launch checklist', 'Incident postmortem #18',
           'API rate limits RFC', 'Analytics dashboard', 'Support queue', 'Release notes 1.17', 'Team offsite agenda',
           'Budget FY26', 'Vendor contract review', 'Security questionnaire', 'Brand guidelines', 'Investor update draft',
           'Competitive teardown', 'Growth metrics weekly', 'Mobile beta feedback', 'Infra cost report', '1:1 notes – Ali'],
    Research: ['Attention is all you need', 'Spaced repetition survey', 'Browser tab overload study', 'Calm technology principles'],
    yc: ['Bookface – Founder forum', 'YC Startup School', 'Demo Day prep', 'Office hours notes', 'Batch directory',
         'Fundraising guide', 'Investor list', 'Pitch deck feedback'],
    Reading: ['The Pragmatic Programmer', 'Essays on product taste'],
    Personal: Array.from({length: 5}, () => ['Recipe: miso ramen', 'Flight to Lisbon', 'Running plan', 'Apartment listing',
      'Birthday gift ideas', 'Bank statement', 'Weekend hike trail', 'Podcast queue', 'Concert tickets', 'Plant care guide',
      'Car service booking', 'Gym schedule']).flat().map((t, i) => `${t} ${i + 1}`),
  };
  const icons = {Work: ['💼', null], Research: ['book.closed.fill', null], yc: ['y.square.fill', null],
                 Reading: ['books.vertical.fill', `${origin}/reading-icon.png`], Personal: ['house.fill', null]};
  const tabs = [];
  const workspaces = Object.entries(titles).map(([title, list], wi) => {
    const ids = list.map((t, ti) => {
      const id = stableUUID(`baseline/${title}/${ti}`);
      const slug = pages[(wi + ti) % pages.length];
      const q = t.toLowerCase().replace(/–/g, '').replace(/:/g, '').replace(/#/g, '').split(/\s+/).filter(Boolean).join('-').slice(0, 40);
      tabs.push(tab(id, t, `${origin}/${slug}.html?p=${q}`));
      return id;
    });
    const [icon, iconUrl] = icons[title];
    return workspace(stableUUID(`baseline/${title}`), title, icon, ids, iconUrl ? {iconUrl} : {});
  });
  const properties = {appBuild: '0.0.0', time, deviceName: 'Baseline Mac · Dew', options: {includeCookies: false, includePrivate: false}};
  return {properties, dump: envelope(properties, workspaces, tabs)};
}

function large({time, pages = 1200, cookieCount = 240, historyCount = 0, visitsPerItem = 8}) {
  const hosts = ['github.com', 'docs.google.com', 'mail.google.com', 'www.notion.so', 'linear.app', 'news.ycombinator.com', 'www.figma.com',
                 'en.wikipedia.org', 'stackoverflow.com', 'developer.apple.com', 'www.youtube.com', 'app.slack.com', 'calendar.google.com',
                 'www.nytimes.com', 'arxiv.org', 'www.amazon.com', 'twitter.com', 'medium.com', 'www.reddit.com', 'vercel.com'];
  const words = ['roadmap', 'design', 'review', 'notes', 'budget', 'hiring', 'launch', 'metrics', 'swift', 'actors', 'browser', 'tabs',
                 'research', 'paper', 'invoice', 'travel', 'recipe', 'workout', 'podcast', 'concert', 'garden', 'kernel', 'cache', 'query'];
  const searches = ['https://www.google.com/search?q=', 'https://duckduckgo.com/?q=', 'https://www.bing.com/search?q=',
                    'https://www.youtube.com/results?search_query=', 'https://www.perplexity.ai/search?q='];
  const spaces = [['Work', '💼', 0.30], ['Research', 'book.closed.fill', 0.12], ['yc', 'y.square.fill', 0.05], ['Reading', '📚', 0.10],
                  ['Personal', 'house.fill', 0.18], ['Side project', 'hammer.fill', 0.07], ['Travel', '✈️', 0.04], ['Health', 'heart.fill', 0.03],
                  ['Finance', 'F', 0.03], ['Music', '🎵', 0.03], ['Ideas', '💡', 0.03], ['Shared with me', '📬', 0.02]];
  let seed = 0x9e3779b9;
  const rand = (n) => { seed ^= seed << 13; seed >>>= 0; seed ^= seed >>> 17; seed ^= seed << 5; seed >>>= 0; return seed % n; };
  const tabs = [];
  let made = 0;
  const workspaces = spaces.map(([title, icon, share, extra = {}], wi) => {
    const count = wi === spaces.length - 1 ? pages - made : Math.round(pages * share);
    made += count;
    const ids = [];
    for (let i = 0; i < count; i++) {
      const id = stableUUID(`large/${title}/${i}`);
      const host = hosts[rand(hosts.length)];
      const a = words[rand(words.length)], b = words[rand(words.length)];
      const kind = rand(40);
      let url = `https://${host}/${a}/${b}-${i}`, t = `${a[0].toUpperCase()}${a.slice(1)} ${b} – ${host.replace(/^www\./, '')}`;
      const extraTab = {};
      if (kind === 0) { url = NEW_PAGE; t = ''; }
      else if (kind < 4) { url = searches[rand(searches.length)] + encodeURIComponent(`${a} ${b}`).replace(/%20/g, '+'); t = `${a} ${b} - Search`; }
      if (kind >= 4 && kind < 8) extraTab.overriddenTitle = `${b} ${a} (pinned)`;
      if (rand(3) === 0) extraTab.favicon = `https://${host}/favicon.ico`;
      tabs.push(tab(id, t, url, extraTab));
      ids.push(id);
    }
    return workspace(stableUUID(`large/${title}`), title, icon, ids, extra);
  });
  // "Shared with me" under its fixed id; a page listed twice (the phone keeps it in the last list).
  const shared = workspaces[workspaces.length - 1];
  shared.id = SHARED_WITH_ME;
  shared.tabs.push(workspaces[0].tabs[0]);
  // An archived workspace: in the dump, not in userData.workspaces (the phone never lists it).
  const oldID = stableUUID('large/Old');
  tabs.push(tab(stableUUID('large/Old/0'), 'Archived page', 'https://example.com/archived'));
  workspaces.push(workspace(oldID, 'Old', '🗄', [stableUUID('large/Old/0')], {archivedTimestamp: time - 86400}));
  const cookies = Array.from({length: cookieCount}, (_, i) => ({domain: i % 2 ? `.${hosts[i % hosts.length]}` : hosts[i % hosts.length],
    path: '/', name: `c${i}`, value: `v${i}`, secure: i % 3 !== 0, ...(i % 5 ? {expires: time + 86400 * 30} : {})}));
  // A second profile (Work) with its own cookie store: its workspace shows on the phone, its cookies stay on the Mac.
  const workProfile = stableUUID('large/profile/Work');
  const work = workspaces[0].id;
  const profiles = [
    {id: PERSONAL, name: 'Personal', color: 'blue', sites: [], isDefault: true, workspaces: workspaces.filter((w) => w.id !== work).map((w) => w.id)},
    {id: workProfile, name: 'Work', color: 'orange', sites: ['linear.app'], isDefault: false, workspaces: [work]},
  ];
  const profileCookies = {[workProfile]: [{domain: 'linear.app', name: 'work-session', value: 'w1', secure: true}]};
  // History the phone never reads (the bulk of a real dump): items with visits linked to pages and workspaces.
  const historyItems = Array.from({length: historyCount}, (_, i) => {
    const host = hosts[i % hosts.length];
    return {url: `https://${host}/${words[i % words.length]}/${i}?ref=history&utm_source=ios`,
            favicon: `https://${host}/favicon.ico`, visitCountScore: 100 * visitsPerItem, tags: [],
            historyVisits: Array.from({length: visitsPerItem}, (_, v) => ({
              title: `${words[(i + v) % words.length]} ${words[(i * 7 + v) % words.length]} – ${host}`, score: 100, visitTime: time - i * 600 - v * 60,
              tab: tabs[(i + v) % tabs.length].id, workspace: workspaces[i % 10].id}))};
  });
  const properties = {appBuild: '0.0.0', time, deviceName: 'Ana’s MacBook Pro · Dew', options: {includeCookies: true, includePrivate: false}};
  return {properties, dump: envelope(properties, workspaces, tabs, {active: workspaces.filter((w) => w.id !== oldID).map((w) => w.id),
                                                                    archived: [oldID], cookies, historyItems, profiles, profileCookies})};
}

/// A session as the changes the Mac's live sync pushes for it (`LiveSyncRecords`), one whole record each: the listed
/// workspaces in order and the archived ones, their pages (one listed by two workspaces belongs to the last, subpages from
/// `children`), every history visit, and each cookie store's cookies as sets by host (`personal/<host>` for the shared
/// store). Private workspaces, "Shared with me" and session cookies are never records. The iOS app's
/// `SessionRecords.swift` is the same for its unit tests.
export function recordsOf(dump, at = Date.now()) {
  const set = (fields) => Object.fromEntries(Object.entries(fields).map(([f, v]) => [f, [v ?? null, at]]));
  const changes = [];
  const listed = dump.userData?.workspaces || [], archived = dump.userData?.archivedWorkspaces || [];
  const byID = new Map((dump.workspaces || []).map((w) => [w.id, w]));
  const tabs = new Map((dump.tabs || []).map((t) => [t.id, t]));
  const parents = new Map();
  for (const t of dump.tabs || []) for (const child of t.children || []) parents.set(child, t.id);
  const pages = new Map();
  [...listed, ...archived].forEach((id, order) => {
    const w = byID.get(id);
    if (!w || w.isPrivate || id === SHARED_WITH_ME || w.title === 'Shared with me') return;
    changes.push({collection: 'workspace', id, create: true, set: set({
      incognito: false, title: w.title, icon: w.icon, iconUrl: w.iconUrl, order,
      archived: archived.includes(id) ? (w.archivedTimestamp ?? 1) : null})});
    (w.tabs || []).forEach((tabID, index) => {
      const t = tabs.get(tabID);
      if (!t) return;
      pages.set(tabID, {collection: 'page', id: tabID, create: true, set: set({
        workspace: id, parent: parents.get(tabID), order: index, url: t.url || NEW_PAGE, title: t.title,
        overriddenTitle: t.overriddenTitle, favicon: t.favicon})});
    });
  });
  changes.push(...pages.values());
  for (const [n, item] of (dump.historyItems || []).entries()) {
    (item.historyVisits || []).forEach((v, index) => changes.push({collection: 'visit', id: stableUUID(`visit/${item.id ?? n}/${index}`), create: true,
                                                                   set: set({url: item.url, title: v.title, time: v.visitTime})}));
  }
  for (const [store, list] of Object.entries(dump.cookies || {})) {
    const profile = store === 'default' ? 'personal' : store;
    const sites = new Map();
    for (const c of list) {
      if (c.expires === undefined) continue;
      const domain = c.domain.toLowerCase();
      const value = {name: c.name, domain, path: c.path || '/', value: c.value, expires: Math.ceil(c.expires / 86400) * 86400};
      if (c.secure) value.secure = true;
      if (c.httpOnly) value.httpOnly = true;
      if (c.sameSite && c.sameSite !== 'unspecified') value.sameSite = c.sameSite;
      const site = domain.replace(/^\./, '');
      sites.set(site, [...(sites.get(site) || []), value]);
    }
    for (const [site, cookies] of sites) changes.push({collection: 'cookies', id: `${profile}/${site}`, create: true, set: set({cookies})});
  }
  return changes;
}

/// {properties, dump} for `name`, or null for an unknown preset.
export function buildPreset(name, {time = 1790000000.25, ...options} = {}) {
  if (name === 'baseline') return baseline({time, ...options});
  if (name === 'large') return large({time, ...options});
  // A large profile (~2.5k pages, ~19.6k history items, tens of MB).
  if (name === 'heavy') return large({time, pages: 2500, cookieCount: 3000, historyCount: 20000, ...options});
  return null;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const name = process.argv[2] || 'baseline';
  const preset = buildPreset(name, {time: 1790000000.25, ...JSON.parse(process.argv[3] || '{}')});
  if (!preset) { console.error(`unknown preset ${name}; known: ${PRESETS.join(', ')}`); process.exit(2); }
  process.stdout.write(JSON.stringify(preset.dump, null, 1) + '\n');
}
