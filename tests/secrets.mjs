// What the server ruled out stays on the server: a condition that reads no state is decided there, and what only the
// other side needs is nowhere in the page. Each case is drawn for a guest and for an admin, and the whole answer is
// searched. In jsdom each case then goes through the states and must show what the server shows for them.
//   node tests/secrets.mjs [case ...]
import { app, ask, check, done, open, rpc, run, same, serve, sleep } from './lib.mjs';

const NEXT = '<button onClick={procedure begin n := if n = 2 then 0 else n + 1; end}>next</button>';
const OUT = `<div>{n}<b>{v}</b>${NEXT}</div>`, NO = `<p>no${NEXT}</p>`, YES = `<p>{secret}${NEXT}</p>`;
const M = 'm: TLynVal;', V = 'v: AnsiString;', SHOW = 'show: Boolean; v: AnsiString;', ROWS = 'rows: TLynVal;';
/** [variables, statements, markup]. Each must show the secret to an admin for some n */
const CASES = {
  return: ['', `if not admin then Exit(<p>denied</p>);`, `<div>{if (n > 0) then ${YES} else ${NO}}</div>`],
  value: [V, `if admin then v := secret else v := 'no';`, OUT],
  valueNot: [V, `v := 'no'; if not (not admin) then v := secret;`, OUT],
  valueState: [V, `v := 'no'; if admin and (n > 0) then v := secret;`, OUT],
  valueStateBack: [V, `v := 'no'; if (n > 0) and admin then v := secret;`, OUT],
  valueElse: [V, `if not admin or (n = 0) then v := 'no' else v := secret;`, OUT],
  and: ['', '', `<div>{if admin and (n > 0) then ${YES} else ${NO}}</div>`],
  andBack: ['', '', `<div>{if (n > 0) and admin then ${YES} else ${NO}}</div>`],
  brackets: ['', '', `<div>{if (n > 0) and ((admin)) then ${YES} else ${NO}}</div>`],
  or: ['', '', `<div>{if not admin or (n = 0) then ${NO} else ${YES}}</div>`],
  orBack: ['', '', `<div>{if (n = 0) or not admin then ${NO} else ${YES}}</div>`],
  not: ['', '', `<div>{if not (not admin or (n = 0)) then ${YES} else ${NO}}</div>`],
  nested: ['', '', `<div>{if admin then (if (n > 0) then <b>{secret}</b> else null) else null}${NEXT}</div>`],
  nestedBack: ['', '', `<div>{if (n > 0) then (if admin then <b>{secret}</b> else null) else null}${NEXT}</div>`],
  signs: ['', '', `<div>{admin && (n > 0) ? <b>{secret}</b> : 'no'}${NEXT}</div>`],
  inText: ['', '', `<div>{str(n) + ' ' + (if admin and (n > 0) then secret else 'no')}${NEXT}</div>`],
  ifThen: ['', '', `<div>{IfThen(admin and (n > 0), secret, 'no')}${NEXT}</div>`],
  attribute: ['', '', `<div><b title={if admin and (n > 0) then secret else 'no'}>x</b>${NEXT}</div>`],
  attributeBack: ['', '', `<div>{if (n > 0) and admin then <b title={secret}>x</b> else null}${NEXT}</div>`],
  joined: ['', '', `<div title={if admin and (str(n) + secret = '1hu' + 'sh-joined') then 'right' else 'no'}>{if admin then <b>{secret}{n}</b> else null}${NEXT}</div>`],
  always: ['', '', `<div>{if admin then <b>{secret}{n}</b> else null}${NEXT}</div>`],
  handler: [M, `m := state('');`, `<div>{n}{m}{if admin then <u onClick={procedure begin m := secret; end}>s</u> else null}${NEXT}</div>`],
  handlerIf: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin if admin then m := secret; end}>s</u>${NEXT}</div>`],
  handlerReturn: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin if not admin then exit; m := secret; end}>s</u>${NEXT}</div>`],
  handlerReturnIn: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin if (n >= 0) then begin if not admin then begin m := 'no'; exit; end; m := secret; end; end}>s</u>${NEXT}</div>`],
  handlerElse: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin if not admin or (n = 0) then m := 'no' else m := secret; end}>s</u>${NEXT}</div>`],
  handlerLocal: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin let may := admin and (n > 0); if may then m := secret; end}>s</u>${NEXT}</div>`],
  handlerCase: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin case role of 'member', '': m := 'no'; 'admin': m := secret; end; end}>s</u>${NEXT}</div>`],
  handlerWhile: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin while admin and (m <> secret) do m := secret; end}>s</u>${NEXT}</div>`],
  handlerRow: [M, `m := state('');`, `<div>{n}{m}{if (n >= 0) and admin then <p>{map(LynArr([1, 2]), x => <u key={x} onClick={procedure begin m := secret + str(x); end}>t</u>)}</p> else null}${NEXT}</div>`],
  handlerLater: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin let may := admin and (n > 0); setTimeout(procedure begin if may then m := secret; end, 0); end}>s</u>${NEXT}</div>`],
  local: ['show: Boolean;', `show := admin and (n > 0);`, `<div>{if show then ${YES} else ${NO}}</div>`],
  localNot: ['hide: Boolean;', `hide := not admin or (n = 0);`, `<div>{if not hide then ${YES} else ${NO}}</div>`],
  localOfLocal: ['a, b, c: Boolean; v: AnsiString;', `a := admin and (n > 0); b := not a; c := not b; v := 'no'; if c then v := secret;`, OUT],
  assigned: [SHOW, `show := False; if admin then show := (n > 0); v := 'no'; if show then v := secret;`, OUT],
  flagElse: [SHOW, `if admin then begin show := (n > 0); end else begin show := False; end; v := 'no'; if show then v := secret;`, OUT],
  flagReset: [SHOW, `show := (n > 0); if not admin then show := False; v := 'no'; if show then v := secret;`, OUT],
  flagSteps: [SHOW, `show := (n > 0); show := show and admin; v := 'no'; if show then v := secret;`, OUT],
  hide: ['hide: Boolean; v: AnsiString;', `hide := False; if not admin then hide := True else if (n = 0) then hide := True; v := 'no'; if not hide then v := secret;`, OUT],
  inner: [V, `v := 'no'; if admin then begin if (n > 0) then v := secret; end;`, OUT],
  innerBack: [V, `v := 'no'; if (n > 0) then begin if admin then v := secret; end;`, OUT],
  chosen: ['', '', `<div>{if (if admin then (n > 0) else false) then ${YES} else ${NO}}</div>`],
  isTrue: [SHOW, `show := admin and (n > 0); v := 'no'; if show = True then v := secret;`, OUT],
  notFalse: [SHOW, `show := admin and (n > 0); v := 'no'; if show <> False then v := secret;`, OUT],
  isFalse: ['show: Boolean;', `show := admin and (n > 0);`, `<div>{if show = False then ${NO} else ${YES}}</div>`],
  loops: [SHOW + ' i: Integer;', `show := False; for i := 1 to 2 do show := (n > 0); v := 'no'; if show and admin then v := secret;`, OUT],
  role: ['', '', `<div>{if (role = 'admin') and (n > 0) then secret else 'no'}${NEXT}</div>`],
  roleLocal: ['ok: Boolean;', `ok := role = 'admin';`, `<div>{if ok and (n > 0) then secret else 'no'}${NEXT}</div>`],
  user: ['', '', `<div>{if user.IsNull then <p>{n}no</p> else <p>{n}{user['name']}</p>}${NEXT}</div>`],
  field: ['row: TLynVal;', `row := row_of('field');`, `<div>{row['id']}{if admin and (n > 0) then <b>{row['hidden']}</b> else null}${NEXT}</div>`],
  fieldAlways: ['row: TLynVal;', `row := row_of('fieldAlways');`, `<div>{if (n > 0) then <i>{row['id']}</i> else null}{if admin then <b>{row['hidden']}{n}</b> else null}${NEXT}</div>`],
  // all of a state is in the page: the condition belongs into its value
  state: ['row, was: TLynVal;', `was := LynNull; if admin then was := row_of('state')['hidden']; row := state(was);`, `<div>{n}{if admin then <b>{row}</b> else null}${NEXT}</div>`],
  list: ['rows, was: TLynVal;', `was := LynArr; if admin then was := rows_of('list'); rows := state(was);`, `<div>{n}{map(rows, r => <i key={r['id']}>{r['id']}{if admin then <b>{r['hidden']}</b> else null}</i>)}${NEXT}</div>`],
  listChange: ['rows, was: TLynVal;', `was := LynArr; if admin then was := rows_of('listChange'); rows := state(was);`, `<div>{n}{map(rows, r => <i key={r['id']}>{r['id']}{if admin then <b>{r['hidden']}</b> else null}</i>)}<u onClick={procedure begin rows := filter(rows, r => r['id'] <> 5); end}>u</u>${NEXT}</div>`],
  compared: ['code: TLynVal;', `code := state('x');`, `<div>{if admin and (code = secret) then 'right' else 'no'}<i onClick={procedure begin code := 'y'; end}>c</i>{if admin then <b>{secret}{n}</b> else null}${NEXT}</div>`],
  worked: ['say: AnsiString;', `say := secret + ' ' + n.AsStr;`, `<div>{n}{if admin then <b>{say}</b> else null}${NEXT}</div>`],
  workedBoth: ['say: AnsiString;', `say := secret + ' ' + n.AsStr;`, `<div>{if admin and (n > 0) then <b>{say}</b> else null}{if (n > 1) and admin then <i title={say}>i</i> else null}${NEXT}</div>`],
  workedTwice: ['say, more: AnsiString;', `say := secret + ' ' + n.AsStr; more := say + '!';`, `<div>{n}{if admin then <b>{more}</b> else null}${NEXT}</div>`],
  markup: ['part: TLynNode;', `part := <b>no</b>; if admin then part := <b>{secret}</b>;`, `<div>{if (n > 0) then <section>{part}</section> else null}${NEXT}</div>`],
  markupKept: ['part: TLynNode;', `part := <b>{secret}</b>;`, `<div>{if (n > 0) and admin then <section>{part}</section> else null}${NEXT}</div>`],
  rowsOfServer: [ROWS, `rows := rows_of('rowsOfServer');`, `<div>{if (n >= 0) then <ul>{map(rows, r => <li key={r['id']}>{r['id']}{if admin and (n > 0) then <b>{r['hidden']}</b> else null}</li>)}</ul> else null}${NEXT}</div>`],
  rowsAsked: [ROWS, `rows := rows_of('rowsAsked');`, `<div>{if (n >= 0) then <ul>{map(rows, r => <li key={r['id']}>{if (n > 0) and admin and (r['id'] = 5) then <b title={r['hidden']}>x</b> else null}</li>)}</ul> else null}${NEXT}</div>`],
  rowsAround: [ROWS, `rows := rows_of('rowsAround');`, `<div>{if admin and (n > 0) then <ul>{map(rows, r => <li key={r['id']}>{r['hidden']}{n}</li>)}</ul> else null}${NEXT}</div>`],
  rowsHandler: ['m, rows: TLynVal;', `m := state(''); rows := rows_of('rowsHandler');`, `<div>{m}{if (n >= 0) then <ul>{map(rows, r => <li key={r['id']}><u onClick={procedure begin if admin and (n > 0) then m := r['hidden']; end}>u</u></li>)}</ul> else null}${NEXT}</div>`],
  handlerLoose: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin let may := false; let f := procedure begin may := admin; end; f(); if may then m := secret; end}>s</u>${NEXT}</div>`],
  handlerSteps: [M, `m := state('');`, `<div>{n}{m}<u onClick={procedure begin let may := false; for i := 1 to 2 do begin if may then m := secret; may := admin and (n > 0); end; end}>s</u>${NEXT}</div>`],
  rowsFiltered: [ROWS, `rows := rows_of('rowsFiltered');`, `<ul>{map(filter(rows, r => r['id'] > n + 3), r => <li key={r['id']}>{r.GetInt('id')}{if admin and (n > 0) then <b>{r.GetStr('hidden')}</b> else null}</li>)}${NEXT}</ul>`],
  rowsTwice: [ROWS, `rows := rows_of('rowsTwice');`, `<div>{if n >= 0 then <ul>{map(rows, (r, i) => <li key={i}>{r['id']}</li>)}</ul> else null}{if (n > 0) and admin then <ul>{map(rows, r => <li key={r['id']}>{r['hidden']}</li>)}</ul> else null}${NEXT}</div>`],
  title: ['', `if admin then LynPageTitle(secret + '!');`, `<p>{n}${NEXT}</p>`],
  allowed: ['may: Boolean;', `may := is_allowed('secrets.see');`, `<div>{if may and (n > 0) then secret else 'no'}${NEXT}</div>`],
  allowedInline: ['', '', `<div>{if is_allowed('secrets.see') and (n > 0) then secret else 'no'}${NEXT}</div>`],
  permission: ['', '', `<div>{n}<b permission="secrets.see">{secret}{n}</b>${NEXT}</div>`],
  permissionIn: ['', '', `<div>{if (n > 0) then <b permission="secrets.see" title={secret}>{secret}{n}</b> else null}${NEXT}</div>`],
  part: ['', '', `<div>{n}{if admin then <SecretPart /> else null}${NEXT}</div>`],
  partState: ['', '', `<div>{if admin and (n > 0) then <SecretPart /> else null}${NEXT}</div>`],
};
const NAMES = Object.keys(CASES), url = n => '/' + n.toLowerCase();
const page = (n, i) => `// @Unit('case_${i}')
uses secrets_lib;

