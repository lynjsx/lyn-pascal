// Lyn Studio: the shared page and every action of its API: the shape of each answer (tests/studio-api.shapes), and who may ask.
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { ROOT, app, ask, check, done, open, rpc, run, same, serve, sleep, view } from './lib.mjs';
import { SHAPES, problems } from './shapes.mjs';

// The files every Lyn port serves: copied from lyn-php, never edited here
const SHARED = {
  'studio.html': '1af507295f019ce5d2013dccbcea52c4df0565350ab44c1b7bfd67b395355c7c',
  'studio-graph.js': '7fa92d536a4584e9d39c6a51505d993c2cf44e47338fc7f1133c532c4e035125',
  'admin.html': 'f9b534977f4673dbffa9e72bfd425f4fba7b3fb0e84acf7d586c30bf368269ec',
  'admin-login.html': '5220f7b6c6574481085bf999c6433bf12d7172de22af5c00d9eecd8f4c4ddc14',
  'admin-forbidden.html': '0bed1b8ecdfe8ff33415ce8d042afc007ca486075eadeed1a5bd02b8ab32e16a',
};
const hash = f => createHash('sha256').update(fs.readFileSync(path.join(ROOT, f))).digest('hex');
for (const [file, want] of Object.entries(SHARED)) {
  same(hash(`runtime/ui/${file}`), want, `runtime/ui/${file} is the shared file, byte for byte`);
  same(hash(`runtime/dist/${file}`), want, `and so is what the server sends: ${file}`);
}

const BOOT = `unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses SysUtils, lyn_types, lyn_db, lyn_auth, lyn_batteries;
function Letter(JobId: Int64; const Payload: TLynVal): TLynVal;
begin
  LynQueueUpdateProgress(JobId, 40, 'Writing');
  Result := LynStr('sent to ' + Payload.GetStr('to'));
end;
function Broken(JobId: Int64; const Payload: TLynVal): TLynVal;
begin
  raise Exception.Create('No ink in the printer');
  Result := LynNull;
end;
procedure BootstrapInit;
begin
  DbExec('CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, role TEXT, password_hash TEXT)');
  DbExec('CREATE TABLE IF NOT EXISTS teas (sku TEXT PRIMARY KEY, name TEXT, price REAL, stock INTEGER)');
  if DbTable('users').Count = 0 then
  begin
    DbExec('INSERT INTO users VALUES (1,''Ada'',''ada@example.com'',''admin'',''hash-of-ada''), (2,''Ben'',''ben@example.com'',''member'',''hash-of-ben'')');
    DbExec('INSERT INTO teas VALUES (''assam'',''Assam'',3.9,10), (''sencha'',''Sencha'',4.5,8)');
  end;
  LynPermGrantRole('staff', 'teas.view');
  LynQueueRegister('letter', @Letter);
  LynQueueRegister('broken', @Broken);
end;
end.
`;
const files = {
  '.env': 'APP_KEY=0123456789abcdef0123456789abcdef\nPAYMENT_SECRET=sk_live_abcdefghijklmnop\nSHORT_TOKEN=abc\nAPP_COLOUR=blue\nDB_URL=postgres://ann:geheim@db/x\n',
  'app/boot.pas': BOOT,
  'ui/pages/Layout.lynpa': view('Layout', '', "  Result := (<main>{props['children']}</main>);", '// @Layout'),
  'ui/pages/Index.lynpa': `// @Rpc
// @Public
// @RateLimit(100, 60)
function order_tickets(quantity: Integer; const note: AnsiString): TLynVal;
begin
  Result := LynStr('Ordered: ' + IntToStr(quantity));
end;

// @Component
${view('Price', '', "  Result := (<b>{props['amount']}</b>);")}
${view('Index', 'n, answer, basket: TLynVal;', `  n := state(1);
  answer := state('');
  basket := context('basket', LynArr);
  Result := (<section><Price amount={3} /><button onClick={procedure begin answer := order_tickets(n, 'x'); end}>{answer} {length(basket)}</button></section>);`, "// @Page('/')")}`,
  'ui/pages/Staff.lynpa': view('Staff', '', '  Result := (<p>staff</p>);', "// @Page('/staff')\n// @Auth('admin')"),
  'ui/Api.lynpa': `uses lyn_batteries;

// @Route('GET', '/api/teas/:sku')
// @Permission('teas.view')
function api_tea(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResJson(DbOne('SELECT * FROM teas WHERE sku = ?', [Req.Params['sku']]));
end;

// @Route('POST', '/api/keep')
function api_keep(const Req: TLynRequest): TLynResponse;
begin
  LynCachePut('report', LynStr('a slow result'), 600);
  LynCachePut('forever', LynInt(1), 0);
  LynQueueDispatch('letter', Req.BodyJson);
  LynQueueDispatch('broken', LynObj);
  LynLivePublish('orders', LynObj(['id', 7]));
  LynMailSend('ben@example.com', 'Your tea', 'It is on its way: open-sesame');
  Result := LynResJson(LynObj);
end;

// @Route('POST', '/api/fail')
function api_fail(const Req: TLynRequest): TLynResponse;
var
  I: Integer;
begin
  if Req.Query.GetStr('many') = 'yes' then for I := 1 to 60 do DbQuery('SELECT 1');
  DbQuery('SELECT name FROM users WHERE password_hash = ?', [LynStr('hush-hush')]);
  raise Exception.Create('It broke');
  Result := LynResText('');
end;

// @Schedule('*/5 * * * *')
procedure clean_up;
begin
  DbExec('UPDATE teas SET stock = stock + 1');
end;

// @Schedule('every now and then')
procedure never_by_itself;
begin
  raise Exception.Create('no broom');
end;

// @Schedule('0 3 * * *')
procedure ends_it;
begin
  Halt(3);
end;
`,
  'database/migrations/001_origin.sql': "-- up\nALTER TABLE teas ADD COLUMN origin TEXT DEFAULT '';\n-- down\nALTER TABLE teas DROP COLUMN origin;\n",
};
const dir = app('studio', files, { services: { billing: 'https://billing.example.com' } });
const s = await serve(dir, { env: { LYN_STUDIO_HOSTS: 'studio.test, other.test' } });
const API = '/_lyn/studio/api/', X = { 'X-Lyn-Studio': '1', 'Content-Type': 'application/json' };
const fits = (action, r, what = action) => { if (r.status === 200) same(problems(r.json, SHAPES[action.split('?')[0]] || [{ word: 'nothing' }]).slice(0, 6), [], `the shape of ${what}`); return r; };
const get = async (action, headers = {}, cookie = '') => fits(action, await ask(s, API + action, { headers: { ...X, ...headers }, cookie }));
const post = async (action, body = {}, headers = {}, cookie = '') => fits(action, await ask(s, API + action, { method: 'POST', headers: { ...X, ...headers }, cookie, body: JSON.stringify(body) }));

