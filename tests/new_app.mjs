// A new app works from the first command: what `lynpa new` and `make:crud` print is done here, word by word, and then a
// visitor signs up. Also the names of new files, unknown options, and folders without an app.
// node tests/new_app.mjs
import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { ask, check, done, LYNPA, open as browse, rpc as call, run, same, serve, TMP } from './lib.mjs';

const rpc = (s, fn, args, cookie = '') => call(s, fn, args, { cookie });

const EXT = '.lynpa', at = path.join(TMP, 'new app'); // (a blank in it, so that every printed path needs its quotes)
fs.rmSync(at, { recursive: true, force: true });
fs.mkdirSync(at, { recursive: true });
const sh = (command, cwd = at, env = {}) => { const r = spawnSync('sh', ['-c', command], { cwd, env: { ...process.env, ...env }, encoding: 'utf8', timeout: 300000 }); return { code: r.status, out: r.stdout + r.stderr }; };
/** The lines that a command says to type */
const steps = out => out.split('\n').filter(l => l.startsWith('  ') && !l.includes('UPDATE ')).map(l => l.trim());
const files = dir => fs.readdirSync(dir, { recursive: true }).filter(f => !f.startsWith('.lyn-cache') && fs.statSync(path.join(dir, f)).isFile()).sort();
const json = r => r.json ?? r.text;
const API = '';

// ---------------------------------------------------------------------------------------------------------------------
// The four presets: every printed step works
// ---------------------------------------------------------------------------------------------------------------------
const COMMON = ['.env', '.gitignore', 'app/boot.pas', 'database/migrations/.gitkeep', 'lyn.json', 'public/.gitkeep'];
const PAGES = ['ui/components/.gitkeep', 'ui/pages/Index'];
const SIGN_IN = ['ui/pages/Dashboard', 'ui/pages/Login', 'ui/pages/Register'];
const HAS = {
  default: [...COMMON, ...PAGES, ...SIGN_IN], minimal: [...COMMON, ...PAGES, 'ui/pages/Layout'], api: [...COMMON, 'ui/api/Health', 'ui/api/Items'],
  saas: [...COMMON, ...PAGES, ...SIGN_IN, 'ui/pages/Projects', 'ui/pages/Settings'],
};
for (const [preset, args] of Object.entries({ default: '', minimal: ' --minimal', api: ' --preset=api', saas: ' --saas' })) {
  const name = `it's ${preset}`, dir = path.join(at, name), made = await run(['new', name, ...args.split(' ').filter(Boolean)], { cwd: at });
  check(made.code === 0, `new${args}`, made.out);
  same(files(dir), HAS[preset].map(f => f.startsWith('ui/') && !f.endsWith('.gitkeep') ? f + EXT : f).sort(), `new${args}: its files`);
  same(fs.statSync(path.join(dir, '.env')).mode & 0o777, 0o600, `new${args}: only you read .env`);
  const todo = steps(made.out), sign = ['default', 'saas'].includes(preset);
  same([todo.length, todo[0], todo.at(-1).endsWith(' dev')], [2, `cd 'it'\\''s ${preset}'`, true], `new${args}: the steps`);
  const before = sh(todo.slice(0, -1).join(' && '));
  check(before.code === 0, `new${args}: the steps before the last one work as printed`, before.out);
  const checked = sh(`${todo[0]} && ${todo.at(-1).replace(/ dev$/, ' check')}`);
  check(checked.code === 0, `new${args}: no mistakes`, checked.out);
  const s = await serve(dir);
  const first = await ask(s, preset === 'api' ? '/api/health' : '/');
  same(first.status, 200, `new${args}: the address that it names answers`);
  if (preset !== 'api') check(/<title>It S [A-Z]/.test(first.text), `new${args}: the page has the app's name`, first.text.slice(0, 300));
  else {
    const post = body => ask(s, '/api/items', { method: 'POST', body, headers: { 'Content-Type': 'application/json' } });
    same([(await post('{"title":"Tea"}')).status, (await post('{}')).status], [201, 422], 'api: a POST, and one without a title');
  }
  same((await ask(s, '/nowhere')).status, 404, `new${args}: a wrong address`);
  if (sign) await signing(s, preset);
  await s.stop();
  const git = sh('git init -q && git add -A && git status --porcelain', dir);
  check(!/\.env|cache|sqlite|storage/.test(git.out), `new${args}: git takes only the app`, git.out);
}