// @Page('${url(n)}')
function C${i}(props: TLynVal): TLynNode;
var
  user, n: TLynVal;
  role, secret: AnsiString;
  admin: Boolean;
  ${CASES[n][0]}
begin
  user := LynAuthUser;
  role := user.GetStr('role');
  admin := role = 'admin';
  secret := secret_of('${n}');
  n := state(LynInt(GCurrentRequest.Query.GetInt('n')));
  ${CASES[n][1]}
  Result := (${CASES[n][2]});
end;
`;

const only = process.argv.slice(2), names = only.length ? NAMES.filter(n => only.includes(n)) : NAMES;
const dir = app('secrets', {
  ...Object.fromEntries(names.map(n => [`ui/pages/${n}.lynpa`, page(n, NAMES.indexOf(n))])),
  'ui/lib/secrets.lynpa': `// @Unit('secrets_lib')
function secret_of(name: AnsiString): AnsiString;
begin
  Result := 'hush-' + name;
end;

function row_of(name: AnsiString): TLynVal;
begin
  Result := LynObj([LynStr('id'), LynInt(5), LynStr('hidden'), LynStr(secret_of(name)), LynStr('other'), LynStr('never-read'), LynStr('password_hash'), LynStr('never-sent')]);
end;

function rows_of(name: AnsiString): TLynVal;
begin
  Result := LynArr([row_of(name), row_of(name)]);
  Result.At[1]['id'] := LynInt(6);
