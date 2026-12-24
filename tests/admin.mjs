// The Admin Console: the shared pages and every action of their API: the shape of each answer (tests/studio-api.shapes),
// who may ask, and what an account may hand out.
import fs from 'node:fs';
import path from 'node:path';
import { ROOT, app, ask, check, done, rpc, run, same, serve, view } from './lib.mjs';
import { SHAPES, problems } from './shapes.mjs';

const BOOT = (more = '', functions = '') => `unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses SysUtils, lyn_types, lyn_db, lyn_auth, lyn_crypto, lyn_batteries, lyn_admin;
${functions}
procedure Person(Id: Integer; const Name, Role, Hash: AnsiString);
begin
  DbExec('INSERT INTO users VALUES (?, ?, ?, ?, ?, ?)', [LynInt(Id), LynStr(Name), LynStr(LowerCase(Name) + '@example.com'), LynStr(LowerCase(Name)), LynStr(Role), LynStr(Hash)]);
end;
procedure BootstrapInit;
var
  Hash: AnsiString;
begin
  DbExec('CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT, email TEXT, username TEXT, role TEXT, password_hash TEXT)');
  DbExec('CREATE TABLE IF NOT EXISTS teas (sku TEXT PRIMARY KEY, name TEXT, stock INTEGER)');
  if DbTable('users').Count = 0 then
  begin
    Hash := LynHashPassword('the right one');
    DbExec('INSERT INTO teas VALUES (''assam'',''Assam'',10), (''sencha'',''Sencha'',8)');
    Person(1, 'Ada', 'admin', Hash);
    Person(2, 'Mia', 'member', Hash);
    Person(3, 'Olga', 'Owner', Hash);
    Person(4, 'Ops', 'operator', Hash);
  end;
${more}
end;
end.
`;
const files = {
  'app/boot.pas': BOOT(`  LynPermRegister('teas.view', 'May see the teas', 'Shop');
  LynPermGrantRole('operator', 'teas.view');
  LynPermGrantRole('operator', 'admin.access');
  LynPermGrantRole('operator', 'admin.rbac');
  LynPermGrantUser('1', 'billing.refund');
  LynAdminGroup('Shop', 'box', 1, 'What is sold');
  LynAdminRegister('cache.clear', LynObj(['title', 'Empty the cache', 'group', 'System', 'type', 'action', 'params', 'tag, limit:int, dry_run:bool', 'danger', True, 'confirm', 'Really?',
    'fields', LynObj(['limit', LynObj(['default', 5]), 'tag', LynObj(['placeholder', 'all'])])]), @EmptyTheCache);`,
  `function EmptyTheCache(const Args: TLynVal): TLynVal;
begin
  if Args.GetStr('tag') = 'bad' then raise ELynRpcError.CreateWithDetails(422, 'Not valid', LynObj(['tag', LynArr(['No such tag'])]));
  if Args.GetStr('tag') = 'worse' then LynThrow(409, 'It is in use');
  Result := LynObj(['got', Args.Clone]);
end;`),
  'ui/pages/Index.lynpa': view('Index', '', `  Result := (<main><button permission="teas.edit">Edit</button>{if is_allowed('teas.view') then <b>1</b> else null}</main>);`, "// @Page('/')"),
  'ui/admin/Actions.lynpa': `uses lyn_batteries, SysUtils;

// @Route('GET', '/api/admin/teas')
// @Auth('admin')
// @Admin(title='Teas', type='table', group='Shop', icon='box', order=1, columns='sku, name', description='Every tea of the shop', params='q, sort')
// @Field('q', label='Search')
// @Field('sort', options='name=Name, stock=In stock', required=false)
function api_teas(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResJson(DbQuery('SELECT * FROM teas WHERE name LIKE ? ORDER BY sku', [LynStr('%' + Req.Query.GetStr('q') + '%')]));
end;

// @Route('POST', '/api/admin/teas/:sku')
// @Auth('admin')
// @Admin(title='Change a tea', group='Shop', params='stock:int, note, active:bool')
// @Field('stock', min=0, required=true)
// @Field('note', input='textarea', required=false)
function api_change(const Req: TLynRequest): TLynResponse;
begin
  if Req.BodyJson.GetInt('stock') > 100 then raise ELynRpcError.CreateWithDetails(422, 'Too many', LynObj(['stock', LynArr(['At most 100'])]));
  Result := LynResJson(LynObj(['sku', Req.Params['sku'], 'stock', Req.BodyJson.GetInt('stock', -1), 'active', Req.BodyJson.GetBool('active')]));
end;

// @Route('DELETE', '/admin/orders/:id')
// @Auth('admin')
function delete_order(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResJson(LynObj(['gone', Req.Params['id']]));
end;

// @Admin(title='Refund', type='form', group='Billing', ability='billing.refund', confirm='Refund it?', submitLabel='Refund')
function refund(invoice_id: Int64; amount: Double; const reason: AnsiString; notify: Boolean = False): TLynVal;
begin
  Result := LynObj(['invoice_id', invoice_id, 'amount', amount, 'reason', reason, 'notify', notify]);
end;

// @Admin(type='stats', group='Billing', autoLoad=false)
// @Auth('admin')
function invoice_stats: TLynVal;
begin
  Result := LynObj(['open', 3]);
end;

// @Admin(hidden=true)
function not_shown: TLynVal;
begin
  Result := LynInt(1);
end;

// @Admin(title='For keepers', group='Shop')
// @Permission('teas.view')
function for_keepers: TLynVal;
begin
  Result := LynInt(7);
end;

// @Admin(title='Slowly', group='Shop', type='action')
// @RateLimit(2, 60)
function slowly: TLynVal;
begin
  Result := LynInt(1);
end;

// @Admin(title='Is broken', group='Shop', type='action')
function broken: TLynVal;
begin
  raise Exception.Create('app:S3cr@cache.internal is down, password=hunter2');
  Result := LynNull;
end;

// @Rpc
// @Auth('admin')
// @Admin(title='Restock', group='Shop', type='form')
function restock(const sku: AnsiString; count: Integer): AnsiString;
begin
  Result := sku + ' +' + IntToStr(count);
end;

// @Rpc
// @Auth('admin')
function admin_ping: AnsiString;
begin
  Result := 'pong';
end;

// @Rpc
// @Public
function sign_in(id: Int64): Boolean;
begin
  LynAuthLogin(DbOne('SELECT id, name, email, role FROM users WHERE id = ?', [LynInt(id)]));
  Result := True;
end;

// @Rpc
// @Public
function plain_one: Integer;
begin
  Result := 1;
end;
`,
};
const API = '/_lyn/admin/api/', X = { 'X-Lyn-Admin': '1', 'Content-Type': 'application/json' };
const ui = name => fs.readFileSync(path.join(ROOT, 'runtime/ui', name), 'utf8');
const esc = t => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#039;');
const fill = (file, values) => ui(file).replace(/__[A-Z]+(?:_[A-Z]+)*__/g, k => values[k] ?? k);
let s;
const fits = (action, r) => { const a = action.split('?')[0]; if (r.status === 200 && SHAPES[a]) same(problems(r.json, SHAPES[a]).slice(0, 6), [], `the shape of ${a}`); return r; };
const send = async (method, action, body, cookie = '', headers = {}) => fits(action, await ask(s, API + action, { method, cookie, headers: { ...X, ...headers }, ...(method === 'GET' ? {} : { body: JSON.stringify(body ?? {}) }) }));
const get = (action, cookie, headers) => send('GET', action, undefined, cookie, headers);
const post = (action, body, cookie, headers) => send('POST', action, body, cookie, headers);
const invoke = (id, args, cookie) => post('invoke', { id, args }, cookie);
const enter = async (who, password = 'the right one') => (await post('login', { email: who, password })).cookie;
const dir = app('admin', files, { name: 'Tea & Co' });
const sql = q => run(['-batch', path.join(dir, 'database/app.sqlite'), '.timeout 5000', q], { bin: 'sqlite3' });

