// What the server draws and what the browser draws must be the same HTML. The browser only touches what changed, so
// comparing after a click says nothing about the rest. Here the whole part goes away and comes back: after two clicks
// every expression in it was worked out by the browser.
import { app, serve, open, check, same, done, view } from './lib.mjs';

// The names are state: see STATE
const EXPRESSIONS = [
  'text', 'empty', 'n', 'dec', 'neg', 'big', 'none', 'yes', 'no', "json['name']", "json['missing']", "json['deep']['x']", "json['t']", "json['nul']", 'list', 'list[1]', 'list[9]', "rows[0]['s']",
  'n + 1', 'n * dec', 'n / 2', '10 / 4', '10 div 4', '-7 div 2', '-7 mod 3', '7 mod 4', 'n - 100', '0.1 + 0.2', 'whole * 0.1', 'whole * 0.1 + 0.2', 'whole / 0.7', '-n', '3 * 1.5', 'big + 1', '1.0', '1.50', '1e21', '0.000001', '0.0000001', '100000000 * 100000000', '1234567890123',
  "text + '!'", "str(n) + ' x ' + str(dec)", "'a' + empty + 'b'", "'5' + '2'", "'it''s'", "json['name'] + ' L.'", "str(json['nul'])", "str(json['t'])", "str(dec)", "str(1e21)",
  "if n = 7 then 'yes' else 'no'", "if n <> 7 then 1 else 2", "if text = 'Tea & <b>cup</b>' then 'same' else 'other'", "if (n > 3) and (dec < 5) then 1 else 2", "if (n = 1) or (n = 7) then 1 else 2", "if (n = 1) xor (n = 7) then 1 else 2",
  "if not (n = 7) then 1 else 2", "if 'b' > 'a' then 1 else 2", "if '10' < '9' then 1 else 2", "if n >= 7 then 'ge' else 'lt'", "if n in [1, 7] then 'in' else 'out'", "if yes then 't' else 'f'", "if none = null then 'null' else 'some'", "if empty = null then 'null' else 'some'",
  "if '7' = n then 'eq' else 'ne'", "if json['t'] = true then 'eq' else 'ne'", "if truthy(list) then 1 else 0", "if truthy(empty) then 1 else 0", "if truthy('0') then 1 else 0", "if truthy(n) then 1 else 0",
  "coalesce(json['missing'], 'none')", "coalesce(json['zero'], 'none')", "coalesce(empty, 'none')", "json['missing'] ?? 'none'", 'n = 7 ? 1 : 2', "get(json, 'name', '-')", "get(json, 'missing', '-')",
  'length(text)', 'length(utf)', 'length(list)', 'count(rows)', 'length(json)', 'lowercase(text)', 'uppercase(text)', 'uppercase(utf)', 'copy(text, 1, 3)', 'copy(utf, 2, 3)', "copy(text, 5)", "pos('cup', text)", "pos('zz', text)", "trim('  a b ')", "'[' + trimleft('  a ') + ']'",
  'inttostr(n)', "strtoint('12') + 1", "strtointdef('x', 5)", "strtointdef('1.5', 5)", "strtointdef(' 7', 5)", "strtofloat('2.5') * 2", "strtofloatdef('', 1)", 'floattostr(dec)', 'booltostr(yes, true)', "num('12.50')", "num('')",
  "formatfloat('0.00', dec)", "formatfloat('0.00', 1.005)", "formatfloat('0.00', 2.675)", "formatfloat('#,##0', 1234567)", "formatfloat('#,##0.00', -1234.5)", 'formatmoney(123456)', 'formatmoney(-5)', "format('%s has %d (%.2f)', ['Ada', n, dec])", "format('%5d|%-5s|%.3d', [n, 'a', n])",
  "stringreplace(text, 'cup', 'mug', [rfReplaceAll])", "stringreplace('aXaX', 'X', '-', [])", "stringreplace('aXax.', 'x.', '$&', [rfReplaceAll, rfIgnoreCase])", "stringreplace('aXax', 'x', '-', [rfIgnoreCase])", "join(splitstring('a,b,c', ','), '-')", "count(splitstring('', ','))", "join(list, '-')", "if containsstr(text, 'cup') then 1 else 0", "if containstext(text, 'CUP') then 1 else 0", "if startswith(text, 'Tea') then 1 else 0", "if endswith(text, '</b>') then 1 else 0", 'urlencode(text)', 'urlencode(utf)',
  "'[' + trimright(' a  ') + ']'", "join(map(entries(order), e => str(e['key']) + str(e['value'])), ',')", "format('%x %% %n %n', [255, 1234567.891, -5])", "format('%.3d|%e|%s', [-5, 1, null])", "strtofloat('1e3') + 1", "num('2.5e-3')", "str(1e25)", "formatfloat('0.00', 1e15)", "formatfloat('0', 1e21)", "formatfloat('0.000', 0.00000123)", "formatfloat('#.##', 0.5)", "z_index('modal') + z_index('nowhere')", 'z_index()', "count('')", "str(0 - 0)", "7 / 2 * 2 = 7", "lower(upper('äß'))", "str(LynFloat(3))", "asint('7.9')", "asint('x')", "asstr(null)", "asstr(yes)", "slice(list, 1)", "splitstring('a b', ' ')", "stringreplace(utf, 'é', 'e', [rfReplaceAll])", "copy(text, -1, 3)", "copy(text, 3, 99)", "copy(text, 99, 3)", "pos('', text)",
  'round(2.5)', 'round(3.5)', 'round(-2.5)', 'round(2.4)', 'trunc(-2.5)', 'floor(-2.5)', 'ceil(2.1)', 'abs(neg)', 'max(1, n)', 'min(1, n)', 'sum(list)', 'max(list)', 'min(list)',
  "join(keys(json), ',')", "join(keys(order), ',')", "join(values(order), ',')", "order['2']", 'length(order)', "if haskey(order, '1') then 1 else 0", "join(keys(merge(order, { z: 1, '0': 2 })), ',')", "json_encode(order)", 'json_encode(rows)', 'json_encode(text)', "json_encode(1.5)", "json_encode(dec * 2)", "json_decode('{\"b\":1,\"1\":2}')['b']", "join(keys(json_decode('{\"b\":1,\"1\":2}')), ',')",
  "join(reverse(list), ',')", "join(push(list, 9), ',')", "join(slice(list, 1, 2), ',')", "join(slice(list, -1), ',')", "join(concat(list, [9]), ',')", "if includes(list, 3) then 'in' else 'out'", "join(range(1, 4), ',')", "join(sort(list), ',')", "join(sort(['b', 'a', 'B']), ',')", "join(sort(rows, (a, b) => b['n'] - a['n']) |> 0, '')",
  "join(map(list, x => x * 2), ',')", "length(filter(list, x => x > 2))", "find(rows, r => r['n'] = 2)['n']", "if some(list, x => x > 2) then 1 else 0", "if every(list, x => x > 2) then 1 else 0", "join(map(rows, r => str(r['s'])), '|')", "join(map(filter(rows, r => r['n'] > 1), r => r['n'] * 10), ',')", "map(list, (x, i) => str(i) + ':' + str(x))[2]",
  "classes(['a', if n = 7 then 'b' else '', ''])", "classes({ on: n = 7, off: n = 8 })", "classes(['a', ['b', n = 7], ['c', n = 8], ['d', 1], ['e', null], [' f ', 'g']], True, False, null)", "classes(['x', n])", 'doubled(n)', "greet('Ada', n)", 'server', "server + ' ' + str(n)", 'whole',
].filter(e => !e.includes('|>'));
const MARKUP = [
  '<p>{n}{\' \'}{text}</p>', "<p title={text} class={if n = 7 then 'on' else 'off'}>x</p>", '<p hidden={n = 7}>x</p>', '<p hidden={n = 8}>x</p>', '<input type="text" value={text} disabled={n > 100} required />',
  '<input type="checkbox" checked={n = 7} />', '<a href={url}>bad</a>', "<a href={'/x?q=' + urlencode(text)}>ok</a>", '<img src={url} alt="" />', '<a href={dataurl}>d</a>',
  "<ul>{map(list, (x, i) => <li class={'n' + str(i)}>{x}{if i = 0 then <b>first</b> else null}</li>)}</ul>", "<table><tbody>{map(rows, r => <tr key={r['n']}><td>{r['n']}</td><td>{r['s']}</td></tr>)}</tbody></table>",
  '<p>{if n = 7 then <b>a</b> else <i>b</i>}</p>', "<p>a{null}b{''}c{false}{true}</p>", "<p>&amp; &lt; &copy; “x” it's // fine</p>", '<><b>1</b><i>2</i></>', "<p style={'width:' + str(n) + 'px'}>w</p>",
  '<select value={pick}><option value="a">A</option><option value="b">B</option></select>', "<p data-n={n} aria-hidden={n = 7}>d</p>", '<textarea value={text}></textarea>', '<textarea>{text}</textarea>', '<p>{server}</p>', '<Tag n={n} label={text}><i>in</i></Tag>', '<p tabindex={0} lang="en">z</p>',
  '<p>{if n > 5 then <span>{map(list, x => <b>{x + n}</b>)}</span> else null}</p>', '<svg viewBox="0 0 10 10"><circle cx={n} cy="5" r="2" /></svg>', '<p>{list}</p>', '<p>{[<b>1</b>, <i>2</i>]}</p>', '<p>{LynIf(n = 7, <b>7</b>, null)}</p>', '<br />', '<circle r={dec / 1000000} />', '<p title={1e21} data-x={0.00001}>t</p>', '<textarea rows={2}>{n} rows</textarea>', '<details open={yes}><summary>s</summary>t</details>',
];
const STATE = `
  show := state(True);
  text := state('Tea & <b>cup</b>'); utf := state('ñandú café 😀'); empty := state(''); n := state(7); dec := state(2.50); neg := state(-3.5); big := state(LynInt(123456789012345));
  none := state(LynNull); yes := state(True); no := state(False); url := state('javascript:alert(1)'); dataurl := state('data:text/html,<script>1</script>'); pick := state('b');
  list := state(J('[3,1,2]')); rows := state(J('[{"n":1,"s":"<a>"},{"n":2,"s":null}]'));
  json := state(J('{"name":"Ada","deep":{"x":4},"zero":0,"t":true,"f":false,"nul":null}'));
  order := state(J('{"b":1,"2":5,"1":3}'));
  server := 'from <C>'; whole := 12.0;`;