/** Signing up, in and out, and who sees what */
async function signing(s, preset) {
  for (const p of ['/dashboard', ...(preset === 'saas' ? ['/projects', '/settings'] : [])]) {
    const r = await ask(s, p);
    same([r.status, r.headers.location], [302, '/login'], `${preset}: ${p} needs a sign-in`);
  }
  for (const [why, given] of Object.entries({ 'a short password': ['Ann', 'ann@example.com', 'short12'], 'no address': ['Ann', 'ann', 'long enough'], 'no name': ['', 'ann@example.com', 'long enough'] }))
    { const r = await rpc(s, `${'sign_up'}`, given); check(r.status === 422 && !/lyn_session=\w/.test(r.cookie), `${preset}: signing up with ${why}`, r.text); }
  const ann = await rpc(s, `${'sign_up'}`, ['Ann', 'Ann@example.com', 'long enough']);
  check(json(ann).result === '/dashboard' && ann.cookie, `${preset}: signing up`, ann.text);
  const twice = await rpc(s, `${'sign_up'}`, ['Eve', 'ann@example.com', 'another one']);
  check(twice.status === 422 && twice.text.includes('already'), `${preset}: an address has one account, whatever its capitals`, twice.text);
  const board = await ask(s, '/dashboard', { headers: { Cookie: ann.cookie } });
  check(board.status === 200 && board.text.includes('Hello, Ann'), `${preset}: the dashboard`, board.text.slice(0, 300));
  const wrong = await rpc(s, `${API}sign_in`, ['ann@example.com', 'long enoughx']), nobody = await rpc(s, `${API}sign_in`, ['bob@example.com', 'long enoughx']);
  same([wrong.status, json(wrong).error], [401, json(nobody).error], `${preset}: a wrong password and no account are told the same`);
  if (preset === 'saas') await projects(s, ann.cookie);
  await rpc(s, `${API}sign_out`, [], ann.cookie);
  same((await ask(s, '/dashboard', { headers: { Cookie: ann.cookie } })).status, 302, `${preset}: signed out`);
  const again = await rpc(s, `${API}sign_in`, ['ann@example.com', 'long enough']);
  check(json(again).result === '/dashboard' && again.cookie, `${preset}: signed in again`, again.text);
  let limited = 0;
  for (let i = 0; i < 12; i++) limited += (await rpc(s, `${API}sign_in`, ['ann@example.com', `guess ${i}`])).status === 429;
  check(limited > 0, `${preset}: the tries are counted`);
}

async function projects(s, ann) {
  for (const [fn, args] of [['add_project', ['x', 'pro']], ['fetch_projects', []]]) same((await rpc(s, fn, args)).status, 401, `saas: ${fn} needs a sign-in`);
  const bob = (await rpc(s, 'sign_up', ['Bob', 'bob@example.com', 'long enough'])).cookie;
  same(json(await rpc(s, 'add_project', ['Secret plan', 'pro'], ann)).result.items.map(p => p.name), ['Secret plan'], 'saas: a project');
  same(json(await rpc(s, 'add_project', [' ', 'pro'], ann)).result.ok, false, 'saas: a project without a name');
  check(!(await ask(s, '/projects', { headers: { Cookie: bob } })).text.includes('Secret plan'), "saas: nobody sees another's projects");
  same(json(await rpc(s, 'fetch_projects', [], bob)).result, [], 'saas: nor asks for them');
  check((await ask(s, '/projects', { headers: { Cookie: ann } })).text.includes('Secret plan'), 'saas: its owner does');
  check((await ask(s, '/settings', { headers: { Cookie: ann } })).text.includes('ann@example.com'), 'saas: the settings');
}

