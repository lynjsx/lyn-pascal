// The rules every Lyn port has: what is reactive, whose state it is, who may call a function, and what the compiler refuses.
import fs from 'node:fs';
import path from 'node:path';
import { app, serve, open, rpc, ask, run, check, same, done, view, TMP } from './lib.mjs';

const page = (name, route, vars, body, notes = '') => view(name, vars, body, `// @Page('${route}')${notes && '\n' + notes}`);
const comp = (name, vars, body) => view(name, vars, body, '// @Component');

// ---- What the compiler refuses, and where it says it is ----
const REFUSED = [
  ['a function for the browser that nobody guards', `// @Rpc\nfunction secret: AnsiString;\nbegin\n  Result := 'x';\nend;\n`, 2, /has to say by whom/],
  ['a guard with a spelling error', `// @Rpc\n// @Atuh\nfunction secret: AnsiString;\nbegin\n  Result := 'x';\nend;\n`, 2, /@Atuh/],
  ['a guard above nothing', `// @Auth\n\nconst\n  A = 1;\n\nfunction f: Integer;\nbegin\n  Result := A;\nend;\n`, 1, /@auth stands right above/i],
  ['changing a variable that isn\'t state', page('Index', '/', 'count: TLynVal;', `  count := LynInt(0);\n  Result := (<button onClick={procedure begin count := count + 1; end}>{count}</button>);`), 7, /isn't state/],
  ['changing a value that is worked out', page('Index', '/', 'a, b: TLynVal;', `  a := state(1);\n  b := a * 2;\n  Result := (<button onClick={procedure begin b := 3; end}>{b}</button>);`), 8, /worked out from state/],
  ['a guard on a part of a page', comp('Part', '', `  Result := (<p>x</p>);`).replace('// @Component', '// @Component\n// @Auth') + page('Index', '/', '', `  Result := (<Part />);`), 3, /nobody would ask/],
  ['a guard on a layout', view('Layout', '', `  Result := (<div>{props['children']}</div>);`, '// @Layout\n// @Auth'), 3, /nobody would ask/],
  ['a limit that is none', `// @Rpc\n// @Public\n// @RateLimit(ten, 60)\nfunction f: Integer;\nbegin\n  Result := 1;\nend;\n`, 3, /@RateLimit/],
  ['a name nobody knows', page('Index', '/', '', `  Result := (<p>{nobody}</p>);`), 4, /nobody/],
  ['a component nobody has', page('Index', '/', 'a: TLynVal;', `  a := state(1);\n  Result := (<main>{if a > 0 then <Nobody /> else null}</main>);`), 7, /Nobody/],
  ['a component of another file that isn\'t used', page('Index', '/', '', `  Result := (<Elsewhere />);`), 4, /ui\/Elsewhere\.lynpa.*uses core_elsewhere;/],
  ['a variable called like its page', page('Index', '/', 'index: Integer;', `  index := 1;\n  Result := (<p>{index}</p>);`), 4, /The function Index has this name/],
  ['a unit with the name of a function', `// @Unit('index')\n` + page('Index', '/', '', `  Result := (<p>x</p>);`), 1, /also the name of a function.*index_ui/],
  ['a unit name there twice', `// @Unit('core_elsewhere')\n` + page('Index', '/', '', `  Result := (<p>x</p>);`), 1, /there already/],
  ['a unit name that is none', `// @Unit('my parts')\n` + page('Index', '/', '', `  Result := (<p>x</p>);`), 1, /can have/],
  ['an open element', page('Index', '/', '', `  Result := (<main><p>x</main>);`), 4, /p/],
  ['an entity nobody knows', page('Index', '/', '', `  Result := (<p>&nosuch;</p>);`), 4, /nosuch/],
  ['a Pascal error in the body', page('Index', '/', 'n: Integer;', `  n := 'text';\n  Result := (<p>{n}</p>);`), 6, /Incompatible types/],
  ['two functions with one name', `function f: Integer;\nbegin\n  Result := 1;\nend;\n\nfunction F: Integer;\nbegin\n  Result := 2;\nend;\n`, 6, /twice/],
  ['a handler that is a text', page('Index', '/', '', `  Result := (<p onClick="alert(1)">x</p>);`), 4, /onClick/],
  ['a server function in the browser that isn\'t one', `function clock: AnsiString;\nbegin\n  Result := DateToStr(Now);\nend;\n\n` + page('Index', '/', 'a: TLynVal;', `  a := state('');\n  Result := (<button onClick={procedure begin a := clock(); end}>{a}</button>);`), 12, /clock/],
];
for (const [what, source, line, says] of REFUSED) {
  const dir = app('refused', { 'ui/pages/Index.lynpa': source, 'ui/Elsewhere.lynpa': `// @Unit('core_elsewhere')\n${comp('Elsewhere', '', `  Result := (<p>x</p>);`)}` });
  const r = await run(['check', dir]);
  const first = r.out.split('\n').find(l => l.includes('Index.lynpa')) || r.out;
  check(r.code === 1 && says.test(r.out), `refused: ${what}`, r.out);
  check(first.includes(`Index.lynpa:${line}:`), `it is said for line ${line}: ${what}`, first);
}

// ---- State, components, context, functions of the server ----
const dir = app('core', {
  'ui/Parts.lynpa': `// @Unit('core_parts')

${comp('Counter', 'n, twice: TLynVal;', `  n := state(props['start']);
  twice := n * 2;
  Result := (<div class="counter"><b>{n}</b><i>{twice}</i><button onClick={procedure begin n := n + 1; end}>+</button></div>);`)}
${comp('Pair', '', `  Result := (<section><Counter start={props['at']} /><Counter start={props['at'] + 10} /></section>);`)}
${comp('ThemeButton', 'theme: TLynVal;', `  theme := context('theme', 'light');
  Result := (<button class={'theme ' + str(theme)} onClick={procedure begin if theme = 'light' then theme := 'dark' else theme := 'light'; end}>{theme}</button>);`)}
`,
  'ui/pages/Index.lynpa': `uses core_parts;

// @Rpc
// @Public
function add(a, b: Integer): Integer;
begin
  Result := a + b;
end;

// @Rpc
// @Public
function refuse(const why: AnsiString): AnsiString;
begin
  LynThrow(422, 'Not this: ' + why);
  Result := '';
end;

// @Rpc
// @Public
function crash: AnsiString;
begin
  raise Exception.Create('internal: table users');
end;

// @Rpc
// @Public
function mirror(const x: TLynVal): TLynVal;
begin
  Result := x;
end;

// @Rpc
// @Auth
function forMembers: AnsiString;
begin
  Result := 'member';
end;

// @Rpc
// @Auth('admin')
function forAdmins: AnsiString;
begin
  Result := 'admin';
end;

// @Rpc
// @Permission('posts.edit', 'Edit posts', 'Posts')
function forEditors: AnsiString;
begin
  Result := 'editor';
end;

function onlyHere: AnsiString;
begin
  Result := 'not for the browser';
end;

${page('Index', '/', 'show, items, sum, said, name: TLynVal;', `  show := state(True);
  items := state(LynArr([LynObj([LynStr('id'), LynInt(1)]), LynObj([LynStr('id'), LynInt(2)]), LynObj([LynStr('id'), LynInt(3)])]));
  sum := state(0);
  said := state('');
  name := state('');
  Result := (<main>
    <div id="two"><Counter start={1} /><Counter start={5} /></div>
    <div id="nested"><Pair at={100} /></div>
    <div id="again">{if show then <Counter start={7} /> else null}</div>
    <ul>{map(items, x => <li key={x['id']}><Counter start={x['id'] * 1000} /></li>)}</ul>
    <ThemeButton /><ThemeButton />
    <p id="sum">{sum}</p><p id="said">{said}</p><p id="hello">{'Hello ' + str(name)}</p>
    <input id="name" value={name} onInput={procedure(e) begin name := e.target.value; end} />
    <button id="toggle" onClick={procedure begin show := not show; end}>t</button>
    <button id="turn" onClick={procedure begin items := reverse(items); end}>r</button>
    <button id="first" onClick={procedure begin items := slice(items, 1); end}>f</button>
    <button id="add" onClick={procedure begin sum := add(sum, 2); sum := add(sum, 3); end}>add</button>
    <button id="refuse" onClick={procedure begin try refuse('x'); said := 'went on'; except on E: Exception do said := E.Message; end; end}>refuse</button>
    <form id="form" onSubmit={procedure(e) begin e.preventDefault(); said := 'sent ' + str(name); end}><button>send</button></form>
  </main>);`)}`,
}, {});

const s = await serve(dir);
const p = await open(s, '/');
const shown = q => p.all(`${q} b`).map(e => e.textContent);
same(p.errors, [], 'no errors in the browser');
same(shown('#two'), ['1', '5'], 'each use of a component starts with its own props');
await p.click(p.all('#two button')[1]);
await p.click(p.all('#two button')[1]);
same(shown('#two'), ['1', '7'], 'and has its own state');
same(p.all('#two i').map(e => e.textContent), ['2', '14'], 'a value worked out from state follows it');
await p.click('#nested .counter button');
same(shown('#nested'), ['101', '110'], 'also inside another component');
await p.click('#toggle');
same(shown('#again'), [], 'a condition takes a component away');
await p.click('#toggle');
same(shown('#again'), ['7'], 'and brings a new one');
await p.click('ul li:nth-child(1) button');
await p.click('ul li:nth-child(3) button');
await p.click('ul li:nth-child(3) button');
same(shown('ul'), ['1001', '2000', '3002'], 'rows of a list have a state each');
await p.click('#turn');
same(shown('ul'), ['3002', '2000', '1001'], 'and keep it when the list turns around');
await p.click('#first');
same(shown('ul'), ['2000', '1001'], 'and when a row goes');
await p.click('.theme');
same(p.all('.theme').map(e => e.className + ' ' + e.textContent), ['theme dark dark', 'theme dark dark'], 'a context is one value for the page');
await p.click('#add');
await p.idle(100);
same(p.text('#sum'), '5', 'a handler waits for a function of the server, and goes on with its answer');
await p.click('#refuse');
await p.idle(50);
same(p.text('#said'), 'Not this: x', 'what the server refuses can be caught, with its text');
await p.type('#name', 'Ada <b>');
same(p.text('#hello'), 'Hello Ada <b>', 'an input keeps state, and text stays text');
await p.submit('#form');
same(p.text('#said'), 'sent Ada <b>', 'a form is handled in the page');
same(p.errors, [], 'no errors in the browser');
p.close();

// ---- Who may call what ----
const call = async (fn, args = [], o) => { const r = await rpc(s, fn, args, o); return [r.status, r.json?.ok ? r.json.result : r.json?.error]; };
same(await call('add', [2, 3]), [200, 5], '@Public: anyone');
same((await call('forMembers'))[0], 401, '@Auth: not without a sign-in');
same((await call('forAdmins'))[0], 401, "@Auth('admin'): neither");
same((await call('forEditors'))[0], 401, '@Permission: neither');
same((await call('onlyHere'))[0], 404, 'a function without @Rpc isn\'t there for the browser');
same((await call('Index'))[0], 404, 'nor is a page');
same(await call('mirror', [{ b: 1, 2: 2, 1: 3, a: { z: 1, 0: 2 } }]), [200, { b: 1, 2: 2, 1: 3, a: { z: 1, 0: 2 } }], 'maps come back as they were');
const text = (await rpc(s, 'mirror', [])).text;
same(JSON.parse(text).result, null, 'a missing argument is null');
const order = await ask(s, '/_lyn/rpc', { method: 'POST', body: '{"fn":"mirror","args":[{"b":1,"2":2,"1":3}]}', headers: { 'Content-Type': 'application/json', 'X-Lyn-Rpc': '1' } });
check(order.text.includes('{"b":1,"2":2,"1":3}'), 'and keep the order of their keys', order.text);
const proto = await ask(s, '/_lyn/rpc', { method: 'POST', body: '{"fn":"mirror","args":[{"__proto__":{"hacked":1},"constructor":2,"a":3}]}', headers: { 'Content-Type': 'application/json', 'X-Lyn-Rpc': '1' } });
check(proto.text.includes('"result":{"__proto__":{"hacked":1},"constructor":2,"a":3}'), 'H-26: a key is only a key on the server', proto.text);
const w = await open(s, '/');
w.window.eval(`__lyn.extend('test', ({ lyn, php }) => {
  lyn.callServer('mirror', [php.parseJson('{"__proto__":{"hacked":1},"constructor":2,"a":3}')]).then(v => { window.got = [({}).hacked, v.a, v.hacked, php.json(v)]; });
  return {};
})`);
await w.until(() => w.window.got, 'the answer');
same([...w.window.got], [undefined, 3, undefined, '{"__proto__":{"hacked":1},"constructor":2,"a":3}'], 'H-26: and in the browser');
same(w.errors, [], 'H-26: without an error');
w.close();
same((await call('add', [1, 2, 3]))[0], 422, 'an argument too many is refused');
same((await call('add', ['x', 2]))[0], 422, 'a text isn\'t a number');
same((await call('add', [1.5, 2]))[0], 422, 'half a number isn\'t an integer');
same((await call('add', [3000000000, 2]))[0], 422, 'nor is one that doesn\'t fit');
same(await call('refuse', ['y']), [422, 'Not this: y'], 'LynThrow says its text and its status');
same((await call('crash'))[0], 500, 'another error is a 500');
const batch = await ask(s, '/_lyn/rpc', { method: 'POST', body: JSON.stringify({ batch: [{ fn: 'add', args: [1, 1] }, { fn: 'forMembers', args: [] }] }), headers: { 'Content-Type': 'application/json', 'X-Lyn-Rpc': '1' } });
same(batch.json.results.map(r => r.ok), [true, false], 'calls in one request are judged one by one');
await s.stop();

// ---- From page to page ----
const site = {
  'ui/Layout.lynpa': `// @Unit('core_parts')

${comp('Counter', 'n: TLynVal;', `  n := state(props['start']);
  Result := (<button class="counter" onClick={procedure begin n := n + 1; end}>{n}</button>);`)}
`,
  'ui/pages/Layout.lynpa': `uses core_parts;

// @Layout
function Layout(props: TLynVal): TLynNode;
begin
  Result := (<div><nav><Counter start={1} /><a href="/">a</a><a href="/two">b</a><a href="/plain">c</a><a href="/in/deep">d</a></nav>{props['children']}</div>);
end;
`,
  'ui/pages/in/Layout.lynpa': view('InnerLayout', '', `  Result := (<section class="inner">{props['children']}</section>);`, '// @Layout'),
  'ui/pages/in/Deep.lynpa': view('Deep', '', `  Result := (<h1>Deep</h1>);`),
  'ui/pages/Index.lynpa': `uses core_parts;

${page('Index', '/', '', `  LynPageTitle('One');
  Result := (<main><h1>One</h1><Counter start={10} /></main>);`)}`,
  'ui/pages/Two.lynpa': `uses core_parts;

${page('Two', '/two', '', `  LynPageTitle('Two');
  Result := (<main><h1>Two</h1><Counter start={20} /><Counter start={30} /><Counter start={40} /></main>);`)}`,
  'ui/pages/[any].lynpa': view('AnyPage', '', `  Result := (<h1>Any {props['any']}</h1>);`),
  'public/site.css': 'p { color: red }',
  'public/plain': 'a file',
  'ui/pages/Plain.lynpa': page('Plain', '/plain', '', `  Result := (<h1>Plain</h1>);`),
};
const s2 = await serve(app('spa', site, {}));
check((await ask(s2, '/site.css')).text === 'p { color: red }' && (await ask(s2, '/other.css')).text.includes('Any other.css') && (await ask(s2, '/plain')).text.includes('<h1>Plain'), 'a file goes before a page for any name, not before a page of that name');
const q = await open(s2, '/');
const counts = () => q.all('.counter').map(e => e.textContent);
let loads = 0;
q.document.addEventListener('lyn:navigated', () => loads++);
await q.click('nav .counter');
await q.click('main .counter');
const go = async (n, h1) => { await q.click(q.all('nav a')[n]); await q.until(() => q.find('h1')?.textContent === h1 && loads, h1); await q.idle(20); };
await go(1, 'Two');
same([counts(), q.document.title, q.window.location.pathname], [['2', '20', '30', '40'], 'Two', '/two'], 'the next page is put into its layout, which keeps its state');
for (const e of q.all('.counter')) await q.click(e);
same(counts(), ['3', '21', '31', '41'], 'each part works, also with the same place as one of the page before');
await go(2, 'Plain');
same(counts(), ['3'], 'a page without state');
await go(3, 'Deep');
check(q.find('.inner h1') && counts()[0] === '3', 'a page with a layout of its own inside');
await go(0, 'One');
same([counts(), q.errors], [['3', '10'], []], 'and back');
q.close();
await s2.stop();
const s3 = await serve(app('mpa', { 'ui/pages/Plain.lynpa': site['ui/pages/Plain.lynpa'] }, { navigation: 'mpa' }));
check(!/<script/.test((await ask(s3, '/plain')).text), 'without that kind of navigation a page without state has no script at all');
await s3.stop();

// A guarded function's code and names of files stay on the server
const js = (await run(['compile', path.join(dir, 'ui/pages/Index.lynpa')])).out;
fs.rmSync(path.join(TMP, 'refused'), { recursive: true, force: true });
check(js.includes('// JavaScript'), 'lynpa compile prints both sides', js.slice(0, 300));
done('core');
