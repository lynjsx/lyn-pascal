// The lynpa command: new apps of every kind, check, dev with changes and errors, build, migrations, the queue and the schedule.
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { app, serve, open, rpc, ask, run, check, same, done, view, sleep, TMP, ROOT, LYNPA } from './lib.mjs';

const text = f => fs.readFileSync(f, 'utf8');
const until = async (f, ms = 60000) => { for (const t = Date.now(); Date.now() - t < ms;) { if (await f()) return true; await sleep(60); } return false; };
const sqlite = (db, sql) => run([db, sql], { bin: 'sqlite3' });

// ---- Options ----
for (const [args, says] of [[['nonsense'], /nonsense/], [['serve', '--prot=1'], /--prot/], [['serve', '--port=99999'], /port/i], [['serve', '--port=x'], /port/i], [['new'], /needs a name/], [['check', path.join(TMP, 'nowhere')], /nowhere/]]) {
  const r = await run(args);
  check(r.code !== 0 && says.test(r.out), `lynpa ${args.join(' ')}`.replace(TMP, '...'), r.out.slice(0, 300));
}
const version = text(path.join(ROOT, 'src/Config/lyn_config.pas')).match(/LYN_VERSION = '([^']+)'/)[1];
check((await run(['version'])).out.startsWith(`lyn-pascal ${version}`), 'lynpa version');

// ---- However lynpa is started, it finds the framework: by its name through PATH, and through links to it ----
// (from a folder outside the repository, where it would be found by chance)
const outside = fs.mkdtempSync(path.join(os.tmpdir(), 'lynpa-path-'));
const small = app('by-name', { 'ui/pages/Index.lynpa': view('Index', '', '  Result := <h1>Hello</h1>;') });
fs.symlinkSync(LYNPA, path.join(outside, 'whole'));
fs.symlinkSync('whole', path.join(outside, 'lynpa'));
for (const [how, bin, PATH] of [['its name', 'lynpa', path.dirname(LYNPA)], ['its name, where PATH has a link', 'lynpa', outside], ['a link to a link', path.join(outside, 'lynpa'), '']]) {
  const r = await run(['check', small], { bin, cwd: outside, env: { PATH: `${PATH}:${process.env.PATH}`, LYN_PASCAL_ROOT: '' } });
  check(r.code === 0 && / 0 problems/.test(r.out), `lynpa started by ${how}`, r.out);
}
fs.rmSync(outside, { recursive: true, force: true });

// ---- lynpa new ----
const fresh = name => { const d = path.join(TMP, name); fs.rmSync(d, { recursive: true, force: true }); return d; };
const keys = new Set();
for (const preset of ['default', 'minimal', 'api', 'saas']) {
  const dir = fresh(`new-${preset}`);
  const made = await run(['new', dir, ...(preset === 'default' ? [] : [`--${preset}`])]);
  check(made.code === 0, `lynpa new --${preset}`, made.out);
  const env = text(path.join(dir, '.env'));
  keys.add(/APP_KEY=(\w{64})/.exec(env)?.[1]);
  same(fs.statSync(path.join(dir, '.env')).mode & 0o777, 0o600, `H-30: only its owner reads .env (${preset})`);
  check(/^\/?\.env$/m.test(text(path.join(dir, '.gitignore'))), `H-34: git leaves .env out (${preset})`);
  const c = await run(['check', dir]);
  check(c.code === 0 && / 0 problems/.test(c.out), `lynpa check (${preset})`, c.out);
}
check(keys.size === 4 && !keys.has(undefined), 'every new app has a key of its own');
const again = await run(['new', path.join(TMP, 'new-default')]);
check(again.code !== 0 && /empty/.test(again.out), 'a folder with files in it is left alone', again.out);

