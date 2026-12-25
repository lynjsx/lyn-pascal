// What markup and handlers can say: statements, values and requests in the browser, markup that only the server can make
// inside a part that changes, and what is refused, with its line.
import { app, serve, open, ask, run, check, same, done, view } from './lib.mjs';

// ---- Handlers: each gives `out` a value ----
const HANDLERS = [
  ['a loop up', `let t := 0; for i := 1 to 4 do t := t + i; out := t;`, '10'],
  ['a loop down', `let t := ''; for i := 3 downto 1 do begin t := t + str(i); end; out := t;`, '321'],
  ['a loop over a list', `let t := 0; for x in list do t += x; out := t;`, '6'],
  ['while, break and continue', `let i := 0; let t := ''; while true do begin i := i + 1; if i = 2 then continue; if i > 4 then break; t := t + str(i); end; out := t;`, '134'],
  ['repeat', `let i := 0; repeat i := i + 2; until i >= 5; out := i;`, '6'],
  ['case', `case n of 1, 2: out := 'few'; 7: begin out := 'seven'; end; else out := 'many'; end;`, 'seven'],
  ['case with nothing that fits', `case text of 'x': out := 'x'; else out := 'other'; end;`, 'other'],
  ['if and else in blocks', `if n > 10 then begin out := 'a'; end else if n = 7 then begin out := 'b'; end else begin out := 'c'; end;`, 'b'],
  ['a block in braces', `if n = 7 { out := 'braces'; }`, 'braces'],
  ['try and except', `try JSON.parse('{'); out := 'no'; except out := 'caught'; end;`, 'caught'],
  ['the error by its name', `try document.querySelector('['); except on e: Exception do out := if e.message <> '' then 'said' else 'silent'; end;`, 'said'],
  ['try and finally', `let t := 'a'; try t := t + 'b'; finally t := t + 'c'; end; out := t;`, 'abc'],
  ['try and catch in braces', `try { JSON.parse('{'); } catch (e) { out := 'braces'; }`, 'braces'],
  ['leaving early', `out := 'before'; if n = 7 then exit; out := 'after';`, 'before'],
  ['the short forms', `let t := 10; t += 5; t -= 3; t *= 2; t /= 4; out := t;`, '6'],
  ['inc and dec', `inc(n); inc(n, 2); dec(n); out := n;`, '9'],
  ['a place in a list', `list[1] := 9; out := join(list, ',');`, '3,9,2'],
  ['a name in a map', `person['age'] := 37; person['deep']['x'] := 'y'; out := json_encode(person);`, '{"name":"Ada","deep":{"x":"y"},"age":37}'],
  ['a number as a name', `person['7'] := 1; out := join(keys(person), ',');`, 'name,deep,7'],
  ['a list of its own', `let c := list.Clone; c.Push(4); out := str(c.Len) + str(list.Len);`, '43'],
  ['taking a name away', `person.Del('name'); out := join(person.Keys, ',');`, 'deep'],
  ['a new list and map', `let a := LynArr([1, 'b']); let m := LynObj(['k', a]); out := json_encode(m);`, '{"k":[1,"b"]}'],
  ['lists and maps as they are written', `let k := 'dyn'; let m := { a: 1, 'b c': 2, [k]: 3, n }; out := json_encode(m) + json_encode([]) + json_encode({});`, '{"a":1,"b c":2,"dyn":3,"n":7}[]{}'],
  ['numbers in sixteens', `out := $ff + 1;`, '256'],
  ['signs in texts', `out := 'a' + #66 + #$43 + "d\\t\\"" + 'e''s';`, `aBCd\t"e's`],
  ['comments', `// one\n (* two *) out := 'x'; /* three */`, 'x'],
  ['the values of a map as kinds', `let p := LynObj(['s', 5, 'i', '7', 'f', '1.5', 'b', 1]); out := p.GetStr('s') + str(p.GetInt('i') + 1) + str(p.GetFloat('f') * 2) + (if p.GetBool('b') then 'y' else 'n') + p.GetStr('none', '-') + str(p.GetInt('none', 4)) + p.Get('none', 'd');`, '583y-4d'],
  ['a value as a kind', `let v := LynStr('12'); out := v.AsStr + str(v.AsInt + 1) + str(v.AsFloat / 5) + (if v.AsBool then 'y' else 'n') + (if v.IsNull then 'y' else 'n') + (if person.Has('name') then 'y' else 'n') + v.ToJson;`, `12132.4yny"12"`],
  ['wrapped values', `out := str(LynInt('5') + LynFloat('0.5')) + LynStr(7) + (if LynBool(1) then 'y' else 'n');`, '5.57y'],
  ['and, or, not, in, xor', `out := (if (n = 7) and not (n = 8) or false then 'y' else 'n') + (if n in [6, 7] then 'y' else 'n') + (if (n = 7) xor true then 'y' else 'n');`, 'yyn'],
  ['&&, || and !', `out := (if n = 7 && !(n = 8) then 'y' else 'n') + (if n = 1 || n = 7 then 'y' else 'n');`, 'yy'],
  ['sorting by a function', `out := join(map(sort(rows, (a, b) => b['n'] - a['n']), r => r['s']), '');`, 'cba'],
  ['a function in a variable', `let twice := x => x * 2; out := twice(n);`, '14'],
  ['the browser\'s own', `out := Math.max(1, n) + window.location.pathname.length; localStorage.setItem('k', 'v'); out := str(out) + localStorage.getItem('k');`, '8v'],
  ['the event', `out := e.target.id;`, 'h', 'procedure(e)'],
  ['a handler without a frame', null, '8', 'n := n + 1; out := n'],
  ['an arrow', null, 'arrow', `() => begin out := 'arrow'; end`],
  ['an arrow with braces', null, 'ada', `(e) => { let who := lowercase(person['name']); out := who; }`],
  ['a function of the server, waited for', `let r := add(n, 5); out := r + 1;`, '13'],
  ['one that refuses', `try add(n, 1000); out := 'no'; except on e: Exception do out := e.message; end;`, 'Too much'],
  ['fetch', `let r := await fetch('/api/hello?name=Bob'); let d := await r.json(); out := d['hello'] + str(r.status);`, 'Bob200'],
  ['a function of the app\'s own', `out := shout(text);`, 'TEA!'],
  ['its own function with a loop', `out := digits(5);`, '12345'],
];
const STATE = `out := state(''); n := state(7); text := state('tea'); list := state(LynArr([LynInt(3), LynInt(1), LynInt(2)])); person := state(LynObj([LynStr('name'), LynStr('Ada'), LynStr('deep'), LynObj]));
  rows := state(LynJsonDecode('[{"n":1,"s":"a"},{"n":2,"s":"b"},{"n":3,"s":"c"}]'));`;