const NAMES = 'show, text, utf, empty, n, dec, neg, big, none, yes, no, url, dataurl, pick, list, rows, json, order: TLynVal;\n  server: AnsiString;\n  whole: Double;';
const HELPERS = `function J(const S: AnsiString): TLynVal;
var
  Ok: Boolean;
begin
  Result := LynJsonDecode(S, Ok);
end;

function doubled(x: TLynVal): TLynVal;
begin
  Result := x * 2;
end;

function greet(name: AnsiString; times: Integer): AnsiString;
begin
  Result := name + ' ' + IntToStr(times);
  if times > 5 then Result := Result + '!';
end;

// @Component
function Tag(props: TLynVal): TLynNode;
begin
  Result := (<span class={'tag' + str(props['n'])}>{props['label']}{props['children']}</span>);
end;
`;

// A value of the server in the page, by which the state starts; the browser gets there from 0 with a button
const NEXT = '<button onClick={procedure begin if n = 2 then n := 0 else n := n + 1; end}>next</button>';
const VIEWS = {
  Computed: ['t: TLynVal;', "t := n * 10;", `<div>{t} {if t > 5 then 'big' else 'small'}${NEXT}</div>`],
  Chain: ['a, b: TLynVal;', "a := n + 1; b := a * a;", `<div class={'c' + str(b)}>{a}/{b}${NEXT}</div>`],
  Nested: ['', '', `<div>{if n = 0 then <p>{if n = 0 then <b>in</b> else <i>out</i>}</p> else <u>{'n' + str(n)}</u>}${NEXT}</div>`],
  Nothing: ['', '', `<div>{if n = 2 then <b>two</b> else null}${NEXT}</div>`],
  Rows: ['', '', `<ul>{map(range(1, n + 1), i => <li key={i}>{i}</li>)}<li>${NEXT}</li></ul>`],
  Fragment: ['', '', `<><i>{n}</i>${NEXT}</>`],
  Child: ['', '', `<div><Tag n={n} label={'l' + str(n)} />${NEXT}</div>`],
};