// ---- A new app: sign up, sign out, sign in ----
for (const preset of ['default', 'saas']) {
  const s = await serve(path.join(TMP, `new-${preset}`));
  const p = await open(s, '/');
  check(p.status === 200 && p.errors.length === 0, `the first page (${preset})`, p.errors);
  const n = p.all('button').find(b => /Clicked/.test(b.textContent));
  if (n) { await p.click(n); await p.click(n); check(/Clicked 2 times/.test(n.textContent), 'its counter counts', n.textContent); }
  p.close();
  check((await ask(s, '/dashboard')).status === 302, 'the dashboard asks for a sign-in');
  const bad = await rpc(s, 'sign_up', ['Ada', 'ada@example.com', 'short']);
  same(bad.status, 422, 'a password that is too short');
  const up = await rpc(s, 'sign_up', ['Ada <b>', 'Ada@example.com', 'long enough']);
  same([up.status, up.json?.result], [200, '/dashboard'], 'an account');
  const home = await ask(s, '/dashboard', { cookie: up.cookie });
  check(home.status === 200 && home.text.includes('Ada &lt;b&gt;') && home.text.includes('ada@example.com'), 'its dashboard', home.text.slice(0, 300));
  check(/no-cache/.test(home.headers['cache-control']) && /private/.test(home.headers['cache-control']), 'H-39: which no cache keeps');
  same((await rpc(s, 'sign_up', ['Eve', 'ada@example.com', 'long enough'])).status, 422, 'an address only once');
  same((await rpc(s, 'sign_in', ['ada@example.com', 'wrong'])).status, 401, 'a wrong password');
  same((await rpc(s, 'sign_in', ['nobody@example.com', 'wrong'])).json?.error, (await rpc(s, 'sign_in', ['ada@example.com', 'wrong'])).json?.error, 'H-15: the answer doesn\'t tell who has an account');
  if (preset === 'default') await rpc(s, 'sign_out', [], { cookie: up.cookie });
  if (preset === 'default') same((await ask(s, '/dashboard', { cookie: up.cookie })).status, 302, 'H-11: the old cookie is worth nothing after signing out');
  // The sign-in page itself, in a browser
  const login = await open(s, '/login');
  await login.type('input[type=email]', 'ada@example.com');
  await login.type('input[type=password]', 'wrong');
  await login.click('button');
  check(/Invalid email/.test(login.text('main')), 'the sign-in page says what is wrong', login.text('main'));
  check(login.errors.length === 0, 'without an error of its own', login.errors);
  login.close();
  if (preset === 'saas') {
    const eve = await rpc(s, 'sign_up', ['Eve', 'eve@example.com', 'long enough']);
    await rpc(s, 'add_project', ['Secret', 'pro'], { cookie: up.cookie });
    same((await rpc(s, 'fetch_projects', [], { cookie: eve.cookie })).json?.result, [], 'the projects of others stay theirs');
    same((await rpc(s, 'fetch_projects', [], { cookie: up.cookie })).json?.result?.length, 1, 'one\'s own are there');
    same((await rpc(s, 'fetch_projects')).status, 401, 'and nobody\'s for a guest');
  }
  await s.stop();
}
{
  const s = await serve(path.join(TMP, 'new-api'));
  const post = (body, headers = { 'Content-Type': 'application/json' }) => ask(s, '/api/items', { method: 'POST', body, headers });
  same((await ask(s, '/api/health')).json, { ok: true, service: 'lyn-pascal-api' }, 'the API app');
  const { status, json } = await post('{"title":"Tea"}');
  same([status, json?.ok], [201, true], 'something new');
  same((await post('{"title":')).status, 400, 'JSON that isn\'t');
  same((await ask(s, '/api/items')).json?.items?.length, 1, 'it is in the list');
  same((await ask(s, `/api/items/${json.id}`, { method: 'DELETE' })).json, { ok: true, deleted: 1 }, 'and gone');
  same((await ask(s, '/api/items/x', { method: 'DELETE' })).status, 404, 'a route takes only the type it says');
  same((await ask(s, '/api/items', { method: 'PUT' })).status, 405, 'and only its method');
  await s.stop();
}