const handler = ([, code, , head]) => code === null ? head : `${head || 'procedure'} begin ${code}\n end`;

const dir = app('language', {
  'ui/pages/Handlers.lynpa': `
function shout(t: AnsiString): AnsiString;
begin
  Result := uppercase(t) + '!';
end;

function digits(upto: Integer): AnsiString;
var
  i: Integer;
begin
  Result := '';
  for i := 1 to upto do
    Result := Result + IntToStr(i);
end;

// @Rpc
// @Public
function add(a, b: Integer): Integer;
begin
  if b > 100 then LynThrow(422, 'Too much');
  Result := a + b;
end;

// @Route('GET', '/api/hello')
// @Public
function hello(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResJson(LynObj([LynStr('hello'), Req.Query['name']]));
end;

${HANDLERS.map((h, i) => view(`H${i}`, 'out, n, text, list, person, rows: TLynVal;', `  ${STATE}\n  Result := (<section id="s${i}"><button id="${h[0] === 'the event' ? 'h' : 'b' + i}" onClick={${handler(h)}}>go</button><pre>{out}</pre></section>);`, '// @Component')).join('\n')}
// @Page('/')
${view('Handlers', '', `  Result := (<main>${HANDLERS.map((h, i) => `<H${i} />`).join('\n')}</main>);`)}`,

  // ---- Markup of the server in a part that the browser draws again ----
  'ui/pages/Kept.lynpa': `
// @Component
function Clock(props: TLynVal): TLynNode;
var
  Row: TLynVal;
begin
  Row := DbQuery('SELECT ? AS v', [LynStr('of the database: ' + props['who'].AsStr)]).At[0];
  Result := (<em>{Row['v']}</em>);
end;

// @Component
function Box(props: TLynVal): TLynNode;
var
  open, n: TLynVal;
  badge: TLynNode;
begin
  open := state(props['open']);
  n := state(1);
  badge := LynUiBadge('new', 'success');
  Result := (
    <section class="box">
      <button onClick={procedure begin open := not open; n := n + 1; end}>{n}</button>
      {if open then <div class="in"><Clock who="Ada" />{badge}{props['children']}</div> else <p>closed</p>}
    </section>
  );
end;

// @Page('/kept')
function Kept(props: TLynVal): TLynNode;
begin
  Result := (<main><Box open={True}><b>child 1</b></Box><Box open={False}><b>child 2</b></Box></main>);
end;
`,

  'ui/pages/Place.lynpa': view('Place', 'list, m: TLynVal;', `  list := state(LynArr([LynInt(1)]));
  m := state(LynObj([LynStr('a'), LynInt(1)]));
  Result := (<main><b>{join(list, ',')}</b><i>{json_encode(m)}</i>
    <button id="push" onClick={procedure begin list.Push(2); end}>p</button>
    <button id="set" onClick={procedure begin m['b'] := 2; list[0] := 5; end}>s</button>
    <button id="del" onClick={procedure begin m.Del('a'); end}>d</button></main>);`, "// @Page('/place')"),

  // ---- Records given by value: Free Pascal on ARM64 freed the first while it made the second ----
  'ui/pages/ByValue.lynpa': `
function item(name: AnsiString; open: Boolean; owner, parts: TLynVal): TLynVal;
begin
  Result := LynObj([LynStr('name'), LynStr(name), LynStr('open'), LynBool(open), LynStr('owner'), owner, LynStr('parts'), parts]);
end;

function added(list, more: TLynVal): TLynVal;

  function both(x, y: TLynVal): TLynVal;
  begin
    Result := LynArr([x, y]);
  end;

begin
  if list.IsNull then list := LynArr;
  Result := both(both(list, LynNull), both(LynArr, more));
end;

// @Component
function Picker(props: TLynVal): TLynNode;
var
  n: TLynVal;
begin
  n := state(3);
  Result := (<p><button class="one" onClick={() => props['onPick'](1)}>1</button><button class="none" onClick={() => props['onPick']()}>0</button>
    <button class="two" onClick={procedure begin if n = 3 then begin props['onPick']('two'); end; end}>2</button><button class="n" onClick={() => props['onPick'](n)}>{n}</button></p>);
end;

// @Page('/by-value')
function ByValue(props: TLynVal): TLynNode;
var
  got, kept: TLynVal;
begin
  got := state('');
  kept := LynNull;
  Result := (<main><Picker onPick={(v) => begin got := json_encode(v); end} /><b>{got}</b>
    <pre>{LynArr([item('a', True, LynNull, LynArr), item('b', False, item('c', True, LynNull, LynArr), LynArr([item('d', False, LynNull, LynArr)]))]).ToJson}</pre>
    <pre>{added(LynNull, LynArr([LynInt(1)])).ToJson}{added(kept, LynArr).ToJson}{kept.ToJson}</pre></main>);
end;
`,

  // ---- Values in markup that only the server works out ----
  'ui/pages/Served.lynpa': `
function Money(cents: Int64; const sign: AnsiString): AnsiString;
begin
  Result := sign + FormatFloat('0.00', cents / 100);
end;

// @Page('/served')
function Served(props: TLynVal): TLynNode;
var
  total, i: Integer;
  names: TStringArray;
  p: TLynVal;
  ok: Boolean;
  rate: Double;
  part: TLynNode;
begin
  total := 1250; rate := 2.5; ok := True;
  names := TStringArray.Create('Ada', 'Bob');
  p := LynJsonDecode('{"n":5,"s":"x","list":[1,2]}');
  part := <i>part</i>;
  for i := 0 to High(names) do
    part := part + (<b>{names[i]}</b>);
  Result := (
    <main>
      <p id="a">{Money(total, '$')} {Money(p['n'], 'E')}</p>
      <p id="b">{names[1]} {Length(names)} {p.GetInt('n') + 1} {p.GetStr('s')} {p.Len}</p>
      <p id="c">{-total} {total div 100} {total mod 100} {rate * 2} {if ok and (total > 1) then 'yes' else 'no'}</p>
      <div id="d">{part}</div>
      <!-- a comment for who reads the source -->
      <p id="e" title="a &quot;b&quot;" hidden={not ok}>&#65;&#x42; &euro;</p>
      <p id="f">{LynInt(3)} {LynStr('t')} {LynFloat(1.5)} {if LynBool(True) then 1 else 0} {count(LynArr)} {count(LynArr([1, 2]))}</p>
      <ul>{map(filter(p['list'], x => x > 1), x => <li>{x}</li>)}</ul>
      (* not shown *)
    </main>
  );
end;

// @Page('/whole')
function Whole(props: TLynVal): TLynNode;
begin
  LynPageTitle('Its own & whole');
  LynPageStatus(410);
  Result := (<html lang="de"><head><meta charset="utf-8" /></head><body><p>whole</p></body></html>);
end;
`,
});

