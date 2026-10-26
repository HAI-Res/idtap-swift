// Local read-only harness for the IDTAP web frontend, for side-by-side checks against the app.
// Serves a built dist/, fakes a signed-in session, answers getOneTranscription from the
// fixtures, forwards every other GET to swara.studio and refuses every other write.
//
//   node scripts/web-harness.mjs ../idtap-vibfix/dist 8765
//   bash scripts/webshot.sh "/editor?id=645ff354deeaf2d1e33b3c44" /tmp/web.png
//
// IDTAP_FIXTURES overrides the fixtures folder (default ../idtap-fixtures).
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
const DIST = process.argv[2], PORT = +(process.argv[3] || 8765);
const FIX = path.join(process.env.IDTAP_FIXTURES ||
  path.join(path.dirname(new URL(import.meta.url).pathname), '../../idtap-fixtures'), 'transcriptions');
const UID = '000000000000000000000000';
const types = { '.js': 'text/javascript', '.css': 'text/css', '.html': 'text/html', '.svg': 'image/svg+xml',
  '.png': 'image/png', '.ico': 'image/x-icon', '.woff2': 'font/woff2', '.json': 'application/json', '.wasm': 'application/wasm' };
const user = { _id: UID, name: 'Harness', given_name: 'Harness', family_name: 'User', email: 'harness@example.invalid', waiverAgreed: true };
http.createServer(async (req, res) => {
  const u = new URL(req.url, 'http://x');
  console.log(req.method, u.pathname + u.search);
  if (req.method === 'POST' && u.pathname === '/getOneTranscription') {
    let body = ''; for await (const c of req) body += c;
    const id = (JSON.parse(body || '{}')._id) || '';
    const f = path.join(FIX, id + '.json');
    if (fs.existsSync(f)) { res.writeHead(200, { 'content-type': 'application/json' }); return res.end(fs.readFileSync(f)); }
    res.writeHead(404); return res.end('not in fixtures');
  }
  if (req.method !== 'GET') { res.writeHead(403); return res.end('read-only harness'); }
  if (u.pathname === '/session/me') { res.writeHead(200, { 'content-type': 'application/json' }); return res.end(JSON.stringify(user)); }
  if (u.pathname === '/getTranscription' || u.pathname.startsWith('/api/transcription/')) {
    const id = u.searchParams.get('_id') || u.pathname.split('/').pop();
    const f = path.join(FIX, id + '.json');
    if (fs.existsSync(f)) { res.writeHead(200, { 'content-type': 'application/json' }); return res.end(fs.readFileSync(f)); }
  }
  const file = path.join(DIST, u.pathname);
  if (u.pathname !== '/' && fs.existsSync(file) && fs.statSync(file).isFile()) {
    res.writeHead(200, { 'content-type': types[path.extname(file)] || 'application/octet-stream' });
    return fs.createReadStream(file).pipe(res);
  }
  const accept = req.headers.accept || '';
  if (accept.includes('text/html')) {
    res.writeHead(200, { 'content-type': 'text/html', 'set-cookie': [`userID=${UID}; Path=/`, `name=Harness; Path=/`] });
    return res.end(fs.readFileSync(path.join(DIST, 'index.html')));
  }
  try {
    const up = await fetch('https://swara.studio' + u.pathname + u.search, { headers: { 'X-IDTAP-Client': 'web' } });
    const buf = Buffer.from(await up.arrayBuffer());
    res.writeHead(up.status, { 'content-type': up.headers.get('content-type') || 'application/octet-stream' });
    res.end(buf);
  } catch (e) { res.writeHead(502); res.end(String(e)); }
}).listen(PORT, '127.0.0.1', () => console.log('harness on', PORT));
