// What every port of Lyn promises beyond Studio and Admin: numbers of live events, who sees an error's details, the task
// scheduler with a bad entry, sign-in without an id, redirects with letters outside ASCII, and the public word on a failed job.
import fs from 'node:fs';
import path from 'node:path';
import { app, serve, ask, raw, rpc, run, check, same, done, view, ROOT, TMP } from './lib.mjs';

const line = (file, words) => fs.readFileSync(file, 'utf8').split('\n').findIndex(l => l.includes(words)) + 1;
const boot = body => `unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses SysUtils, lyn_types, lyn_db, lyn_batteries, lyn_config, stock;
procedure Good;
begin
  WriteLn('good ran');
end;
function Fails(JobId: Int64; const Payload: TLynVal): TLynVal;
begin
  raise Exception.Create('no ink at printer 7');
end;
function Says(JobId: Int64; const Payload: TLynVal): TLynVal;
begin
  LynThrow(422, 'The printer is out of paper');
end;
procedure BootstrapInit;
begin
${body}
end;
end.
`;
const files = {
  'app/boot.pas': boot(`  LynScheduleAdd('bad', 'every tuesday', @Good);
  LynScheduleAdd('worse', '61 * * * *', @Good);
  LynScheduleAdd('good', '* * * * *', @Good);
  LynQueueRegister('fails', @Fails);
  LynQueueRegister('says', @Says);`),
  'app/stock.pas': `unit stock;
{$mode objfpc}{$H+}
interface
function Pieces(const Of_: AnsiString): Integer;
implementation
uses SysUtils;
function Pieces(const Of_: AnsiString): Integer;
begin
  Result := StrToInt(Of_); // from the shelf
end;
end.
`,
  'ui/pages/Index.lynpa': `// @Rpc
// @Public
function say(const what: AnsiString): Boolean;
begin
  LynLivePublish('news', what);
  Result := True;
end;

// @Rpc
// @Public
function fail_here(n: Integer): Integer;
begin
  Result := 1;
  if n > 0 then
    raise Exception.Create('cannot open mysql://ann:geheim@db.internal/shop'); // the line of fail_here
end;

// @Rpc
// @Public
function start_job(const which: AnsiString): Int64;
begin
  Result := LynQueueDispatch(which, LynObj);
end;

${view('Index', 'news: TLynVal;', `  news := live('news', '');
  Result := (<main><b id="news">{news}</b></main>);`, "// @Page('/')")}`,
  'ui/components/Part.lynpa': `// @Unit('part_ui')
${view('Part', 'n: TLynVal;', `  n := state(0);
  Result := (
    <section onClick={procedure begin n := n + 1; end}>
      <p>{n}</p>
      {props['children']}
    </section>
  );`)}`,
  'ui/pages/Broken.lynpa': `uses part_ui, stock;

function count_all: Integer;
begin
  Result := Pieces('none');
end;

${view('Broken', 'list: TLynVal;', `  Result := (
    <main>
      <Part>
        <p>one</p>
      </Part>
      <p>
        two
      </p>
      <b>{IntToStr(LynArr([1, 2]).At[count_all].AsInt)}</b>
    </main>
  );
  if Result.Html = '' then list := LynNull;`, "// @Page('/broken')")}`,
  'ui/pages/After.lynpa': `uses part_ui;

${view('After', 'inner: TLynNode;\n  a: array of Integer;\n  i: Integer;', `  inner := (
    <Part>
      <i>first</i>
    </Part>
  );
  i := Length(GCurrentRequest.Path) * 10;
  SetLength(a, 2);
  a[i] := 3; // too far
  Result := (<main>{inner}</main>);`, "// @Page('/after')")}`,
  'ui/Api.lynpa': `// @Route('GET', '/go')
// @Public
function go(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResRedirect(Req.Query.GetStr('next'), 302);
end;

// @Route('GET', '/by-hand')
// @Public
function by_hand(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResMake(302, 'text/plain', '');
  LynResSetHeader(Result, 'location', '/' + Req.Query.GetStr('to'));
  LynResSetHeader(Result, 'X-Note', Req.Query.GetStr('to'));
end;

// @Page('/away')
function Away(props: TLynVal): TLynNode;
begin
  LynPageRedirect('/' + GCurrentRequest.Query.GetStr('to'));
  Result := (<p>x</p>);
end;
`,
};
const FROM = { 'X-Forwarded-For': '192.0.2.7' };