const s = await serve(dir);
const p = await open(s, '/');
same(p.errors, [], 'no errors in the browser');
for (const [i, h] of HANDLERS.entries()) {
  await p.click(`#s${i} button`);
  await p.idle(h[0].includes('server') || h[0] === 'fetch' || h[0].includes('refuses') ? 60 : 0);
  same(p.text(`#s${i} pre`), h[2], `in a handler: ${h[0]}`);
}
same(p.errors, [], 'no errors in the browser');
p.close();

const g = await open(s, '/place');
for (const [id, items, map] of [['push', '1,2', '{"a":1}'], ['set', '5,2', '{"a":1,"b":2}'], ['del', '5,2', '{"b":2}']]) {
  await g.click(`#${id}`);
  same([g.text('b'), g.text('i')], [items, map], `what is changed where it is, is drawn again: ${id}`);
}
g.close();

const v = await open(s, '/by-value');
same(v.all('pre').map(e => e.textContent), ['[{"name":"a","open":true,"owner":null,"parts":[]},{"name":"b","open":false,"owner":{"name":"c","open":true,"owner":null,"parts":[]},"parts":[{"name":"d","open":false,"owner":null,"parts":[]}]}]',
  '[[[],null],[[],[1]]][[[],null],[[],[]]]null'], 'values given by value, made by functions');
