// What a stranger, another site, a former member or a colleague in another window may not get, asked of a real server.
// The numbers are those of the list that every Lyn port keeps to (H-01 to H-53); docs/security.md says what each is.
import fs from 'node:fs';
import http from 'node:http';
import os from 'node:os';
import path from 'node:path';
import { app, serve, open, rpc, ask, raw, run, check, same, done, view, freePort, ROOT } from './lib.mjs';

const fn = (name, above, params = '', type = 'AnsiString', body = `Result := 'ran ${name}';`) => `// @Rpc\n${above.map(a => `// ${a}\n`).join('')}function ${name}${params && `(${params})`}: ${type};\nbegin\n  ${body}\nend;\n\n`;
const route = (name, method, url, above = [], body = `Result := LynResJson(LynObj([LynStr('ran'), LynStr('${name}')]));`) =>
  `// @Route('${method}', '${url}')\n${above.map(a => `// ${a}\n`).join('')}function ${name}(const Req: TLynRequest): TLynResponse;\nbegin\n  ${body}\nend;\n\n`;
const page = (name, url, above = [], body = `<p>SECRET-${name}</p>`) => view(name, '', `  Result := (${body});`, [`// @Page('${url}')`, ...above.map(a => `// ${a}`)].join('\n')) + '\n';

const dir = app('security', {
  'app/boot.pas': `unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses SysUtils, lyn_types, lyn_db, lyn_auth, lyn_crypto;
function Account(const Id: TLynVal): TLynVal;
begin
  Result := DbOne('SELECT id, name, email, role FROM users WHERE id = ?', [Id]);
end;
procedure BootstrapInit;
var
  Hash: AnsiString;
begin
  DbExec('CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, role TEXT, password TEXT, api_token TEXT)');
  DbExec('CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, body TEXT)');
  if DbTable('users').Count = 0 then
  begin
    Hash := LynHashPassword('right-password');
    DbExec('INSERT INTO users VALUES (1,''Ann'',''ann@example.com'',''admin'',?,''TOKEN-ANN''),(2,''Sam'',''sam@example.com'',''staff'',?,''TOKEN-SAM''),(3,''Mia'',''mia@example.com'',''member'',?,''TOKEN-MIA''),(4,''Rob'',''rob@example.com'','''',?,'''')',
      [LynStr(Hash), LynStr(Hash), LynStr(Hash), LynStr(Hash)]);
  end;
  LynAuthProvider(@Account);
  LynPermRegister('reports.see', 'See the reports', 'Reports');
  LynPermGrantRole('staff', 'reports.see');
end;
end.
`,
  'ui/Actions.lynpa': `// @Unit('actions')
uses lyn_batteries, lyn_crypto;

${fn('open_one', ['@Public'])}${fn('limited', ['@Public', '@RateLimit(3, 60)'])}${fn('for_members', ['@Auth'])}${fn('for_staff', ["@Auth('staff')"])}${fn('for_admin', ["@Auth('admin')"])}${fn('for_permission', ["@Permission('reports.see')"])}
${fn('admin_only', ["@Admin(title='People', type='table')"])}
${fn('typed', ['@Public'], 'amount: Integer; const name: AnsiString', 'AnsiString', "Result := IntToStr(amount) + ':' + name;")}
${fn('sign_in', ['@Public'], 'id: Int64', 'AnsiString', "LynAuthLogin(DbOne('SELECT * FROM users WHERE id = ?', [LynInt(id)]));\n  Result := 'in';")}
${fn('sign_out', ['@Public'], '', 'AnsiString', "LynAuthLogout;\n  Result := 'out';")}
${fn('new_password', ['@Auth'], 'elsewhere: Boolean', 'AnsiString', "LynInvalidateUserSessions(LynAuthUser.GetStr('id'), not elsewhere);\n  Result := 'changed';")}
${fn('fails', ['@Public'], '', 'AnsiString', "raise Exception.Create('secret detail');")}
${fn('refuses', ['@Public'], '', 'AnsiString', "LynThrow(409, 'No more tickets');\n  Result := '';")}
${fn('publish', ['@Public'], '', 'AnsiString', "LynLivePublish('news', LynStr('NEWS'));\n  LynLivePublish('staff', LynStr('STAFF'));\n  Result := 'done';")}
${fn('address', ['@Public'], '', 'AnsiString', 'Result := GCurrentRequest.RemoteIp;')}
${fn('echo', ['@Public'], 'const value: TLynVal', 'TLynVal', 'Result := value;')}
function helper_without_guard: AnsiString;
begin
  Result := 'not for the browser';
end;
`,
  'ui/api/Routes.lynpa': `${route('api_open', 'GET', '/api/open')}${route('api_save', 'POST', '/api/save', ['@Auth'])}${route('api_staff', 'GET', '/api/staff', ["@Auth('staff')"])}${route('api_perm', 'GET', '/api/perm', ["@Permission('reports.see')"])}
${route('api_busy', 'GET', '/api/busy', ['@RateLimit(3, 60)'])}
${route('api_go', 'GET', '/api/go', [], "Result := LynResRedirect(Req.Query.GetStr('to'));")}
${route('api_header', 'GET', '/api/header', [], "Result := LynResText('x');\n  LynResSetHeader(Result, 'X-Said', Req.Query.GetStr('say'));")}
${route('api_upload', 'POST', '/api/upload', [], `if Length(Req.Files) = 0 then Exit(LynResText('no file', 422));
  Result := LynResJson(LynObj([LynStr('name'), LynStr(LynUploadName(Req.Files[0])), LynStr('mime'), LynStr(LynSniffMime(Req.Files[0].Content, Req.Files[0].FileName)), LynStr('size'), LynInt(Req.Files[0].Size), LynStr('field'), LynStr(Req.Form.GetStr('field'))]));`)}`,
  'ui/pages/Index.lynpa': `uses actions;

${view('Index', 'r, news: TLynVal;', `  r := state('');
  news := live('news', '');
  Result := (<main>
    <p id="q">{props['q']}</p><a id="link" href={str(props['q'])}>x</a><p id="who">{coalesce(LynAuthUser['name'], 'nobody')}</p>
    <b id="news">{news}</b>
    <button onClick={procedure begin r := open_one(); end}>{r}</button>
  </main>);`, "// @Page('/')")}`,
  'ui/pages/Private.lynpa': `${page('Members', '/members', ['@Auth'])}`,
  'ui/pages/Staff.lynpa': `${page('Staff', '/staff', ["@Auth('staff')"])}`,
  'ui/pages/Busy.lynpa': `${page('Busy', '/busy', ['@RateLimit(3, 60)'])}`,
  'ui/pages/Reports.lynpa': `${page('Reports', '/reports', ["@Permission('reports.see')"])}`,
  'ui/pages/Broken.lynpa': view('Broken', '', `  raise Exception.Create('secret detail');\n  Result := (<p>x</p>);`, "// @Page('/broken')"),
  'ui/pages/Parts.lynpa': view('Parts', '', `  Result := (<main><p>for all</p><p permission="reports.see">SECRET-part</p></main>);`, "// @Page('/parts')"),
  'public/ok.txt': 'OK', 'public/.hidden': 'HIDDEN', 'public/sub/page.txt': 'SUB', '.env': 'SECRET_IN_ENV=1\nMAIL_API_KEY=sk_live_0123456789abcdef\n',
}, { bootstrap: 'app/boot.pas', database: 'database/app.sqlite' });
fs.symlinkSync(path.join(dir, '.env'), path.join(dir, 'public/link.txt'));