// ---- Points 16, 17, 18, 22, 24, 27 on one app ----
for (const inDb of [true, false]) {
  const dir = app(inDb ? 'contract' : 'memory', files, { bootstrap: 'app/boot.pas', database: inDb ? 'database/app.sqlite' : ':memory:' });
  let s = await serve(dir);

  // 18: a task whose time can't be read
  check(/The task bad won't run by itself/.test(s.log) && /The task worse won't run by itself/.test(s.log), '18: an app starts although a task\'s time can\'t be read, and says so', s.log);
  const tasks = (await ask(s, '/_lyn/studio/api/schedules', { headers: { 'X-Lyn-Studio': '1' } })).json;
  check(tasks?.tasks?.length === 3 && JSON.stringify(tasks).includes('every tuesday'), '18: Studio has all three', JSON.stringify(tasks)?.slice(0, 500));

  // 19: whoever sees that a run has ended can start the next one at once
  const start = () => ask(s, '/_lyn/studio/api/schedules/run', { method: 'POST', body: JSON.stringify({ id: tasks.tasks[2].id }), headers: { 'X-Lyn-Studio': '1', 'Content-Type': 'application/json', Origin: s.base } });
  const runs = [];
  for (let i = 0; i < 4; i++) runs.push((await start()).json?.status);
  same(runs, ['ran', 'ran', 'ran', 'ran'], '19: "Run now" four times, one right after the other');

  // 16: numbers never start over, though the server and its memory (or its database) are new
  const channel = /"channels":\["([^"]+)"\]/.exec((await ask(s, '/')).text)?.[1] || '';
  check(channel !== '', '16: the page listens to its channel');
  const live = async since => (await ask(s, `/_lyn/live?channels=${encodeURIComponent(channel)}&since=${since}`)).json;
  for (let i = 0; i < 5; i++) await rpc(s, 'say', [`n${i}`]);
  const before = await live(0);
  same(before?.events?.map(e => e.payload), ['n0', 'n1', 'n2', 'n3', 'n4'], '16: five events, in order');
  check(before.cursor > 1.7e12 && new Set(before.events.map(e => e.id)).size === 5, '16: their numbers follow the clock', before.cursor);
  await s.stop();
  if (inDb) for (const f of fs.readdirSync(path.join(dir, 'database'))) fs.rmSync(path.join(dir, 'database', f));
  const left = path.join(dir, '.lyn-cache/studio/run/0123456789abcdef.json');
  for (const f of [left, left + '.wait']) fs.writeFileSync(f, '{}');
  s = await serve(dir);
  same([fs.existsSync(left), fs.existsSync(left + '.wait')], [false, false], '20: what a server that died has left is removed at the next start');
  await rpc(s, 'say', ['after']);
  const after = await live(before.cursor);
  same(after?.events?.map(e => e.payload), ['after'], `16: after a restart a page that is open hears the next event (${inDb ? 'new database' : 'memory'})`);
  check(after.cursor > before.cursor, '16: whose number is higher', after.cursor);
  if (!inDb) { await s.stop(); continue; }

  // 17 and 22: the details are for the developer
  const at = (f, words) => `${f}:${line(path.join(dir, f), words)}`;
  const seen = [
    ['/broken', at('app/stock.pas', 'from the shelf'), 'EConvertError', 'an error in a unit of the app, asked by a page after a component'],
    ['/after', at('ui/pages/After.lynpa', 'too far'), 'ERangeError', 'an error after a component in markup of several lines'],
  ];
  for (const [url, place, kind, what] of seen) {
    const mine = await ask(s, url), far = await ask(s, url, { headers: FROM });
    check(mine.status === 500 && mine.text.includes(kind) && mine.text.includes(place) && mine.text.includes('&gt; '), `22: ${what}: the page names ${place}`, mine.text.slice(-900));
    check(s.log.includes(place), `22: and the terminal (${url})`, s.log.slice(-400));
    check(far.status === 500 && ![kind, 'stock', 'lynpa', TMP, 'shelf', 'too far'].some(w => far.text.includes(w)) && /in the terminal/.test(far.text), '17: somebody else reads where the details are, and no detail', far.text);
  }
  const mine = await rpc(s, 'fail_here', [1]), far = await rpc(s, 'fail_here', [1], { headers: FROM });
  check(mine.status === 500 && mine.text.includes(at('ui/pages/Index.lynpa', 'the line of fail_here')) && /cannot open mysql/.test(mine.text), '22: a function\'s error names its place', mine.text);
  check(!mine.text.includes('geheim') && !s.log.includes('geheim'), '17: a password in the message is masked, for the developer and in the terminal', mine.text);
  check(far.status === 500 && !/mysql|fail_here|lynpa|Exception|geheim/.test(far.text) && /in the terminal/.test(far.json?.error), '17: the others get no detail of it', far.text);

  // 24: a redirect's address
  const location = async url => { const r = await raw(s, `GET ${url} HTTP/1.1\r\nHost: localhost\r\n\r\n`); return { all: r.text, lines: r.text.split('\r\n\r\n')[0].split('\r\n').filter(l => /^location:/i.test(l)) }; };
  for (const [url, want] of [
    ['/go?next=/%C4%8D', '/%C4%8D'], ['/go?next=/%C4%AF/other.example', '/%C4%AF/other.example'], ['/go?next=/a%20b', '/a%20b'], ['/go?next=%2F%2525', '/%25'],
    ['/go?next=%C4%8D%C4%8A', '/'], ['/go?next=%C4%AF%C4%AFother.example', '/'], ['/go?next=/%0d%0aSet-Cookie:x=1', '/'], ['/go?next=%20//other.example', '/'], ['/go?next=/%5Cother.example', '/'], ['/go?next=//other.example', '/'],
    ['/by-hand?to=%C4%8D%C4%8A', '/%C4%8D%C4%8A'], ['/by-hand?to=x%0d%0aSet-Cookie:x=1', '/xSet-Cookie:x=1'], ['/away?to=%C4%8D', '/%C4%8D'],
  ]) {
    const r = await location(url);
    same(r.lines.map(l => l.replace(/^location: /i, '')), [want], `24: Location for ${url}`);
    check(!/\r\nset-cookie: ?x=/i.test(r.all), `24: and nothing after it (${url})`, r.all);
  }

  // 27: what pages may read of a failed job
  for (const [which, says] of [['fails', 'The job failed'], ['says', 'The printer is out of paper']]) {
    await rpc(s, 'start_job', [which]);
    await run(['queue:work', dir, '--once']);
    const all = (await ask(s, '/_lyn/studio/api/live', { headers: { 'X-Lyn-Studio': '1' } })).json;
    const told = JSON.stringify(all?.events?.filter(e => e.channel.startsWith('job:')));
    check(told.includes(says) && !told.includes('no ink'), `27: a page is told "${says}"`, told);
  }
  await s.stop();

  // 22 again, with a cache folder that is reached through a link
  const linked = app('linked', files, { bootstrap: 'app/boot.pas', database: ':memory:', cache: 'cache-link' });
  const real = path.join(TMP, 'real-cache');
  fs.rmSync(real, { recursive: true, force: true });
  fs.mkdirSync(real);
  fs.symlinkSync(real, path.join(linked, 'cache-link'));
  s = await serve(linked);
  check((await ask(s, '/after')).text.includes(at('ui/pages/After.lynpa', 'too far')), '22: also when the cache folder is a link', s.log.slice(-500));
  await s.stop();
  fs.writeFileSync(path.join(linked, 'ui/pages/After.lynpa'), files['ui/pages/After.lynpa'].replace('SetLength(a, 2);', 'SetLength(a, nobody);'));
  const wrong = await run(['check', linked]);
  check(wrong.code !== 0 && wrong.out.includes(`After.lynpa:${line(path.join(linked, 'ui/pages/After.lynpa'), 'nobody')}`), '22: a compile error too', wrong.out);
}

