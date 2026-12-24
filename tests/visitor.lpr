program visitor;

{$mode objfpc}{$H+}

{ Who counts as the developer at this computer (src/Http/lyn_visitor.pas), and which addresses a redirect may go to.
  A tunnel (ngrok, cloudflared) or a proxy connects from 127.0.0.1 for visitors anywhere. tests/visitor.mjs asks the same
  of a real server. The cases are those of every Lyn port. }

uses
  SysUtils, lyn_types, lyn_visitor, lyn_http;

const
  TUNNELS: array[0..43, 0..6] of AnsiString = (
    ('X-Forwarded-For', 'X-Forwarded-For', '203.0.113.9', '', '', '', ''),
    ('a visitor who says 127.0.0.1', 'X-Forwarded-For', '127.0.0.1, 203.0.113.9', '', '', '', ''),
    ('a tunnel in front of a local proxy', 'X-Forwarded-For', '203.0.113.9:4000, 127.0.0.1', '', '', '', ''),
    ('IPv6', 'X-Forwarded-For', '2001:db8::7', '', '', '', ''),
    ('X-Real-IP', 'X-Real-IP', '203.0.113.9', '', '', '', ''),
    ('CF-Connecting-IP', 'CF-Connecting-IP', '203.0.113.9', '', '', '', ''),
    ('CF-Connecting-IPv6 is no address header, but Via is there', 'CF-Connecting-IPv6', '2001:db8::7', 'Via', '1.1 edge', '', ''),
    ('True-Client-IP', 'True-Client-IP', '203.0.113.9', '', '', '', ''),
    ('X-Client-IP', 'X-Client-IP', '203.0.113.9', '', '', '', ''),
    ('X-Cluster-Client-IP', 'X-Cluster-Client-IP', '203.0.113.9', '', '', '', ''),
    ('Fly-Client-IP', 'Fly-Client-IP', '203.0.113.9', '', '', '', ''),
    ('X-Original-Forwarded-For', 'X-Forwarded-For', '127.0.0.1', 'X-Original-Forwarded-For', '203.0.113.9', '', ''),
    ('glued to a line before it', 'X-AX-Forwarded-For', '203.0.113.9', '', '', '', ''),
    ('with ''_''', 'X_Forwarded_For', '203.0.113.9', '', '', '', ''),
    ('with ''.'', behind a local address', 'X-Forwarded-For', '127.0.0.1', 'x_forwarded.FOR', '203.0.113.9', '', ''),
    ('Forwarded', 'Forwarded', 'for=127.0.0.1, for="[2001:db8::7]:4711";proto=https', '', '', '', ''),
    ('X-Forwarded', 'X-Forwarded', 'for=203.0.113.9', '', '', '', ''),
    ('Forwarded, for= not in front', 'Forwarded', 'proto=https; For = 203.0.113.9', '', '', '', ''),
    ('Forwarded after a quote that was left open', 'Forwarded', 'for="127.0.0.1:, for="203.0.113.9:4711";host="localhost:8080"', '', '', '', ''),
    ('the same with a bracket', 'Forwarded', 'for="[::1], for="[2001:db8::7]:4711"', '', '', '', ''),
    ('a quote left open in another part', 'Forwarded', 'for=127.0.0.1;by=", for=203.0.113.9', '', '', '', ''),
    ('Forwarded, text after the address', 'Forwarded', 'for=127.0.0.1 203.0.113.9', '', '', '', ''),
    ('Forwarded, text after the quotes', 'Forwarded', 'for="127.0.0.1"x', '', '', '', ''),
    ('Forwarded, a second for= without a comma', 'Forwarded', 'for=127.0.0.1 for=203.0.113.9', '', '', '', ''),
    ('more than an address', 'X-Forwarded-For', '127.0.0.1:80 203.0.113.9', '', '', '', ''),
    ('a port that isn''t one', 'X-Forwarded-For', '127.0.0.1:x', '', '', '', ''),
    ('a port that is missing', 'X-Forwarded-For', '127.0.0.1:', '', '', '', ''),
    ('half a bracket', 'X-Forwarded-For', '[::1', '', '', '', ''),
    ('text after a bracket', 'X-Forwarded-For', '[::1]x', '', '', '', ''),
    ('an IPv4 address in brackets', 'X-Forwarded-For', '[127.0.0.1]', '', '', '', ''),
    ('a quote alone in front', 'X-Forwarded-For', '"127.0.0.1', '', '', '', ''),
    ('a name that begins like an address', 'X-Forwarded-For', '127.evil.example', '', '', '', ''),
    ('a short way to write 127.0.0.1', 'X-Forwarded-For', '127.1', '', '', '', ''),
    ('only a port', 'X-Forwarded-For', ':80', '', '', '', ''),
    ('an address it hides', 'X-Forwarded-For', 'unknown', '', '', '', ''),
    ('an address of the network', 'X-Forwarded-For', '192.168.1.20', '', '', '', ''),
    ('only the name', 'X-Forwarded-Host', 'abc.example-tunnel.dev', '', '', '', ''),
    ('a name behind a local address', 'X-Forwarded-For', '127.0.0.1', 'X-Forwarded-Host', 'localhost, abc.example-tunnel.dev', '', ''),
    ('a proxy that doesn''t say for whom, Via', 'Via', '1.1 edge', '', '', '', ''),
    ('the same, X-Forwarded-Proto', 'X-Forwarded-Proto', 'https', '', '', '', ''),
    ('the same, X_Forwarded_Port', 'X_Forwarded_Port', '443', '', '', '', ''),
    ('the same, X-Forwarded-Host', 'X-Forwarded-Host', 'localhost', '', '', '', ''),
    ('the same, Forwarded', 'Forwarded', 'proto=https;host=localhost;fort=127.0.0.1;for', '', '', '', ''),
    ('the same, an empty address', 'X-Forwarded-Proto', 'https', 'X-Forwarded-For', ', " "', '', ''));
  AT_HOME: array[0..9, 0..6] of AnsiString = (
    ('nothing of a proxy', '', '', '', '', '', ''),
    ('headers that have nothing to do with it', 'X-Forward', '203.0.113.9', 'User-Agent', 'Forwarded for=203.0.113.9', 'Client-IPs', '203.0.113.9'),
    ('a proxy of the developer''s', 'X-Forwarded-For', '127.0.0.1', 'X-Forwarded-Host', 'localhost:8080', 'X-Forwarded-Proto', 'http'),
    ('its host is another name of this computer', 'X-Forwarded-For', '127.0.0.1', 'X-Forwarded-Host', 'shop.localhost, [::1]:80', '', ''),
    ('Forwarded and X-Real-IP', 'Forwarded', 'For = "[::1]:4711";proto=http', 'X-Real-IP', '::1', '', ''),
    ('two local proxies', 'X-Forwarded-For', '::1, 127.0.0.1:9000', 'Via', '1.1 local', '', ''),
    ('other ways to write it', 'X-Forwarded-For', ' "127.8.9.10" ,::ffff:127.0.0.1,'#9'::FFFF:7f00:1, LOCALHOST', '', '', '', ''),
    ('a list with an end missing', 'X-Forwarded-For', '127.0.0.1, ', '', '', '', ''),
    ('parts that say nothing', 'X-Forwarded-For', ', 127.0.0.1, "" ,::1', 'Forwarded', 'for=;for=127.0.0.1', '', ''),
    ('empty headers', 'X-Forwarded-For', '', 'Via', '  ', '', ''));
  HERE: array[0..5] of AnsiString = (
    '127.0.0.1',
    '127.8.9.10',
    '::1',
    '0:0:0:0:0:0:0:1',
    '0000:0000:0000:0000:0000:0000:0000:0001',
    '::ffff:127.0.0.1');
  AWAY: array[0..27] of AnsiString = (
    '',
    'unknown',
    '128.0.0.1',
    '10.0.0.1',
    '192.168.1.20',
    '0.0.0.0',
    '::',
    '::2',
    '::ffff:10.0.0.1',
    '::127.0.0.1',
    '1::1',
    '2001:db8::1',
    '127.0.0.1.evil.test',
    '127.evil.example',
    '127.1',
    '127.',
    '127',
    '127.0.0.256',
    '0177.0.0.1',
    '127.0.0.01',
    '::ffff:127.0.0.01',
    '0x7f.0.0.1',
    '2130706433',
    '127.0.0.0/8',
    '::1%lo0',
    '127.0.0.1'#10,
    '[::1]',
    '127.0.0.1:80');
  NAMES: array[0..8] of AnsiString = (
    'localhost',
    'LOCALHOST:8080',
    'a.localhost',
    'my_shop-2.LocalHost:80',
    '127.0.0.1',
    '127.0.0.1:80',
    '127.9.9.9',
    '[::1]',
    '[::1]:80');
  OTHERS: array[0..28] of AnsiString = (
    '',
    ':80',
    '.localhost',
    '[]',
    '[]:80',
    '[::1',
    '[::1]x',
    '[::1]:',
    'evil.test',
    'localhost.evil.test',
    '127.evil.example',
    '127.0.0.1.evil.example',
    'evillocalhost',
    'localhost@evil.test',
    'evil.test/.localhost',
    'evil.test#.localhost',
    '192.168.1.5',
    '0.0.0.0',
    '[2001:db8::1]',
    'localhost:x',
    'localhost:',
    'localhost:80:80',
    '127.1',
    'a b.localhost',
    #255#254,
    'localhost'#255,
    #226#128#174'localhost',
    #255'.localhost',
    '<script>');
  NOWHERE: array[0..16] of AnsiString = (
    '//evil.example',
    '/\evil.example',
    '\\evil.example',
    '/'#9'/evil.example',
    '/'#10'/evil.example',
    '/'#13'/evil.example',
    '/'#13#10'/evil.example',
    #9'//evil.example',
    ' //evil.example',
    '/'#9'\evil.example',
    '/a'#13#10'Set-Cookie: x=1',
    '/'#127'/evil.example',
    'https://evil.example',
    'https:evil.example',
    'evil.example',
    'javascript:alert(1)',
    '');

var
  Passed: Integer = 0;
  Failed: Integer = 0;
  Why: AnsiString;

procedure Check(Ok: Boolean; const What: AnsiString);
begin
  if Ok then begin Inc(Passed); Exit; end;
  Inc(Failed);
  WriteLn('  FAIL ', What);
end;

function Local(const Peer, Host: AnsiString; const Pairs: array of AnsiString): Boolean;
var
  L: THeaderLines;
  I: Integer;
begin
  L := nil;
  if Host <> '' then LynAddHeader(L, 'Host', Host);
  I := 0;
  while I < Length(Pairs) do
  begin
    if Pairs[I] <> '' then LynAddHeader(L, Pairs[I], Pairs[I + 1]);
    Inc(I, 2);
  end;
  Result := LynIsThisComputer(Peer, L, Why);
end;

const
  LISTS: array[0..4] of AnsiString = ('X-Forwarded-For', 'x_real_ip', 'Forwarded', 'X-Forwarded-Host', 'Fly-Client-IP');
  BYTES: array[0..7] of AnsiString = ('127.0.0.1'#0, '127.0.0.1'#0', 203.0.113.9', #0, #0'127.0.0.1', 'localhost'#0, #255#254, '127.0.0.1'#255, #226#152);
  BITS: array[0..20] of AnsiString = ('for=', '"', '[', ']', ',', ';', ' ', #9, ':', '127.0.0.1', '::1', 'localhost', '=', 'host=', '80', #255, '\', 'x', '\"', 'by=', #0);
var
  I, J, K: Integer;
  F, S, Big: AnsiString;
begin
  for I := 0 to High(HERE) do Check(Local(HERE[I], 'localhost', []), HERE[I] + ' is this computer');
  for I := 0 to High(AWAY) do Check(not Local(AWAY[I], 'localhost', []), '"' + AWAY[I] + '" is not');
  for I := 0 to High(NAMES) do Check(Local('127.0.0.1', NAMES[I], []), NAMES[I] + ' names this computer');
  for I := 0 to High(OTHERS) do Check(not Local('127.0.0.1', OTHERS[I], []), '"' + OTHERS[I] + '" does not');
  Check(not Local('127.0.0.1', 'localhost'#0'.evil.test', []), 'a name with NUL in it does not');
  Check(not Local('127.0.0.1', '', []) and (Pos('localhost', Why) > 0), 'no Host');
  Check(not Local('127.0.0.1', 'localhost', ['host', 'localhost']), 'two Hosts');

  for I := 0 to High(TUNNELS) do
    Check(not Local('127.0.0.1', 'localhost:8080', [TUNNELS[I][1], TUNNELS[I][2], TUNNELS[I][3], TUNNELS[I][4], TUNNELS[I][5], TUNNELS[I][6]]) and (Pos('proxy', Why) > 0), TUNNELS[I][0]);
  for I := 0 to High(AT_HOME) do
  begin
    Check(Local('127.0.0.1', 'localhost:8080', [AT_HOME[I][1], AT_HOME[I][2], AT_HOME[I][3], AT_HOME[I][4], AT_HOME[I][5], AT_HOME[I][6]]), AT_HOME[I][0] + ': ' + Why);
    Check(not Local('192.168.1.20', 'localhost:8080', [AT_HOME[I][1], AT_HOME[I][2], AT_HOME[I][3], AT_HOME[I][4], AT_HOME[I][5], AT_HOME[I][6]]), AT_HOME[I][0] + ', from the network');
  end;
  Check(not Local('::1', 'localhost', ['Accept', '*/*', 'CF-Connecting-IP', '203.0.113.9']) and (Pos('(CF-Connecting-IP)', Why) > 0), 'a refusal names the header');
  Check(not Local('::1', 'localhost', ['Via', '1.1 edge']) and (Pos('it sent Via', Why) > 0), 'also of a proxy that does not say for whom');

  for K := 0 to High(LISTS) do
  begin
    F := '';
    if LISTS[K] = 'Forwarded' then F := 'for=';
    for I := 0 to High(BYTES) do Check(not Local('127.0.0.1', 'localhost', [LISTS[K], F + BYTES[I]]), LISTS[K] + ', bytes ' + IntToStr(I));
    Check(Local('127.0.0.1', 'localhost', [LISTS[K], '']), 'an empty ' + LISTS[K] + ' says nothing');
    Check(not Local('127.0.0.1', 'localhost', [LISTS[K], F + StringOfChar('9', 300000)]), 'a very long ' + LISTS[K]);
    Check(not Local('127.0.0.1', 'localhost', [LISTS[K], StringOfChar(',', 300000)]), LISTS[K] + ' of nothing but commas');
    Big := '';
    for I := 1 to 5000 do Big := Big + F + '127.0.0.1, ';
    if LISTS[K] <> 'X-Forwarded-Host' then Check(Local('127.0.0.1', 'localhost', [LISTS[K], Big]), 'a long ' + LISTS[K] + ' of this computer');
    Check(not Local('127.0.0.1', 'localhost', [LISTS[K], Big + F + '203.0.113.9']), 'and somebody else at its end');
  end;

  // Whatever a visitor sends, what the tunnel adds to it counts
  RandSeed := 7;
  J := 0;
  for I := 1 to 20000 do
  begin
    S := '';
    for K := Random(12) downto 1 do S := S + BITS[Random(Length(BITS))];
    F := LISTS[I mod 5];
    Local('127.0.0.1', 'localhost', [F, S]); // any answer, no error
    if S <> '' then S := S + ', ';
    if F = 'Forwarded' then S := S + 'for="203.0.113.9:4711"' else S := S + '203.0.113.9';
    if Local('127.0.0.1', 'localhost', [F, S]) then begin Inc(J); WriteLn('  ', F, ': ', S); end;
  end;
  Check(J = 0, 'a visitor hides what the tunnel says');

  // Networks
  Check(LynIpInList('10.1.2.3', ['192.168.0.0/16', ' 10.0.0.0/8 ']) and LynIpInList('2001:db8::9', ['2001:db8::/32']) and LynIpInList('::ffff:10.0.0.1', ['10.0.0.1']), 'in a network');
  Check(not LynIpInList('11.0.0.1', ['10.0.0.0/8', '10.0.0.0/33', '10.0.0.0/', '10.0.0.0/x', '', '::/0']) and not LynIpInList('2001:db9::9', ['2001:db8::/32', '0.0.0.0/0']) and not LynIpInList('x', ['0.0.0.0/0']), 'not in one');
  Check(LynIpInList('10.0.0.129', ['10.0.0.128/25']) and not LynIpInList('10.0.0.127', ['10.0.0.128/25']), 'a part of a byte');
  Check((LynIpKey('2001:db8:1:2::9') = LynIpKey('2001:db8:1:2:ffff::1')) and (LynIpKey('2001:db8:1:2::9') <> LynIpKey('2001:db8:1:3::9')) and (LynIpKey('::ffff:1.2.3.4') = '1.2.3.4'), 'what a rate limit counts');

  // Redirects
  for I := 0 to High(NOWHERE) do Check(not LynIsSafeRedirect(NOWHERE[I]), 'no redirect to ' + NOWHERE[I]);
  Check(not LynIsSafeRedirect('/'#0'/evil.example') and not LynIsSafeRedirect('http:/other.example') and not LynIsSafeRedirect('/a'#127) and
    LynIsSafeRedirect('/') and LynIsSafeRedirect('/a?next=//b') and LynIsSafeRedirect('/caf'#195#169), 'redirects');

  WriteLn('Visitors: ', Passed, ' passed, ', Failed, ' failed');
  if Failed > 0 then Halt(1);
end.