// The form in a browser says what is wrong
const shop = path.join(at, "it's default");
{
  const s = await serve(shop), p = await browse(s, '/login');
  await p.type('input[name=email]', 'ann@example.com');
  await p.type('input[name=password]', 'not this one');
  await p.submit('form');
  await p.until(() => p.find('[role=alert]')?.textContent === 'Invalid email or password.', 'the form says that the password is wrong');
  same(p.errors, [], 'the form says that the password is wrong');
  p.close();
  const up = await browse(s, '/register');
  for (const [name, value] of [['name', 'Dee'], ['email', 'dee@example.com'], ['password', 'short']]) await up.type(`input[name=${name}]`, value);
  await up.submit('form');
  await up.until(() => /password/i.test(up.find('[role=alert]')?.textContent || ''), 'signing up says that the password is too short');
  await up.type('input[name=password]', 'long enough');
  await up.submit('form');
  await up.until(() => up.jar.lyn_session || Object.keys(up.jar).length, 'and then signs up');
  same([up.errors, (await ask(s, '/dashboard', { headers: { Cookie: Object.entries(up.jar).map(c => c.join('=')).join('; ') } })).text.includes('Hello, Dee')], [[], true], 'signing up in the form');
  up.close();
  await s.stop();
}

// ---------------------------------------------------------------------------------------------------------------------
// make:crud ends in a page that works
// ---------------------------------------------------------------------------------------------------------------------
const crud = await run(['make:crud', 'Product', '--fields=name:string,price:float'], { cwd: shop });
check(crud.code === 0 && crud.out.includes('/products'), 'make:crud', crud.out);
const todo = steps(crud.out);
same([todo.length, todo[0].endsWith(' migrate'), todo[1].endsWith(' dev')], [2, true, true], 'make:crud: the steps');
check(sh(todo[0], shop).code === 0, 'make:crud: its migration runs as printed');
const sql = fs.readdirSync(path.join(shop, 'database/migrations')).find(f => f.endsWith('_create_products.sql'));
check(/"name" TEXT[^]*"price" REAL/.test(fs.readFileSync(path.join(shop, 'database/migrations', sql), 'utf8')), 'make:crud: the table has the fields');
const users = await run(['make:crud', 'User'], { cwd: shop }), open = await run(['make:crud', 'Tea', 'name:string', 'grams:int', '--public'], { cwd: path.join(shop, 'ui/pages') });
check(users.code === 0 && users.out.includes('role admin') && open.code === 0 && open.out.includes('Everybody may open it'), 'make:crud says who may open the page; from a folder in the app, too', users.out + open.out);
check((await run(['migrate'], { cwd: shop })).code === 0, 'the migration of teas');
{
  const s = await serve(shop), cookie = (await rpc(s, `${'sign_up'}`, ['Cy', 'cy@example.com', 'long enough'])).cookie;
  const get = async (p, who = '') => { const r = await ask(s, p, { headers: who ? { Cookie: who } : {} }); return [r.status, r.headers.location ?? '']; };
  same([await get('/products'), await get('/users'), await get('/teas')], [[302, '/login'], [302, '/login'], [200, '']], 'signed out: only the public page');
  same([await get('/products', cookie), await get('/users', cookie)], [[200, ''], [403, '']], 'signed in: the accounts are for administrators');
  same((await rpc(s, 'products_create', ['Mug', '12'])).status, 401, 'signed out: no row is added');
  same(json(await rpc(s, 'products_create', ['Mug', '12.5'], cookie)).result?.total, 1, 'signed in: a row is added');
  same((await rpc(s, 'users_delete', ['1', 1], cookie)).status, 403, 'nobody but an administrator deletes an account');
  const role = users.out.match(/UPDATE .*/)[0].replace('you@example.com', 'cy@example.com');
  const studio = { 'X-Lyn-Studio': '1', 'Content-Type': 'application/json' };
  const ran = await ask(s, '/_lyn/studio/api/db/query', { method: 'POST', headers: studio, body: JSON.stringify({ sql: role, allowWrite: true }) });
  check(ran.status === 200, 'the printed statement runs in Studio', ran.text);
  const admin = (await rpc(s, 'sign_in', ['cy@example.com', 'long enough'])).cookie;
  same(await get('/users', admin), [200, ''], 'and then, signed in again, the page of the accounts opens');
  await s.stop();
}
const refused = {
  'an unknown type': [['Cup', 'name:strin'], 'strin'], 'a page that is there': [['Product'], '--force'], 'an unknown option': [['Cup', 'name', '--foo'], '--foo'],
  'both': [['Cup', 'name:string', '--auth', '--public'], 'not both'], 'no name': [[], 'needs a name'], 'no fields': [['Cup'], 'fields'], 'too many words': [['Cup', '.', 'x', 'y'], 'too many'],
};
const was = files(shop);
for (const [why, [args, says]] of Object.entries(refused)) { const r = await run(['make:crud', ...args], { cwd: shop }); check(r.code === 1 && r.out.includes(says), `make:crud refuses ${why}`, r.out); }
same(files(shop), was, 'and writes nothing');
await run(['make:crud', 'Cup', '--fields=name:string', '--auth'], { cwd: shop });
const waits = await run(['make:crud', 'Cup', '--fields=name:string', '--force'], { cwd: shop });
check(waits.code === 1 && waits.out.includes("hasn't run yet"), 'make:crud: its migration has to run first', waits.out);
check(fs.readFileSync(path.join(shop, `ui/pages/cups${EXT}`), 'utf8').includes('// @Auth\n'), 'make:crud --auth');
const bare = path.join(at, "it's minimal"), alone = await run(['make:crud', 'Cup', 'name:string'], { cwd: bare });
check(alone.code === 0 && alone.out.includes('no page /login'), 'make:crud in an app without a sign-in says so', alone.out);

