// Many visitors at once, clients that go away, and nonsense: the server stays up, nobody gets the data of another, and
// the heap trace of Free Pascal finds no block of memory that wasn't freed.
import fs from 'node:fs';
import net from 'node:net';
import path from 'node:path';
import { app, serve, ask, raw, rpc, run, check, same, done, view, sleep, TMP } from './lib.mjs';

const dir = app('load', {
  'ui/pages/Index.lynpa': `// @Rpc
// @Public
function sign_in(id: Int64): Int64;
begin
  LynAuthLogin(LynObj([LynStr('id'), LynInt(id), LynStr('name'), LynStr('visitor' + IntToStr(id))]));
  Result := id;
end;

// @Rpc
// @Auth
function add_note(const text: AnsiString): Int64;
begin
  LynDbInstance.BeginTx;
  try
    DbExec('INSERT INTO notes (owner, text) VALUES (?, ?)', [LynAuthId, LynStr(text)]);
    Result := DbTable('notes').Where('owner', LynAuthId).Count;
    LynDbInstance.CommitTx;
  except
    LynDbInstance.RollbackTx;
    raise;
  end;
  LynLivePublish('notes', LynInt(Result));
end;

// @Rpc
// @Public
function fails(n: Int64): Int64;
var
  A: array of Int64;
begin
  SetLength(A, 3);
  Result := A[n];
end;

// @Component
function Row(props: TLynVal): TLynNode;
var
  open: TLynVal;
begin
  open := state(False);
  Result := (<li class={classes(['row', ['open', open]])} onClick={procedure begin open := not open; end}>{props['text']}</li>);
end;

${view('Index', 'who, notes: TLynVal;', `  who := coalesce(LynAuthUser['name'], 'nobody');
  LynPageTitle('Notes of ' + str(who));
  notes := DbTable('notes').Where('owner', LynAuthId).OrderBy('id').Limit(20).Get;
  Result := (<main><p id="who">{who}</p><p id="q">{props['q']}</p><ul>{map(notes, n => <Row key={n['id']} text={n['text']} />)}</ul></main>);`, "// @Page('/')")}`,
  'app/boot.pas': `unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses lyn_db;
procedure BootstrapInit;
begin
  DbExec('CREATE TABLE IF NOT EXISTS notes (id INTEGER PRIMARY KEY, owner INTEGER, text TEXT)');
end;
end.
`,
}, { bootstrap: 'app/boot.pas', database: 'database/app.sqlite' });
const trace = path.join(TMP, 'heap.txt');
fs.rmSync(trace, { force: true });
const s = await serve(dir, { env: { LYN_FPC_OPTIONS: '-gh', HEAPTRC: `log=${trace}` } });
const memory = async () => Number((await run(['-o', 'rss=', '-p', String(s.process.pid)], { bin: 'ps' })).out) / 1024;

const VISITORS = 40, ROUNDS = 12;
const wrong = [];
const visit = async id => {
  const { cookie } = await rpc(s, 'sign_in', [id]);
  for (let i = 1; i <= ROUNDS; i++) {
    const [note, page, plain] = await Promise.all([
      rpc(s, 'add_note', [`note ${id}/${i} <b>`], { cookie }),
      ask(s, `/?q=${id}-${i}`, { cookie }),
      ask(s, `/?q=g${id}-${i}`),
    ]);
    if (note.json?.result !== i) wrong.push(`note ${id}/${i}: ${note.status} ${note.text.slice(0, 100)}`);
    const who = /id="who"[^>]*>(?:<!--.*?-->)?([^<]*)/.exec(page.text)?.[1];
    if (who !== `visitor${id}` || !page.text.includes(`${id}-${i}<`) || [...page.text.matchAll(/note (\d+)\//g)].some(m => m[1] !== String(id))) wrong.push(`page of ${id}: ${page.status} ${who}`);
    if (!/nobody/.test(plain.text) || /note \d/.test(plain.text)) wrong.push(`a guest saw something of ${id}`);
  }
};
const since = Date.now();
await Promise.all(Array.from({ length: VISITORS }, (_, i) => visit(i + 1)));
const n = VISITORS * (1 + ROUNDS * 3);
same(wrong.slice(0, 5), [], `${VISITORS} visitors at once: everybody gets their own`);
same((await run([path.join(dir, 'database/app.sqlite'), 'SELECT COUNT(*) FROM notes'], { bin: 'sqlite3' })).out.trim(), String(VISITORS * ROUNDS), 'and nothing is lost');
console.log(`  ${n} requests in ${Date.now() - since} ms (with the heap trace), ${Math.round(await memory())} MB`);

// ---- An array index that isn't there ends the call, not the server ----
for (const i of [3, -1, 10 ** 9]) same((await rpc(s, 'fails', [i])).status, 500, `H-06: index ${i} of an array of 3`);

// ---- Clients that go away in the middle, and nonsense ----
let seed = 7;
const rnd = k => (seed = (seed * 1103515245 + 12345) & 0x7fffffff) % k;
const GOOD = 'POST /_lyn/rpc HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nX-Lyn-Rpc: 1\r\nCookie: a=b; lyn=x.y\r\nContent-Length: 34\r\n\r\n{"fn":"sign_in","args":[1,"a\\u00"]}';
const FORM = 'POST / HTTP/1.1\r\nHost: localhost\r\nContent-Type: multipart/form-data; boundary=b\r\nContent-Length: 90\r\n\r\n--b\r\nContent-Disposition: form-data; name="a"; filename="b"\r\n\r\nx\r\n--b--\r\n';
for (let round = 0; round < 12; round++) {
  await Promise.all(Array.from({ length: 40 }, () => {
    const bytes = Buffer.from(rnd(2) ? GOOD : FORM, 'latin1');
    for (let k = rnd(6); k > 0; k--) bytes[rnd(bytes.length)] = rnd(256);
    const part = rnd(3) ? bytes : bytes.subarray(0, rnd(bytes.length));
    return new Promise(r => {
      const c = net.connect(s.port, '127.0.0.1', () => { c.write(part); if (rnd(2)) c.end(); setTimeout(() => { c.destroy(); r(); }, 20 + rnd(60)); });
      c.on('error', () => r());
      c.on('data', () => {});
    });
  }));
}
same((await ask(s, '/')).status, 200, '480 broken requests later the server answers');
const slow = net.connect(s.port, '127.0.0.1');
slow.on('error', () => {});
slow.write('GET / HTTP/1.1\r\nHos');
same((await ask(s, '/')).status, 200, 'somebody who doesn\'t finish a request keeps nobody waiting');
slow.destroy();

const first = await memory();
for (let round = 0; round < 15; round++) await Promise.all(Array.from({ length: 30 }, (_, i) => ask(s, `/?q=${i}`)));
const last = await memory();
check(last - first < 15, 'memory doesn\'t grow with the requests', `${first} -> ${last} MB`);
same(s.ended, null, 'it is still the same process');
await sleep(1200);
await s.stop();
const heap = fs.existsSync(trace) ? fs.readFileSync(trace, 'utf8') : '';
check(/^0 unfreed memory blocks/m.test(heap), 'every block of memory was freed', heap.slice(0, 1500) || s.log.slice(-500));
done('load');
