// Mock of the server's currency rates: the ECB's day,
// served whole with no sign-in. The 12 November 2026 file's rates for the currencies tests use, dated today (UTC) unless a
// test posts a date: the app answers nothing from rates 30 days old.
//
// Controls (under /mock-api):
//   POST /__mock/rates {date?, rates?}   replaces the day and any rates (what a new day's file would bring)
//   DELETE /__mock/rates                 none yet: GET /v1/rates answers 503 not_ready, as before the first fetch

const DAY = {source: 'ecb', sourceName: 'European Central Bank',
             sourceURL: 'https://www.ecb.europa.eu/stats/policy_and_exchange_rates/euro_reference_exchange_rates/html/index.en.html',
             date: null, base: 'EUR',
             rates: {USD: 1.0832, JPY: 165.42, GBP: 0.84115, CHF: 0.9398, CAD: 1.5123, AUD: 1.6512, CNY: 7.7341, INR: 91.3415,
                     KRW: 1512.37, SEK: 11.452, NOK: 11.7065, DKK: 7.4589, MXN: 21.6894, BRL: 6.2147},
             // Beyond the ECB's (the server's `combine`), apart from `rates`: a peg, a central bank's day and
             // HMRC's month, with their own tables.
             extraRates: {AED: 3.6725 * 1.0832, KZT: 540.2 * 1.0832, TWD: 41.6 / 1.18},
             currencySources: {AED: 'peg:AED', KZT: 'nbk', TWD: 'hmrc'},
             sources: {'peg:AED': {name: 'the Central Bank of the UAE\'s peg of 3.6725 AED to the US dollar', url: 'https://www.centralbank.ae/', cadence: 'fixed', viaEcb: true},
                       nbk: {name: 'the National Bank of Kazakhstan', url: 'https://nationalbank.kz/en/page/data-usage-terms', cadence: 'daily', viaEcb: true},
                       hmrc: {name: 'HMRC\'s monthly exchange rates (Open Government Licence v3.0)', url: 'https://www.trade-tariff.service.gov.uk/exchange_rates', cadence: 'monthly', viaEcb: false,
                              notice: 'Contains public sector information licensed under the Open Government Licence v3.0.',
                              licenseURL: 'https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/'}},
             sourceTables: {nbk: {base: 'USD', rates: {KZT: 540.2}}, hmrc: {base: 'GBP', rates: {EUR: 1.18, USD: 1.30, TWD: 41.6}}}};

export function createRatesRoutes(ctx) {
  const {sendJSON, sendError, state} = ctx;
  return async function route(r) {
    const {req, res, path, mount} = r;
    if (mount !== 'api') return false;
    if (path === '/__mock/rates' && req.method === 'POST') {
      const b = r.json() || {};
      state.rates = {...(state.rates || DAY), ...(b.date ? {date: b.date} : {}),
                     ...(b.rates ? {rates: b.rates} : {})};
      return sendJSON(res, 200, state.rates);
    }
    if (path === '/__mock/rates' && req.method === 'DELETE') {
      state.rates = null;
      return sendJSON(res, 200, {ok: true});
    }
    if (path === '/v1/rates' && req.method === 'GET') {
      // The day's table until a test changes it (a reset of the mock's state brings it back).
      const day = state.rates === undefined ? DAY : state.rates;
      if (!day) return sendError(res, 503, 'not_ready', 'Currency rates aren\'t available yet.');
      // Every source's day is the table's (today, or what a test posted), HMRC's month its 1st.
      const date = day.date || new Date().toISOString().slice(0, 10);
      const dayOf = (k) => (k === 'hmrc' ? `${date.slice(0, 8)}01` : date);
      const sources = Object.fromEntries(Object.entries(day.sources || {}).map(([k, s]) => [k, {...s, date: dayOf(k)}]));
      const sourceTables = Object.fromEntries(Object.entries(day.sourceTables || {}).map(([k, t]) => [k, {...t, date: dayOf(k)}]));
      return sendJSON(res, 200, {...day, date, sources, sourceTables, fetchedAt: Date.now()});
    }
    return false;
  };
}