// ---- 21: a failing migration names its file ----
{
  const dir = app('migrations', { 'ui/pages/Index.lynpa': view('Index', '', '  Result := (<p>x</p>);', "// @Page('/')"), 'database/migrations/001_first.sql': '-- up\nCREATE TABLE a (id INTEGER);\n-- down\nDROP TABLE nothing_like_it;\n', 'database/migrations/002_second.sql': '-- up\nCREATE TABLE b (id INTEGER);\nINSERT INTO nowhere VALUES (1);\n' });
  let r = await run(['migrate', dir]);
  check(r.code !== 0 && /002_second/.test(r.out) && /nowhere/.test(r.out), '21: a migration that fails names its file', r.out);
  same((await run([path.join(dir, 'database/app.sqlite'), '.tables'], { bin: 'sqlite3' })).out.trim().split(/\s+/).sort(), ['_lyn_migrations', 'a'], '21: nothing of it stays');
  r = await run(['migrate:rollback', dir]);
  check(r.code !== 0 && /001_first/.test(r.out), '21: also on the way back', r.out);
}

// ---- A request on a live site does nothing that its answer doesn't need ----
{
  const dir = app('unneeded', {
    'ui/pages/Index.lynpa': view('Index', '', '  Result := (<p>plain</p>);', "// @Page('/')"),
    'ui/pages/Count.lynpa': view('Count', 'n: TLynVal;', '  n := state(0);\n  Result := (<button onClick={procedure begin n := n + 1; end}>{n}</button>);'),
    'ui/Api.lynpa': `// @Rpc\n// @Public\nfunction add(a, b: Integer): Integer;\nbegin\n  Result := a + b;\nend;\n\n// @Route('GET', '/api/x')\n// @Public\nfunction x(const Req: TLynRequest): TLynResponse;\nbegin\n  Result := LynResJson(LynObj(['ok', True]));\nend;\n`,
    'public/a.txt': 'a',
  }, { database: 'database/app.sqlite' });
  const env = { APP_ENV: 'production', APP_KEY: 'k3y-'.repeat(4) + 'fjw93hf8wh3fg8ow4hf8w' };
  const counted = process.platform === 'darwin';
  if (counted) {
    const lib = path.join(TMP, 'files.dylib');
    const made = await run(['-dynamiclib', '-o', lib, path.join(ROOT, 'tests/files.c')], { bin: 'cc' });
    check(made.code === 0, 'the counter of files', made.out);
    env.DYLD_INSERT_LIBRARIES = lib;
  }
  same((await run(['build', dir])).code, 0, 'an app for a live site');
  const s = await serve(path.join(dir, 'dist'), { bin: path.join(dir, 'dist/server'), env });
  fs.rmSync(path.join(dir, 'dist/database'), { recursive: true, force: true }); // (looked at once, at the start)
  const asked = [['a plain page', () => ask(s, '/')], ['a page with state', () => ask(s, '/count')], ['a route', () => ask(s, '/api/x')], ['a function', () => rpc(s, 'add', [1, 2])], ['a page for a cookie that isn\'t ours', () => ask(s, '/', { cookie: 'lyn_pascal_session=made-up' })]];
  for (const [, get] of asked) await get(); // (what is read once)
  for (const [what, get] of asked) {
    const from = s.log.length;
    same((await get()).status, 200, what);
    if (counted) same(s.log.slice(from).match(/^FILE .*/gm) || [], [], `${what}: files it looked for`);
  }
  check(!fs.existsSync(path.join(dir, 'dist/database/app.sqlite')), 'none of them opened the database');
  await s.stop();
}