for (const [button, wants] of [['one', '1'], ['none', 'null'], ['two', '"two"'], ['n', '3']]) { await v.click(`.${button}`); same(v.find('b').textContent, wants, `a handler from the props, called with ${wants}`); }
same(v.errors, [], 'no errors in the browser');
v.close();

const k = await open(s, '/kept');
const inside = i => { const e = k.all('.box')[i].querySelector('.in'); return e && [...e.querySelectorAll('em, span, b')].map(x => x.textContent); };
const first = ['of the database: Ada', 'new', 'child 1'], second = ['of the database: Ada', 'new', 'child 2'];
same([inside(0), inside(1)], [first, null], 'the server draws what is open');
await k.click(k.all('.box button')[0]);
await k.click(k.all('.box button')[1]);
same([inside(0), inside(1)], [null, second], 'what only the server can make is there when a part opens');
await k.click(k.all('.box button')[0]);
await k.click(k.all('.box button')[1]);
await k.click(k.all('.box button')[1]);
same([inside(0), inside(1)], [first, second], 'and again');
same([k.all('.box button').map(b => b.textContent), k.errors], [['3', '4'], []], 'the rest of the part goes on');
check(!/SELECT \?/.test((await ask(s, '/kept')).text), 'how the server made it isn\'t in the page');
k.close();

const text = (html, id) => new RegExp(`id="${id}"[^>]*>(.*?)</(p|div)>`, 's').exec(html)?.[1].replace(/<!--.*?-->/g, '');
const served = (await ask(s, '/served')).text;
same(text(served, 'a'), '$12.50 E0.05', 'a function of the app with values of each kind');
same(text(served, 'b'), 'Bob 2 6 x 3', 'arrays of Pascal, and the values of a map');
same(text(served, 'c'), '-1250 12 50 5 yes', 'numbers of Pascal');
same(text(served, 'd'), '<i>part</i><b>Ada</b><b>Bob</b>', 'markup in variables');
check(served.includes('title="a &quot;b&quot;"') && text(served, 'e') === 'AB €', 'signs by their number and name', served);
same(text(served, 'f'), '3 t 1.5 1 0 2', 'wrapped values');
check(served.includes('<li>2</li>') && !served.includes('<li>1</li>') && !served.includes('who reads') , 'lists, and no comment in the page', served);
const whole = await ask(s, '/whole');
same(whole.status, 410, 'a page with another status');
check(/^<!DOCTYPE html>\s*<html lang="de">/.test(whole.text) && whole.text.split('<html').length === 2 && /<title>Its own &amp; whole<\/title>[^]*<\/head>/.test(whole.text), 'a page that brings its own <html>', whole.text);
await s.stop();