// ---- An app without a database; other ways to listen; the scheduler, which runs while the rest is tested ----
const boot = (body, uses) => `unit boot;\n{$mode objfpc}{$H+}\ninterface\nprocedure BootstrapInit;\nimplementation\nuses SysUtils, ${uses};\n${body}\nend.\n`;
const ticking = app('ticking', {
  'app/boot.pas': boot(`procedure Tick;\nbegin\n  LynStoragePut('tick.txt', 'ran');\nend;\nprocedure BootstrapInit;\nbegin\n  LynScheduleAdd('tick', '* * * * *', @Tick);\nend;`, 'lyn_types, lyn_batteries'),
  'ui/pages/Index.lynpa': view('Index', '', '  Result := (<p>x</p>);', "// @Page('/')"),
}, { bootstrap: 'app/boot.pas' });
const scheduler = run(['schedule:work', ticking], { stopWhen: () => fs.existsSync(path.join(ticking, 'storage/tick.txt')) });
{
  const dir = app('no-database', {
    'ui/pages/Index.lynpa': `// @Rpc\n// @Public\nfunction sign_in(id: Integer): Boolean;\nbegin\n  LynAuthLogin(LynObj(['id', id, 'name', 'Ada', 'role', 'member']));\n  Result := True;\nend;\n
// @Rpc\n// @Auth\nfunction who: AnsiString;\nbegin\n  Result := LynAuthUser.GetStr('name');\nend;\n
// @Rpc\n// @Auth\nfunction sign_out: Boolean;\nbegin\n  LynAuthLogout;\n  Result := True;\nend;\n\n${view('Index', '', '  Result := (<p>x</p>);', "// @Page('/')")}`,
  }, { database: false });
  const s = await serve(dir, { args: ['--host', '::1'], from: '::1' });
  const call = (fn, args, cookie = '') => ask(s, '/_lyn/rpc', { method: 'POST', from: '::1', cookie, headers: { 'Content-Type': 'application/json', 'X-Lyn-Rpc': '1' }, body: JSON.stringify({ fn, args }) });
  const ada = (await call('sign_in', [1])).cookie, bo = (await call('sign_in', [2])).cookie;
  same([(await call('who', [], ada)).json?.result, (await call('who', [])).status], ['Ada', 401], 'without a database sessions are in memory; at an address of IPv6');
  await call('sign_out', [], ada);
  same([(await call('who', [], ada)).status, (await call('who', [], bo)).status], [401, 200], 'signing out ends one session, not another');
  check(!fs.readdirSync(dir, { recursive: true }).some(f => /sqlite/.test(f)), 'and no database appears');
  const two = await run(['serve', dir, '--host', '::1', '--port', String(s.port)]);
  check(two.code !== 0 && /Can't listen on ::1/.test(two.out), 'a port that is taken', two.out.slice(-300));
  await s.stop();
  const dist = path.join(TMP, 'one');
  await run(['build', dir, `--out=${dist}`]);
  const env = { APP_ENV: 'production', APP_KEY: 'k3y-'.repeat(4) + 'fjw93hf8wh3fg8ow4hf8w' };
  const one = await run(['--oneshot', 'GET', '/'], { bin: path.join(dist, 'server'), cwd: dist, env });
  check(one.code === 0 && one.out.startsWith('STATUS:200') && one.out.includes('<p>x</p>'), 'one request without a server', one.out.slice(0, 300));
  const none = await run(['nonsense'], { bin: path.join(dist, 'server'), cwd: dist, env });
  check(none.code !== 0 && /Not a command: nonsense/.test(none.out), 'a command that isn\'t one', none.out.slice(0, 300));
}

// ---- Functions passed on by their address keep the header that their type says; a record of the app's own unit is copied like Lyn's ----
{
  const dir = app('addresses', {
    'app/kinds.pas': `unit kinds;\n{$mode objfpc}{$H+}\ninterface\nuses lyn_types;\ntype\n  TPick = function(V: TLynVal): Boolean;\n  TOne = record\n    Name: AnsiString;\n    List: TLynVal;\n  end;
function Count(const List: TLynVal; Pick: TPick): Integer;\nfunction Loose(V: TLynVal): Integer;\nimplementation\nfunction Count(const List: TLynVal; Pick: TPick): Integer;\nvar I: Integer;\nbegin
  Result := 0;\n  for I := 0 to List.Len - 1 do if Pick(List.At[I]) then Inc(Result);\nend;\nfunction Loose(V: TLynVal): Integer;\nbegin\n  Result := V.Len;\nend;\nend.\n`,
    'app/more.pas': `unit more;\n{$mode objfpc}{$H+}\ninterface\nuses lyn_types;\nfunction Small(const List: TLynVal): Integer;\nimplementation\nuses kinds, parts;\nfunction Small(const List: TLynVal): Integer;\nbegin\n  Result := Count(List, @parts.IsSmall);\nend;\nend.\n`,
    'ui/lib/parts.lynpa': `// @Unit('parts')\nuses kinds;\n\nfunction IsBig(V: TLynVal): Boolean;\nbegin\n  V := V.Clone;\n  V.Push(1);\n  Result := V.Len > 2;\nend;\n
function IsSmall(V: TLynVal): Boolean;\nbegin\n  Result := V.Len < 2;\nend;\n
function Named(O: TOne; More: TLynVal): AnsiString;\nbegin\n  O.Name := O.Name + '!';\n  O.List.Push(More);\n  Result := O.Name + O.List.ToJson;\nend;\n`,
    'ui/pages/Index.lynpa': `uses kinds, parts, more;\n\nfunction Made(Name: AnsiString): TOne;\nbegin\n  Result.Name := Name;\n  Result.List := LynArr;\nend;\n
${view('Index', 'L: TLynVal; F: TPick; Big, Small: Integer; Names: AnsiString;', `  L := LynArr([LynArr, LynArr([LynInt(1), LynInt(2)]), LynArr([LynInt(1), LynInt(2), LynInt(3)])]);\n  F := @IsBig;\n  Big := Count(L, F);\n  Small := more.Small(L);
  Names := Named(Made('a'), LynArr([LynInt(1)])) + Named(Made('b'), LynArr);\n  Result := (<p>{Big} {Small} {Names} {L}</p>);`, "// @Page('/')")}`,
  });
  const r = await run(['check', dir]);
  check(r.code === 0 && / 0 problems/.test(r.out), 'functions passed on by their address, here and in another file', r.out.slice(0, 1500));
  const notes = r.out.split('\n').filter(l => l.includes(': note: ')).map(l => l.slice(dir.length + 1).split('. On ARM64')[0]);
  same(notes, ['ui/lib/parts.lynpa:4: note: write const V: TLynVal in IsBig() wherever its header stands, and in the function type it is used for',
    'ui/lib/parts.lynpa:11: note: write const V: TLynVal in IsSmall() wherever its header stands, and in the function type it is used for',
    'app/kinds.pas:12: note: write const V: TLynVal in Loose()'], 'the check names those that Lyn leaves as they are');
  const s = await serve(dir);
  const got = (await ask(s, '/')).text;
  check(got.includes('2 1 a![[1]]b![[]] '), 'and they work', got.slice(0, 600));
  await s.stop();
}

// ---- lynpa dev: a change, an error, an end to it ----
{
  const page = t => view('Index', '', `  Result := (<h1>${t}</h1>);`, "// @Page('/')");
  const dir = app('dev', { 'ui/pages/Index.lynpa': page('First') });
  const file = path.join(dir, 'ui/pages/Index.lynpa');
  const s = await serve(dir, { command: 'dev' });
  const get = async () => { try { return await ask(s, '/'); } catch { return { status: 0, text: '' }; } };
  check((await get()).text.includes('First'), 'lynpa dev', (await get()).text.slice(0, 200));
  check((await get()).text.includes('name="lyn-hmr"'), 'a page looks for changes while developing');
  fs.writeFileSync(file, page('Second'));
  check(await until(async () => (await get()).text.includes('Second')), 'a change is there without a restart by hand', s.log.slice(-600));
  fs.writeFileSync(file, page('{nobody}'));
  check(await until(async () => /Index\.lynpa:4/.test((await get()).text + s.log) && /nobody/.test((await get()).text)), 'an error is on the page, with its place', (await get()).text.slice(0, 400) + s.log.slice(-400));
  fs.writeFileSync(file, page('Third'));
  check(await until(async () => (await get()).text.includes('Third')), 'and gone once it is put right', s.log.slice(-600));
  fs.writeFileSync(path.join(dir, 'ui/pages/Other.lynpa'), view('Other', '', '  Result := (<h1>Other</h1>);', "// @Page('/other')"));
  check(await until(async () => { try { return (await ask(s, '/other')).text.includes('Other'); } catch { return false; } }), 'a new page is found', s.log.slice(-600));
  const hot = async () => (await ask(s, '/_lyn/hmr')).json;
  const was = await hot();
  fs.mkdirSync(path.join(dir, 'public/css'), { recursive: true });
  fs.writeFileSync(path.join(dir, 'public/css/a.css'), 'p { color: red }');
  const now = await hot();
  check(was?.code && was.code === now?.code && was.css !== now?.css, 'another style sheet is only that, not another program', `${JSON.stringify(was)} ${JSON.stringify(now)}`);
  await s.stop();
  const left = await until(async () => { try { await ask(s, '/'); return false; } catch { return true; } }, 5000);
  check(left, 'nothing keeps running after lynpa dev');
}

// ---- lynpa build: the folder works by itself, somewhere else, in production ----
const site = app('build', {
  'app/boot.pas': `unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses SysUtils, lyn_types, lyn_db, lyn_batteries;
function Greet(JobId: Int64; const Payload: TLynVal): TLynVal;
begin
  LynQueueUpdateProgress(JobId, 50, 'half');
  DbExec('INSERT INTO notes (text) VALUES (?)', [LynStr('job ' + Payload.GetStr('who'))]);
  Result := LynNull;
end;
procedure Minutely;
begin
  DbExec('INSERT INTO notes (text) VALUES (''scheduled'')');
end;
procedure BootstrapInit;
begin
  LynQueueRegister('greet', @Greet);
  LynScheduleAdd('minutely', '* * * * *', @Minutely);
end;
end.
`,
  'database/migrations/001_notes.sql': '-- up\nCREATE TABLE notes (id INTEGER PRIMARY KEY, text TEXT);\n-- down\nDROP TABLE notes;\n',
  'public/hello.txt': 'hello',
  'public/.hidden': 'hidden',
  'ui/pages/Index.lynpa': `// @Rpc
// @Public
function ask_for(const who: AnsiString): Int64;
begin
  Result := LynQueueDispatch('greet', LynObj([LynStr('who'), LynStr(who)]));
end;

${view('Index', 'n: TLynVal;', `  n := state(0);
  Result := (<main><b>{n}</b><button onClick={procedure begin n := n + 1; end}>+</button></main>);`, "// @Page('/')")}`,
}, { bootstrap: 'app/boot.pas', database: 'database/app.sqlite', migrations: 'database/migrations' });
const db = path.join(site, 'database/app.sqlite');
{
  let r = await run(['migrate:status', site]);
  check(/001_notes/.test(r.out) && r.code === 0, 'lynpa migrate:status', r.out);
  r = await run(['migrate', site]);
  check(r.code === 0 && /1/.test(r.out), 'lynpa migrate', r.out);
  check(/notes/.test((await sqlite(db, '.tables')).out), 'the table is there');
  r = await run(['migrate:rollback', site]);
  check(r.code === 0 && !/notes/.test((await sqlite(db, '.tables')).out), 'lynpa migrate:rollback', r.out);
  await run(['migrate', site]);
  const s = await serve(site);
  same((await rpc(s, 'ask_for', ['Ada'])).json?.ok, true, 'a job for later');
  await s.stop();
  r = await run(['queue:work', site, '--once']);
  check(/job Ada/.test((await sqlite(db, 'select text from notes')).out), 'lynpa queue:work --once', r.out);
  r = await run(['schedule:run', site]);
  check(/scheduled/.test((await sqlite(db, 'select text from notes')).out), 'lynpa schedule:run', r.out);
  r = await run(['list', site]);
  check(/ask_for/.test(r.out) && /Index/.test(r.out), 'lynpa list', r.out);
  // who may use what
  const fn = (name, notes) => `${notes}\nfunction ${name}: TLynVal;\nbegin\n  Result := LynStr('x');\nend;\n`;
  const route = (name, notes) => `${notes}\nfunction ${name}(const Req: TLynRequest): TLynResponse;\nbegin\n  Result := LynResJson(LynObj([]));\nend;\n`;
  const who = app('who', {
    'ui/Who.lynpa': [fn('open_one', '// @Rpc\n// @Public'), fn('inside', '// @Rpc\n// @Auth'), fn('staff', "// @Rpc\n// @Auth('staff')"), fn('add', "// @Rpc\n// @Permission('items.add', 'Add', 'Shop')"),
      fn('both', "// @Rpc\n// @Auth\n// @Permission('items.add', 'Add', 'Shop')"), fn('numbers', "// @Admin(title='Numbers')"), fn('wages', "// @Admin(title='Wages')\n// @Permission('wages.see', 'See', 'Shop')"),
      route('feed', "// @Route('GET', '/feed')\n// @Auth"), route('all_of_it', "// @Route('POST', '/all')")].join('\n'),
    'ui/pages/Index.lynpa': view('Index', '', '  Result := <h1>Hello</h1>;', "// @Page('/')"),
    'ui/pages/Secret.lynpa': view('Secret', '', '  Result := <h1>Hello</h1>;', "// @Page('/secret')\n// @Permission('items.see', 'See', 'Shop')"),
  });
  r = await run(['list', who]);
  const list = JSON.parse((await run(['list', who, '--json'])).out);
  for (const [name, may] of [['Index', 'everybody'], ['Secret', 'permission items.see'], ['open_one', 'everybody'], ['inside', 'signed in'], ['staff', 'role staff'], ['add', 'permission items.add'], ['both', 'signed in, permission items.add'],
    ['numbers', 'Lyn Admin'], ['wages', 'Lyn Admin, permission wages.see'], ['feed', 'signed in'], ['all_of_it', 'everybody']]) {
    check(new RegExp(` ${name} .* ${may} +\\S+$`, 'm').test(r.out), `lynpa list: ${name} is for ${may}`, r.out);
    same(list.find(x => x.name === name)?.access, may, `and with --json (${name})`);
  }
}
{
  const r = await run(['build', site]);
  check(r.code === 0, 'lynpa build', r.out);
  const out = fs.mkdtempSync(path.join(TMP, 'moved-'));
  fs.cpSync(path.join(site, 'dist'), out, { recursive: true });
  const names = fs.readdirSync(out, { recursive: true }).map(String);
  check(!names.some(n => /\.env|\.lynpa|\.sqlite|\.pas$/.test(n)), 'the folder has no source, no database and no .env', names);
  const bin = fs.readFileSync(path.join(out, 'server'));
  check(!bin.includes(ROOT) && !bin.includes(os.homedir()), 'the program names no folder of this computer');
  // Without a key production doesn't start
  const none = await run(['--port', '1'], { bin: path.join(out, 'server'), cwd: out, env: { APP_ENV: 'production', APP_KEY: '' }, timeout: 20000 });
  check(none.code !== 0 && /APP_KEY/.test(none.out), 'H-03: production doesn\'t start without APP_KEY', none.out);
  const weak = await run(['--port', '1'], { bin: path.join(out, 'server'), cwd: out, env: { APP_ENV: 'production', APP_KEY: 'secret' }, timeout: 20000 });
  check(weak.code !== 0 && /APP_KEY/.test(weak.out), 'H-03: nor with a weak one', weak.out);
  const env = { APP_ENV: 'production', APP_KEY: 'k3y-'.repeat(4) + 'fjw93hf8wh3fg8ow4hf8w' };
  same((await run(['migrate'], { bin: path.join(out, 'server'), cwd: '/', env })).code, 0, 'the built program does its migrations');
  const s = await serve(out, { bin: path.join(out, 'server'), cwd: '/', env });
  const p = await open(s, '/');
  await p.click('button');
  same([p.status, p.text('b'), p.errors], [200, '1', []], 'and serves its page, from any folder');
  p.close();
  same((await ask(s, '/hello.txt')).text, 'hello', 'and its files');
  for (const u of ['/.hidden', '/lyn.json', '/server', '/database/app.sqlite', '/../lyn.json', '/%2e%2e/lyn.json', '/_lyn/studio', '/_lyn/studio/api/overview', '/_lyn/hmr'])
    check([400, 403, 404].includes((await ask(s, u)).status), `H-10: ${u} isn't there in production`, String((await ask(s, u)).status));
  await s.stop();
  const own = await run(['build', site, '--out=.']);
  check(own.code !== 0 && fs.existsSync(path.join(site, 'lyn.json')), 'lynpa build doesn\'t write over the app itself', own.out);
}

// ---- make:* ----
{
  const dir = app('make', { 'ui/pages/Index.lynpa': view('Index', '', '  Result := (<p>x</p>);', "// @Page('/')") }, { migrations: 'database/migrations', database: 'database/app.sqlite' });
  let r = await run(['make:migration', 'create_notes', dir]);
  const files = fs.readdirSync(path.join(dir, 'database/migrations'));
  check(r.code === 0 && files.length === 1 && /create_notes\.sql$/.test(files[0]), 'lynpa make:migration', r.out + files);
  same((await run(['migrate', dir])).code, 0, 'which runs as it is');
  r = await run(['make:model', 'Note', dir]);
  check(r.code === 0, 'lynpa make:model', r.out);
  r = await run(['check', dir]);
  check(r.code === 0, 'which compiles', r.out);
  check((await run(['make:model', 'Note', dir])).code !== 0, 'and isn\'t written twice');
  check((await run(['make:model', '../Note', dir])).code !== 0, 'a name is a name');
}

const ticked = await scheduler;
check(ticked.code === 0 && /The scheduler runs 1 task/.test(ticked.out) && fs.existsSync(path.join(ticking, 'storage/tick.txt')), 'schedule:work runs what is due each minute, and ends when it is told to', `${ticked.code} ${ticked.out.slice(-400)}`);
done('cli');