s = await serve(dir, { env: { LYN_ADMIN_HOSTS: 'admin.test, other.test' } });
// ---- The pages ----
const SAFE = [['cache-control', 'no-store'], ['x-content-type-options', 'nosniff'], ['x-frame-options', 'DENY'], ['cross-origin-resource-policy', 'same-origin'], ['referrer-policy', 'no-referrer']];
const values = login => ({ __BASE_JSON__: '"/_lyn/admin"', __ADMIN_TITLE__: esc('Tea & Co Admin'), __ADMIN_PREFIX__: '/_lyn/admin', __LOGIN_JSON__: login });
const login = await ask(s, '/_lyn/admin/login');
const dataOf = login.text.match(/const LOGIN = (.*);/)?.[1] ?? 'null', LOGIN = JSON.parse(dataOf);
same(LOGIN?.devAccounts?.map(a => a.name).sort(), ['Ada', 'Olga'], 'one click for administrators, while developing');
same(login.text === fill('admin-login.html', values(dataOf)), true, 'the sign-in page is the shared file with its placeholders filled in');
check(!/[<>&']/.test(dataOf), 'and what it knows is safe in a script', dataOf);
same((await ask(s, '/_lyn/admin')).text.replace(/ nonce="[^"]*"/g, '') === login.text.replace(/ nonce="[^"]*"/g, ''), true, 'without a session the console is the sign-in page');
const head = await ask(s, '/_lyn/admin/login', { method: 'HEAD' });
same([head.status, head.text], [200, ''], 'HEAD');
for (const m of ['POST', 'PUT', 'DELETE']) { const r = await ask(s, '/_lyn/admin/login', { method: m }); same([r.status, r.headers.allow], [405, 'GET, HEAD'], `${m} of the sign-in page`); }
let ada = await enter('ada@example.com');
same(await enter('mia@example.com'), '', 'a member does not sign in to the console');
const page = await ask(s, '/_lyn/admin', { cookie: ada });
same(page.text === fill('admin.html', values('')), true, 'the console is the shared file with its placeholders filled in');
for (const [name, r] of [['sign-in', login], ['console', page], ['API', await get('schema')]]) for (const [h, v] of SAFE) same(r.headers[h], v, `${name}: ${h}`);
for (const r of [login, page, await get('schema')]) check(/frame-ancestors 'none'/.test(r.headers['content-security-policy']), 'no other page may show it in a frame');
same([(await ask(s, '/_lyn/admin/', { cookie: ada })).status, (await ask(s, '/_lyn/admin/nothing', { cookie: ada })).status], [200, 404], 'with a / behind it, and no other pages');

// ---- Who may ask ----
for (const host of ['localhost', 'app.localhost', '127.0.0.1:1', '[::1]:80', 'admin.test:99', 'other.test']) same((await get('schema', ada, { Host: host })).status, 200, `Host: ${host}`);
for (const host of ['evil.test', 'localhost.evil.test', 'admin.test.evil.test']) { const r = await get('schema', ada, { Host: host }); same([r.status, r.json?.ok, typeof r.json?.error], [403, false, 'string'], `Host: ${host} is refused`); }
const ALL = [['GET', 'schema'], ['GET', 'docs'], ['GET', 'rbac'], ['GET', 'rbac/inspect?userId=1'], ['POST', 'invoke'], ['POST', 'rbac/roles'], ['DELETE', 'rbac/roles'], ['POST', 'rbac/groups'], ['DELETE', 'rbac/groups'], ['POST', 'rbac/permissions'], ['DELETE', 'rbac/permissions']];
for (const [m, a] of ALL) {
  const r = await send(m, a, {});
  same([r.status, r.json], [401, { ok: false, error: 'Unauthenticated' }], `${m} ${a} without a session`);
  for (const [what, h] of [['without X-Lyn-Admin', { 'X-Lyn-Admin': '' }], ['from another site', { 'Sec-Fetch-Site': 'cross-site' }], ['from the same site, another origin', { 'Sec-Fetch-Site': 'same-site' }], ['with another Origin', { Origin: 'http://localhost:1' }], ['through a proxy while developing', { 'X-Forwarded-For': '9.9.9.9' }]]) {
    const no = await send(m, a, {}, ada, h);
    same([no.status, no.json?.ok], [403, false], `${m} ${a} ${what}`);
  }
}
for (const [m, a, allow] of [['POST', 'schema', 'GET'], ['GET', 'invoke', 'POST'], ['POST', 'docs', 'GET'], ['GET', 'login', 'POST'], ['GET', 'logout', 'POST'], ['GET', 'dev-login', 'POST'], ['POST', 'rbac', 'GET'], ['GET', 'rbac/roles', 'POST, DELETE'], ['PUT', 'rbac/groups', 'POST, DELETE'], ['GET', 'rbac/permissions', 'POST, DELETE'], ['POST', 'rbac/inspect', 'GET']]) {
  const r = await ask(s, API + a, { method: m, headers: X, cookie: ada });
  same([r.status, r.headers.allow, r.json?.ok], [405, allow, false], `${m} ${a}`);
}
same([(await get('nothing', ada)).status, (await get('nothing', ada)).json, (await get('rbac/nothing', ada)).status], [404, { ok: false, error: 'Unknown admin API endpoint' }, 404], 'no other actions');

// ---- Signing in ----
const ok = await post('login', { email: 'ADA@example.com', password: 'the right one' });
same([ok.status, ok.json], [200, { ok: true, user: { id: 1, name: 'Ada', email: 'ada@example.com', role: 'admin' } }], 'an administrator signs in');
same((await post('login', { username: 'olga', password: 'the right one' })).json?.user?.name, 'Olga', 'with the user name too, and as an owner');
same((await rpc(s, 'admin_ping', [], { cookie: ok.cookie })).json?.result, 'pong', 'and is signed in to the app as well');
same([(await post('login', { email: 'ada@example.com' })).status, (await post('login', { password: 'x' })).status], [422, 422], 'both fields are needed');
const wrong = await post('login', { email: 'ada@example.com', password: 'wrong' }), nobody = await post('login', { email: 'nobody@example.com', password: 'wrong' });
same([wrong.status, wrong.json, nobody.status], [401, nobody.json, 401], 'a wrong password and no such account look the same');
same((await post('login', { email: 'mia@example.com', password: 'the right one' })).status, 403, 'a member is no administrator');
for (const a of ['login', 'logout', 'dev-login']) same((await ask(s, API + a, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' })).status, 403, `${a} needs its header`);
const off = await post('logout', {}, ok.cookie);
same([off.status, off.json, (await get('schema', ok.cookie)).status], [200, { ok: true }, 401], 'signing out');
same([(await post('dev-login', {})).status, (await post('dev-login', { id: 2 })).status, (await post('dev-login', { id: 77 })).status], [422, 403, 403], 'one-click sign-in wants an administrator');
same((await post('dev-login', { id: '3' })).json, { ok: true, user: { id: 3, name: 'Olga', email: 'olga@example.com', role: 'Owner' } }, 'and gives one');
const signedIn = await enter('olga@example.com');
await sql("UPDATE users SET password_hash = password_hash || 'x' WHERE id = 3");
same((await get('schema', signedIn)).status, 401, 'another password ends the session');
await sql("UPDATE users SET role = 'member' WHERE id = 1");
const out = await get('schema', ada);
same([out.status, out.json], [403, { ok: false, error: out.json?.error }], 'who is no administrator any more is out at once');
const forbidden = await ask(s, '/_lyn/admin', { cookie: ada });
const reason = forbidden.text.match(/<p>(.*)<\/p>/)?.[1];
same([forbidden.status, forbidden.text === fill('admin-forbidden.html', { ...values(''), __REASON__: reason })], [403, true], 'and is told on the shared page');
await sql("UPDATE users SET role = 'admin' WHERE id = 1");
await s.stop(); // (ten sign-ins a minute are the most)
s = await serve(dir);
ada = await enter('ada@example.com');

// ---- Schema ----
const { json: schema } = await get('schema', ada);
same([schema.title, schema.prefix, schema.rpcPath, schema.mode, schema.loggedIn, schema.loginAvailable, schema.framework.id], ['Tea & Co Admin', '/_lyn/admin', '/_lyn/rpc', 'dev-loopback', true, true, 'lyn-pascal'], 'the console itself');
const wanted = [...new Set([...ui('admin.html').matchAll(/\bT\('(\w+)'/g)].map(m => m[1]))].sort();
check(wanted.length > 5 && wanted.every(k => schema.text[k]), 'every text the page asks for', wanted.filter(k => !schema.text[k]));
const item = title => schema.items.find(i => i.title === title), param = (title, name) => item(title)?.params.find(p => p.name === name);
same(schema.items.map(i => i.id).sort(), ['admin_rpc:broken', 'admin_rpc:for_keepers', 'admin_rpc:invoice_stats', 'admin_rpc:refund', 'admin_rpc:slowly', 'endpoint:DELETE:/admin/orders/{id}', 'endpoint:GET:/api/admin/teas', 'endpoint:POST:/api/admin/teas/{sku}', 'registered:cache.clear', 'rpc:admin_ping', 'rpc:restock'],
  'what is shown: @Admin, the names and addresses of administrators, LynAdminRegister; nothing hidden or public');
same([schema.counts.total, schema.counts.endpoints, schema.counts.rpcs, schema.counts.adminRpcs, Object.values(schema.counts.byType).reduce((a, b) => a + b, 0)], [11, 3, 2, 6, 11], 'the counts');
same([schema.groups[0].name, schema.groups[0].slug, schema.groups[0].icon, schema.groups[0].order, schema.groups[0].description], ['Shop', 'shop', 'box', 1, 'What is sold'], 'LynAdminGroup comes first');
const teas = item('Teas');
same([teas.kind, teas.type, teas.method, teas.path, teas.columns, teas.autoLoad, teas.submitLabel, teas.discovery, teas.description, teas.source, teas.icon], ['endpoint', 'table', 'GET', '/api/admin/teas', ['sku', 'name'], true, 'Load', 'attribute', 'Every tea of the shop', 'ui/admin/Actions.lynpa:8', 'box'], 'an endpoint with @Admin');
same(param('Teas', 'sort'), { name: 'sort', label: 'Sort', valueType: 'string', input: 'select', source: 'query', required: false, nullable: true, default: null, placeholder: '', help: '', options: [{ value: 'name', label: 'Name' }, { value: 'stock', label: 'In stock' }], min: null, max: null, step: null, rows: 3 }, 'a field with a choice');
same(item('Change a tea').params.map(p => [p.name, p.valueType, p.input, p.source, p.required]), [['sku', 'string', 'text', 'path', true], ['stock', 'int', 'number', 'body', true], ['note', 'string', 'textarea', 'body', false], ['active', 'bool', 'checkbox', 'body', false]], 'its fields');
same([item('Change a tea').placeholders, param('Change a tea', 'stock').min], [['sku'], '0'], 'the placeholders and limits');
same(item('Refund').params.map(p => [p.name, p.valueType, p.input, p.source, p.required]), [['invoice_id', 'int', 'number', 'arg', true], ['amount', 'float', 'number', 'arg', true], ['reason', 'string', 'textarea', 'arg', true], ['notify', 'bool', 'checkbox', 'arg', false]], 'the parameters of a function');
same([item('Refund').confirm, item('Refund').submitLabel, item('Refund').ability, item('Refund').danger], ['Refund it?', 'Refund', 'billing.refund', false], 'what @Admin says');
const order = schema.items.find(i => i.method === 'DELETE');
same([order.discovery, order.type, order.danger, order.group, order.ability, order.confirm, order.attributes.includes("@Auth('admin')")], ['convention', 'action', true, 'Orders', 'admin', 'Are you sure you want to run Delete Order?', true], 'one without @Admin gets what its name and address say');
same([item('Empty the cache').discovery, item('Empty the cache').params.map(p => [p.name, p.valueType, p.default, p.placeholder])], ['registered', [['tag', 'string', null, 'all'], ['limit', 'int', 5, ''], ['dry_run', 'bool', false, '']]], 'LynAdminRegister');
same([item('Invoice Stats').autoLoad, item('Restock').fn, item('Restock').kind], [false, 'restock', 'rpc'], 'autoLoad=false, and the name the page calls');

// ---- Invoke ----
const ran = await invoke(item('Refund').id, { invoice_id: 7, amount: 12.5, reason: 'broken' }, ada);
same([ran.status, ran.json.ok, ran.json.status, ran.json.result, typeof ran.json.durationMs], [200, true, 200, { invoice_id: 7, amount: 12.5, reason: 'broken', notify: false }, 'number'], 'a function with named values');
const missing = await invoke(item('Refund').id, { invoice_id: '', amount: 'much', notify: 'yes' }, ada);
same([missing.status, missing.json.ok, missing.json.status, Object.keys(missing.json.errors).sort(), missing.json.errors.invoice_id], [422, false, 422, ['amount', 'invoice_id', 'notify', 'reason'], ['Invoice Id is required']], 'what is missing or wrong, by field');
same((await invoke(teas.id, { q: 'enc' }, ada)).json.result, [{ sku: 'sencha', name: 'Sencha', stock: 8 }], 'a GET endpoint gets its query');
same((await invoke(item('Change a tea').id, { sku: 'a b/c', stock: 4, active: true }, ada)).json.result, { sku: 'a b/c', stock: 4, active: true }, 'a POST endpoint its address and body');
const tooMany = await invoke(item('Change a tea').id, { sku: 'x', stock: 400 }, ada);
same([tooMany.status, tooMany.json.errors], [422, { stock: ['At most 100'] }], 'what an endpoint finds stands beside its field');
same((await invoke(order.id, { id: '12' }, ada)).json.result, { gone: '12' }, 'an address with :id');
const reg = await invoke('registered:cache.clear', { tag: 'pages' }, ada);
same(reg.json.result, { got: { tag: 'pages', limit: 5, dry_run: false } }, 'a registered function');
same([(await invoke('registered:cache.clear', { tag: 'bad' }, ada)).json.errors, (await invoke('registered:cache.clear', { tag: 'worse' }, ada)).status], [{ tag: ['No such tag'] }, 409], 'and its errors');
same([(await invoke(item('Restock').id, { sku: 'assam', count: 3 }, ada)).json.result, (await rpc(s, 'restock', { sku: 'assam', count: 4 }, { cookie: ada })).json?.result], ['assam +3', 'assam +4'], 'a function of the browser, here and at /_lyn/rpc with names');
same([(await rpc(s, 'plain_one', { a: 1 }, { cookie: ada })).status, (await rpc(s, 'refund', [1, 1, 'x'], { cookie: ada })).status], [422, 404], 'names only where the function has them, and what is only for the console is no function of the browser');
same([(await post('invoke', {}, ada)).status, (await invoke('rpc:plain_one', {}, ada)).status, (await invoke('admin_rpc:not_shown', {}, ada)).status, (await post('invoke', { fn: 'plain_one', args: {} }, ada)).status], [400, 404, 404, 400], 'only what is shown can be run');
const broke = await invoke(item('Is broken').id, {}, ada);
check(broke.status === 500 && !/S3cr|hunter2/.test(broke.text), 'what went wrong, without its secrets', broke.text);
const slow = []; for (let i = 0; i < 3; i++) slow.push(await invoke(item('Slowly').id, {}, ada));
same([slow.map(r => r.status), Number(slow[2].headers['retry-after']) > 0], [[200, 200, 429], true], '@RateLimit counts here too');

// ---- An account that isn't an administrator's ----
same((await post('login', { email: 'ops@example.com', password: 'the right one' })).status, 403, 'who only holds admin.access signs in at the app');
const ops = (await rpc(s, 'sign_in', [4])).cookie;
const his = (await get('schema', ops)).json;
same([his.items.some(i => i.title === 'For keepers'), his.items.some(i => i.title === 'Refund'), his.items.some(i => i.title === 'Restock'), his.items.some(i => i.title === 'Teas'), his.items.some(i => i.title === 'Slowly')], [true, false, false, false, false], 'with admin.access an account sees what it may use');
same([(await invoke('admin_rpc:for_keepers', {}, ops)).json.result, (await invoke(item('Refund').id, {}, ops)).status, (await invoke(item('Restock').id, {}, ops)).status, (await invoke(item('Slowly').id, {}, ops)).status], [7, 403, 403, 403], 'and runs only that');

// ---- Access Control ----
const { json: rbac } = await get('rbac', ada);
same(Object.keys(rbac.users[0]), ['id', 'name', 'email', 'role'], 'accounts without anything else of their row');
const perm = key => rbac.permissions.find(p => p.key === key);
same([perm('teas.view')?.category, perm('teas.view')?.sources.map(x => [x.kind, x.file]).sort()], ['Shop', [['component_attr', 'ui/admin/Actions.lynpa'], ['component_body', 'ui/pages/Index.lynpa']]], 'where a permission is asked for');
same([perm('teas.edit')?.sources[0]?.kind, perm('teas.edit')?.label], ['jsx_tag', 'Teas — Edit'], 'in a tag');
const role = (body, who = ada) => post('rbac/roles', body, who), group = (body, who = ada) => post('rbac/groups', body, who);
const made = await role({ name: 'Sprint Auditor', description: 'Reads', permissions: ['teas.view', 'TEAS.VIEW ', 'reports.*'] });
same([made.status, made.json?.role?.slug, made.json?.role?.permissions, made.json?.role?.permissionCount], [200, 'sprint-auditor', ['reports.*', 'teas.view'], 2], 'a new role');
const rid = made.json?.role?.id;
same([(await role({ name: 'Sprint auditor' })).status, (await role({ name: ' ' })).status, (await role({ id: 999, name: 'x' })).status, (await role({ name: 'x', permissions: ['a b'] })).status], [422, 422, 422, 422], "what can't be a role");
const big = (await role({ name: 'Big', permissions: ['teas.*'] })).json.role;
const g1 = await group({ name: 'Night Shift', roleIds: [rid], memberIds: ['2'] });
same([g1.status, g1.json?.group?.roleIds, g1.json?.group?.memberIds.map(String), g1.json?.group?.effectivePermissions], [200, [rid], ['2'], ['reports.*', 'teas.view']], 'a group');
const looked = (await get('rbac/inspect?userId=2&check=teas.view', ada)).json;
same([looked?.user?.name, looked?.permissions.includes('teas.view'), looked?.check], ['Mia', true, { key: 'teas.view', allowed: true }], 'what somebody may do, and why');
same((await get('rbac/inspect', ada)).status >= 400, true, 'whose?');
const custom = await post('rbac/permissions', { key: ' Billing.Export_Invoices ', category: 'Money' }, ada);
same([custom.json?.permission?.key, custom.json?.permission?.label, custom.json?.permission?.category, custom.json?.permission?.isCustom], ['billing.export_invoices', 'Billing — Export Invoices', 'Money', true], 'a permission of its own');
for (const key of ['', 'has space', '*', '.x', 'a|b', '<b>', 'x'.repeat(200)]) same((await post('rbac/permissions', { key }, ada)).status, 422, `no permission: ${key.slice(0, 12) || 'nothing'}`);
same([(await send('DELETE', 'rbac/permissions', { key: 'billing.export_invoices' }, ada)).json, (await send('DELETE', 'rbac/permissions', { key: 'teas.view' }, ada)).json], [{ ok: true, deleted: true }, { ok: true, deleted: false }], 'only what was made here can be removed');
// Ops holds admin.rbac, teas.view and admin.access, and no more
same((await role({ name: 'Mine', permissions: ['teas.view'] }, ops)).status, 200, 'with admin.rbac an account hands out what it holds');
for (const [what, r] of [['everything', role({ name: 'All', permissions: ['*'] }, ops)], ['a pattern', role({ name: 'Up', permissions: ['teas.*'] }, ops)], ['taking away what it lacks', role({ id: big.id, name: 'Big', permissions: [] }, ops)], ['deleting such a role', send('DELETE', 'rbac/roles', { id: big.id }, ops)],
  ['a group with one', group({ name: 'Us', roleIds: [big.id], memberIds: ['4'] }, ops)], ['a group that has one', group({ id: g1.json?.group?.id, name: 'N', roleIds: [], memberIds: [] }, ops)], ['a permission of its own', post('rbac/permissions', { key: 'admin.all' }, ops)]]) same((await r).status, 403, `but not ${what}`);
same([(await send('DELETE', 'rbac/groups', { id: g1.json?.group?.id }, ada)).json, (await send('DELETE', 'rbac/groups', { id: g1.json?.group?.id }, ada)).json, (await send('DELETE', 'rbac/roles', { id: rid }, ada)).json, (await send('DELETE', `rbac/roles?id=${big.id}`, {}, ada)).json, (await send('DELETE', 'rbac/roles', {}, ada)).status, (await send('DELETE', 'rbac/groups', {}, ada)).status],
  [{ ok: true, deleted: true }, { ok: true, deleted: false }, { ok: true, deleted: true }, { ok: true, deleted: true }, 400, 400], 'deleting');

// ---- Docs ----
const { json: docs } = await get('docs', ada);
same(docs.sections.map(x => x.id), ['quickstart', 'discovery', 'attributes', 'groups', 'types', 'fields', 'csv', 'rbac', 'security'], 'the Docs tab has its nine sections');
const known = /^(icon:[\w-]+:\d+|copy|prefix|rpcPath|mode|count:(total|endpoints|groups|rpcsAll)|widget:discoveryRows)$/;
for (const x of docs.sections) {
  const odd = [...x.html.matchAll(/\{\{([^{}]*)\}\}/g)].map(m => m[1]).filter(t => !known.test(t));
  check(!odd.length && !/<\?php|#\[|\$this|-&gt;query\(|\bfunc \w+\(ctx/.test(x.html), `${x.id} is about Pascal, with the page's own tokens`, odd);
}
const samples = {};
for (const { html } of docs.sections)
  for (const [, code] of html.matchAll(/<pre>([^]*?)<\/pre>/g)) {
    const text = code.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#x27;|&#0?39;/g, "'").replace(/&amp;/g, '&'), file = /^\/\/ ((?:app|ui)\/\S+)\n/.exec(text)?.[1];
    if (file) samples[file] = (samples[file] ?? '') + text;
  }
check(Object.keys(samples).length >= 5, 'the files in the Docs tab', Object.keys(samples));
const compiled = await run(['check', app('admin-docs', { 'ui/pages/Index.lynpa': view('Index', '', '  Result := (<p>x</p>);', "// @Page('/')"), ...samples })]);
same([compiled.code, compiled.code ? compiled.out : ''], [0, ''], 'they compile');
const tries = [];
for (let i = 0; i < 12; i++) tries.push(await post('login', { email: 'ada@example.com', password: `guess ${i}` }));
same([tries.at(-1).status, Number(tries.at(-1).headers['retry-after']) > 0], [429, true], 'guessing passwords is slowed down');
await s.stop();

// ---- LYN_ADMIN_PASSWORD, and a live site ----
const LIVE = { APP_KEY: 'zq8f3nVx0LwT7pRk2HsYb5JcEu9GmDa1', APP_ENV: 'production' };
const HASH = (await sql('SELECT password_hash FROM users WHERE id = 1')).out.trim();
for (const [what, env, who, password] of [['LYN_ADMIN_PASSWORD', { LYN_ADMIN_PASSWORD: 'the operator', LYN_ADMIN_EMAIL: 'Boss@Example.com' }, 'boss@example.com', 'the operator'], ['LYN_ADMIN_PASSWORD_HASH', { LYN_ADMIN_PASSWORD_HASH: HASH, LYN_ADMIN_USER: 'root' }, 'root', 'the right one'], ['the name when there is none', { LYN_ADMIN_PASSWORD: 'xyzzy-long' }, 'admin', 'xyzzy-long']]) {
  s = await serve(dir, { env: { ...LIVE, ...env } });
  const r = await post('login', { email: who, password });
  same([r.status, r.json?.user?.role, (await get('schema', r.cookie)).json?.mode], [200, 'admin', 'guarded'], `${what} opens the console`);
  same([(await post('login', { email: who, password: `${password}!` })).status, (await post('login', { email: 'ada@example.com', password: 'the right one' })).status, (await get('schema')).status], [401, 401, 401], 'nothing else signs in there');
  same([(await get('schema', r.cookie)).json?.studioUrl, (await post('dev-login', { id: 1 })).status, (await get('schema', r.cookie, { Host: 'any.example' })).status], [null, 403, 200], 'no Studio, no one-click sign-in, any Host');
  same(JSON.parse((await ask(s, '/_lyn/admin/login')).text.match(/const LOGIN = (.*);/)[1]), { studioUrl: null, devAccounts: [] }, 'and its sign-in page names nobody');
  same((await rpc(s, 'admin_ping', [], { cookie: r.cookie })).status, 401, 'it is no account of the app');
  await post('logout', {}, r.cookie);
  same((await get('schema', r.cookie)).status, 401, 'signed out');
  await s.stop();
}
s = await serve(dir, { env: { ...LIVE, LYN_ADMIN_HOSTS: 'admin.example' } });
same([(await get('schema', '', { Host: 'www.example' })).status, (await get('schema', '', { Host: 'admin.example' })).status, (await ask(s, '/_lyn/admin', { headers: { Host: 'admin.example' } })).status], [403, 401, 200], 'LYN_ADMIN_HOSTS on a live site');
await s.stop();

// ---- An app without accounts ----
const bare = app('bare', { 'ui/pages/Index.lynpa': view('Index', '', '  Result := (<p>x</p>);', "// @Page('/')"), 'ui/Actions.lynpa': "// @Admin(title='One')\nfunction one: TLynVal;\nbegin\n  Result := LynInt(1);\nend;\n" }, { name: undefined, admin: { title: 'My <Console>' } });
s = await serve(bare);
let r = (await get('schema')).json;
same([r?.title, r?.user, r?.loggedIn, r?.loginAvailable, r?.items.map(i => i.title), r?.groups.map(g => g.name)], ['My <Console>', null, false, false, ['One'], ['General']], 'without accounts the console is open to this computer, while developing');
same((await invoke(r.items[0].id, {})).json?.result, 1, 'and runs what is in it');
same((await post('login', { email: 'a', password: 'b' })).status, 400, 'there is nothing to sign in to');
await get('rbac');
same((await run(['-batch', path.join(bare, 'database/app.sqlite'), "SELECT COUNT(*) FROM sqlite_master WHERE name LIKE '_lyn_role%' OR name LIKE '_lyn_user_group%' OR name LIKE '_lyn_perm%'"], { bin: 'sqlite3' })).out.trim(), '0', 'reading makes no tables');
await s.stop();
s = await serve(bare, { env: LIVE });
same([(await ask(s, '/_lyn/admin')).status, (await get('schema')).status, (await ask(s, '/_lyn/admin')).text.includes('LYN_ADMIN_PASSWORD_HASH')], [403, 403, true], 'on a live site it stays shut, and says what it needs');
await s.stop();

// ---- Accounts that can't be read: nobody comes in, the developer neither ----
const file = path.join(dir, 'database/app.sqlite');
const root = Number((await run(['-batch', file, '.timeout 5000', "SELECT rootpage FROM sqlite_master WHERE name = 'users'; PRAGMA wal_checkpoint(TRUNCATE);"], { bin: 'sqlite3' })).out.split('\n')[0]);
const whole = fs.readFileSync(file), size = whole.readUInt16BE(16) === 1 ? 65536 : whole.readUInt16BE(16);
s = await serve(dir);
const was = await enter('ada@example.com');
same((await get('schema', was)).status, 200, 'with a healthy database the administrator is in');
fs.writeFileSync(file, Buffer.from(whole).fill(0xff, (root - 1) * size, root * size));
await s.stop();
fs.rmSync(file + '-wal', { force: true }); fs.rmSync(file + '-shm', { force: true });
fs.writeFileSync(file, Buffer.from(whole).fill(0xff, (root - 1) * size, root * size));
fs.writeFileSync(path.join(dir, 'app/boot.pas'), 'unit boot;\n{$mode objfpc}{$H+}\ninterface\nprocedure BootstrapInit;\nimplementation\nprocedure BootstrapInit;\nbegin\nend;\nend.\n');
s = await serve(dir);
for (const [name, r] of Object.entries({ schema: await get('schema', was), docs: await get('docs', was), rbac: await get('rbac', was), invoke: await post('invoke', { id: 'x' }, was), login: await post('login', { email: 'ada@example.com', password: 'the right one' }), 'dev-login': await post('dev-login', { id: '1' }) }))
  same([r.status, r.json?.ok, /not a database|malformed|disk image|sqlite/i.test(r.text)], [503, false, false], `accounts that can't be read: ${name} is closed, and says why without the driver's message`) || console.log(r.text.slice(0, 200));
same((await ask(s, '/_lyn/admin', { cookie: was })).status, 403, 'the page too');
await s.stop();
done('Admin');