// ---- What stands in fields, as the server sends it and as the browser draws it ----
const fields = app('fields', { 'ui/pages/Index.lynpa': view('Index', 'n, lines, yes, no: TLynVal; own: AnsiString;', `  n := state(LynInt(GCurrentRequest.Query.GetInt('n')));
  lines := state(#10#10'after two </textarea>');
  yes := state(True);
  no := state(False);
  own := #10'own </b>';
  Result := (<main><button onClick={procedure begin n := n + 1; end}>{n}</button>
    <input id="yes" value={yes} /><input id="no" value={no} /><input id="fixed" value={True} />
    <textarea id="lines" value={lines}></textarea><textarea id="t-yes" value={yes}></textarea>
    <textarea id="own">{own}</textarea><pre id="pre">{own}</pre><pre id="pre-lines">{lines}</pre>
    {if n >= 0 then <section>{n}<input id="b-yes" value={yes} /><input id="b-no" value={no} /><textarea id="b-lines" value={lines}></textarea>
      <textarea id="b-yes-area" value={yes}></textarea><textarea id="b-own">{own}</textarea><pre id="b-pre">{own}</pre></section> else null}
  </main>);`, `// @Page('/')`) });
const fs_ = await serve(fields);
const TWO = '\n\nafter two </textarea>', OWN = '\nown </b>';
const FIELDS = { yes: '1', no: '', fixed: '1', lines: TWO, 't-yes': '1', own: OWN, pre: OWN, 'pre-lines': TWO, 'b-yes': '1', 'b-no': '', 'b-lines': TWO, 'b-yes-area': '1', 'b-own': OWN, 'b-pre': OWN };
{
  const { JSDOM } = await import('jsdom');
  const all = d => Object.fromEntries(Object.keys(FIELDS).map(id => { const e = d.getElementById(id); return [id, e.localName === 'pre' ? e.textContent : e.value]; }));
  same(all(new JSDOM((await ask(fs_, '/')).text).window.document), FIELDS, 'fields as the server sends them');
  const p = await open(fs_, '/');
  same(all(p.document), FIELDS, 'and once the scripts ran');
  await p.click('button');
  same([all(p.document), p.errors], [FIELDS, []], 'and when the page changed');
  p.close();
  const late = await open(fs_, '/?n=-1');
  await late.click('button');
  same([all(late.document), late.errors], [FIELDS, []], 'and in a part that the browser draws');
  late.close();
}
await fs_.stop();

// ---- How a file may be written ----
const free = app('written', { 'ui/pages/Index.lynpa': `
uses
  Math,
  StrUtils, // more
  DateUtils;

(* it's a "comment" with <b> *)
// it's
{ another: <p>it's }

function Sum3(A: Integer;
  B: Integer = 2;
  C: Integer = 3): Integer;
begin
  Result := A + B + C;
end;

function Pairs(const X, Y: TLynVal; // two of them
  Sep: AnsiString = ';' (* between; *)): AnsiString;
begin
  Result := X.AsStr + Sep + Y.AsStr;
end;

// @Component
function Box(title: AnsiString; n: Integer = 4): TLynNode;
begin
  Result := (<b title={title}>{title}{n}</b>);
end;

// @Route('/r')
function Second: TLynNode;
begin
  Result := (<p>second</p>);
end;

// @Page('/')
function Index(props: TLynVal): TLynNode;
var t: AnsiString; t2: TLynVal;
begin
  t2 := state(0);
  t := IfThen(Max(1, 2) = 2, 'max', 'min'); (* it's <i> *)
  { <p>'</p> }
  Result := (<main>
    <input pattern="\\d+" title='it''s' />
    <a href="/x" title="a &quot;q&quot; b">x</a>
    {/* it's a note */}
    <p>{t} {Sum3(1)} {Pairs(LynStr('a'), LynStr('b'))}</p>
    <Box title="hi" />
    <p>This site
uses cookies; it says so
    uses them</p>
    <button onClick={procedure begin /* it's */ t2 := 1; end}>{t2}</button>
  </main>);
end;
` });
const f = await serve(free);
const read = (await ask(f, '/')).text;
check(read.includes('pattern="\\d+" title="it&#039;s"') && read.includes('title="a &quot;q&quot; b"'), 'a backslash in an attribute is a backslash', read);
check(read.includes('<p>max 6 a;b</p>'), 'uses and heads over several lines, with comments', read);
check(read.includes('<b title="hi">hi4</b>'), 'a prop that isn\'t given has its default value', read);
check(read.includes('This site\nuses cookies; it says so\n    uses them</p>'), 'a text that starts with uses', read);
check((await ask(f, '/r')).text.includes('<p>second</p>'), '@Route with markup is a page');
await f.stop();