const dir = app('same', {
  'ui/pages/Index.lynpa': `uses same_parts;\n\n// @Page('/')\n${view('Index', NAMES, `${STATE}
  Result := (<main><button id="toggle" onClick={procedure begin show := not show; end}>toggle</button>
    {if show then <div id="all">
${EXPRESSIONS.map(e => `      <p>{${e}}</p>`).join('\n')}
${MARKUP.map(m => `      <section>${m}</section>`).join('\n')}
    </div> else null}
  </main>);`)}`,
  'ui/Parts.lynpa': `// @Unit('same_parts')\n${HELPERS}`,
  'ui/pages/Views.lynpa': `uses same_parts;\n\n${Object.entries(VIEWS).map(([v, [vars, body, markup]]) => view(`V${v}`, `n: TLynVal; ${vars}`, `  n := state(StrToIntDef(GCurrentRequest.Query.GetStr('n'), 0)); ${body}\n  Result := (${markup});`, '// @Component')).join('\n')}
// @Page('/views')\n${view('Views', '', `  Result := (<main>${Object.keys(VIEWS).map(v => `<section id="${v}"><V${v} /></section>`).join('\n')}</main>);`)}`,
});

const s = await serve(dir);
const p = await open(s, '/');
const rows = () => p.all('#all > *').map(e => p.bare(e));
const drawn = rows();
same(p.errors, [], 'no errors in the browser');
same(drawn.length, EXPRESSIONS.length + MARKUP.length, 'the server draws every row');
await p.click('#toggle');
check(!p.find('#all'), 'the part goes away');
await p.click('#toggle');
const again = rows();
[...EXPRESSIONS, ...MARKUP].forEach((e, i) => same(again[i], drawn[i], `the browser draws what the server drew: ${e}`));
if (process.env.SHOW) [...EXPRESSIONS, ...MARKUP].forEach((e, i) => console.log(`${e.padEnd(60)} ${drawn[i]}`));
same(p.errors, [], 'no errors in the browser');
p.close();

const byServer = [];
for (const n of [0, 1, 2]) { const q = await open(s, `/views?n=${n}`); byServer.push(Object.fromEntries(q.all('main > section').map(e => [e.id, q.bare(e)]))); q.close(); }
const q = await open(s, '/views?n=0');
for (const v of Object.keys(VIEWS)) {
  check(new Set(byServer.map(x => x[v])).size > 1, `${v} changes with the state`);
  for (const n of [1, 2, 0]) { await q.click(`#${v} button`); same(q.bare(q.find(`#${v}`)), byServer[n][v], `${v} with ${n}, reached in the browser`); }
}
same(q.errors, [], 'no errors in the browser');
q.close();
await s.stop();
done('same on both sides');