// ---- The page ----
const ui = name => fs.readFileSync(path.join(ROOT, 'runtime/ui', name), 'utf8');
const page = await ask(s, '/_lyn/studio');
same(page.text === ui('studio.html').replace('__STUDIO_GRAPH_JS__', () => ui('studio-graph.js')), true, 'the page is the shared file with the graph script in its place');
same(['content-type', 'cache-control', 'x-content-type-options', 'x-frame-options', 'referrer-policy'].map(h => page.headers[h]), ['text/html; charset=utf-8', 'no-store', 'nosniff', 'DENY', 'no-referrer'], 'the headers of the page');
same((await ask(s, '/_lyn/studio/')).status, 200, 'the page with a / behind it');
same((await ask(s, '/_lyn/studio/nothing')).status, 404, 'no other pages');
const none = await ask(s, API + 'nothing');
same([none.status, none.json], [404, { error: 'Unknown studio endpoint' }], 'no other actions');

// ---- Who may ask ----
for (const host of ['localhost', 'LOCALHOST:8080', 'app.localhost', '127.0.0.1:1', '[::1]:80', 'studio.test:99', 'other.test']) same((await ask(s, '/_lyn/studio', { headers: { Host: host } })).status, 200, `Host: ${host}`);
for (const host of ['evil.test', 'localhost.evil.test', 'studio.test.evil.test', '127.0.0.1.evil.test']) {
  const r = await ask(s, API + 'overview', { headers: { Host: host } });
  same([r.status, typeof r.json?.error], [403, 'string'], `Host: ${host} is refused`);
}
for (const [what, headers] of Object.entries({
  'another site': { 'Sec-Fetch-Site': 'cross-site' }, 'the Origin of another site': { Origin: 'https://evil.test' }, 'the Origin of another port': { Host: 'localhost:1', Origin: 'http://localhost:2' },
  'a proxy': { 'X-Forwarded-For': '9.9.9.9' }, 'a proxy with Forwarded': { Forwarded: 'for=9.9.9.9' } })) {
  same((await ask(s, API + 'overview', { headers })).status, 403, `${what} may not read`);
  same((await ask(s, '/_lyn/studio', { headers })).status, 403, `${what} doesn't get the page`);
}
same((await get('overview', { Host: 'localhost:81', Origin: 'http://localhost:81' })).status, 200, 'the same Origin may');
const MUTATIONS = ['impersonation/start', 'impersonation/stop', 'env/reveal', 'db/query', 'migrations/run', 'migrations/rollback', 'queue/work', 'queue/retry', 'queue/forget', 'cache/forget', 'cache/flush', 'profiler/clear',
  'ui/remote/install', 'ui/add', 'ui/crud', 'ui/export', 'ui/install', 'live/send', 'schedules/run', 'mail/clear'];