// ---------------------------------------------------------------------------------------------------------------------
// Other new files, and the order of migrations
// ---------------------------------------------------------------------------------------------------------------------
const make = async (...args) => (await run(args, { cwd: bare }));
for (const a of ['zebra', 'create_notes', 'add_color', 'create_kites_table']) check((await make('make:migration', a)).code === 0, `make:migration ${a}`);
const order = fs.readdirSync(path.join(bare, 'database/migrations')).filter(f => f.endsWith('.sql')).sort();
same(order.map(f => f.slice(18, -4)), ['create_cups', 'zebra', 'create_notes', 'add_color', 'create_kites_table'], 'migrations of one second run in the order in which they were made');
check(order.every(f => /^\d{4}_\d\d_\d\d_\d{6}_/.test(f)) && Math.abs(Date.UTC(...order[0].slice(0, 10).split('_').map((n, i) => n - (i === 1)), order[0].slice(11, 13), order[0].slice(13, 15)) - Date.now()) < 180000, 'their names are in UTC', order);
fs.writeFileSync(path.join(bare, 'database/migrations/2099_12_31_235959_far.sql'), '-- up\nCREATE TABLE far (x INTEGER);\n-- down\nDROP TABLE far;\n');
await make('make:migration', 'after_it');
check(fs.existsSync(path.join(bare, 'database/migrations/2100_01_01_000000_after_it.sql')), 'a new one is later than the newest');
same([(await make('migrate:status')).out.split('\n').filter(l => l.startsWith('pending')).length, (await make('migrate')).code, (await make('migrate:status')).out.includes('pending')], [7, 0, false], 'migrate:status and migrate');
same([(await make('migrate:rollback')).out.trim(), (await make('migrate', '--back')).out.trim(), (await make('migrate:status')).out.split('\n').filter(l => l.startsWith('pending')).length, (await make('migrate')).code], ['1 migration(s) taken back', '1 migration(s) taken back', 2, 0], 'migrate:rollback, and migrate --back');
for (const a of [['make:page', 'about'], ['make:page', 'shop/price-list'], ['make:page', 'teas/[id]'], ['make:component', 'PriceTag']]) { const r = await make(...a); check(r.code === 0 && r.out.startsWith('Made ui/'), a.join(' '), r.out); }
for (const a of [['make:page', 'about'], ['make:page', '../x'], ['make:page', 'a//b'], ['make:page', 'teas/[i-d]'], ['make:page'], ['make:component', 'PriceTag'], ['make:component', 'a/b'], ['make:page', '__'], ['make:page', ''], ['make:component'], ['make:migration', '!!'], ['make:migration'], ['ui:add'], ['ui:add', 'Nothing']])
  same((await make(...a)).code, 1, `refused: ${a.join(' ')}`);