const KEY = 'zq8f3nVx0LwT7pRk2HsYb5JcEu9GmDa1';
const PROD = { APP_ENV: 'production', APP_KEY: KEY };
const as = async (s, id) => { const r = await rpc(s, 'sign_in', [id]); if (r.status !== 200) throw new Error(`sign_in: ${r.text}`); return r.cookie; };
const sql = q => run(['-batch', path.join(dir, 'database/app.sqlite'), '.timeout 5000', q], { bin: 'sqlite3' });
const CROSS = [['another Origin', { Origin: 'https://other.example' }], ['Origin null', { Origin: 'null' }], ['Sec-Fetch-Site cross-site', { 'Sec-Fetch-Site': 'cross-site' }], ['Sec-Fetch-Site same-site', { 'Sec-Fetch-Site': 'same-site' }]];
const ADMIN = { 'X-Lyn-Admin': '1', 'Content-Type': 'application/json' }, STUDIO = { 'X-Lyn-Studio': '1', 'Content-Type': 'application/json' };
const post = (s, url, body, headers = {}, cookie = '') => ask(s, url, { method: 'POST', headers, cookie, body: JSON.stringify(body) });
const LAN = Object.values(os.networkInterfaces()).flat().find(a => !a.internal && a.family === 'IPv4')?.address;