for (const a of MUTATIONS) {
  const g = await ask(s, API + a, { headers: X });
  same([g.status, g.headers.allow], [405, 'POST'], `${a} takes only a POST`);
  same((await ask(s, API + a, { method: 'POST', body: '{}', headers: { 'Content-Type': 'application/json' } })).status, 403, `${a} without X-Lyn-Studio`);
  same((await ask(s, API + a, { method: 'POST', body: '{}', headers: { ...X, 'Sec-Fetch-Site': 'same-site' } })).status, 403, `${a} from the same site, another origin`);
  same((await ask(s, API + a, { method: 'POST', body: '{}', headers: { ...X, Origin: 'http://localhost:1' } })).status, 403, `${a} with another Origin`);
}
for (const a of ['overview', 'routes', 'graph', 'services', 'middlewares', 'impersonation', 'db/tables', 'migrations', 'queue', 'cache', 'profiler', 'ui/catalog', 'diagnostics', 'schedules']) same((await ask(s, API + a)).status, 200, `${a} can be read`);
for (const a of ['live', 'mail', 'mail/message', 'ui/remote', 'ui/remote/preview']) same((await ask(s, API + a)).status, 403, `${a} without X-Lyn-Studio`);
for (const [what, h] of [['no Sec-Fetch-Site', {}], ['same-site', { 'Sec-Fetch-Site': 'same-site' }], ['none', { 'Sec-Fetch-Site': 'none' }], ['another Origin', { 'Sec-Fetch-Site': 'same-origin', Origin: 'http://localhost:1' }]])
  same((await ask(s, API + 'ui/remote/demo?file=a.lynpa&demo=b.lynpa', { headers: h })).status, 403, `the demo frame with ${what}`);