// ---- What is refused ----
const page = (vars, body) => view('Index', vars, body, `// @Page('/')`);
const inHandler = code => page('a: TLynVal;', `  a := state(1);\n  Result := (<button onClick={procedure begin\n${code}\n  end}>{a}</button>);`);
const inMarkup = code => page('a: TLynVal;', `  a := state(1);\n  Result := (<main>\n${code}\n  </main>);`);
const REFUSED = [
  ['a wrong end of a statement', inHandler(`a := 1 a := 2;`), 8, /Expected ;/],
  ['with', inHandler(`with a do a := 1;`), 8, /with isn't available/],
  ['a range in case', inHandler(`case a of 1..3: a := 1; end;`), 8, /Ranges in case/],
  ['try with nothing after it', inHandler(`try a := 1; end;`), 8, /Expected except before "end"/],
  ['two kinds of errors', inHandler(`try a := 1; except on e: Exception do a := 2; on f: Exception do a := 3; end;`), 8, /Only one "on"/],
  ['a text in `', inHandler('a := `x`;'), 8, /not in `/],
  ['a text that doesn\'t end', inHandler(`a := 'x;`), 7, /Unclosed/],
  ['the address of a function', inHandler(`a := @foo;`), 8, /address/],
  ['...', inHandler(`a := [...a];`), 8, /concat\(\) or merge\(\)/],
  ['a statement that does nothing', inHandler(`a + 1;`), 8, /does nothing/],
  ['push() without its result', inHandler(`push(a, 1);`), 8, /push\(\) gives a new list/],
  ['a value that isn\'t a variable', inHandler(`a + 1 := 2;`), 8, /Only a variable|:=/],
  ['a component that is called', view('Part', '', `  Result := (<p>x</p>);`, '// @Component') + inHandler(`a := Part(1);`), 13, /as a tag: <Part/],
  ['an arrow with an assignment', page('a: TLynVal;', `  a := state(1);\n  Result := (<button onClick={() => a := 2}>{a}</button>);`), 7, /between begin and end/],
  ['odd pairs', inHandler(`a := LynObj(['k']);`), 8, /takes pairs/],
  ['too many values for Push', inHandler(`a.Push(1, 2);`), 8, /takes one value/],
  ['a name of a map after a point', inMarkup(`{a.name}`), 8, /in brackets: \['name'\]/],
  ['a method in markup', inMarkup(`{a.toFixed(2)}`), 8, /only in handlers|isn't available in markup/],
  ['new in markup', inMarkup(`{new Date()}`), 8, /works in handlers/],
  ['state() in markup', inMarkup(`{state(1)}`), 8, /before the markup/],
  ['the browser\'s functions in markup', inMarkup(`{navigate('/')}`), 8, /only works in handlers/],
  ['map() without a function', inMarkup(`{map(a)}`), 8, /needs a list and a function/],
  ['a statement in markup', inMarkup(`{for i := 1 to 2 do a}`), 8, /statement/],
  ['a function in a tag', inMarkup(`<script>x</script>`), 8, /script/],
  ['an address that runs code', inMarkup(`<a href="javascript:alert(1)">x</a>`), 8, /H-25/],
  ['an attribute without quotes', inMarkup(`<p class=x>x</p>`), 8, /quote/i],
  ['an attribute without a value', inMarkup(`<p class=></p>`), 8, /value|quote/i],
  ['a tag that ends in another way', inMarkup(`<p>x</p x>`), 8, /Expected ">"/],
  ['a sign that is none', inMarkup(`<p>&#xD800;</p>`), 8, /is no character/],
  ['braces that don\'t end', page('', `  Result := (<p>{1 + (2</p>);`), 4, /LYN/],
  ['state in the wrong place', page('a: TLynVal;', `  if 1 > 0 then\n    a := state(1);\n  Result := (<p>{a}</p>);`), 7, /top of the component|if|state/],
  ['state twice', page('a: TLynVal;', `  a := state(1);\n  a := state(2);\n  Result := (<p>{a}</p>);`), 7, /twice/],
  ['state in a number of Pascal', page('a: Integer;', `  a := state(1);\n  Result := (<p>{a}</p>);`), 6, /TLynVal/],
  ['an option of call() that isn\'t one', page('a: TLynVal;', `  a := call('/x', LynObj([LynStr('methode'), LynStr('POST')]));\n  Result := (<p>{a['data']}</p>);`), 6, /not "methode"/],
  ['a note without its )', `// @Page('/'\n${view('Index', '', `  Result := (<p>x</p>);`)}`, 1, /needs its \)/],
  ['something behind a note', `// @Page('/') home\n${view('Index', '', `  Result := (<p>x</p>);`)}`, 1, /nothing behind it/],
  ['a parameter of a kind that no request has', `// @Rpc\n// @Public\nfunction f(x: TStringList): Integer;\nbegin\n  Result := 1;\nend;\n`, 3, /Parameter x can be/],
  ['and before a comparison', inMarkup(`{if a > 0 and a < 5 then 'x' else 'y'}`), 8, /Brackets are missing.*a and \(b > c\)/],
  ['or behind one', inHandler(`if a = 1 or a = 2 then a := 3;`), 8, /Brackets are missing.*a or \(b = c\)/],
  ['not before a comparison', inMarkup(`{if not a = 1 then 'x' else 'y'}`), 8, /Brackets are missing.*not \(a = b\)/],
  ['uses without an end', `uses\n  Math\n// (nothing more)\n`, 1, /end with ;/],
  ['@Field without a name', `// @Admin\n// @Field(label='Why')\nfunction f(why: AnsiString): Integer;\nbegin\n  Result := 1;\nend;\n`, 2, /needs the name of the parameter/],
  ['@RateLimit of nothing', `// @Rpc\n// @Public\n// @RateLimit(0, 60)\nfunction f: Integer;\nbegin\n  Result := 1;\nend;\n`, 3, /whole numbers above 0/],
  ['markup in a function that gives none', `function f: Integer;\nbegin\n  Result := <p>x</p>;\nend;\n`, 3, /TLynNode/],
  ['an attribute that does not end', inMarkup(`<p class="x>x</p>`), 8, /Unterminated|LYN00/],
  ['a tag that does not end', page('', `  Result := (<p class="x"`), 5, /Unexpected character ";"/],
  ['a sign that is no attribute', inMarkup(`<p ;>x</p>`), 8, /Unexpected character ";" in <p>/],
  ['context() with a key that is computed', page('a, k: TLynVal;', `  k := LynStr('x');\n  a := context(k.AsStr, LynInt(1));\n  Result := (<p>{a}</p>);`), 7, /needs its key as a text/],
  ['sort() by a function in markup', inMarkup(`{map(sort(a, (x, y) => x - y), x => <b>{x}</b>)}`), 8, /only works in handlers: sort the list before/],
  ['a handler that gives a function', inMarkup(`<button onClick={() => () => a}>x</button>`), 8, /gives a function/],
  ['a statement that gives markup', inMarkup(`{if a > 1 then a := 2}`), 8, /LYN/],
  ['a part of a request that isn\'t one', page('a: TLynVal;', `  a := call('/x');\n  Result := (<p>{a['dataa']}</p>);`), 7, /'loading'/],
  ['a request as a value', page('a: TLynVal;', `  a := call('/x');\n  Result := (<p>{a}</p>);`), 7, /is a request: read/],
  ['options of call() that are computed', page('a, o: TLynVal;', `  o := LynObj;\n  a := call('/x', o);\n  Result := (<p>{a['data']}</p>);`), 7, /stand there as they are/],
  ['state of a function without markup at its end', page('a: TLynVal;', `  a := state(1);\n  Result := LynH('p', LynObj);`), 2, /has to end with its markup/],
  ['a change of what isn\'t state', page('a, b: TLynVal;', `  a := state(1);\n  b := LynInt(1);\n  Result := (<button onClick={procedure begin b := 2; end}>{a}</button>);`), 8, /isn't state/],
  ['a guarded function without @Rpc in a handler', `function secret: Integer;\nbegin\n  Result := 1;\nend;\n` + inHandler(`a := nothere(1);`), 12, /nothere/],
  ['try without except in braces', inHandler(`try { a := 1; } a := 2;`), 8, /except or finally|catch/],
  ['a map without its key', inHandler(`a := { : 1 };`), 8, /Expected a key/],
  ['an end that is missing', inHandler(`a := (1 + 2;`), 8, /Expected \)/],
  ['nothing after :=', inHandler(`a := ;`), 8, /Unexpected ";"$/m],
  ['StringReplace with a flag of its own', inHandler(`a := StringReplace('a', 'b', 'c', [rfOther]);`), 8, /rfReplaceAll/],
  ['live() without a name', page('a: TLynVal;', `  a := live(1, 2);\n  Result := (<p>{a}</p>);`), 6, /AnsiString/],
];
for (const [what, source, line, says] of REFUSED) {
  const r = await run(['check', app('refused', { 'ui/pages/Index.lynpa': source })]);
  const at = r.out.split('\n').find(l => l.includes('Index.lynpa')) || r.out;
  check(r.code === 1 && says.test(r.out), `refused: ${what}`, r.out.slice(0, 600));
  check(at.includes(`Index.lynpa:${line}:`), `it is said for line ${line}: ${what}`, at.slice(0, 400));
}

// ---- The line that a message names, behind calls and in markup over several lines ----
const P = `// @Page('/')`;
const LINES = {
  bodyAfterCall: [view('Index','a: TLynVal;',`  a := LynInt(1);\n  LynPageTitle(\n    'x'\n  );\n  a := nothere;\n  Result := (<p>{a}</p>);`,P), 10],
  bodyAfterCallState: [view('Index','a, b: TLynVal;',`  a := state(1);\n  LynPageTitle('x');\n  b := a.nothere;\n  Result := (<p>{b}</p>);`,P), 8],
  bodyTypes: [view('Index','a: TLynVal; i: Integer;',`  a := state(1);\n  LynPageTitle('x');\n\n  i := 'text';\n  Result := (<p>{a}</p>);`,P), 9],
  handler: [view('Index','a: TLynVal;',`  a := state(1);\n  Result := (<button onClick={procedure begin\n    navigate('/x');\n    foo(\n      1);\n    a := 2;\n  end}>{a}</button>);`,P), 9],
  handler2: [view('Index','a: TLynVal;',`  a := state(1);\n  Result := (<button onClick={procedure begin\n    navigate('/x');\n\n    b := 2;\n  end}>{a}</button>);`,P), 10],
  handler3: [view('Index','a: TLynVal;',`  a := state(1);\n  Result := (<button onClick={procedure begin\n    navigate(\n      '/x'\n    );\n    a := 2 +;\n  end}>{a}</button>);`,P), 11],
  handler4: [view('Index','a: TLynVal;',`  a := state(1);\n  Result := (<button onClick={procedure begin\n    navigate('/x');\n    a.foo := 2; b();\n    c := 1;\n  end}>{a}</button>);`,P), 9],
  markup: [view('Index','a: TLynVal;',`  a := LynInt(1);\n  Result := (<p>\n    {str(\n      1)}\n    {nothere(a)}\n  </p>);`,P), 10],
  markup2: [view('Index','a: TLynVal;',`  a := state(1);\n  Result := (<p>\n    {str(\n      a)}\n    {str(1) +\n      nothere(2)}\n  </p>);`,P), 11],
  exprMulti: [view('Index','a: TLynVal;',`  a := state(1);\n  Result := (<p>\n    {str(\n      a) + \n      nothere(a)}\n  </p>);`,P), 10],
  helper: [`function f(a: Integer): Integer;\nbegin\n  Result := LynInt(\n    1).AsInt;\n  Inc(a);\n  a := 'x';\nend;\n` + view('Index','',`  Result := (<p>{f(1)}</p>);`,P), 6],
  slice: [view('Index','a: TLynVal; b: AnsiString;',`  a := state(1);\n  b := 'x';\n  LynPageTitle('y');\n  if a.AsInt > 1 then\n    b := frob(a);\n  Result := (<p>{b}</p>);`,P), 10],
};
for (const [what, [source, line]] of Object.entries(LINES)) {
  const at = (await run(['check', app('refused', { 'ui/pages/Index.lynpa': source })])).out.split('\n')[0];
  check(at.includes(`Index.lynpa:${line}:`), `the line of a mistake: ${what} (${line})`, at.slice(0, 400));
}

// ---- A long file is read in a time that grows with its length ----
{
  const since = Date.now();
  const r = await run(['check', app('long', { 'ui/pages/Index.lynpa': 'function twice(a: Integer): Integer;\nbegin\n  Result := a + 1;\nend;\n\n'.repeat(100000) })], { timeout: 60000 });
  check(r.code === 1 && /Index.lynpa:6:.*twice is declared twice/.test(r.out), '100,000 functions of one name', r.out.slice(0, 300));
  check(Date.now() - since < 20000, 'are refused within 20 seconds', `${Date.now() - since} ms`);
}
done('language');