let s = await serve(dir);
let csrfCookie;
{
  // ---- H-13: guards, at every door ----
  const ann = await as(s, 1), sam = await as(s, 2), mia = await as(s, 3), rob = await as(s, 4);
  for (const [f, who] of [['for_members', { guest: 401, mia: 200, rob: 200 }], ['for_staff', { guest: 401, mia: 403, rob: 403, sam: 200, ann: 200 }], ['for_admin', { guest: 401, mia: 403, sam: 403, ann: 200 }], ['for_permission', { guest: 401, mia: 403, rob: 403, sam: 200 }]])
    for (const [w, want] of Object.entries(who)) same((await rpc(s, f, [], { cookie: { guest: '', ann, sam, mia, rob }[w] })).status, want, `H-13: ${f} for ${w}`);
  for (const [url, who] of [['/members', [302, 200, 200]], ['/staff', [302, 403, 200]], ['/reports', [302, 403, 200]], ['/api/staff', [401, 403, 200]], ['/api/perm', [401, 403, 200]]])
    for (const [i, cookie] of ['', mia, sam].entries()) {
      const r = await ask(s, url, { cookie });
      check([who[i], who[i] === 302 ? 401 : 0].includes(r.status) && (r.status === 200) === /SECRET|"ran"/.test(r.text), `H-13: ${url} for ${['a guest', 'a member', 'staff'][i]}`, `${r.status} ${r.text.slice(0, 200)}`);
    }
  for (const [who, cookie, sees] of [['a guest', '', false], ['a member', mia, false], ['staff', sam, true]]) same((await ask(s, '/parts', { cookie })).text.includes('SECRET-part'), sees, `H-13: a part of a page for ${who}`);
  const unknown = await rpc(s, 'no_such_function');
  for (const f of ['helper_without_guard', 'Index', 'api_open', 'OPEN_ONE', 'LynAuthLogin', '', '__proto__', 'constructor']) same([(await rpc(s, f, [], { cookie: ann })).status, unknown.status], [404, 404], `H-13: ${f || 'no name'} isn't for the browser`);
  same((await rpc(s, 'admin_only', [], { cookie: ann })).status, 403, 'H-13: a function of Lyn Admin is called there only');
  check(!unknown.text.includes('no_such_function'), 'the 404 doesn\'t repeat the name');

  // ---- H-14: limits ----
  for (const [what, go] of [['a function', () => rpc(s, 'limited')], ['a route', () => ask(s, '/api/busy')], ['a page', () => ask(s, '/busy')]]) {
    const got = []; let last;
    for (let i = 0; i < 4; i++) got.push((last = await go()).status);
    same(got, [200, 200, 200, 429], `H-14: @RateLimit on ${what}`);
    check(Number(last.headers['retry-after']) > 0, `H-14: ${what} says when to come back`, last.headers);
  }
  same((await ask(s, '/api/busy', { headers: { 'X-Forwarded-For': '9.9.9.9' } })).status, 429, 'H-12: a made-up address starts no new count');
  same((await rpc(s, 'limited', [], { headers: { 'X-Real-IP': '9.9.9.9' } })).status, 429, 'H-12: nor does another header');

  // ---- H-24: arguments ----
  for (const [args, want] of [[[1, 'x'], 200], [['one', 'x'], 422], [['0x1', 'x'], 422], [['1;', 'x'], 422], [[true, 'x'], 422], [[1.5, 'x'], 422], [[2 ** 40, 'x'], 422], [[1, 'x', 2], 422], [[{}, 'x'], 422], [[1, []], 422], [[1, { a: 1 }], 422]]) same((await rpc(s, 'typed', args)).status, want, `H-24: typed(${JSON.stringify(args)})`);
  const deep = '['.repeat(20000) + ']'.repeat(20000);
  same((await ask(s, '/_lyn/rpc', { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Lyn-Rpc': '1' }, body: `{"fn":"echo","args":[${deep}]}` })).status, 400, 'H-06: JSON nested 20000 deep');
  const tricky = '{"z":1,"__proto__":{"admin":true},"1":2,"constructor":"x"}';
  const back = await ask(s, '/_lyn/rpc', { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Lyn-Rpc': '1' }, body: `{"fn":"echo","args":[${tricky}]}` });
  check(back.text.includes(tricky), 'names like __proto__ are only names', back.text);
  same((await post(s, '/_lyn/rpc', { batch: Array(101).fill({ fn: 'open_one', args: [] }) }, { 'Content-Type': 'application/json', 'X-Lyn-Rpc': '1' })).status, 400, 'H-06: a batch has at most 100 calls');
  const batch = await post(s, '/_lyn/rpc', { batch: [{ fn: 'for_admin', args: [] }, { fn: 'open_one', args: [] }] }, { 'Content-Type': 'application/json', 'X-Lyn-Rpc': '1' });
  same(batch.json?.results?.map(r => r.ok), [false, true], 'H-13: guards hold in a batch');

  // ---- H-07: requests that another site makes ----
  for (const [what, h] of CROSS) {
    same((await ask(s, '/api/save', { method: 'POST', cookie: mia, headers: { 'Content-Type': 'application/x-www-form-urlencoded', ...h }, body: 'a=1' })).status, 403, `H-07: a form of another site, ${what}`);
    same((await rpc(s, 'open_one', [], { cookie: mia, headers: h })).status, 403, `H-07: a function called by another site, ${what}`);
  }
  same((await ask(s, '/_lyn/rpc', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{"fn":"open_one","args":[]}' })).status, 403, 'H-07: without the header that a form can\'t send');
  same((await ask(s, '/_lyn/rpc', { method: 'POST', headers: { 'Content-Type': 'text/plain', 'X-Lyn-Rpc': '1' }, body: '{"fn":"open_one","args":[]}' })).status, 415, 'H-07: nor as text');
  same((await ask(s, '/_lyn/rpc?fn=open_one')).status, 405, 'H-07: nor with GET');
  same((await ask(s, '/api/save', { method: 'POST', cookie: mia, headers: { Origin: s.base, 'Sec-Fetch-Site': 'same-origin' }, body: 'a=1' })).status, 200, 'H-07: the site\'s own form works');
  same((await ask(s, '/api/save', { cookie: mia })).status, 405, 'H-07: only with its method');
  const pre = await ask(s, '/_lyn/rpc', { method: 'OPTIONS', headers: { Origin: 'https://other.example', 'Access-Control-Request-Method': 'POST' } });
  check(!pre.headers['access-control-allow-origin'], 'H-07: another site isn\'t told that it may', pre.headers);

  // ---- H-09, H-08: redirects and headers ----
  for (const to of ['//other.example', '/\\other.example', '/\t/other.example', '/\n/other.example', 'http:/other.example', 'https:other.example', 'https://other.example', '\\\\other.example', ' //other.example', 'javascript:alert(1)', '/ok\r\nSet-Cookie: a=b']) {
    const r = await ask(s, '/api/go?to=' + encodeURIComponent(to));
    check(!/other\.example|javascript/.test(r.headers.location || '') && !r.headers['set-cookie'], `H-09: no redirect to ${JSON.stringify(to)}`, `${r.status} ${r.headers.location}`);
  }
  same((await ask(s, '/api/go?to=' + encodeURIComponent('/members?x=1'))).headers.location, '/members?x=1', 'H-09: within the site it goes');
  for (const u of ['//other.example/', '/..//other.example', '//other.example/%2e%2e']) { const r = await ask(s, u); check(!/other\.example/.test(r.headers.location || '') && r.status !== 200, `H-09: ${u} opens nothing`, `${r.status} ${r.headers.location}`); }
  const said = await ask(s, '/api/header?say=' + encodeURIComponent('a\r\nX-Injected: yes\r\n\r\n<script>'));
  check(!said.headers['x-injected'] && !said.text.includes('<script>'), 'H-08: a value ends no line of the headers', said.headers);

  // ---- H-25, H-27: what a visitor sends, in the page ----
  const p = await open(s, '/?q=' + encodeURIComponent('javascript:alert(1)"><script>window.pwned=1</script>'));
  check(!p.window.pwned && !/^javascript:/i.test(p.find('#link').href) && p.text('#q').includes('<script>'), 'H-25: it is text, and no address of a script', p.html.match(/<a id.*?<\/a>/)?.[0]);
  p.close();
  const bytes = await raw(s, `GET /?q=%ff%fe%00%c0%80 HTTP/1.1\r\nHost: localhost\r\n\r\n`);
  check(/^HTTP\/1.1 (200|400)/.test(bytes.text), 'H-27: bytes that are no text are no error', bytes.text.slice(0, 100));

  // ---- H-05, H-39: headers ----
  const home = await ask(s, '/');
  const nonce = /<script[^>]* nonce="([^"]+)"/.exec(home.text)?.[1];
  check(home.headers['x-content-type-options'] === 'nosniff' && /DENY|SAMEORIGIN/.test(home.headers['x-frame-options']) && home.headers['referrer-policy'] && home.headers['cross-origin-opener-policy'], 'H-05: the security headers', home.headers);
  check(nonce && home.headers['content-security-policy']?.includes(`'nonce-${nonce}'`) && !/unsafe-inline/.test(/script-src[^;]*/.exec(home.headers['content-security-policy'])?.[0]), 'H-05: only scripts of the page itself run', home.headers['content-security-policy']);
  check(/<script[^>]* nonce="([^"]+)"/.exec((await ask(s, '/')).text)[1] !== nonce, 'H-05: with a nonce of its own for every answer');
  check(!home.headers['set-cookie'], 'who only looks gets no cookie', home.headers['set-cookie']);
  check(!/lyn-?pascal|fpc|0\.[1-9]\d*\.\d/i.test(JSON.stringify(home.headers) + (await ask(s, '/_lyn/health')).text), 'H-04: no version in the headers or in /_lyn/health');
  const mine = await ask(s, '/', { cookie: mia });
  check(mine.text.includes('Mia') && /private/.test(mine.headers['cache-control']) && /no-cache|no-store/.test(mine.headers['cache-control']), 'H-39: no cache keeps the page of an account', mine.headers['cache-control']);
  for (const u of ['/%73taff', '/staff/', '//staff', '/./staff', '/x/../staff']) check((await ask(s, u, { cookie: mia })).status >= 300, `H-39: ${u} is no way around a guard`);
  same((await ask(s, '/_lyn/%73tudio', { headers: { Host: 'other.example' } })).status, 403, 'H-39: nor around Studio\'s');

  // ---- H-11, H-53: sessions ----
  const set = (await rpc(s, 'sign_in', [3])).headers['set-cookie']?.join();
  check(/HttpOnly/i.test(set) && /SameSite=Lax/i.test(set) && /Path=\//i.test(set), 'H-11: the cookie is HttpOnly and SameSite', set);
  const works = async cookie => (await rpc(s, 'for_members', [], { cookie })).status;
  const one = await as(s, 3), other = await as(s, 3);
  check(one !== other, 'H-11: every sign-in has its own session');
  const again = await rpc(s, 'sign_in', [3], { cookie: one });
  same([again.cookie !== one, await works(again.cookie), await works(one)], [true, 200, 401], 'H-11: signing in gives a new session and ends the one before');
  await rpc(s, 'sign_out', [], { cookie: again.cookie });
  same([await works(again.cookie), await works(other)], [401, 200], 'H-11: a copy of the cookie ends with signing out, another device doesn\'t');
  for (const bad of [other.slice(0, -2) + (other.endsWith('A') ? 'BB' : 'AA'), other.replace(/=.*/, '=x'), other.replace(/=.*/, '=' + 'a'.repeat(5000)), other.replace(/=(.*)\..*/, '=$1')]) same(await works(bad), 401, 'H-11: a changed cookie is none');
  const third = await as(s, 3);
  const kept = await rpc(s, 'new_password', [false], { cookie: third });
  same([await works(other), await works(kept.cookie || third)], [401, 200], 'H-53: a new password ends the other sessions of the account');
  const sam2 = await as(s, 2);
  await sql("UPDATE users SET role = 'member' WHERE id = 2");
  same((await rpc(s, 'for_staff', [], { cookie: sam2 })).status, 403, 'H-53: a role that is taken away is gone at once');
  await sql('DELETE FROM users WHERE id = 2');
  same(await works(sam2), 401, 'H-53: a deleted account is signed out');
  await sql("INSERT INTO users (id, name, email, role) VALUES (2, 'Sam', 'sam@example.com', 'staff')");
  const late = await as(s, 4);
  await sql('UPDATE _lyn_sessions SET updated_at = updated_at - 6 * 86400');
  same(await works(late), 200, 'H-11: six days without a visit are fine');
  await sql('UPDATE _lyn_sessions SET updated_at = updated_at - 8 * 86400');
  same(await works(late), 401, 'H-11: after a week without one a session is over');
  const long = await as(s, 4);
  await sql(`UPDATE _lyn_sessions SET data = json_set(data, '$._since', json_extract(data, '$._since') - 31 * 86400)`);
  same(await works(long), 401, 'H-11: after 30 days every session is over');
  csrfCookie = await as(s, 4);
  check(!(await sql('SELECT * FROM _lyn_sessions')).out.includes(decodeURIComponent(csrfCookie.split('=')[1]).split('.')[0]), 'H-11: the database doesn\'t hold the cookie itself');

  // ---- H-10: files ----
  same((await ask(s, '/ok.txt')).text, 'OK', 'H-10: a public file');
  for (const u of ['/.env', '/../.env', '/%2e%2e/.env', '/..%2f.env', '/sub/../../.env', '/sub/%2e%2e/%2e%2e/.env', '/..\\.env', '/..%5c.env', '/.hidden', '/%2ehidden', '/link.txt', '/ok.txt%00.html', '/lyn.json', '/database/app.sqlite', '/app/boot.pas', '/ui/Actions.lynpa',
    '/_lyn/assets/../../lyn.json', '/_lyn/assets/%2e%2e%2f%2e%2e%2flyn.json', '/_lyn/assets/studio.html', '/_lyn/assets/', '/%252e%252e/.env', '/.lyn-cache/app-key', '/sub', '/sub/']) {
    const r = await ask(s, u);
    check(r.status >= 400 && !/SECRET_IN_ENV|HIDDEN|SQLite|bootstrap/.test(r.text), `H-10: ${u}`, `${r.status} ${r.text.slice(0, 100)}`);
  }
  const text = await ask(s, '/ok.txt');
  check(/^text\/plain/.test(text.headers['content-type']) && text.headers['x-content-type-options'] === 'nosniff', 'H-10: with its type', text.headers);

  // ---- H-29: uploads ----
  const form = (name, content, type = 'image/png') => `--b\r\nContent-Disposition: form-data; name="field"\r\n\r\nv\r\n--b\r\nContent-Disposition: form-data; name="f"; filename="${name}"\r\nContent-Type: ${type}\r\n\r\n${content}\r\n--b--\r\n`;
  const up = (body, type = 'multipart/form-data; boundary=b') => ask(s, '/api/upload', { method: 'POST', headers: { 'Content-Type': type }, body });
  const evil = await up(form('../../evil.php', '<?php echo 1; ?><script>1</script>'));
  check(evil.status === 200 && evil.json.field === 'v' && /^[0-9a-f]+(\.html)?\.txt$/.test(evil.json.name) && !/image/.test(evil.json.mime), 'H-29: the name and type of an upload are what it is', evil.text);
  for (const [what, body, type] of [['a boundary that is missing', form('a', 'b'), 'multipart/form-data'], ['an end that is missing', '--b\r\nContent-Disposition: form-data; name="f"; filename="a"\r\n\r\nxyz'], ['nothing', ''], ['no name', '--b\r\n\r\nx\r\n--b--'], ['a very long boundary', form('a', 'b'), `multipart/form-data; boundary=${'b'.repeat(5000)}`],
    ['20000 parts', '--b\r\nContent-Disposition: form-data; name="a"\r\n\r\n1\r\n'.repeat(20000) + '--b--']]) {
    const t = Date.now(), r = await up(body, type);
    check([200, 400, 413, 422].includes(r.status) && Date.now() - t < 3000, `H-36: a form with ${what}`, `${r.status} ${Date.now() - t} ms`);
  }

  // ---- H-17, H-19: live channels ----
  await rpc(s, 'publish');
  const grant = /"news":"([^"]+)"|name="lyn-live-grants?"[^>]*content="([^"]+)"/.exec(home.text.replace(/&quot;/g, '"'));
  const live = q => ask(s, '/_lyn/live?' + q);
  for (const q of ['', 'channels=news', 'channels=*', 'channels=staff&grants=x', 'channels=news,staff&grants=,']) same((await live(q)).status, 403, `H-19: no channel without the page's signature: ${q || 'nothing'}`);
  const grants = [...home.text.matchAll(/[\w-]+(?:\.[\w-]+){1,4}/g)].map(m => m[0]).filter(x => x.length > 40);
  let heard = null;
  for (const g of grants) { const r = await live(`channels=${g}&since=0`); if (r.status === 200) heard = [g, r.text]; }
  check(heard?.[1].includes('NEWS'), 'H-19: with it, it is heard', grants);
  if (heard) {
    same((await live(`channels=staff.${heard[0].split('.').slice(1).join('.')}`)).status, 403, 'H-19: the signature of one channel opens no other');
    check(!(await live(`channels=${heard[0]},staff&since=0`)).text.includes('STAFF'), 'H-19: nor together with it');
    same(await works(csrfCookie.replace(/=.*/, '=' + heard[0])), 401, 'H-17: nor is it a session');
  }

  // ---- H-02: errors while developing ----
  check((await ask(s, '/broken')).text.includes('secret detail'), 'while developing the page says what went wrong');
  check(!(await ask(s, '/broken', { headers: { 'X-Forwarded-For': '203.0.113.9' } })).text.includes('secret detail'), 'H-02: but to the developer only');
  same([(await rpc(s, 'refuses')).status, (await rpc(s, 'refuses')).json.error], [409, 'No more tickets'], 'what a function says is what the browser hears');

  // ---- H-01, H-37: the tools, for the developer at this computer ----
  for (const u of ['/_lyn/studio', '/_lyn/studio/api/overview', '/_lyn/studio/api/db/tables']) {
    same((await ask(s, u)).status, 200, `H-01: ${u} here`);
    for (const [what, h] of [['a name of its own', { Host: 'other.example' }], ['a name that begins right', { Host: '127.0.0.1.other.example' }], ['a tunnel', { 'X-Forwarded-For': '203.0.113.9' }], ['another way to write it', { X_Forwarded_For: '203.0.113.9' }], ['a tunnel\'s header', { 'CF-Connecting-IP': '203.0.113.9' }], CROSS[0], CROSS[2]])
      same((await ask(s, u, { headers: h })).status, 403, `H-01: ${u}, ${what}`);
  }
  same((await post(s, '/_lyn/studio/api/db/query', { sql: 'SELECT 1' }, { 'Content-Type': 'application/json' })).status, 403, 'H-07: Studio needs its header');
  const studio = (act, body, cookie) => post(s, `/_lyn/studio/api/${act}`, body, STUDIO, cookie);
  check((await studio('db/query', { sql: 'SELECT name FROM users' })).text.includes('Ann'), 'H-46: Studio reads the database');
  await sql("INSERT INTO notes (body) VALUES ('one')");
  for (const q of ['DELETE FROM notes', 'SELECT 1; DELETE FROM notes', 'WITH a AS (SELECT 1) DELETE FROM notes', "ATTACH 'x' AS y", 'PRAGMA user_version = 5', "VACUUM INTO 'x.db'", 'EXPLAIN DELETE FROM notes; DELETE FROM notes', 'SELECT * FROM _LYN_SESSIONS'])
    check((await studio('db/query', { sql: q })).status >= 400, `H-46: not run: ${q}`);
  same((await sql('SELECT COUNT(*) FROM notes')).out.trim(), '1', 'H-46: and nothing is gone');
  const view1 = (await ask(s, '/_lyn/studio/api/overview')).text;
  check(!view1.includes('sk_live_0123456789abcdef') && !view1.includes(fs.readFileSync(path.join(dir, '.lyn-cache/app-key'), 'utf8').trim()), 'Studio\'s list of settings hides secrets', view1.slice(0, 300));
  const rows = (await ask(s, '/_lyn/studio/api/db/rows?table=users&page=1')).text;
  check(rows.includes('Ann') && !/TOKEN-|pbkdf2|\$[0-9a-f]{20}/.test(rows), 'H-45: nor does it show passwords and tokens', rows.slice(0, 400));
  for (const t of ['_lyn_sessions', 'users"; DROP TABLE users; --', "users' OR 1=1"]) check((await ask(s, `/_lyn/studio/api/db/rows?table=${encodeURIComponent(t)}`)).status >= 400, `H-22: no table ${t}`);
  const ann2 = await as(s, 1);
  const then = await studio('impersonation/start', { id: '3' }, ann2);
  same([then.json?.currentUser?.name, (await rpc(s, 'for_admin', [], { cookie: then.cookie || ann2 })).status], ['Mia', 403], 'Studio shows the app as another account sees it');
  const home2 = await studio('impersonation/stop', {}, then.cookie || ann2);
  same([home2.json?.currentUser?.name], ['Ann'], 'and goes back');
  const act = await studio('impersonation/start', { id: '3' }, await as(s, 1));
  const inn = await rpc(s, 'sign_in', [4], { cookie: act.cookie });
  same((await studio('impersonation/stop', {}, inn.cookie)).json?.currentUser?.name ?? null, 'Rob', 'H-53: a sign-in in between ends it: nobody comes back as Ann');

  // ---- H-45: Lyn Admin ----
  const call = (url, body, cookie = '', headers = ADMIN) => post(s, '/_lyn/admin/api/' + url, body, headers, cookie);
  for (const [who, cookie, want] of [['a guest', '', 401], ['a member', await as(s, 3), 401], ['staff', await as(s, 2), 401]]) check([want, 403].includes((await ask(s, '/_lyn/admin/api/schema', { headers: ADMIN, cookie })).status), `H-45: the console isn't for ${who}`);
  const boss = await call('login', { email: 'ann@example.com', password: 'right-password' });
  same(boss.status, 200, 'H-45: an admin signs in');
  check(!/pbkdf2|TOKEN-/.test(boss.text), 'H-45: the answer has no password', boss.text);
  same((await call('invoke', { id: 'rpc:admin_only', args: {} }, boss.cookie)).json?.result, 'ran admin_only', 'H-45: and runs what is there for it');
  for (const f of ['rpc:open_one', 'rpc:helper_without_guard', 'open_one']) same((await call('invoke', { id: f, args: {} }, boss.cookie)).status, 404, `H-45: and nothing else: ${f}`);
  same((await call('invoke', { id: 'rpc:admin_only', args: {} }, boss.cookie, { 'Content-Type': 'application/json' })).status, 403, 'H-07: the console needs its header');
  same((await call('invoke', { id: 'rpc:admin_only', args: {} }, boss.cookie, { ...ADMIN, Origin: 'https://other.example' })).status, 403, 'H-07: and its own origin');
  const role = await call('rbac/roles', { name: 'Reader', permissions: ['reports.see'] }, boss.cookie);
  const group = (await call('rbac/groups', { name: 'Night', roleIds: [role.json?.role?.id], memberIds: ['4'] }, boss.cookie)).json?.group;
  const rob2 = await as(s, 4);
  same((await rpc(s, 'for_permission', [], { cookie: rob2 })).status, 200, 'H-45: a group gives its permissions');
  await ask(s, '/_lyn/admin/api/rbac/groups', { method: 'DELETE', headers: ADMIN, cookie: boss.cookie, body: JSON.stringify({ id: group?.id }) });
  same((await rpc(s, 'for_permission', [], { cookie: rob2 })).status, 403, 'H-45: and takes them with it');
  for (const u of ['rbac/roles', 'rbac/groups', 'rbac/permissions']) same((await call(u, { name: 'x', key: 'x' }, rob2)).status, 403, `H-45: ${u} isn't for a member`);
  const seen = await ask(s, '/_lyn/admin/api/rbac/inspect?userId=3', { headers: ADMIN, cookie: boss.cookie });
  check(seen.status === 200 && !/TOKEN-|pbkdf2/.test(seen.text), 'H-45: looking at an account shows no token', seen.text.slice(0, 300));
  const tries = [];
  for (let i = 0; i < 12; i++) tries.push((await call('login', { email: 'ann@example.com', password: 'guess' + i })).status);
  check(tries[0] === 401 && tries.at(-1) === 429, 'H-45: guessing is slowed down', tries);

  // ---- Requests that two readers could read in two ways ----
  const G = 'GET / HTTP/1.1\r\nHost: localhost\r\n';
  for (const [what, bytes, want] of [
    ['two lengths', `POST /api/save HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\nContent-Length: 0\r\n\r\nabcd`, 400],
    ['a length and chunks', `POST /api/save HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n`, '400|501'],
    ['chunks', `POST /api/save HTTP/1.1\r\nHost: localhost\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n`, 501],
    ['a length with a sign', `POST /api/save HTTP/1.1\r\nHost: localhost\r\nContent-Length: +4\r\n\r\nabcd`, 400],
    ['a length below zero', `POST /api/save HTTP/1.1\r\nHost: localhost\r\nContent-Length: -4\r\n\r\nabcd`, 400],
    ['a length that is a list', `POST /api/save HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4, 4\r\n\r\nabcd`, 400],
    ['a space before the colon', `${G}X-A : b\r\n\r\n`, 400], ['a line that goes on', `${G}X-A: b\r\n c\r\n\r\n`, 400], ['a line without a colon', `${G}nonsense\r\n\r\n`, 400],
    ['a line end that is only LF', 'GET / HTTP/1.1\nHost: localhost\r\n\r\n', 400], ['a zero byte', `${G}X-A: b\0c\r\n\r\n`, 400], ['two hosts', `${G}Host: other.example\r\n\r\n`, 400], ['no host', 'GET / HTTP/1.1\r\n\r\n', 400],
    ['an address of another server', 'GET http://other.example/ HTTP/1.1\r\nHost: localhost\r\n\r\n', 400], ['no address', 'GET  HTTP/1.1\r\nHost: localhost\r\n\r\n', 400], ['another protocol', 'GET / HTTP/3.0\r\nHost: localhost\r\n\r\n', 505],
    ['a very long address', `GET /${'a'.repeat(20000)} HTTP/1.1\r\nHost: localhost\r\n\r\n`, 414], ['very long headers', `${G}X-A: ${'a'.repeat(60000)}\r\n\r\n`, 431], ['300 headers', `${G}${'X-A: b\r\n'.repeat(300)}\r\n`, 431],
    ['a body that is too large', `POST /api/save HTTP/1.1\r\nHost: localhost\r\nContent-Length: 99999999999\r\n\r\n`, 413], ['a length beyond every number', `POST /api/save HTTP/1.1\r\nHost: localhost\r\nContent-Length: 99999999999999999999999\r\n\r\n`, 400],
  ]) {
    const r = await raw(s, bytes);
    check(new RegExp(`^HTTP/1\\.1 (${want}) `).test(r.text) && !/HTTP\/1\.1 \d.*HTTP\/1\.1 \d/s.test(r.text), `H-06: ${what} (${want})`, r.text.slice(0, 120));
  }
  for (const junk of ['\x16\x03\x01\x02\x00\x01\x00', '\0\0\0\0', '\r\n\r\n\r\n', 'A'.repeat(100000), '{"json":true}\r\n\r\n']) await raw(s, junk, 300);
  same((await ask(s, '/')).status, 200, 'after all this the server is still there');
  same(s.ended, null, 'as the same process');
}
await s.stop();
let operator;

// ---- In production ----
s = await serve(dir, { env: { ...PROD, LYN_ADMIN_PASSWORD: 'the-operator-password' } });
{
  for (const u of ['/_lyn/studio', '/_lyn/studio/api/overview', '/_lyn/hmr']) same((await ask(s, u)).status, 404, `H-01: ${u} isn't there in production`);
  const broken = await ask(s, '/broken');
  same([broken.status, broken.text.includes('secret detail')], [500, false], 'H-02: production doesn\'t say why');
  const f = await rpc(s, 'fails');
  same([f.status, f.text.includes('secret detail')], [500, false], 'H-02: nor does a function');
  check(await s.logged('secret detail'), 'H-02: the log does', s.log.slice(-300));
  same((await post(s, '/_lyn/admin/api/dev-login', { id: '1' }, ADMIN)).status, 403, 'H-01: no sign-in without a password');
  check(!/Ann|ann@/.test((await ask(s, '/_lyn/admin/login')).text), 'H-01: nor does the page name an account');
  const own = await post(s, '/_lyn/admin/api/login', { email: 'admin', password: 'the-operator-password' }, ADMIN);
  same([own.status, (await ask(s, '/_lyn/admin/api/schema', { headers: ADMIN, cookie: own.cookie })).status], [200, 200], 'LYN_ADMIN_PASSWORD opens the console');
  same((await rpc(s, 'for_members', [], { cookie: own.cookie })).status, 401, 'and is no account of the app');
  check((await ask(s, '/')).headers['x-frame-options'], 'H-05: the headers are there too');
  const log = await ask(s, '/x%0a2026-01-01%20forged%1b[31m');
  check(log.status >= 400 && !/^2026-01-01 forged/m.test(s.log) && !s.log.includes('\x1b'), 'H-40: a visitor writes no lines into the log');
  operator = own.cookie;
}
await s.stop();
s = await serve(dir, { env: { ...PROD, LYN_ADMIN_PASSWORD: 'another-password-now' } });
same((await ask(s, '/_lyn/admin/api/schema', { headers: ADMIN, cookie: operator })).status, 401, 'H-53: a new LYN_ADMIN_PASSWORD ends the sessions made with the old one');
await s.stop();

// ---- Behind a proxy that the app names ----
s = await serve(dir, { env: { ...PROD, TRUSTED_PROXIES: '127.0.0.1' } });
{
  const from = async h => (await rpc(s, 'address', [], { headers: h })).json?.result;
  same(await from({ 'X-Forwarded-For': '198.51.100.7, 203.0.113.9' }), '203.0.113.9', 'H-12: the address that the proxy saw, not the one the visitor wrote');
  same(await from({}), '127.0.0.1', 'H-12: without the header the connection\'s');
  const r = await rpc(s, 'sign_in', [3], { headers: { 'X-Forwarded-For': '203.0.113.9', 'X-Forwarded-Proto': 'https' } });
  check(/; ?Secure/i.test(r.headers['set-cookie']?.join()), 'H-11: over HTTPS the cookie is Secure', r.headers['set-cookie']);
  check((await ask(s, '/', { headers: { 'X-Forwarded-For': '203.0.113.9', 'X-Forwarded-Proto': 'https' } })).headers['strict-transport-security'], 'H-05: and the browser stays with it');
  same((await rpc(s, 'open_one', [], { headers: { Host: 'shop.example', Origin: 'https://shop.example', 'X-Forwarded-For': '203.0.113.9', 'X-Forwarded-Proto': 'https' } })).status, 200, 'H-07: the site\'s own address behind the proxy is no other site');
}
await s.stop();

// ---- H-47: a limit holds when all come at once ----
s = await serve(dir);
const rush = await Promise.all(Array.from({ length: 30 }, () => ask(s, '/busy')));
same(rush.filter(r => r.status === 200).length, 3, 'H-47: thirty at once: three get in');
const mode = f => (fs.statSync(path.join(dir, f)).mode & 0o777).toString(8);
const kept = fs.readdirSync(path.join(dir, 'database')).filter(f => /sqlite/.test(f));
same([kept.length > 0, ...new Set(kept.map(f => mode(`database/${f}`)))], [true, '600'], 'H-30: only its owner reads the database');
await s.stop();

// ---- The repository ----
const repo = f => fs.readFileSync(path.join(ROOT, f), 'utf8');
const sources = fs.readdirSync(path.join(ROOT, 'src'), { recursive: true }).filter(f => /\.(pas|lpr)$/.test(f)).map(f => [f, repo(`src/${f}`)]);
same(sources.filter(([, c]) => /\bRandom(ize)?\b/.test(c)).map(([f]) => f), ['Runtime/lyn_types.pas'], 'H-16: chance that nobody can guess comes from the system (Random only spreads the keys of maps)');
same(sources.flatMap(([f, c]) => c.split('\n').filter(l => /(Sig|Hmac|Mac|Mark|State|Token)\w* *(=|<>) *(LynHmac|LynSha256|Lyn\w*Hmac)/i.test(l) && !/:=/.test(l)).map(l => `${f}: ${l.trim()}`)), [], 'H-16: signatures are compared in constant time');
same(sources.filter(([, c]) => /GetTemp(Dir|File)|'\/tmp/.test(c)).map(([f]) => f), [], 'H-50: nothing is kept in a folder that others can write to');
check(/privately/i.test(repo('SECURITY.md')), 'H-32: how to report a problem');
check(/github-actions/.test(repo('.github/dependabot.yml')) && /npm/.test(repo('.github/dependabot.yml')), 'H-33: updates are proposed');
for (const f of fs.readdirSync(path.join(ROOT, '.github/workflows'))) {
  const text = repo(`.github/workflows/${f}`);
  same([...text.matchAll(/uses: *(\S+)/g)].map(m => m[1]).filter(u => !/@[0-9a-f]{40}$/.test(u)), [], `H-52: ${f} uses actions by their commit`);
  same((text.match(/actions\/checkout@/g) || []).length, (text.match(/persist-credentials: false/g) || []).length, `H-52: ${f} keeps no token`);
  check(!/npm (ci|install)(?!.*--ignore-scripts)/.test(text) && /^permissions:\n  contents: read$/m.test(text), `H-52: ${f} runs no scripts of packages, and may only read`);
}

// ---- From the network, while developing ----
if (LAN) {
  s = await serve(dir, { args: ['--host', '0.0.0.0'] });
  same((await ask(s, '/', { from: LAN })).status, 200, 'the app answers the network');
  for (const u of ['/_lyn/studio', '/_lyn/studio/api/overview']) same((await ask(s, u, { from: LAN })).status, 403, `H-01: ${u} doesn't`);
  same((await ask(s, '/_lyn/admin/api/dev-login', { from: LAN, method: 'POST', headers: ADMIN, body: '{"id":"1"}' })).status, 403, 'H-01: nor does signing in without a password');
  await s.stop();
} else console.log('  this computer has no address in a network: requests from there are LEFT OUT');

// ---- A server function named in a handler without brackets is called by the click, not while the page is made ----
{
  const by = await serve(app('by-name', { 'ui/pages/Index.lynpa': `var
  Asked: Integer = 0;

// @Rpc
// @Auth('admin')
function secret_of_admins: AnsiString;
begin
  Result := 'SECRET-OF-ADMINS';
end;

// @Rpc
// @Public
function how_often: Integer;
begin
  Inc(Asked);
  Result := Asked;
end;

// @Rpc
// @Public
procedure once_more;
begin
  Inc(Asked, 100);
end;

${view('Index', 'told, n, how_many: TLynVal;', `  told := state('');
  n := state(0);
  how_many := LynInt(7);
  Result := (<main><p>{told}|{n}</p>
    <button id="a" onClick={procedure begin told := secret_of_admins; end}>a</button>
    <button id="b" onClick={procedure begin told := 'it is ' + secret_of_admins; end}>b</button>
    <button id="c" onClick={procedure begin if how_often > 0 then n := how_often; end}>c</button>
    <button id="d" onClick={procedure begin once_more; n := how_often; end}>d</button>
    <button id="e" onClick={procedure begin n := how_many; end}>e</button></main>);`, "// @Page('/')")}` }));
  check(!(await ask(by, '/')).text.includes('SECRET'), 'what a guarded function gives isn\'t in the page');
  const p = await open(by, '/');
  const n = async (id) => { await p.click(id); return p.text('p'); };
  same(await n('#c'), '|2', 'the click calls it, each time it is named');
  same(await n('#d'), '|103', 'a procedure too');
  same(await n('#e'), '|7', 'a variable of the page is still a value of the page');
  await p.click('#a');
  await p.click('#b');
  same(await p.text('p'), '|7', 'and a stranger is told nothing by the guarded one');
  await by.stop();
}

done('security');