// ---- Overview ----
const o = (await get('overview')).json;
same([o.framework.id, o.framework.lang, o.framework.fileExt, o.framework.runtime, o.root, o.navigation, o.dbDriver, o.dbConnected], ['lyn-pascal', 'pascal', '.lynpa', 'Free Pascal', fs.realpathSync(dir), 'spa', 'sqlite', true], 'the framework and the app');
check(/^\d+\.\d+\.\d+$/.test(o.framework.version) && /^\d+\.\d+/.test(o.framework.runtimeVersion), 'the versions', o.framework);
same([o.pagesCount, o.endpointsCount, o.serverFunctionsCount, o.componentsCount, o.interactiveComponentsCount, o.staticComponentsCount, o.filesCount], [2, 3, 1, 4, 1, 3, 4], 'what the app has');
check(!/php|\$app|composer|::/i.test(JSON.stringify([o.text, o.framework])), 'no text of another language', o.text);
const wanted = [...new Set([...ui('studio.html').matchAll(/\bT\('(\w+)'/g)].map(m => m[1]))];
check(wanted.length > 5 && wanted.every(k => o.text[k] || /^(workflows|traces)/.test(k)), 'every text the page asks for', wanted.filter(k => !o.text[k]));
check(o.lastCompile && o.lastCompile.totalFiles === 4 && o.lastCompile.durationMs >= 0, 'how long the last compile took', o.lastCompile);
const env = Object.fromEntries(o.env.map(e => [e.key, e]));
same([env.PAYMENT_SECRET, env.SHORT_TOKEN, env.APP_COLOUR], [{ key: 'PAYMENT_SECRET', value: 'sk_l••••••••mnop', masked: true }, { key: 'SHORT_TOKEN', value: '••••••••', masked: true }, { key: 'APP_COLOUR', value: 'blue', masked: false }], 'secrets are hidden in the middle');
check(!JSON.stringify(o.env).includes('geheim'), 'a password inside an address too', env.DB_URL);
same((await post('env/reveal', { key: 'PAYMENT_SECRET' })).json, { key: 'PAYMENT_SECRET', value: 'sk_live_abcdefghijklmnop' }, 'and shown on demand');
same([(await post('env/reveal', { key: 'PATH' })).status, (await post('env/reveal', {})).status], [404, 404], 'but only what .env sets');

// ---- Routes, graph, services, middlewares ----
const routes = (await get('routes')).json;
same(routes.pages.map(p => [p.path, p.component, p.layouts, p.attributes]), [['/', 'Index', ['Layout'], ["@Page('/')"]], ['/staff', 'Staff', ['Layout'], ["@Page('/staff')", "@Auth('admin')"]]], 'the pages');
same(routes.serverFunctions, [{ function: 'order_tickets', path: 'ui/pages/Index.lynpa', line: 4, callers: ['Index'], signature: 'function order_tickets(quantity: Integer; const note: AnsiString): TLynVal', 
  params: [{ name: 'quantity', type: 'Integer', optional: false }, { name: 'note', type: 'AnsiString', optional: false }], attributes: ['@Rpc', '@Public', '@RateLimit(100, 60)'] }], 'the function browser code calls');
same(routes.endpoints.map(e => [e.method, e.path, e.function, e.attributes]), [['GET', '/api/teas/:sku', 'api_tea', ["@Route('GET', '/api/teas/:sku')", "@Permission('teas.view')"]], ['POST', '/api/keep', 'api_keep', ["@Route('POST', '/api/keep')"]], ['POST', '/api/fail', 'api_fail', ["@Route('POST', '/api/fail')"]]], 'the endpoints');
same((await rpc(s, routes.serverFunctions[0].function, [3, 'x'])).json.result, 'Ordered: 3', 'the playground can call a function by that name');
const graph = (await get('graph')).json;
same(graph.components.map(c => [c.id, c.kind, c.route]), [['Price', 'component', null], ['Index', 'page', '/'], ['Layout', 'layout', null], ['Staff', 'page', '/staff']], 'every component');
check(graph.components.find(c => c.id === 'Index')?.renders.some(r => r.component === 'Price' && r.props.includes('amount')), 'who renders what', graph.components);
same(graph.contexts.map(c => [c.key, c.kind, c.readers]), [['basket', 'client', ['Index']]], 'and what they share');
same((await get('services')).json.services.map(x => [x.name, x.url, x.signed]), [['billing', 'https://billing.example.com', false]], 'the other services that lyn.json names');
const mw = (await get('middlewares')).json;
same(mw.routes.map(r => [r.kind, r.target, r.protected]), [['page', '/', false], ['page', '/staff', true], ['endpoint', '/api/teas/:sku', true], ['endpoint', '/api/keep', false], ['endpoint', '/api/fail', false], ['rpc', 'order_tickets()', false]], 'who is protected');

// ---- Impersonation ----
const im = (await get('impersonation')).json;
same([im.currentUser, im.isImpersonating, im.impersonatorId, im.accounts.map(a => a.email)], [null, false, null, ['ada@example.com', 'ben@example.com']], 'nobody is signed in');
check(!JSON.stringify(im).includes('hash-of'), 'accounts come without what their password is stored as');
const start = await post('impersonation/start', { email: 'BEN@example.com' });
same([start.json?.ok, start.json?.currentUser?.name, start.json?.isImpersonating], [true, 'Ben', true], 'as another account');
const now = (await get('impersonation', {}, start.cookie)).json;
same([now.currentUser?.name, now.isImpersonating], ['Ben', true], 'and it stays');
check((await ask(s, '/staff', { cookie: start.cookie })).status !== 200, 'a member is no admin');
const again = await post('impersonation/start', { id: 1 }, {}, start.cookie);
same((await ask(s, '/staff', { cookie: again.cookie || start.cookie })).status, 200, 'an admin is');
const stop = await post('impersonation/stop', {}, {}, again.cookie || start.cookie);
same([stop.json.ok, stop.json.currentUser, stop.json.isImpersonating, stop.json.impersonatorId], [true, null, false, null], 'back to nobody');
same([(await post('impersonation/start', {})).status, (await post('impersonation/start', { id: 99 })).status], [400, 404], 'which account?');

// ---- Database ----
const tables = (await get('db/tables')).json;
same(tables.tables.find(t => t.name === 'teas')?.rows, 2, 'how many rows');
const rows = (await get('db/rows?table=users&perPage=1&page=2')).json;
same([rows.items.length, rows.items[0].name, rows.total, rows.page, rows.perPage, rows.lastPage, rows.hasMore, JSON.stringify(rows).includes('hash-of')], [1, 'Ben', 2, 2, 1, 2, false, false], 'the second page, without the password');
same((await get('db/rows?table=teas&perPage=5000')).json.perPage, 100, 'at most 100 a page');
same([(await get('db/rows?table=nope')).status, (await get(`db/rows?table=${encodeURIComponent('teas" --')}`)).status], [404, 404], 'no other table');
const sessions = await get('db/rows?table=_lyn_sessions');
check(sessions.status >= 400, "nobody's session", sessions.text.slice(0, 200));
const sel = (await post('db/query', { sql: 'SELECT sku, price FROM teas ORDER BY sku' })).json;
same([sel.type, sel.rows, sel.count], ['select', [{ sku: 'assam', price: 3.9 }, { sku: 'sencha', price: 4.5 }], 2], 'a SELECT');
const many = (await post('db/query', { sql: 'WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 500) SELECT i FROM n' })).json;
same([many.rows?.length, many.count], [200, 500], 'the first 200 rows, and how many there are');
for (const sql of ['DELETE FROM teas', 'SELECT 1; DELETE FROM teas', 'WITH x AS (SELECT 1) DELETE FROM teas', 'PRAGMA user_version = 5', 'PRAGMA user_version(5)', 'PRAGMA journal_mode(DELETE)', "ATTACH 'x.db' AS x", 'BEGIN', 'VACUUM', '-- SELECT\nDROP TABLE teas', "INSERT INTO teas (sku) VALUES ('x') RETURNING sku"]) {
  const r = await post('db/query', { sql });
  check(r.status === 403 && /Allow write queries/.test(r.json?.error), `not run: ${sql}`, `${r.status} ${r.text}`);
}
for (const sql of ['EXPLAIN SELECT * FROM teas', 'PRAGMA table_info(teas)', 'VALUES (1), (2)', ' select 1 ; ']) same((await post('db/query', { sql })).status, 200, `a read: ${sql}`);
const wrote = (await post('db/query', { sql: "UPDATE teas SET stock = 2 WHERE sku = 'assam'", allowWrite: true })).json;
same([wrote.type, wrote.affected], ['statement', 1], 'with "Allow write queries" it runs');
same([(await post('db/query', { sql: 'SELECT nope FROM teas' })).status, (await post('db/query', { sql: '' })).status], [422, 400], 'mistakes');
for (const [sql, more] of [['SELECT * FROM _lyn_sessions', {}], ['DELETE FROM _lyn_sessions', { allowWrite: true }]]) same((await post('db/query', { sql, ...more })).status, 403, `sessions stay closed: ${sql}`);
check(!(await post('db/query', { sql: 'SELECT * FROM users' })).text.includes('hash-of'), 'stored passwords stay hidden');

// ---- Migrations ----
const m0 = (await get('migrations')).json;
check(m0.directory?.endsWith('database/migrations'), 'where they are', m0.directory);
const states = m => m.migrations.map(x => [x.migration, x.status, x.batch]);
if (m0.migrations[0].status === 'ran') await post('migrations/rollback'); // (a server started by lynpa serve has run them)
same(states((await get('migrations')).json), [['001_origin.sql', 'pending', null]], "one hasn't run");
const m1 = (await post('migrations/run')).json;
same([m1.ok, m1.applied, states(m1), !!m1.migrations[0].ran_at], [true, ['001_origin.sql'], [['001_origin.sql', 'ran', 1]], true], 'now it has');
check((await get('db/tables')).json.tables.find(t => t.name === 'teas').columns.some(c => c.name === 'origin'), 'the column is there');
const m2 = (await post('migrations/rollback')).json;
same([m2.ok, m2.rolledBack, m2.migrations[0].status], [true, ['001_origin.sql'], 'pending'], 'and undone');

// ---- Queue ----
await ask(s, '/api/keep', { method: 'POST', body: '{"to":"Ben"}', headers: { 'Content-Type': 'application/json' } });
let q = (await get('queue')).json;
same([q.stats.pending, q.stats.queues, q.jobs.map(j => j.name).sort(), q.jobs.find(j => j.name === 'letter').payload], [2, { default: 2 }, ['broken', 'letter'], { to: 'Ben' }], 'what waits');
let w = (await post('queue/work', { maxJobs: 1 })).json;
same([w.ok, w.processed], [true, 1], 'one job is done');
for (let i = 0; i < 5 && !(await get('queue')).json.failed.length; i++) { await post('db/query', { sql: 'UPDATE _lyn_jobs SET available_at = 0', allowWrite: true }); await post('queue/work', {}); }
q = (await get('queue')).json;
same([q.failed.length, q.failed[0]?.name, q.failed[0]?.error_message], [1, 'broken', 'No ink in the printer'], 'the other fails for good and says why');
check(q.progress.some(p => p.name === 'letter' && p.progress === 100), 'how far they are', q.progress);
same([(await post('queue/retry', {})).status, (await post('queue/forget', {})).status, (await post('queue/retry', { id: 999 })).status], [400, 400, 404], 'which job?');
const retried = (await post('queue/retry', { id: q.failed[0].id })).json;
same([retried?.ok, retried?.retried, retried?.stats?.failed], [true, 1, 0], 'it runs again');
for (let i = 0; i < 5 && !(await get('queue')).json.failed.length; i++) { await post('db/query', { sql: 'UPDATE _lyn_jobs SET available_at = 0', allowWrite: true }); await post('queue/work', {}); }
const forgot = (await post('queue/forget', { all: true })).json;
same([forgot.ok, forgot.removed, forgot.stats.failed], [true, 1, 0], 'or is forgotten');

// ---- Cache ----
const c0 = (await get('cache')).json;
same([c0.entries.map(e => e.key).sort(), JSON.stringify(c0).includes('a slow result')], [['forever', 'report'], false], 'the names, never the values');
check(c0.entries.find(e => e.key === 'report').expiresAt > c0.now && c0.entries.find(e => e.key === 'forever').expiresAt === null, 'when each ends', c0);
same([(await post('cache/forget', { key: 'report' })).json, (await post('cache/forget', {})).status, (await get('cache')).json.entries.map(e => e.key)], [{ ok: true }, 422, ['forever']], 'one is forgotten');
same([(await post('cache/flush')).json, (await get('cache')).json.entries], [{ ok: true }, []], 'all are');

// ---- Live, Schedules, Mail ----
const live = (await get('live')).json;
same(live.events.filter(e => e.channel === 'orders').map(e => JSON.parse(e.payload)), [{ id: 7 }], 'what was published');
check(live.events.some(e => e.channel.startsWith('job:')) && !JSON.stringify(live).includes('No ink'), 'and how the jobs went, without why');
same((await post('live/send', { channel: 'orders', payload: '{"id": 8}' })).json, { ok: true, registered: true }, 'one from Studio');
same(JSON.parse((await get('live')).json.events[0].payload), { id: 8 }, 'is there');
same([(await post('live/send', {})).status, (await post('live/send', { channel: 'orders', payload: '{' })).status, (await post('live/send', { channel: 'orders', payload: '1e400' })).status], [400, 422, 422], 'what is no channel or no JSON');
const tasks = (await get('schedules')).json.tasks;
same(tasks.map(t => [t.name, t.expression, !!t.problem, t.nextRun > Date.now() / 1000, t.lastRun]), [['clean_up', '*/5 * * * *', false, true, null], ['never_by_itself', 'every now and then', true, false, null], ['ends_it', '0 3 * * *', false, true, null]], 'what runs when, and what never does');
const ran = (await post('schedules/run', { id: tasks[0].id })).json;
same([ran.ok, ran.status, ran.error], [true, 'ran', null], 'Run now');
same((await post('db/query', { sql: "SELECT stock FROM teas WHERE sku = 'assam'" })).json.rows, [{ stock: 3 }], 'did it');
const failed = (await post('schedules/run', { id: tasks[1].id })).json;
same([failed.ok, failed.status, failed.error], [false, 'failed', 'no broom'], 'one that fails says why');
const halted = (await post('schedules/run', { id: tasks[2].id })).json;
same([halted.ok, halted.status, halted.error], [false, 'failed', 'The task ended its process (exit code 3)'], 'one that ends its process, and not the app\'s');
same((await get('schedules')).json.tasks.map(t => t.lastRun?.status), ['ran', 'failed', 'failed'], 'and all are remembered');
same([(await post('schedules/run', { id: 'nope' })).status, (await post('schedules/run', {})).status >= 400], [404, true], 'no other task');
const mails = (await get('mail')).json.messages;
same(mails.map(m => [m.to, m.subject, m.status, m.recipients]), [[['ben@example.com'], 'Your tea', 'logged', 1]], 'a mail that was not sent for want of a server');
check((await get(`mail/message?id=${mails[0].id}`)).json.text?.includes('open-sesame'), 'its text');
same([(await get('mail/message?id=77')).status, (await post('mail/clear')).json, (await get('mail')).json.messages], [404, { ok: true }, []], 'and it can be cleared');

// ---- Profiler ----
await post('profiler/clear');
await ask(s, '/api/fail', { method: 'POST', body: '{"password":"hush-hush","name":"Ann"}', headers: { 'Content-Type': 'application/json', Authorization: 'Bearer hush-hush', Cookie: 'x=hush-hush' } });
await rpc(s, 'order_tickets', [2, 'note']);
await ask(s, '/?tab=1');
const prof = (await get('profiler')).json;
same(prof.entries.map(e => [e.method, e.path, e.status, e.route?.kind]), [['GET', '/', 200, 'page'], ['POST', '/_lyn/rpc', 200, 'rpc'], ['POST', '/api/fail', 500, 'endpoint']], "the newest first, without Studio's own requests");
const bad = prof.entries[2];
same([bad.queryCount, bad.queries[0].sql.startsWith('SELECT name FROM users'), /It broke/.test(bad.error)], [1, true, true], 'its query and what went wrong');
check(!JSON.stringify(prof).includes('hush-hush'), 'no secret of a request, a header or a query', bad);
await ask(s, '/api/fail?many=yes', { method: 'POST', body: '{}', headers: { 'Content-Type': 'application/json' } });
const long = (await get('profiler')).json.entries[0];
same([long.queryCount, long.queries.length], [61, 50], 'of many queries the first 50 are kept, and all counted');
same(((await get('overview')).json.recentErrors), 2, 'the overview counts the errors');
await s.stop();

// ---- UI Kit: components, bundles, and a page for a table; lynpa dev starts the app again with each ----
const kit = app('kit', { 'app/boot.pas': BOOT.replace('  LynPermGrantRole', `  DbExec('CREATE TABLE IF NOT EXISTS parcels (id INTEGER PRIMARY KEY, label TEXT, code TEXT UNIQUE, parent INTEGER REFERENCES parcels (id), weight REAL, pieces INTEGER NOT NULL)');
  DbExec('CREATE TABLE IF NOT EXISTS staff (id INTEGER PRIMARY KEY, name TEXT NOT NULL, role TEXT NOT NULL DEFAULT ''member'', is_admin INTEGER, password_hash TEXT NOT NULL)');
  DbExec('INSERT OR IGNORE INTO staff VALUES (1, ''Ada'', ''admin'', 1, ''hash-of-ada''), (2, ''Ben'', ''member'', 0, ''hash-of-ben'')');
  DbExec('CREATE TABLE IF NOT EXISTS "order" (id INTEGER PRIMARY KEY, "group" INTEGER)');
  DbExec('CREATE TABLE IF NOT EXISTS "my old things" (id INTEGER PRIMARY KEY, name TEXT)');
  DbExec('CREATE TRIGGER IF NOT EXISTS keep BEFORE DELETE ON parcels WHEN OLD.id = 13 BEGIN SELECT RAISE(IGNORE); END');
  DbExec('INSERT OR IGNORE INTO parcels VALUES (9007199254740992, ''even'', NULL, NULL, NULL, 1), (9007199254740993, ''odd'', NULL, NULL, NULL, 1), (12, ''twelve'', NULL, NULL, NULL, 1), (13, ''kept'', NULL, NULL, NULL, 1)');
  LynPermGrantRole`), 'ui/pages/Index.lynpa': view('Index', '', '  Result := (<p>x</p>);', "// @Page('/')") });
const k = await serve(kit, { command: 'dev' });
const kget = async (a, cookie) => fits(a, await ask(k, API + a, { headers: X, cookie }));
const kpost = async (a, body = {}) => { for (let i = 0; ; i++) try { return fits(a, await ask(k, API + a, { method: 'POST', headers: X, body: JSON.stringify(body) })); } catch (e) { if (i > 100) throw e; await sleep(100); } };
const until = async (f, what) => { for (const t = Date.now(); Date.now() - t < 20000; await sleep(100)) try { if (await f()) return true; } catch { /* it starts again */ } check(false, what, k.log.replace(/^(GET|POST) .*\n/gm, '').slice(-1500)); return false; };
const catalog = (await kget('ui/catalog')).json;
check(catalog.catalog.length === 5 && catalog.tables.includes('teas') && !catalog.tables.some(t => /^_lyn/.test(t)), 'components to add, and tables to make a page for', catalog);
for (const c of catalog.catalog) {
  const r = await kpost('ui/add', { name: c.name });
  same([r.status, r.json?.path], [200, `ui/components/${c.name}.lynpa`], `${c.name} is added`);
}
same([(await kpost('ui/add', { name: 'KitCard' })).status, (await kpost('ui/add', { name: 'KitCard', force: true })).status, (await kpost('ui/add', { name: 'Nothing' })).status, (await kpost('ui/add', {})).status], [409, 200, 404, 400], 'not twice, unless told to; no other');
let c = await run(['check', kit]);
same([c.code, c.out.slice(-600)], [0, c.out.slice(-600)], 'all of them compile');
fs.writeFileSync(path.join(kit, 'ui/pages/Kit.lynpa'), 'uses kit_card, kit_alert, kit_table, kit_tabs, kit_dialog;\n\n' + view('KitPage', 'shown, tab: TLynVal;', `  shown := state(False);
  tab := state('a');
  Result := (<main><KitCard title="A card">inside</KitCard><KitAlert tone="success">Done</KitAlert><KitTable columns={LynArr(['name', 'city'])} rows={LynArr([LynObj(['name', 'Zoe', 'city', 'Ghent']), LynObj(['name', 'Ann', 'city', 'Delft'])])} /></main>);`, "// @Page('/kit')"));
await until(async () => (await ask(k, '/kit')).text.includes('inside'), 'a page with two of them');
const kp = await open(k, '/kit');
same([kp.status, kp.errors, kp.html.includes('Done')], [200, [], true], 'shows them');
const table = () => kp.all('.kit-table tbody tr').map(r => r.cells[0].textContent);
same(table(), ['Zoe', 'Ann'], 'a table');
await kp.click('.kit-table th button');
same(table(), ['Ann', 'Zoe'], 'sorted by its reader');
await kp.type('.kit-table input', 'gent');
same(table(), [], 'nothing of that name');
await kp.type('.kit-table input', 'delf');
same([table(), kp.errors], [['Ann'], []], 'and searched, also in the other column');
kp.close();
const bundle = (await kpost('ui/export', { file: 'ui/components/KitCard.lynpa', name: 'KitCard' })).json?.bundle;
same([bundle?.schema, bundle?.name, bundle?.components], ['lyn-ui/v1', 'KitCard', ['KitCard']], 'a component as a bundle');
same((await kpost('ui/install', { bundle: JSON.stringify(bundle) })).status, 409, 'which is there');
same((await kpost('ui/install', { bundle: JSON.stringify(bundle), force: true })).status, 200, 'and is installed when told to');
same([(await kpost('ui/install', { bundle: '{' })).status, (await kpost('ui/install', {})).status, (await kpost('ui/export', { file: '../.env' })).status], [422, 400, 400], 'what is no bundle and no component');
same([(await kget('ui/remote?repo=../x')).status, (await kget('ui/remote?branch=../x')).status, (await kget('ui/remote/preview')).status, (await kpost('ui/remote/install', {})).status], [422, 422, 400, 400], 'a repository is owner/name, and a file has a name');

const made = (await kpost('ui/crud', { model: 'teas' })).json;
same([made?.path, made?.table, made?.route], ['ui/pages/teas.lynpa', 'teas', '/teas'], 'a page for a table');
for (const model of ['parcels', 'order', 'my old things', 'users', 'staff']) same((await kpost('ui/crud', { model })).status, 200, `a page for ${model}`);
c = await run(['check', kit]);
same([c.code, c.code ? c.out.slice(-900) : ''], [0, ''], 'the pages compile');
const TOLD = f => fs.readFileSync(path.join(kit, f), 'utf8');
await until(async () => (await ask(k, '/parcels')).status === 200 && (await ask(k, '/staff')).status === 200, 'the pages are there');
const asBen = await kpost('impersonation/start', { id: 2 }), asAda = await kpost('impersonation/start', { id: 1 });
const people = await ask(k, '/users', { cookie: asAda.cookie });
check((await ask(k, '/users')).status !== 200 && (await ask(k, '/users', { cookie: asBen.cookie })).status !== 200, 'the page of the accounts is neither for visitors nor for members');
same([people.status, people.text.includes('ada@example.com')], [200, true], 'but for the role admin');
check(!/hash-of|password_hash/.test(people.text), 'no secret of the table on its page');
check(!/^(?!\s*\/\/).*\b(password_hash|role(?!=))\b/m.test(TOLD('ui/pages/users.lynpa')) && !/hash-of/.test(TOLD('ui/pages/users.lynpa')), 'nor a field for it, or for who may do what', TOLD('ui/pages/users.lynpa').slice(0, 900));
same(TOLD('ui/pages/staff.lynpa').split('\n').filter(l => /^\/\/ Not on this page/.test(l)).map(l => /page: (\w+)/.exec(l)[1]).sort(), ['password_hash', 'role'], 'it says which ones a row must have');
const names = (await kget('routes')).json.serverFunctions.map(f => f.function);
const call = async (f, ...a) => { const r = await rpc(k, f, a); return r.json?.ok ? r.json.result.rows : `${r.status} ${r.json?.error}`; };
check(['parcels_create', 'parcels_delete', 'order_create', 'my_old_things_create'].every(n => names.includes(n)), 'what the pages call', names);
const first = (await ask(k, '/parcels')).text;
same([...first.matchAll(/<tr[^>]*>(?:<!--[^>]*-->)*<td[^>]*>(?:<!--[^>]*-->)*(\d+)/g)].map(m => m[1]), ['9007199254740993', '9007199254740992', '13', '12'], 'each row has its own id, latest first');
same((await call('parcels_delete', '9007199254740993', 1)).map?.(r => [r.id, r.label]), [['9007199254740992', 'even'], [13, 'kept'], [12, 'twelve']], 'Delete takes the row that was clicked, not the one a browser would round its id to');
const gone = [await call('parcels_delete', '9007199254740993', 1), await call('parcels_delete', 13, 1), await call('parcels_delete', 'x', 1)];
check(gone.every(x => typeof x === 'string' && !x.startsWith('200') && !x.startsWith('500')), 'Delete says so when no row went', gone);
const add = async (...a) => { const r = await call('parcels_create', ...a); return Array.isArray(r) ? [r[0].label, r[0].code, r[0].parent, r[0].weight, r[0].pieces] : r; };
same([await add('a', '', null, null, 2), await add('b', '', 13, 1.5, '2')], [['a', null, null, null, 2], ['b', null, 13, 1.5, 2]], 'a field left empty has no value');
same(await add('long', '', '9007199254740993', null, 1), ['long', null, '9007199254740993', null, 1], 'a long whole number is kept as it was typed') || true;
const wrong = [await add('x', '', null, null, ''), await add('x', '', null, null, '9223372036854775808'), await add('x', '', null, null, '12kg'), await add('x', '', 77, null, 2)];
check(wrong.every(x => /^4\d\d /.test(x)), 'what is no whole number, and a parent that is not there', wrong);
same([(await call('order_create', '9007199254740993'))[0], (await call('my_old_things_create', 'x'))[0]], [{ id: 1, group: '9007199254740993' }, { id: 1, name: 'x' }], 'tables called "order" and "my old things"');
const pp = await open(k, '/parcels');
const ids = () => pp.all('tbody tr').map(r => r.cells[0].textContent.trim());
const before = ids();
await pp.click([...pp.all('tbody tr')].find(r => r.cells[0].textContent.trim() === '9007199254740992').querySelector('button'));
await pp.until(() => ids().length === before.length - 1, 'one row less');
same([ids(), pp.errors], [before.filter(i => i !== '9007199254740992'), []], 'the button takes its own row away');
pp.close();
same([(await kpost('ui/crud', { model: 'teas' })).status, (await kpost('ui/crud', { model: 'teas', force: true })).status], [409, 200], 'not twice, unless told to');
const plan = (await kpost('ui/crud', { model: 'OrderItem', fields: 'title:string, count:int, begin:string, paid:bool', virtual: true, auth: true })).json;
same([plan?.component, plan?.table, plan?.route], ['OrderItemsPage', 'order_items', '/order_items'], "a page for a table that isn't there yet");
check(fs.readdirSync(path.join(kit, 'database/migrations')).some(f => /_create_order_items\.sql$/.test(f)), 'with a migration that makes it');
same([(await kpost('ui/crud', {})).status, (await kpost('ui/crud', { model: 'a/b' })).status, (await kpost('ui/crud', { model: 'Thing' })).status, (await kpost('ui/crud', { model: '_lyn_jobs' })).status], [400, 422, 422, 422], 'mistakes');
c = await run(['check', kit]);
same([c.code, c.code ? c.out.slice(-900) : ''], [0, ''], 'that page compiles too, with a field that is a word of Pascal');
await until(async () => [401, 302, 303].includes((await ask(k, '/order_items')).status), 'and is for who is signed in');

// ---- A mistake in the source: Studio still answers ----
fs.writeFileSync(path.join(kit, 'ui/pages/Bad.lynpa'), view('Bad', '', '  Result := (<p><b>x</p>);', "// @Page('/bad')"));
let d;
await until(async () => { d = await kget('diagnostics'); return d.json.problems.length > 0; }, 'the mistake is found');
same([d.json.problems[0].file, d.json.problems[0].line], ['ui/pages/Bad.lynpa', 4], 'and where it is');
fs.writeFileSync(path.join(kit, 'ui/pages/Bad.lynpa'), view('Bad', '', '  no_such_thing(1);\n  Result := (<p>x</p>);', "// @Page('/bad')"));
await until(async () => { d = await kget('diagnostics'); return d.json.problems.some(p => /no_such_thing/i.test(p.message)); }, 'what only the Pascal compiler sees is there too');
same([d?.json.problems[0]?.file, d?.json.problems[0]?.line], ['ui/pages/Bad.lynpa', 4], 'with its place in the .lynpa file');
await k.stop();

// ---- On a live site there is no Studio; without a database it says so ----
const prod = await serve(app('live', { '.env': 'APP_ENV=production\nAPP_KEY=0123456789abcdef0123456789abcdef\n', 'ui/pages/Index.lynpa': view('Index', '', '  Result := (<p>x</p>);', "// @Page('/')") }));
for (const u of ['/_lyn/studio', '/_lyn/studio/api/overview']) same((await ask(prod, u)).status, 404, `${u} in production`);
await prod.stop();
done('Studio');