end;

// @Component
function SecretPart(props: TLynVal): TLynNode;
var
  Row: TLynVal;
begin
  WriteLn(StdErr, 'PART RAN');
  Row := DbQuery('SELECT ? AS v', [LynStr('hush-part')]).At[0];
  Result := (<b>{Row['v']}</b>);
end;

// @Rpc
// @Public
function enter: Boolean;
begin
  LynAuthLogin(LynObj([LynStr('id'), LynInt(1), LynStr('role'), LynStr('admin'), LynStr('name'), LynStr('hush-user')]));
  Result := True;
end;
`,
  'app/boot.pas': `unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses lyn_auth;
procedure BootstrapInit;
begin
  LynPermGrantRole('admin', 'secrets.see');
end;
end.
`,
});

const checked = await run(['check', dir]);
check(checked.code === 0, 'the cases compile', checked.out.slice(0, 6000));
if (checked.code) { done('Secrets'); process.exit(1); }
const s = await serve(dir);
try {
  const cookie = (await rpc(s, 'enter')).cookie;
  check(!!cookie, 'the admin signs in');
  for (const n of names) {
    let seen = '';
    for (const i of [0, 1, 2]) {
      const guest = await ask(s, `${url(n)}?n=${i}`), admin = await ask(s, `${url(n)}?n=${i}`, { cookie });
      check(guest.status === 200 && !guest.text.includes('hush-'), `${n}: nothing for a guest with ${i}`, `${guest.status} ${(guest.text.match(/.{0,120}hush-.{0,40}/s) || [''])[0]}`);
      seen += admin.text;
      check(admin.status === 200 && !(/^list/.test(n) ? /never-sent/ : /never-read|never-sent/).test(admin.text), `${n}: fields nobody reads aren't sent; of state no hash of a password`, (admin.text.match(/.{0,120}never-.{0,40}/s) || [''])[0]);
    }
    check(/hush-/.test(seen), `${n}: an admin gets it`);
  }
  for (let i = 0; i < 50 && s.log.split('PART RAN').length < 7; i++) await sleep(20);
  if (names.includes('part') && names.includes('partState')) same(s.log.split('PART RAN').length - 1, 6, 'a component that is ruled out does not run');
  const jar = Object.fromEntries([cookie.split(/=(.*)/s).slice(0, 2)]);
  for (const n of names) for (const who of ['guest', 'admin']) {
    const seen = at => open(s, at, { jar: who === 'admin' ? { ...jar } : {} });
    // (without the frames that take no part in the layout: which markup gets one isn't the point here)
    const all = p => {
      const c = p.document.body.cloneNode(true);
      for (let e; (e = c.querySelector('[style="display:contents"]'));) e.replaceWith(...e.childNodes);
      return p.document.title + ' | ' + p.bare(c);
    };
    const want = [], acts = [];
    // what a handler does with the secret, for each n
    for (const i of [0, 1, 2]) {
      const p = await seen(`${url(n)}?n=${i}`);
      want.push(all(p));
      if (n.startsWith('handler') || n === 'rowsHandler') { const u = p.find('u'); if (u) { await p.click(u); await p.idle(5); } acts.push(all(p).includes('hush-')); }
      p.close();
    }
    if (acts.length) same(acts, who === 'guest' ? [false, false, false] : [!/Else|Local|Later|Steps|rowsHandler/.test(n), true, true], `${n} for ${who}: what the handler does`);
    const p = await seen(`${url(n)}?n=0`), next = () => p.all('button').find(b => b.textContent === 'next');
    for (const i of [1, 2, 0, 1]) { if (!next()) break; await p.click(next()); same(all(p), want[i], `${n} for ${who === 'guest' ? 'a guest' : 'an admin'} with ${i}`); }
    same(p.errors, [], `${n} for ${who}: no errors in the browser`);
    p.close();
  }
} finally { await s.stop(); }
done('Secrets');