const kit = await make('ui:add', '--all'), more = await make('ui:add', '--all');
check(kit.code === 0 && kit.out.split('Made').length > 5 && more.code === 0 && more.out.split('already there').length === kit.out.split('Made').length, 'ui:add --all, also twice', kit.out + more.out);
const whole = await make('check');
check(whole.code === 0, 'all of it compiles', whole.out);
{
  const s = await serve(bare);
  same([(await ask(s, '/about')).status, (await ask(s, '/shop/price-list')).status, (await ask(s, '/teas/7')).status], [200, 200, 200], 'the new pages answer');
  await s.stop();
}
fs.chmodSync(path.join(bare, 'database/migrations'), 0o555); fs.chmodSync(path.join(bare, 'ui/pages'), 0o555);
if (process.getuid() !== 0) same([(await make('make:migration', 'x')).code, (await make('make:page', 'y')).code], [1, 1], 'a folder that nobody may write to');
fs.chmodSync(path.join(bare, 'database/migrations'), 0o755); fs.chmodSync(path.join(bare, 'ui/pages'), 0o755);

// ---------------------------------------------------------------------------------------------------------------------
// The clock and the queue
// ---------------------------------------------------------------------------------------------------------------------
same([(await make('schedule:list')).out.trim(), (await make('schedule:run')).out.trim(), (await make('queue:failed')).out.trim()], ['No scheduled tasks', 'No scheduled tasks', 'No failed jobs'], 'empty lists say so');
const boot = path.join(bare, 'app/boot.pas'), plain = fs.readFileSync(boot, 'utf8');
fs.writeFileSync(boot, `unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses SysUtils, lyn_types, lyn_db, lyn_batteries;
procedure EveryMinute;
begin
end;
procedure Never;
begin
end;
function Breaks(JobId: Int64; const Payload: TLynVal): TLynVal;
begin
  Result := LynNull;
  raise Exception.Create('It broke');
end;
procedure BootstrapInit;
begin
  LynScheduleAdd('every_minute', '* * * * *', @EveryMinute);
  LynScheduleAdd('never', '0 0 30 2 *', @Never);
  LynQueueRegister('breaks', @Breaks);
  if not LynDbInstance.HasTable('_lyn_jobs') then LynQueueDispatch('breaks', LynObj);
end;
end.
`);
const list = await make('schedule:list'), ran = await make('schedule:run');
check(list.code === 0 && /every_minute  \* \* \* \* \*/.test(list.out) && /never/.test(list.out), 'schedule:list', list.out);
check(ran.code === 0 && /1 task\(s\) run/.test(ran.out), 'schedule:run', ran.out);
await make('queue:work', '--once');
const failed = await make('queue:failed');
check(failed.code === 0 && /breaks  \d times  .*It broke/.test(failed.out), 'queue:failed', failed.out);
fs.writeFileSync(boot, plain);
check((await make('clear')).code === 0 && !fs.existsSync(path.join(bare, '.lyn-cache')) && (await make('clear')).code === 0, 'clear');
const config = JSON.parse(fs.readFileSync(path.join(bare, 'lyn.json'), 'utf8'));
fs.writeFileSync(path.join(bare, 'lyn.json'), JSON.stringify({ ...config, database: ':memory:', pages: false }));
same([(await make('make:page', 'x')).code, (await make('make:crud', 'X', 'a:int')).code], [1, 1], 'no pages folder');
fs.mkdirSync(path.join(bare, 'mine'));
fs.writeFileSync(path.join(bare, 'lyn.json'), JSON.stringify({ ...config, cache: 'mine' }));
check((await make('clear')).code === 1 && fs.existsSync(path.join(bare, 'mine')), 'clear leaves a folder with another name');
fs.writeFileSync(path.join(bare, 'lyn.json'), JSON.stringify(config));

