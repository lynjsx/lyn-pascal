// What the app says to other servers: sign-in with a provider (OAuth), requests, and mail. The others are small servers in here.
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import { createHash } from 'node:crypto';
import { app, serve, ask, check, same, done } from './lib.mjs';

const listen = server => new Promise(r => server.listen(0, '127.0.0.1', () => r(server.address().port)));

// A provider: one code, for one verifier
const got = [];
let claims = { email: 'Ann@example.com', email_verified: true };
const provider = http.createServer((req, res) => {
  let body = '';
  req.on('data', d => { body += d; });
  req.on('end', () => {
    const form = Object.fromEntries(new URLSearchParams(body));
    got.push({ url: req.url, form, headers: req.headers });
    res.setHeader('Content-Type', 'application/json');
    if (req.url === '/token') res.end(JSON.stringify(form.code === 'good' ? { access_token: 'AT', user: claims } : { error: 'invalid_grant' }));
    else if (req.url === '/away') { res.statusCode = 302; res.setHeader('Location', '/secret'); res.end(); }
    else if (req.url === '/big') res.end('x'.repeat(300000));
    else if (req.url === '/slow') setTimeout(() => res.end('late'), 5000);
    else res.end(JSON.stringify({ secret: 'INSIDE' }));
  });
});
const pp = await listen(provider);

// A mail server; what it can do is in offers
let offers = [], mails = [], said = [];
const smtp = net.createServer(c => {
  let data = null, buf = '';
  c.write('220 test\r\n');
  c.on('error', () => {});
  c.on('data', d => {
    buf += d;
    for (let i; (i = buf.indexOf('\r\n')) >= 0;) {
      const line = buf.slice(0, i); buf = buf.slice(i + 2);
      if (data !== null) { if (line === '.') { mails.push(data); data = null; c.write('250 ok\r\n'); } else data += line + '\n'; continue; }
      said.push(line);
      const v = line.slice(0, 4).toUpperCase();
      if (v === 'EHLO') c.write(['test', ...offers].map((o, n, a) => `250${n === a.length - 1 ? ' ' : '-'}${o}\r\n`).join(''));
      else if (v === 'DATA') { data = ''; c.write('354 go\r\n'); }
      else if (v === 'AUTH') c.write('235 ok\r\n');
      else if (v === 'QUIT') { c.write('221 bye\r\n'); c.end(); }
      else c.write('250 ok\r\n');
    }
  });
});
await new Promise(r => smtp.listen(0, r));
const mp = smtp.address().port;

const route = (name, method, url, body, vars = '') => `// @Route('${method}', '${url}')\nfunction ${name}(const Req: TLynRequest): TLynResponse;\n${vars ? `var\n  ${vars}\n` : ''}begin\n  ${body}\nend;\n\n`;
const dir = app('outbound', {
  'ui/api/Routes.lynpa': `uses lyn_fetch;

${route('go', 'GET', '/go', `Result := LynResRedirect(LynOAuthStart('test', 'https://id.example/authorize', 'client', 'https://app.example/back', 'openid email'), 302, True);`)}
${route('back', 'GET', '/back', `T := LynOAuthFinish('test', 'http://127.0.0.1:${pp}/token', 'client', 'shh', 'https://app.example/back', True);
  Result := LynResJson(LynObj([LynStr('email'), LynStr(LynOAuthEmail(T['user']))]));`, 'T: TLynVal;')}
${route('fetch', 'GET', '/fetch', `R := LynFetch('GET', Req.Query.GetStr('url'), LynObj, '', 1500, 100000, Req.Query.GetStr('local') = '1');
  Result := LynResJson(R);`, 'R: TLynVal;')}
${route('header', 'GET', '/header', `R := LynFetch('GET', 'http://127.0.0.1:${pp}/x', LynObj([LynStr('X-A'), LynStr(Req.Query.GetStr('v'))]), '', 1500, 100000, True);
  Result := LynResJson(R);`, 'R: TLynVal;')}
${route('mail', 'GET', '/mail', `LynMailSend(Req.Query.GetStr('to'), Req.Query.GetStr('subject'), Req.Query.GetStr('body'), 'app@example.com');
  Result := LynResText('sent');`)}`,
}, { database: 'database/app.sqlite' });