// ---- Middleware, and other sites that may call this one ----
{
  const files = {
    'app/boot.pas': `unit boot;

{$mode objfpc}{$H+}

interface

procedure BootstrapInit;

implementation

uses SysUtils, lyn_types, lyn_http, lyn_runtime;

function Office(const Req: TLynRequest; var Res: TLynResponse): Boolean;
begin
  Result := LynHeaderGet(Req, 'x-closed') = '';
  if not Result and (LynHeaderGet(Req, 'x-closed') <> 'silent') then Res := LynResText('We are closed.', 503);
end;

procedure BootstrapInit;
begin
  LynMiddleware('office', @Office);
end;
end.
`,
    'ui/pages/Index.lynpa': view('Index', '', '  Result := (<p>open</p>);', "// @Page('/')\n// @Middleware('office')"),
    'ui/Api.lynpa': `// @Rpc\n// @Public\n// @Middleware('office')\nfunction add(a, b: Integer): Integer;\nbegin\n  Result := a + b;\nend;\n
// @Route('GET', '/api/x')\n// @Public\n// @Middleware('office')\nfunction x(const Req: TLynRequest): TLynResponse;\nbegin\n  Result := LynResJson(LynObj(['ok', True]));\nend;\n
// @Route('POST', '/api/upload')\n// @Public\nfunction upload(const Req: TLynRequest): TLynResponse;\nbegin\n  Result := LynResJson(LynObj(['form', Req.Form, 'files', Length(Req.Files)]));\nend;\n
// @Route('PATCH', '/api/x')\n// @Public\nfunction patch_x(const Req: TLynRequest): TLynResponse;\nbegin\n  Result := LynResText('patched');\nend;\n`,
  };
  const s = await serve(app('middleware', files, { bootstrap: 'app/boot.pas' }), { env: { LYN_CORS_ORIGINS: 'https://app.example.com, https://two.example.com' } });
  const closed = { 'X-Closed': '1' }, silent = { 'X-Closed': 'silent' };
  same([(await ask(s, '/')).status, (await ask(s, '/api/x')).status, (await rpc(s, 'add', [1, 2])).json.result], [200, 200, 3], 'what middleware lets through');
  for (const url of ['/', '/api/x']) {
    const r = await ask(s, url, { headers: closed });
    same([r.status, r.text], [503, 'We are closed.'], `its own answer, instead of ${url}`);
    const q = await ask(s, url, { headers: silent });
    check(q.status === 403 && !/open|"ok":true/.test(q.text), `a no without an answer is a 403: ${url}`, q.text);
  }
  same([(await rpc(s, 'add', [1, 2], { headers: closed })).status, (await rpc(s, 'add', [1, 2], { headers: silent })).status], [503, 403], 'a function, too');

  const from = { Origin: 'https://app.example.com', 'Sec-Fetch-Site': 'cross-site' }, other = { Origin: 'https://evil.example.com', 'Sec-Fetch-Site': 'cross-site' };
  const cors = r => ['access-control-allow-origin', 'access-control-allow-credentials', 'access-control-allow-methods'].map(h => r.headers[h]);
  let r = await ask(s, '/_lyn/rpc', { method: 'OPTIONS', headers: from });
  same([r.status, ...cors(r)], [204, 'https://app.example.com', 'true', 'GET, POST, PUT, PATCH, DELETE'], 'a site that is named may ask whether it may call');
  r = await rpc(s, 'add', [2, 3], { headers: from });
  same([r.json.result, ...cors(r).slice(0, 2), r.headers.vary], [5, 'https://app.example.com', 'true', 'Origin'], 'and call');
  r = await ask(s, '/_lyn/rpc', { method: 'OPTIONS', headers: other });
  same(cors(r), [undefined, undefined, undefined], 'another site may not');
  r = await rpc(s, 'add', [2, 3], { headers: other });
  same([r.status, ...cors(r)], [403, undefined, undefined, undefined], 'nor call');
  same((await ask(s, '/api/x', { method: 'OPTIONS' })).headers.allow, 'GET, HEAD, PATCH', 'what an address takes');
  same([(await ask(s, '/', { method: 'OPTIONS' })).headers.allow, (await ask(s, '/', { method: 'POST' })).headers.allow], ['GET, HEAD', 'GET, HEAD'], 'and a page');
  r = await ask(s, '/api/x', { method: 'DELETE' });
  check(r.status === 405 && /GET/.test(r.headers.allow), 'another way to ask is a 405', `${r.status} ${r.headers.allow}`);

  // A form with files, as different programs write it
  const form = (type, body) => ask(s, '/api/upload', { method: 'POST', headers: { 'Content-Type': `multipart/form-data; ${type}` }, body });
  const part = (nl, name, value, file = '') => `--b1${nl}Content-Disposition: form-data; name="${name}"${file && `; filename="${file}"`}${nl}${nl}${value}${nl}`;
  same((await form('boundary=b1', part('\r\n', 'a', '1') + part('\r\n', 'f', 'text', 'a.txt') + '--b1--\r\n')).json, { form: { a: '1' }, files: 1 }, 'a form with a file');
  same((await form('boundary="b1"; charset=utf-8', part('\n', 'a', 'x\ny') + '--b1--\n')).json, { form: { a: 'x\ny' }, files: 0 }, 'its mark in quotes, and lines that end in another way');
  same((await form('', part('\r\n', 'a', '1'))).json, { form: {}, files: 0 }, 'without a mark there are no fields');
  same((await form('boundary=b1', `--b1\r\n${'x'.repeat(17000)}\r\n\r\ny\r\n--b1--`)).status, 400, 'a part with a head that is too long');
  await s.stop();
  r = await serve(app('no-middleware', { 'ui/pages/Index.lynpa': files['ui/pages/Index.lynpa'] })).then(x => x.stop().then(() => ''), e => e.message);
  check(/office/.test(r), 'a name that nobody added stops the start', r);
}

done('contract');