// ---------------------------------------------------------------------------------------------------------------------
// What isn't known is refused, and a folder without an app gets nothing
// ---------------------------------------------------------------------------------------------------------------------
const empty = path.join(at, 'empty');
fs.mkdirSync(empty);
for (const c of ['check', 'serve', 'dev', 'build', 'migrate', 'migrate:status', 'list', 'make:page x', 'make:component X', 'make:migration x', 'make:crud X a:int', 'ui:add KitCard', 'schedule:run', 'queue:work']) {
  const r = await run(c.split(' '), { cwd: empty });
  check(r.code === 1 && /There is no lyn\.json in .*empty or above: .*lynpa'? new my-app makes an app/.test(r.out), `${c} without an app`, r.out);
}
same(fs.readdirSync(empty), [], 'nothing was made there');
check(/There is no nowhere/.test((await run(['check', 'nowhere'], { cwd: empty })).out) && !fs.existsSync(path.join(empty, 'nowhere')), 'a folder that is not there');
for (const a of [['nosuch'], ['new', 'x', '--blog'], ['new', 'x', '--preset=blog'], ['new', 'x', '--saas', '--api'], ['new', 'x', '--saas=1'], ['new', 'x', '--preset'], ['new', 'x', 'y'], ['new'], ['check', '--foo'], ['serve', '--port'], ['compile'], ['serve', '--port=x']]) {
  const r = await run(a, { cwd: empty });
  check(r.code === 1 && r.out.length > 10, `refused: ${a.join(' ').slice(0, 40)}`, r.out);
}
same(fs.readdirSync(empty), [], 'nothing was made there either');
const help = (await run(['help'])).out;
for (const c of 'new serve check build clear migrate migrate:rollback migrate:status make:page make:component make:migration make:crud ui:list ui:add schedule:list schedule:run queue:work queue:failed version help'.split(' ')) check(help.includes(`\n  ${c} `) || help.includes(`\n  ${c}, `) || help.includes(`, ${c}\n`), `help names ${c}`);
fs.writeFileSync(path.join(empty, 'notes.txt'), 'mine');
check((await run(['new', '.'], { cwd: empty })).out.includes("isn't empty") && !fs.existsSync(path.join(empty, 'lyn.json')), 'new in a folder with files');
fs.rmSync(path.join(empty, 'notes.txt'));
fs.mkdirSync(path.join(empty, '.git'));
const here = await run(['new', '.', '--minimal'], { cwd: empty });
check(here.code === 0 && steps(here.out).length === 1, 'new in this folder, with only .git in it: no cd', here.out);

// The plain name when it is this program on the PATH, also by a link; another program of that name isn't it
const bin = path.join(at, 'bin'), other = path.join(at, 'other');
fs.mkdirSync(bin); fs.mkdirSync(other);
fs.symlinkSync(LYNPA, path.join(bin, 'lynpa'));
fs.writeFileSync(path.join(other, 'lynpa'), '#!/bin/sh\nexit 9\n', { mode: 0o755 });
same(steps(sh('lynpa new linked --minimal', at, { PATH: `${bin}:${process.env.PATH}` }).out), ['cd linked', 'lynpa dev'], 'a link on the PATH');
check(steps(sh(`${JSON.stringify(LYNPA)} new hidden --minimal`, at, { PATH: `${other}:${bin}:${process.env.PATH}` }).out)[1].startsWith('/') || LYNPA.includes(' '), 'another lynpa comes first on the PATH');

// Moved with its cache, it builds again
fs.renameSync(path.join(at, 'linked'), path.join(at, 'moved'));
{
  const s = await serve(path.join(at, 'moved'));
  same((await ask(s, '/')).status, 200, 'an app that was moved');
  await s.stop();
}
// A port that is taken, and a folder that nobody may write to
{
  const s = await serve(path.join(at, 'moved'));
  const taken = await run(['dev', path.join(at, 'moved'), '--port', String(s.port)]);
  check(taken.code === 1 && /Port \d+ is taken.*--port/.test(taken.out), 'dev with a port that is taken ends', taken.out);
  await s.stop();
  fs.mkdirSync(path.join(at, 'closed'), { mode: 0o555 });
  if (process.getuid() !== 0) check(/can't be made: choose one/.test((await run(['new', path.join(at, 'closed/app')])).out), 'new where nobody may write');
}

// What `build` made is in production unless somebody says otherwise, and wants a key there
{
  const out = path.join(at, 'out of it'), built = await run(['build', '--out', out], { cwd: shop });
  check(built.code === 0 && built.out.includes("out of it/server' --port"), 'build', built.out);
  const bin = path.join(out, 'server'), none = { APP_ENV: '', LYN_ENV: '', APP_KEY: '' };
  const refused = await run(['--port', '9702'], { bin, env: none });
  check(refused.code !== 0 && refused.out.includes('APP_KEY') && !refused.out.includes('Listening'), 'a built app without a key does not start', refused.out);
  const env = { ...none, APP_KEY: '0123456789abcdef'.repeat(4) }, ran = await run(['migrate'], { bin, env });
  check(ran.code === 0 && ran.out.includes('create_products'), 'a built app migrates', ran.out);
  const status = await run(['migrate:status'], { bin, env });
  check(status.code === 0 && !status.out.includes('pending'), 'a built app knows what has run', status.out);
  const s = await serve(out, { bin, env });
  same([(await ask(s, '/')).status, (await ask(s, '/_lyn/studio')).status], [200, 404], 'it runs in production by default: no Studio');
  check(/<title>It S Default/.test((await ask(s, '/')).text), 'and has its name', s.log);
  await s.stop();
  const d = await serve(out, { bin, env: { ...env, APP_ENV: 'development' } });
  same((await ask(d, '/_lyn/studio')).status, 200, 'APP_ENV=development is kept');
  await d.stop();
}
// The first page of the guide and the one of the README, pasted into a new app
for (const doc of ['docs/getting-started.md', 'README.md']) {
  const page = fs.readFileSync(new URL(`../${doc}`, import.meta.url), 'utf8').match(/```pascal\n(\/\/ ui\/pages\/Index\.lynpa\n[^]*?)```/)[1];
  const pasted = path.join(at, `pasted ${path.basename(doc, '.md')}`);
  await run(['new', pasted]);
  fs.writeFileSync(path.join(pasted, 'ui/pages/Index.lynpa'), page);
  const checked = await run(['check', pasted]), s = await serve(pasted);
  const first = await ask(s, '/'), order = json(await rpc(s, 'order_tickets', [3]));
  same([checked.code, first.status, /<title>Tickets/.test(first.text), order.result], [0, 200, true, 'Ordered: 3'], `${doc}: its first page works in a new app`);
  await s.stop();
}
done('A new app');
