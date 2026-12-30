// https servers on 127.0.0.1 that ask for a client certificate, for run.sh. Each port is a server of its own (an engine
// remembers its answer by host and port). server.log has every connection and request.
//   base+0…29   ask; without one: a 400 page. Certificates of ca.crt
//   base+30…34  turn the connection down without one of ca.crt's
//   base+35…36  ask for certificates of an authority nobody has one from
//   base+37     turns the connection down without one of that authority's
//   base+38…41  ask for certificates of ca3.crt (one matches)
//   base+42     asks for nothing: a page with a frame at https://localhost:<p>/; /late… answers after 6 s, /half at once
//               with a picture that takes as long
//   base+43     a proxy that asks, and answers every http address itself
//   base+44     asks, any authority
//   base+45     asks as the first ones do, 1.5 s after it's connected to
//   base+46     turns the connection down, as 30…34
import fs from 'node:fs';
import https from 'node:https';
import net from 'node:net';

const [dir, base] = [process.argv[2], Number(process.argv[3])];
const file = (name) => fs.readFileSync(`${dir}/${name}`);
const started = Date.now();
const log = (line) => fs.appendFileSync(`${dir}/server.log`, `${((Date.now() - started) / 1000).toFixed(2)} ${line}\n`);
const page = (title, body) => `<!doctype html><title>${title}</title><meta name="viewport" content="width=device-width">` +
  `<body style="font:16px -apple-system;margin:0;padding:48px;color:#222;background:#fff">${body}`;
const name = (socket) => socket.authorized ? socket.getPeerCertificate().subject?.CN ?? '' : '';

let connections = 0;
function serve(offset, options, handler, delay = 0) {
  const server = https.createServer({key: file('server.key'), cert: file('server.crt'), keepAliveTimeout: 120000, ...options}, handler);
  server.on('connection', (socket) => { socket.number = ++connections; log(`${offset} connection ${socket.number}`); });
  server.on('secureConnection', (socket) => log(`${offset} secure ${name(socket) || 'none'} ${socket.getProtocol()} resumed=${socket.isSessionReused()}`));
  server.on('tlsClientError', (error) => log(`${offset} refused ${error.code}`));
  if (!delay) return server.listen(base + offset, '127.0.0.1');
  // Its handshake, and so its question, waits `delay` ms.
  net.createServer({pauseOnConnect: true}, (socket) => setTimeout(() => server.emit('connection', socket), delay)).listen(base + offset, '127.0.0.1');
}

const answer = (offset) => (request, response) => {
  const who = name(request.socket);
  log(`${offset} ${request.method} ${request.url} ${who || 'none'}`);
  response.setHeader('cache-control', 'no-store');
  response.setHeader('content-type', 'text/html');
  if (request.url === '/favicon.ico') { response.statusCode = 404; return response.end(); }
  if (request.url === '/slow.bin') {  // a download that takes 24 s
    response.writeHead(200, {'content-type': 'application/octet-stream', 'content-disposition': 'attachment; filename="slow.bin"', 'content-length': 24 * 65536});
    let sent = 0;
    const timer = setInterval(() => { response.write(Buffer.alloc(65536)); if (++sent === 24) { clearInterval(timer); response.end(); } }, 1000);
    return response.on('close', () => { clearInterval(timer); log(`${offset} slow.bin ended after ${sent} of 24`); });
  }
  if (!who) {
    response.statusCode = 400;
    return response.end('<html><head><title>400 No required SSL certificate was sent</title></head><body><center><h1>400 Bad Request</h1></center>' +
      '<center>No required SSL certificate was sent</center><hr></body></html>');
  }
  response.end(page('Staff portal', `<h1 style="margin:0 0 8px">Staff portal</h1><p>Signed in as ${who}</p>`));
};

const asks = (ca, rejectUnauthorized = false) => ({requestCert: true, rejectUnauthorized, ...(ca && {ca: [file(ca)]})});
for (let i = 0; i < 30; i++) serve(i, asks('ca.crt'), answer(i));
for (let i = 30; i < 35; i++) serve(i, asks('ca.crt', true), answer(i));
for (let i = 35; i < 37; i++) serve(i, asks('other-ca.crt'), answer(i));
serve(37, asks('other-ca.crt', true), answer(37));
for (let i = 38; i < 42; i++) serve(i, asks('ca3.crt'), answer(i));
serve(42, {}, (request, response) => {
  log(`42 ${request.method} ${request.url}`);
  response.setHeader('content-type', 'text/html');
  response.setHeader('cache-control', 'no-store');
  if (request.url.startsWith('/late')) return void setTimeout(() => response.end(page('Late', '<h1>Late page</h1>')), 6000);
  if (request.url === '/half') return response.end(page('Half', '<h1>Half page</h1><img src="/late.png">'));
  const port = Number(new URL(request.url, 'https://localhost').searchParams.get('p'));
  response.end(page('Outer', `<h1>Outer page</h1><iframe src="https://localhost:${port}/" width="600" height="200"></iframe>`));
});
serve(43, asks('ca.crt'), answer(43));
serve(44, {...asks(null)}, answer(44));
serve(45, asks('ca.crt'), answer(45), 1500);
serve(46, asks('ca.crt', true), answer(46));
fs.writeFileSync(`${dir}/ready`, '1');