let s = await serve(dir, { env: { LYN_SMTP_URL: `smtp://127.0.0.1:${mp}` } });
const q = o => '?' + new URLSearchParams(o);
{
  // ---- H-20: OAuth ----
  const begin = async () => {
    const r = await ask(s, '/go');
    const u = new URL(r.headers.location);
    return { cookie: r.cookie, state: u.searchParams.get('state'), challenge: u.searchParams.get('code_challenge'), u };
  };
  const a = await begin(), b = await begin();
  same([a.u.origin + a.u.pathname, a.u.searchParams.get('code_challenge_method'), a.u.searchParams.get('redirect_uri')], ['https://id.example/authorize', 'S256', 'https://app.example/back'], 'the visitor is sent to the provider');
  check(a.state.length >= 32 && a.state !== b.state, 'H-20: with a state of its own', a.state);
  const back = (x, more = {}, cookie = x.cookie) => ask(s, '/back' + q({ code: 'good', state: x.state, ...more }), { cookie });
  same((await back(a, {}, b.cookie)).status, 403, 'H-20: the answer to one browser is none for another');
  same((await back(a, {}, '')).status, 403, 'H-20: nor for one that didn\'t ask');
  same((await back(b, { state: b.state })).status, 403, 'H-20: after a wrong answer the right one comes too late');
  same((await back(a, { state: a.state + 'x' })).status, 403, 'H-20: a changed state');
  const c = await begin();
  const before = got.length;
  const ok = await back(c);
  same([ok.status, ok.json], [200, { email: 'ann@example.com' }], 'the right one signs in');
  const token = got[before];
  same(createHash('sha256').update(token.form.code_verifier).digest('base64url'), c.challenge, 'with the proof that it was this app that asked (PKCE)');
  same((await back(c)).status, 403, 'H-20: once');
  claims = { email: 'ann@example.com', email_verified: false };
  same((await back(await begin())).json, { email: '' }, 'H-20: an address that nobody checked isn\'t one');
  same((await back(await begin(), { code: 'bad' })).status, 502, 'a code that the provider doesn\'t know');

  // ---- H-31: requests ----
  const f = (url, local = '1') => ask(s, '/fetch' + q({ url, local }));
  const own = `http://127.0.0.1:${pp}`;
  check((await f(own + '/x')).text.includes('INSIDE'), 'a server of this network, when the app says so');
  for (const url of [own, `http://localhost:${pp}`, `http://[::1]:${pp}`, `http://[::ffff:127.0.0.1]:${pp}`, `http://2130706433:${pp}`, `http://0x7f.1:${pp}`, `http://127.1:${pp}`, `http://user@127.0.0.1:${pp}`, `http://example.com@127.0.0.1:${pp}`, 'http://169.254.169.254/latest', 'http://10.0.0.1/', 'file:///etc/passwd', 'gopher://127.0.0.1/', 'ftp://127.0.0.1/', 'http://', '']) {
    const r = await f(url, '');
    check(r.status === 500 && !/INSIDE|root:/.test(r.text), `H-31: not asked: ${url}`.replace(String(pp), 'PORT'), `${r.status} ${r.text.slice(0, 200)}`);
  }
  same((await f(own + '/away')).json?.status, 302, 'H-31: a redirect isn\'t followed');
  same([(await f(own + '/big')).status, (await f(own + '/slow')).status], [500, 500], 'H-31: an answer that is too large, or too slow');
  const n = got.length;
  await ask(s, '/header' + q({ v: 'a\r\nX-B: c' }));
  check(got.length === n || !got.at(-1).headers['x-b'], 'H-08: a value ends no line of a request', got.at(-1).headers);

  // ---- H-28: mail ----
  same((await ask(s, '/mail' + q({ to: 'ada@example.com', subject: 'Grüße', body: '.\n.hidden\r\n.\r\nMAIL FROM:<x@example.com>' }))).text, 'sent', 'a mail');
  const mail = mails[0] || '';
  const content = Buffer.from(mail.split('\n\n').slice(1).join(''), 'base64').toString();
  check(mails.length === 1 && content.includes('.hidden') && content.includes('MAIL FROM'), 'H-28: a line with a dot ends nothing', { mails, said });
  check(/Subject: =\?utf-8\?B\?/.test(mail) && /^To: <ada@example\.com>$/m.test(mail), 'with its subject', mail);
  for (const o of [{ to: 'ada@example.com\r\nBcc: eve@example.com', subject: 'x' }, { to: 'ada@example.com', subject: 'x\r\nBcc: eve@example.com' }, { to: 'ada@example.com, eve@example.com', subject: 'x' }, { to: '<eve@example.com> ada@example.com', subject: 'x' }, { to: 'nobody', subject: 'x' }]) {
    const r = await ask(s, '/mail' + q({ ...o, body: 'x' }));
    check(r.status === 500 && mails.length === 1, `H-28: no mail to ${JSON.stringify(o.to)} about ${JSON.stringify(o.subject)}`, r.text.slice(0, 200));
  }
}
await s.stop();

// A mail server that offers no encryption hears no password, unless it is this computer
const LAN = Object.values(os.networkInterfaces()).flat().find(a => !a.internal && a.family === 'IPv4')?.address;
for (const [what, url] of [['smtps', `smtps://127.0.0.1:${mp}`], ...(LAN ? [['smtp at another address', `smtp://${LAN}:${mp}`]] : [])]) {
  s = await serve(dir, { env: { LYN_SMTP_URL: url, LYN_SMTP_USER: 'app', LYN_SMTP_PASSWORD: 'secret-of-the-mail' } });
  said = [];
  offers = ['AUTH PLAIN LOGIN'];
  same([(await ask(s, '/mail' + q({ to: 'ada@example.com', subject: 'x', body: 'x' }))).status, mails.length], [500, 1], `H-28: ${what}, without encryption: no mail`);
  check(!said.some(l => /AUTH|MAIL/i.test(l)), `H-28: ${what}: and no password`, said);
  await s.stop();
}
if (!LAN) console.log('  this computer has no address in a network: the test of STARTTLS is LEFT OUT');
provider.close();
smtp.close();
provider.closeAllConnections();
done('outbound');
