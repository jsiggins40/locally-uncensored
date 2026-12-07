// Seedream 5.5 page + Atlas Cloud relay, as one Cloudflare Worker (free plan is plenty).
//
//   GET  /                                -> the Photo Edit page (index.html, built in below)
//   POST /api/v1/model/generateImage      -> forwarded to api.atlascloud.ai
//   GET  /api/v1/model/prediction/{id}    -> forwarded to api.atlascloud.ai
//   POST /api/v1/model/uploadMedia        -> forwarded to api.atlascloud.ai
//
// The page and the relay share one address, so the browser never makes a cross-site
// call. Your Atlas key is NOT stored here: the page sends it with each request (it
// lives in your phone's browser) and this worker passes it straight on to Atlas.
// Only the three Atlas paths above are forwarded; anything else gets 404.
//
// worker.js is generated from this file and index.html by build-worker.py. Edit
// those two, then run: python3 build-worker.py

const ATLAS = 'https://api.atlascloud.ai';
const ALLOWED = [/^\/api\/v1\/model\/generateImage$/, /^\/api\/v1\/model\/uploadMedia$/, /^\/api\/v1\/model\/prediction\/[\w.-]+$/];
// Atlas sits behind Cloudflare, which refuses some non-browser user agents
// ("error code: 1010"); send an ordinary browser one.
const UA = 'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36 seedream-relay';
const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type',
  'Access-Control-Max-Age': '86400',
};

const PAGE = __PAGE__;

export default {
  async fetch(request) {
    const url = new URL(request.url);
    if (request.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
    if (request.method === 'GET' && (url.pathname === '/' || url.pathname === '/index.html')) {
      // Tell the page to send its Atlas calls back here (same origin)
      const html = PAGE.replace('<!--RELAY-->', '<script>window.ATLAS_BASE = location.origin;</script>');
      return new Response(html, { headers: { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' } });
    }
    if (!ALLOWED.some(re => re.test(url.pathname)) || !['GET', 'POST'].includes(request.method))
      return new Response('Not found', { status: 404, headers: CORS });
    const auth = request.headers.get('Authorization') || '';
    if (!/^Bearer \S+$/.test(auth)) return new Response(JSON.stringify({ message: 'No Atlas key sent' }), { status: 401, headers: { ...CORS, 'Content-Type': 'application/json' } });
    const headers = { Authorization: auth, 'User-Agent': UA, Accept: 'application/json' };
    const ct = request.headers.get('Content-Type');
    if (ct) headers['Content-Type'] = ct;
    const r = await fetch(ATLAS + url.pathname, {
      method: request.method, headers,
      body: request.method === 'POST' ? request.body : undefined,
    });
    const out = new Headers(CORS);
    out.set('Content-Type', r.headers.get('Content-Type') || 'application/json');
    return new Response(r.body, { status: r.status, headers: out });
  },
};
