program units;

{$mode objfpc}{$H+}

{ The parts of Lyn by themselves, and the app of LynHandleRequest without a network. "make test" builds this with range
  and overflow checks and the heap trace: a leak fails the run (see the Makefile). }

uses
  {$ifdef unix}cthreads,{$endif}
  SysUtils, Classes, StrUtils, DateUtils,
  lyn_types, lyn_crypto, lyn_html, lyn_config, lyn_db, lyn_state, lyn_visitor, lyn_http, lyn_fetch, lyn_auth, lyn_batteries,
  lyn_source_map, lyn_bdd, lyn_runtime, lyn_server, lyn_test, lyn_studio_ui, lyn_mask, lyn_value_params;

const
  KEY = 'units-app-key-0123456789abcdef0123';

var
  GPassed: Integer = 0;
  GFailed: Integer = 0;
  GPart: AnsiString = '';
  GTmp: AnsiString = '';

procedure Check(Ok: Boolean; const What: AnsiString; const Detail: AnsiString = '');
begin
  if Ok then
  begin
    Inc(GPassed);
    Exit;
  end;
  Inc(GFailed);
  WriteLn('  FAIL ', GPart, ': ', What);
  if Detail <> '' then WriteLn('       ', Copy(Detail, 1, 600));
end;

procedure Same(const Got, Want, What: AnsiString);
begin
  Check(Got = Want, What, 'got  ' + Got + LineEnding + '       want ' + Want);
end;

procedure Same(Got, Want: Int64; const What: AnsiString);
begin
  Same(IntToStr(Got), IntToStr(Want), What);
end;

type
  TPart = procedure;

{ What P raises: 'status message', or '' }
function Raised(P: TPart): AnsiString;
begin
  Result := '';
  try
    P();
  except
    on E: ELynRpcError do Result := IntToStr(E.StatusCode) + ' ' + E.Message;
    on E: Exception do Result := E.Message;
  end;
end;

{ ---- the functions and operators of the language, on the server ---- }

procedure FarBehind; var L: TLynVal; begin L := LynJsonDecode('[1]'); L['999999999'] := LynInt(1); end;
procedure NameInList; var L: TLynVal; begin L := LynJsonDecode('[1]'); L['name'] := LynInt(1); end;
procedure KeyInText; var L: TLynVal; begin L := LynStr('abc'); L['a'] := LynInt(1); end;
procedure PushToMap; var L: TLynVal; begin L := LynJsonDecode('{"a":1}'); L.Push(LynInt(1)); end;

procedure Language;
var
  L, O, N, T, E, Seven: TLynVal;
begin
  L := LynJsonDecode('[3,1,2]');
  O := LynJsonDecode('{"b":1,"2":5}');
  N := LynNull; T := LynStr('Tea cup'); E := LynStr(''); Seven := LynInt(7);

  Same((Seven + LynInt(2)).ToJson + (Seven - 2).ToJson + (10 - Seven).ToJson + (1 + Seven).ToJson, '9538', 'sums');
  Same((T + '!').AsStr + ('<' + T).AsStr, 'Tea cup!<Tea cup', 'texts put together');
  Same((LynInt(High(Int64)) + LynInt(1)).AsStr, (LynFloat(Double(High(Int64)) + 1)).AsStr, 'larger than a whole number can be');
  Check((LynInt(Low(Int64)) - LynInt(1)).AsFloat < -9e18, 'or smaller');
  Check((LynInt(High(Int64)) * LynInt(2)).AsFloat > 1.8e19, 'or a product');
  Check((T = 'Tea cup') and ('Tea cup' = T) and (Seven = 7) and (7 = Seven) and (LynBool(True) = True) and not (N = False), 'the same');
  Check((T <> 'x') and ('x' <> T) and (Seven <> 8) and (8 <> Seven) and (LynBool(True) <> False), 'not the same');
  Check((Seven < 8) and (Seven <= 7) and (Seven > 6) and (Seven >= 7), 'less and more');
  Check((not E) and (Seven and T) and (True and Seven) and (Seven and True) and (E or T) and (False or T) and (T or False), 'and, or, not');

  Check(truthy(Seven) and not truthy(N) and truthy(True), 'truthy');
  Check(not LynBool(False).Truthy and LynFloat(0.5).Truthy and not LynFloat(0).Truthy and L.Truthy and not LynArr.Truthy, 'each kind has its own');
  Check(LynTruthy(True) and LynTruthy(1) and not LynTruthy('0') and not LynTruthy(''), 'also of plain values');
  Check(null.IsNull and (num(LynStr('1.5')) > 1.4) and (num(LynStr('x'), 3) > 2.9), 'null and num');
  Check(containsStr(T, LynStr('cup')) and not containsStr(T, LynStr('CUP')) and containsText(T, LynStr('CUP')), 'contains');
  Check(startsWith(T, LynStr('Tea')) and not startsWith(LynStr('T'), T) and endsWith(T, LynStr('cup')) and not endsWith(LynStr('p'), T), 'starts and ends');
  Check(includes(T, LynStr('a c')) and includes(L, LynInt(2)) and not includes(L, LynInt(9)) and not includes(N, N), 'includes');
  Same(lyn_types.classes([LynStr(' a '), LynStr(''), N, LynStr('b')]), 'a b', 'classes');
  Same(join(range(1, 4), '-') + join(range(2, 1), '-'), '1-2-3-4', 'range');
  Same(get(O, 'b').AsStr + get(O, 'x').ToJson + get(O, 'x', LynInt(4)).AsStr, '1null4', 'get');
  Check(hasKey(O, '2') and not hasKey(O, '3'), 'hasKey');
  Same(keys(O).ToJson + lyn_types.values(O).ToJson + lyn_types.values(L).ToJson, '["b","2"][1,5][3,1,2]', 'keys and values');
  Same(merge(O, LynJsonDecode('{"b":2,"c":3}')).ToJson, '{"b":2,"2":5,"c":3}', 'merge');
  Same(push(L, LynInt(9)).ToJson + push(N, LynInt(1)).ToJson + L.ToJson, '[3,1,2,9][1][3,1,2]', 'push leaves the list it was given');
  Same(slice(L, 1, 2).ToJson + slice(L, -1, -1).ToJson + slice(L, -9, 9).ToJson, '[1][2][3,1,2]', 'slice');
  Same(concat(L, LynJsonDecode('[4]')).ToJson + reverse(L).ToJson, '[3,1,2,4][2,1,3]', 'concat and reverse');
  Same(formatMoney(LynFloat(1234.5)) + lower(T) + upper(T) + trimStr(LynStr(' x ')), '1,234.50tea cupTEA CUPx', 'texts');
  Same(Round(sum(L)) * 10 + Round(sum(O)), 66, 'sum');
  Check((LynFloat(2.6).AsInt = 2) or (LynFloat(2.6).AsInt = 3), 'a number with a fraction as a whole one');
  Same(LynBool(True).AsInt + Round(LynBool(True).AsFloat), 2, 'true counts as 1');

  L['5'] := LynInt(6);
  Same(L.ToJson, '[3,1,2,null,null,6]', 'a place further on: the ones before it are null');
  Check(Raised(@FarBehind) <> '', 'but not one that takes all memory');
  Same(Raised(@NameInList), 'A list has no place "name"', 'a list isn''t dropped for a name');
  Check((Raised(@KeyInText) <> '') and (Raised(@PushToMap) <> ''), 'nor a text, nor a map');
  O['7'] := LynInt(1);
  Same(O.ToJson, '{"b":1,"2":5,"7":1}', 'a map takes a number as a name');
  N['a'] := LynInt(1);
  Same(N.ToJson, '{"a":1}', 'null that gets a name as well');
  Same(LynStr('a'#8#9#12#1'"\').ToJson, '"a\b\t\f\u0001\"\\"', 'signs that JSON writes in another way');
  Same(LynJsonDecode('"\b\f\r\u004A"').AsStr, #8#12#13'J', 'and reads');
  Same(LynJsonDecode('123456789012345678901').AsStr, LynFloat(1.2345678901234568e20).AsStr, 'a number that is longer than a whole one');
end;

procedure Layers;
begin
  LynPageReset('/');
  Same(z_index('base') + z_index('toast') + z_index('unknown'), 1000, 'layers');
  Same(z_index_current('modal'), 400, 'nothing is open');
  Same(z_index_next('modal') + z_index_next('modal'), 401 + 402, 'one over the other');
  Same(z_index_current('modal'), 402, 'the highest');
  Same(z_index_release('modal') * 1000 + z_index_release('modal') + z_index_release('modal'), 401 * 1000 + 800, 'closed again, never below the layer');
  z_index_configure(LynJsonDecode('{"modal":1000}'));
  z_index_configure(LynNull);
  Check(Pos('--z-modal:1000;--z-popover:500', z_index_css_vars) > 0, 'an app''s own numbers, and as variables of CSS', z_index_css_vars);
  LynPageMeta('description', 'a "b"');
  LynPageHead('<link rel="x">');
  LynPageHead('<link rel="x">');
  Same(LynPageRenderHead, '<meta name="description" content="a &quot;b&quot;"><link rel="x">', 'the head has each once');
  LynPageReset('/');
end;

{ ---- values and JSON ---- }

procedure Values;
var
  O, A, B: TLynVal;
  Ok: Boolean;
  F, G: Double;
  N: Int64;
  Whole: Boolean;
  S: AnsiString;
begin
  O := LynJsonDecode('{"z":1,"10":2,"a":{"y":true,"b":null},"2":[1,2.5,"x"]}', Ok);
  Check(Ok, 'JSON is read');
  Same(O.ToJson, '{"z":1,"10":2,"a":{"y":true,"b":null},"2":[1,2.5,"x"]}', 'the keys keep their order, also those that look like numbers');
  Same(LynJsonDecode('9223372036854775807').ToJson, '9223372036854775807', 'the largest whole number');
  Same(LynJsonDecode('-9223372036854775808').ToJson, '-9223372036854775808', 'the smallest whole number');
  Same(LynJsonDecode('"\ud83d\ude00\u00e9\n"').AsStr, #$F0#$9F#$98#$80#$C3#$A9#10, 'escapes of JSON');
  for S in TStringArray.Create('', '{', '[1,]', '{"a":1,}', '01', '1.', '.5', '+1', 'nul', '"a', '"\x"', '"' + #10 + '"', '[1] 2', '{a:1}', '"\ud800"x', #$EF#$BB#$BF, 'NaN', '-', '1e', '{"a"}') do
  begin
    LynJsonDecode(S, Ok);
    Check(not Ok, 'not JSON: ' + S);
  end;
  LynJsonDecode(StringOfChar('[', 100000) + StringOfChar(']', 100000), Ok);
  Check(not Ok, 'JSON nested 100000 deep is refused, not followed');
  LynJsonDecode(StringOfChar('[', 50) + StringOfChar(']', 50), Ok);
  Check(Ok, 'JSON nested 50 deep');
  Check(Pos('<', LynSafeJson(LynStr('</script><!--&'))) = 0, 'JSON for a page has no <');
  Same(LynJsonDecode(LynSafeJson(LynStr('</script><!--&' + #$E2#$80#$A8))).AsStr, '</script><!--&' + #$E2#$80#$A8, 'and reads back as it was');
  A := LynObj([LynStr('n'), LynInt(1)]);
  B := A.Clone;
  B['n'] := LynInt(2);
  Same(A.GetInt('n'), 1, 'a clone is its own');
  // (variables: FPC works out 0.1 + 0.2 itself, on Linux with more digits than a Double has)
  F := 0.1;
  G := 0.2;
  Same(LynFloatToStr(F + G), '0.30000000000000004', 'numbers as the browser writes them');
  Same(LynFloatToStr(1.7976931348623157e308) + ' ' + LynFloatToStr(-5e-324) + ' ' + LynFloatToStr(9.9e-324) + ' ' + LynFloatToStr(1.5e-323), '1.7976931348623157e+308 -5e-324 1e-323 1.5e-323', 'the largest and the smallest');
  Same(LynFloatToStr(LynStr('9007199254740993.0').AsFloat), '9007199254740992', 'read once, not first with more digits than there are');
  Same(Ord(LynTryStrToNum('1.8e308', F, N, Whole)) + Ord(LynTryStrToNum('-1e9999', F, N, Whole)) + Ord(LynTryStrToNum(StringOfChar('9', 399), F, N, Whole)), 0, 'too large is no number');
  Same(LynFloatToStr(1e21), '1e+21', 'large ones too');
  Same(LynFloatToStr(100.0), '100', 'and whole ones');
  Same((LynInt(10) + LynInt(5) * LynInt(2)).AsInt, 20, 'operators');
  Same(LynValidUtf8('a' + #$FF + 'b' + #$C0#$80), 'a' + #$EF#$BF#$BD + 'b' + #$EF#$BF#$BD#$EF#$BF#$BD, 'bytes that are no UTF-8 become U+FFFD');
  Same(LynEscapeHtml('<a href="x" b=''y''>&'), '&lt;a href=&quot;x&quot; b=&#039;y&#039;&gt;&amp;', 'HTML is escaped');
end;

{ ---- markup ---- }

procedure ScriptTag; begin LynH('script', LynObj, [LynNodeText('x')]); end;
procedure OddTag; begin LynH('p onclick=x', LynObj); end;

procedure Markup;
const
  BAD: array[0..7] of AnsiString = ('javascript:alert(1)', 'JaVaScRiPt:alert(1)', ' javascript:alert(1)', 'java'#9'script:alert(1)', 'java'#10'script:alert(1)', #1'javascript:alert(1)',
    'vbscript:x', 'data:text/html,<script>1</script>');
  GOOD: array[0..8] of AnsiString = ('/a', '#top', '?q=a:b', 'a/b:c', 'https://example.com/?x=javascript:1', 'mailto:a@example.com', 'tel:+1', './x', '');
var
  U, A: AnsiString;
begin
  for U in BAD do
    for A in TStringArray.Create('href', 'src', 'action', 'formaction', 'xlink:href', 'data', 'poster', 'HREF') do
      Check(Pos('script', LowerCase(LynH('a', LynObj([LynStr(A), LynStr(U)])).Html)) = 0,
        'H-25: ' + A + '=' + U, LynH('a', LynObj([LynStr(A), LynStr(U)])).Html);
  for U in GOOD do Check(LynIsSafeUrl(U), 'an ordinary address: ' + U);
  Check(Pos('data:image/png', LynH('img', LynObj([LynStr('src'), LynStr('data:image/png;base64,AAAA')])).Html) > 0, 'a picture in the page itself');
  for A in TStringArray.Create('onclick', 'onLoad', 'a"b', 'a b', 'a>', 'srcdoc', '') do
    Same(LynH('p', LynObj([LynStr(A), LynStr('x')])).Html, '<p></p>', 'an attribute that isn''t written: ' + A);
  Same(LynH('p', LynObj([LynStr('title'), LynStr('"><script>')]), [LynNodeText('<b>')]).Html, '<p title="&quot;&gt;&lt;script&gt;">&lt;b&gt;</p>', 'texts and attributes are escaped');
  Same(LynSafeCsvCell('=1+1'), '''=1+1', 'H-44: a formula in a CSV cell');
  Same(LynSafeCsvCell(#9'=1'), '''' + #9'=1', 'H-44: one behind a tab');
  Same(LynSafeCsvCell('-5'), '-5', 'a negative number is none');
  Same(LynSafeCsvCell('plain'), 'plain', 'nor is a text');
  Check(Pos(#10, LynLogText('a'#10'2026-01-01 forged')) + Pos(#27, LynLogText(#27'[31m')) = 0, 'H-40: control characters don''t reach the log');
  Same(LynStripCrLf('a'#13#10'b'), 'ab', 'line breaks taken out');
  Same(LynSafeCsvCell('+a,"b"'), '"''+a,""b"""', 'a cell with a comma and quotes');
  Check((Pos('script', Raised(@ScriptTag)) > 0) and (Raised(@OddTag) <> ''), 'H-25: no element that runs code, and none with a name that isn''t one');
  Same(LynH('img', LynObj([LynStr('srcset'), LynStr('/a.png 1x, /b.png 2x')])).Html, '<img srcset="/a.png 1x, /b.png 2x">', 'pictures for several screens');
  Same(LynH('img', LynObj([LynStr('srcset'), LynStr('/a.png 1x, javascript:x 2x')])).Html, '<img srcset="about:blank">', 'H-25: one of them runs code');
  Same(LynH('a', LynObj([LynStr('href'), LynStr(StringOfChar('a', 50) + ':x')])).Html, '<a href="about:blank"></a>', 'H-25: a scheme that nobody knows');
  Same(LynH('p', LynObj([LynStr('class'), LynJsonDecode('["a",null,"b",""]')])).Html, '<p class="a b"></p>', 'a list of names');
  Same(LynH('p', LynObj([LynStr('class'), LynJsonDecode('{"on":true,"off":0}')])).Html, '<p class="on"></p>', 'names with a condition');
  Same(LynH('p', LynObj([LynStr('className'), LynStr('a'), LynStr('hidden'), LynBool(True), LynStr('data-x'), LynBool(True), LynStr('title'), LynBool(False), LynStr('aria-busy'), LynBool(False), LynStr('key'), LynInt(1)])).Html, '<p class="a" hidden="" data-x="" aria-busy="false"></p>', 'true, false and the names React uses');
  Same(LynH('p', LynObj([LynStr('style'), LynJsonDecode('{"color":"red;x:y","top":null,"left":false,"margin":0}')])).Html, '<p style="color:red\;x:y;margin:0"></p>', 'a style can''t leave its place');
  Same(LynH('select', LynObj([LynStr('value'), LynStr('b')]), [LynH('option', LynObj([LynStr('value'), LynStr('a'), LynStr('selected'), LynBool(True)]), [LynNodeText('A')]), LynH('option', LynObj, [LynNodeText('b')]), LynH('option', LynObj, [LynNodeText('b')])]).Html,
    '<select><option value="a">A</option><option selected="">b</option><option>b</option></select>', 'which option is chosen');
  Same(LynH('textarea', LynObj([LynStr('value'), LynStr('<b>')])).Html, '<textarea>&lt;b&gt;</textarea>', 'what is in a text area');
end;

{ ---- cryptography, against the published vectors ---- }

procedure Crypto;
var
  H, S, V: AnsiString;
  C: TLynVal;
begin
  Same(LynSha256Hex(''), 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855', 'SHA-256 of nothing');
  Same(LynSha256Hex('abc'), 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad', 'SHA-256 of abc');
  Same(LynSha256Hex(StringOfChar('a', 1000000)), 'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0', 'SHA-256 of a million a');
  Same(LynHmacSha256Hex('Jefe', 'what do ya want for nothing?'), '5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843', 'HMAC-SHA-256, RFC 4231 case 2');
  Same(LynHmacSha256Hex(StringOfChar(#$AA, 131), 'Test Using Larger Than Block-Size Key - Hash Key First'), '60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54', 'case 6');
  Same(LynBytesToHex(LynPbkdf2Sha256('passwd', 'salt', 1, 64)), '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783', 'PBKDF2, RFC 7914');
  Same(LynPkceChallengeS256('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'), 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM', 'PKCE, RFC 7636');
  Same(LynBase64Decode(LynBase64Encode(#0#1#255'x')), #0#1#255'x', 'Base64 there and back');

  Check(GLynHashRounds >= 600000, 'H-15: PBKDF2 has at least 600000 rounds');
  GLynHashRounds := 1000;
  H := LynHashPassword('correct horse');
  Check(H <> LynHashPassword('correct horse'), 'H-15: every password hash has its own salt');
  Check(LynVerifyPassword('correct horse', H), 'the password');
  Check(not LynVerifyPassword('correct hors', H), 'another one');
  Check(not LynVerifyPassword('', ''), 'no password against no hash');
  Check(not LynVerifyPassword('correct horse', 'correct horse'), 'a password stored as it is never counts');
  Check(not LynVerifyPassword('x', 'pbkdf2_sha256$99999999999$aa$bb'), 'a broken hash is no error');
  Check(not LynPasswordNeedsRehash(H), 'fresh');
  GLynHashRounds := 2000;
  Check(LynPasswordNeedsRehash(H), 'H-15: with more rounds it is due again');

  S := LynSignValue('7', KEY, 'reset', 60);
  Check(LynVerifySignedValue(S, KEY, V, 'reset') and (V = '7'), 'a signed value');
  Check(not LynVerifySignedValue(S, KEY, V, 'invite'), 'H-17: it counts for its purpose only');
  Check(not LynVerifySignedValue(S, KEY + 'x', V, 'reset'), 'and with its key');
  Check(not LynVerifySignedValue(S + 'a', KEY, V, 'reset') and not LynVerifySignedValue('8' + Copy(S, 2, Length(S)), KEY, V, 'reset') and not LynVerifySignedValue('', KEY, V, 'reset'), 'and unchanged');
  S := LynSignValue('7', KEY, 'reset', 1);
  Sleep(2100);
  Check(not LynVerifySignedValue(S, KEY, V, 'reset'), 'H-17: it ends');

  S := LynJwtSign(LynObj([LynStr('sub'), LynStr('7')]), KEY, 60, 'app');
  Check(LynJwtVerify(S, KEY, C, 'app') and (C.GetStr('sub') = '7'), 'a JWT');
  Check(not LynJwtVerify(S, KEY, C, 'other'), 'H-17: for its audience only');
  Check(not LynJwtVerify(S, KEY, C), 'H-17: nor where no audience is asked for');
  Check(not LynJwtVerify(LynBase64UrlEncode('{"alg":"none"}') + '.' + Copy(S, Pos('.', S) + 1, RPos('.', S) - Pos('.', S) - 1) + '.', KEY, C, 'app'), 'H-17: alg none is refused');
  Check(LynJwtVerify(S, KEY, C, 'app'), 'still valid');
  LynJwtRevoke(C.GetStr('jti'));
  Check(not LynJwtVerify(S, KEY, C, 'app'), 'until it is revoked');
  LynJwtRevoke('', 0);
  LynJwtRevoke('an-old-one', 5);
  LynJwtRevoke('a-new-one');
  Check(LynJwtIsRevoked('a-new-one') and not LynJwtIsRevoked('an-old-one') and not LynJwtIsRevoked(''), 'what has ended anyway is forgotten');
  S := LynJwtSign(LynObj([LynStr('sub'), LynStr('7'), LynStr('nbf'), LynInt(DateTimeToUnix(Now, False) + 100)]), KEY, 200, 'app');
  Check(not LynJwtVerify(S, KEY, C, 'app'), 'one that counts only later');
  for S in TStringArray.Create('', 'a', 'a.b', 'a.b.c', 'a.b.c.d', '...', StringOfChar('a', 20000)) do Check(not LynJwtVerify(S, KEY, C, 'app') and C.IsNull, 'no JWT: ' + Copy(S, 1, 10));
  C := LynAwsSigV4Headers('put', 'Examplebucket.s3.amazonaws.com', '/test.txt', '', 'Welcome', 'AKIDEXAMPLE', 'wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY', 'us-east-1', 's3', '20150830T123600Z');
  Same(C.GetStr('Authorization'), 'AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/s3/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=9230d928b993c21b7af5265a6dffc8cd2027b80353456e366da82069c9843d51', 'a request for S3, worked out with another program');
end;

{ ---- the database ---- }

var
  GCommitted: Integer = 0;

procedure OnCommit;
begin
  Inc(GCommitted);
end;

procedure WhereBadColumn; begin DbTable('users').Where('name = ''x'' OR 1=1 --', LynStr('x')).Get; end;
procedure WhereBadOp; begin DbTable('users').Where('name', '= 1 OR 1 =', LynStr('x')).Get; end;
procedure OrderBad; begin DbTable('users').OrderBy('name', 'ASC; DROP TABLE users').Get; end;
procedure OrderBadColumn; begin DbTable('users').OrderBy('(SELECT 1)').Get; end;
procedure TableBad; begin DbTable('users; DROP TABLE users').Get; end;
procedure InsertBadColumn; begin DbTable('users').Insert(LynObj([LynStr('name) VALUES (1) --'), LynInt(1)])); end;
procedure StudioDrop; begin LynDbInstance.StudioReadOnlyQuery('DROP TABLE users'); end;
procedure StudioCte; begin LynDbInstance.StudioReadOnlyQuery('WITH x AS (SELECT 1) DELETE FROM users'); end;
procedure StudioTwo; begin LynDbInstance.StudioReadOnlyQuery('SELECT 1; DELETE FROM users'); end;
procedure StudioPragma; begin LynDbInstance.StudioReadOnlyQuery('PRAGMA user_version = 5'); end;
procedure StudioAttach; begin LynDbInstance.StudioReadOnlyQuery('ATTACH DATABASE ''x.db'' AS y'); end;
procedure StudioVacuum; begin LynDbInstance.StudioReadOnlyQuery('VACUUM INTO ''copy.db'''); end;

procedure DeleteLimited; begin DbTable('users').Limit(1).Delete; end;
procedure UpdateJoined; begin DbTable('users').Join('posts', 'users.id', 'posts.user_id').Update(LynObj([LynStr('age'), LynInt(1)])); end;
procedure SelectUnknown; begin DbTable('users').Select('load_extension(name)').Get; end;
procedure OrBadOp; begin DbTable('users').OrWhere('id', '= 1 --', LynInt(1)).Get; end;
procedure InsertNothing; begin DbTable('users').Insert(LynObj); end;
procedure TooFewValues; begin DbQuery('SELECT ?', []); end;
procedure TwoStatements; begin DbQuery('SELECT 1; SELECT 2', []); end;

{ The rest of the query builder, on users (Ada 36, Bob 20) and one post of Ada }
procedure Queries;
var
  Q: TLynVal;
begin
  Same(DbTable('users').Select('users.*, posts.title AS post').Join('posts', 'users.id', 'posts.user_id').Get.Len, 1, 'a join');
  Same(DbTable('users').Join('posts', 'users.id', 'posts.user_id', 'left').Get.Len, 2, 'a left join has everybody');
  Same(DbTable('users').Join('posts', 'users.id', 'posts.user_id').Value('posts.title').AsStr, 'One', 'one value, of the other table');
  Same(DbTable('users').Where('id', LynInt(99)).Value('name').ToJson, 'null', 'or none');
  Same(DbTable('users').Select('"age"').OrderBy('id').First['age'].AsInt, 36, 'a name in quotes');
  Q := DbTable('users').Select('COUNT(*) AS n, MAX(age) AS oldest, lower(name) AS low').GroupBy('name').GroupBy('age').OrderBy('age').Get;
  Same(Q.At[0].ToJson, '{"n":1,"oldest":20,"low":"bob"}', 'functions and groups');
  Same(DbTable('users').Where('age', LynInt(36)).OrWhere('age', '<', LynInt(21)).Count, 2, 'one or the other');
  Same(DbTable('users').OrWhere('age', '=', LynNull).Count, 0, 'or without one');
  Same(DbTable('users').Where('age', LynInt(36)).OrWhere('age', '!=', LynNull).Count, 2, 'or with one');
  Same(DbTable('users').Where('age', LynNull).Count, 0, 'without an age');
  Same(DbTable('users').Where('age', 'is not', LynNull).Count, 2, 'with an age');
  Same(DbTable('users').WhereNull('age').WhereNull('name').Count, 0, 'without both');
  Same(DbTable('users').WhereNotNull('age').WhereNotNull('name').Count, 2, 'with both');
  Same(DbTable('users').Where('name', 'like', LynStr('b%')).Count, 1, 'by its beginning');
  Same(DbTable('users').Where('age', '>', LynInt(1)).WhereIn('id', LynJsonDecode('[1,2,3]')).Count, 2, 'in a list');
  Same(Round(DbTable('users').Sum('age')), 56, 'a sum');
  Same(Round(DbTable('posts').Where('id', LynInt(99)).Sum('id')), 0, 'of nothing');
  Same(DbTable('users').OrderBy('age', 'desc').OrderBy('id').Offset(1).Get.At[0].GetStr('name'), 'Bob', 'from the second on');
  Same(Ord(DbTable('users').Where('id', LynInt(1)).Exists), 1, 'there is one');
  Same(DbTable('users').Where('id', LynInt(1)).Update(LynObj), 0, 'no fields, no change');
  Same(DbTable('users').Where('name', LynStr('Bob')).Update(LynObj([LynStr('age'), LynInt(21)])), 1, 'a change');
  Same(DbTable('posts').Insert(LynObj([LynStr('user_id'), LynInt(2), LynStr('title'), LynNull])), 2, 'the id of the new row');
  Same(LynDbInstance.LastInsertId, 2, 'also afterwards');
  Same(DbTable('posts').Where('id', LynInt(2)).Delete, 1, 'and it is gone');
  Same(DbQuery('SELECT ? AS a, ? AS b, ? AS c, x''6162'' AS d', [LynBool(True), LynFloat(1.5), LynNull]).At[0].ToJson, '{"a":1,"b":1.5,"c":null,"d":"ab"}', 'values of each kind');
  Check(Pos('takes only conditions', Raised(@DeleteLimited)) > 0, 'Delete doesn''t forget a limit', Raised(@DeleteLimited));
  Check(Pos('takes only conditions', Raised(@UpdateJoined)) > 0, 'nor Update a join');
  Check(Pos('LOAD_EXTENSION', Raised(@SelectUnknown)) > 0, 'H-22: a function that isn''t a plain one');
  Check(Raised(@OrBadOp) <> '', 'H-22: an operator that isn''t one, after or');
  Check(Raised(@InsertNothing) <> '', 'a row without fields');
  Check(Pos('1 places', Raised(@TooFewValues)) > 0, 'a place without its value', Raised(@TooFewValues));
  Check(Pos('One statement', Raised(@TwoStatements)) > 0, 'two statements in one');
  Same(DbTable('users').Count, 2, 'nobody was deleted');
end;

procedure Database;
var
  M: array[0..1] of TLynMigration;
  Rows, R: TLynVal;

  Db: TLynDb;
begin
  Db := LynDbOpen(':memory:');
  M[0].Version := '001_users';
  M[0].UpSql := 'CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT, age INTEGER); CREATE TABLE posts (id INTEGER PRIMARY KEY, user_id INTEGER, title TEXT);';
  M[0].DownSql := 'DROP TABLE posts; DROP TABLE users;';
  M[1].Version := '002_broken';
  M[1].UpSql := 'CREATE TABLE half (id INTEGER); INSERT INTO nowhere VALUES (1);';
  M[1].DownSql := '';
  try LynMigrateUp(Db, M); Check(False, 'a broken migration is an error') except Check(True, '') end;
  Same(Db.Scalar('SELECT COUNT(*) FROM sqlite_master WHERE name = ''half''').AsInt, 0, 'and leaves nothing half done');
  Same(Db.Scalar('SELECT COUNT(*) FROM sqlite_master WHERE name = ''users''').AsInt, 1, 'the one before it stays');
  Same(LynMigrateUp(Db, [M[0]]), 0, 'and doesn''t run twice');

  DbTable('users').Insert(LynObj([LynStr('name'), LynStr('Ada'''';--'), LynStr('age'), LynInt(36)]));
  DbTable('users').Insert(LynObj([LynStr('name'), LynStr('Bob'), LynStr('age'), LynInt(20)]));
  Same(DbTable('users').Where('name', LynStr('Ada'''';--')).Get.Len, 1, 'H-22: values are parameters');
  Same(DbTable('users').Where('name', LynStr(''' OR ''1''=''1')).Get.Len, 0, 'H-22: a value isn''t SQL');
  Check(Raised(@WhereBadColumn) <> '', 'H-22: a column that isn''t a name');
  Check(Raised(@WhereBadOp) <> '', 'H-22: an operator that isn''t one');
  Same(Raised(@OrderBad), '', 'H-22: a direction that isn''t one is none');
  Check(Raised(@OrderBadColumn) <> '', 'H-22: sorting by a query');
  Check(Raised(@TableBad) <> '', 'H-22: a table that isn''t a name');
  Check(Raised(@InsertBadColumn) <> '', 'H-22: a field that isn''t a name');
  Same(DbTable('users').Count, 2, 'both are still there');
  Same(DbTable('users').WhereIn('id', LynArr).Count, 0, 'in an empty list is nobody');
  R := DbTable('users').OrderBy('age').Paginate(1, 1);
  Same(R.ToJson, LynJsonDecode(R.ToJson).ToJson, 'a page of rows');
  Rows := DbTable('users').OrderBy('id').Get;
  DbTable('posts').Insert(LynObj([LynStr('user_id'), LynInt(1), LynStr('title'), LynStr('One')]));
  Queries;
  Rows := LynEagerLoad(Db, Rows, 'posts', 'user_id', 'id', 'posts');
  Same(Rows.At[0]['posts'].Len, 1, 'the rows of another table with them');
  Same(Rows.At[1]['posts'].Len, 0, 'and none where there are none');
  Same(LynFilterFillable(LynObj([LynStr('name'), LynStr('Eve'), LynStr('is_admin'), LynBool(True)]), ['name']).ToJson, '{"name":"Eve"}', 'H-21: only fields that may be filled');

  Db.BeginTx;
  Db.AfterCommit(@OnCommit);
  DbExec('DELETE FROM users WHERE id = 2');
  Same(GCommitted, 0, 'what waits for the commit waits');
  Db.RollbackTx;
  Same(GCommitted, 0, 'and is forgotten with a rollback');
  Same(DbTable('users').Count, 2, 'as is the change');
  Db.BeginTx;
  Db.AfterCommit(@OnCommit);
  Db.CommitTx;
  Same(GCommitted, 1, 'a commit runs it once');

  Same(Db.StudioReadOnlyQuery('SELECT * FROM users').GetInt('count'), 2, 'Studio reads');
  Check((Raised(@StudioDrop) <> '') and (Raised(@StudioCte) <> '') and (Raised(@StudioTwo) <> '') and (Raised(@StudioPragma) <> '') and (Raised(@StudioAttach) <> '') and (Raised(@StudioVacuum) <> ''), 'H-46: and only reads');
  Same(DbTable('users').Count, 2, 'H-46: nothing changed');
  DbExec('INSERT INTO users (name) VALUES (?)', [LynStr('after')]);
  Same(DbTable('users').Count, 3, 'the app can still write afterwards');
end;

{ ---- requests ---- }

function Req(const Method, Target: AnsiString; const Headers: array of AnsiString; const Body: AnsiString = ''; const Peer: AnsiString = '127.0.0.1'): TLynRequest;
var
  L: THeaderLines;
  I: Integer;
begin
  L := nil;
  LynAddHeader(L, 'Host', '127.0.0.1:8080');
  I := 0;
  while I < High(Headers) do
  begin
    LynAddHeader(L, Headers[I], Headers[I + 1]);
    Inc(I, 2);
  end;
  Result := LynParseRequest(Method, Target, Peer, L, Body);
end;

procedure Requests;
var
  P, Err: AnsiString;
  R: TLynRequest;
  F: TLynUploadedFile;
  Res: TLynResponse;
begin
  Check(LynCleanPath('/%61dmin/', P) and (P = '/admin') or (P = '/admin/'), 'H-39: a path is decoded before anything looks at it', P);
  for P in TStringArray.Create('/a/../b', '/%2e%2e/etc/passwd', '/a/%2E%2E/b', '/a%2fb', '/a\b', '/a%5cb', '/a%00b', '/a%zz', 'http://x/', '//x', '/a'#10'b', '/%c0%ae%c0%ae/') do
    Check(not LynCleanPath(P, Err), 'H-10: no page has the path ' + P, Err);
  Same(LynParseQueryString('a=1&b=x%20y+z&a=2&c').ToJson, '{"a":"2","b":"x y z","c":""}', 'a query');

  for P in TStringArray.Create('/', '/a?b=//c', '/a#b', '/a/b') do Check(LynIsSafeRedirect(P), 'H-09: within the site: ' + P);
  for P in TStringArray.Create('//other.example', '/\other.example', '\\other.example', '/'#9'/other.example', '/'#10'/other.example', 'http:/other.example', 'http:other.example', 'https://other.example', 'javascript:alert(1)', ' //other.example', '', 'x', '/a'#13#10'Set-Cookie: a=b', #1'/a') do
    Check(not LynIsSafeRedirect(P), 'H-09: leaves the site: ' + LynLogText(P));

  Res := LynResText('x');
  try LynResSetHeader(Res, 'X-A', 'b'#13#10'Set-Cookie: c=d'); except end;
  Check(Pos(#10'Set-Cookie: c', LynFormatHttpResponse(Res)) = 0, 'H-08: a header can''t end its line', LynFormatHttpResponse(Res));

  // An upload is what its content says
  F := Default(TLynUploadedFile);
  F.FileName := 'cat.png';
  F.Content := '<html><script>alert(1)</script>';
  F.Size := Length(F.Content);
  Check(not LynValidateUpload(F, 1000, ['image/png'], Err), 'H-29: a page that is called .png');
  F.Content := '<svg xmlns="http://www.w3.org/2000/svg" onload="x"/>';
  F.Size := Length(F.Content);
  Check(not LynValidateUpload(F, 1000, ['image/png'], Err), 'H-29: a drawing with a script');
  F.FileName := '../../x.php';
  F.Content := #$89'PNG'#13#10#26#10 + StringOfChar('x', 20);
  F.Size := Length(F.Content);
  Check(LynValidateUpload(F, 1000, ['image/png'], Err), 'a picture', Err);
  Check(not LynValidateUpload(F, 10, ['image/png'], Err), 'H-29: one that is too large');
  P := LynUploadName(F);
  Check((RightStr(P, 4) = '.png') and (Pos('/', P) = 0) and (Pos('php', P) = 0), 'H-29: the stored name says nothing the visitor chose', P);
  Same(LynSniffMime('GIF89a'), 'image/gif', 'GIF');
  Check(LynSniffMime('hello', 'x.html') <> 'text/html', 'H-29: an upload is never served as a page');

  LynEnsureDir(GTmp + '/shown');
  for P in TStringArray.Create('a.html', 'a.svg', 'a.xml', 'a.js') do
  begin
    LynWriteFileText(GTmp + '/shown/' + P, '<svg/>');
    Res := LynResFile(GTmp + '/shown', P);
    Same(IntToStr(Res.StatusCode) + ' ' + Res.Headers.GetStr('Content-Disposition') + ' ' + IntToStr(Ord(Pos('sandbox', Res.Headers.GetStr('Content-Security-Policy')) > 0)), '200 attachment 1',
      'H-29: ' + P + ' that somebody uploaded is no page of the site');
    Check(not LynResFile(GTmp + '/shown', P, True).Headers.Has('Content-Disposition'), 'one of the app''s own is: ' + P);
  end;

  R := Req('POST', '/x', ['Content-Type', 'multipart/form-data; boundary=b', 'Content-Length', '1'],
    '--b'#13#10'Content-Disposition: form-data; name="a"'#13#10#13#10'1'#13#10'--b'#13#10'Content-Disposition: form-data; name="f"; filename="x.txt"'#13#10'Content-Type: image/png'#13#10#13#10'hello'#13#10'--b--'#13#10);
  Same(R.Form.GetStr('a'), '1', 'a field of a form with files');
  Same(Length(R.Files), 1, 'and its file');
  R := Req('POST', '/x', ['Content-Type', 'multipart/form-data; boundary='], '--'#13#10);
  Same(Length(R.Files), 0, 'a form without a boundary');
  R := Req('POST', '/x', ['Content-Type', 'multipart/form-data; boundary=b'], '--b'#13#10'Content-Disposition: form-data; name="a"');
  Same(Length(R.Files), 0, 'a form that ends in the middle');

  // Forwarded addresses count only from a proxy that the app names
  SetLength(GLynConfig.TrustedProxies, 0);
  Same(Req('GET', '/', ['X-Forwarded-For', '203.0.113.9']).RemoteIp, '127.0.0.1', 'H-12: anybody can write X-Forwarded-For');
  GLynConfig.TrustedProxies := TStringArray.Create('127.0.0.1', '10.0.0.0/8');
  Same(Req('GET', '/', ['X-Forwarded-For', '1.2.3.4, 203.0.113.9, 10.0.0.5']).RemoteIp, '203.0.113.9', 'H-12: the last address that isn''t a trusted proxy');
  Same(Req('GET', '/', ['X-Forwarded-For', 'x'], '', '10.1.1.1').RemoteIp, '10.1.1.1', 'H-12: what isn''t an address doesn''t count');
  SetLength(GLynConfig.TrustedProxies, 0);
  Same(LynIpKey('2001:db8:1:2:3::4'), LynIpKey('2001:db8:1:2:ffff::1'), 'H-45: an IPv6 network counts as one visitor');
  Check(LynIpKey('2001:db8:1:2::1') <> LynIpKey('2001:db8:1:3::1'), 'another network as another');

  for P in TStringArray.Create('127.0.0.1', '127.1.2.3', '10.0.0.5', '172.16.0.1', '192.168.1.1', '169.254.169.254', '100.64.0.1', '0.0.0.0', '224.0.0.1', '::1', '[::1]', 'fe80::1', 'fd00::1', '::ffff:127.0.0.1', '64:ff9b::7f00:1', 'localhost', 'a.localhost', '2130706433', '0x7f.1', '017700000001', '127.1', '') do
    Check(LynIsBlockedHost(P), 'H-31: not a server of the public internet: ' + P);
end;

{ ---- sign-in, permissions, limits, forms ---- }

procedure Accounts;
var
  Wait: Integer;
  V: TLynVal;
  S: AnsiString;

  function Problem(const Data, Rules: AnsiString): AnsiString;
  begin
    Result := '';
    try LynValidate(LynJsonDecode(Data), LynJsonDecode(Rules)); except on E: ELynRpcError do Result := IntToStr(E.StatusCode) + ' ' + E.Details.ToJson; on E: Exception do Result := E.Message; end;
  end;

begin
  LynRateLimitClear;
  Check(LynRateLimitAllow('k', 2, 1, Wait) and LynRateLimitAllow('k', 2, 1, Wait), 'H-14: two calls');
  Check(not LynRateLimitAllow('k', 2, 1, Wait) and (Wait >= 1), 'H-14: the third waits');
  Check(LynRateLimitAllow('other', 2, 1, Wait), 'somebody else doesn''t');
  Sleep(1100);
  Check(LynRateLimitAllow('k', 2, 1, Wait), 'and later it goes on');

  V := LynValidate(LynJsonDecode('{"email":"a@example.com","age":"7","admin":true}'), LynJsonDecode('{"email":"required|email","age":"required|int|min:1|max:120"}'));
  Same(V.ToJson, '{"email":"a@example.com","age":7}', 'H-21: a form gives only the fields that have rules');
  Check(Pos('422', Problem('{"email":"x"}', '{"email":"required|email"}')) = 1, 'an address that isn''t one');
  Check(Pos('422', Problem('{"email":"a@example.com\nBcc: b@example.com"}', '{"email":"required|email"}')) = 1, 'nor with a second line');
  Check(Pos('422', Problem('{}', '{"email":"required"}')) = 1, 'a field that is missing');
  Check(Pos('422', Problem('{"a":["x"]}', '{"a":"required|string"}')) = 1, 'H-23: a list where a text belongs');
  Check(Pos('422', Problem('{"n":"99999999999999999999"}', '{"n":"int"}')) = 1, 'H-23: a number that is too large');
  Check(Pos('422', Problem('{"n":"1e3"}', '{"n":"int"}')) = 1, 'H-23: 1e3 is no whole number');
  Check(Pos('422', Problem('{"c":"red"}', '{"c":"in:blue,green"}')) = 1, 'one of a list');
  Check(Pos('requird', Problem('{"a":"1"}', '{"a":"requird"}')) > 0, 'a rule with a spelling error is an error of the app');

  V := LynValidate(LynJsonDecode('{"on":"on","off":"0","list":["a","b"],"site":"https://example.com/a","day":"2028-02-29","code":"ab|c","n":"1.50","none":""}'),
    LynJsonDecode('{"on":"bool","off":"boolean","list":"array|min:1|max:2","site":"url","day":"date","code":"required|regex:^ab\\|c$","n":"numeric","none":"nullable|email"}'));
  Same(V.ToJson, '{"on":true,"off":false,"list":["a","b"],"site":"https://example.com/a","day":"2028-02-29","code":"ab|c","n":1.5,"none":""}', 'a form becomes values of the kinds that the rules name');
  Same(Problem('{"b":"maybe"}', '{"b":"bool"}'), '422 {"b":["b must be true or false"]}', 'neither true nor false');
  Same(Problem('{"l":"x"}', '{"l":"array"}'), '422 {"l":["l must be a list"]}', 'no list');
  Same(Problem('{"l":[1,2,3]}', '{"l":"array|max:2"}'), '422 {"l":["l must be at most 2 entries"]}', 'too long a list');
  Same(Problem('{"t":"abc"}', '{"t":"min:4"}'), '422 {"t":["t must be at least 4 characters"]}', 'too short a text');
  Same(Problem('{"n":"1e999"}', '{"n":"numeric"}'), '422 {"n":["n must be numeric"]}', 'one that is too large is none');
  Same(Problem('{"n":"x"}', '{"n":"numeric"}'), '422 {"n":["n must be numeric"]}', 'no number');
  for S in TStringArray.Create('javascript:alert(1)', 'http://', 'https://a b', 'ftp://example.com', 'https:///x', 'http://"x') do
    Check(Pos('422', Problem(LynObj([LynStr('u'), LynStr(S)]).ToJson, '{"u":"url"}')) = 1, 'no web address: ' + S);
  for S in TStringArray.Create('2027-02-29', '2027-13-01', '27-01-01', '2027/01/01', '2027-01-0x') do
    Check(Pos('422', Problem(LynObj([LynStr('d'), LynStr(S)]).ToJson, '{"d":"date"}')) = 1, 'no day: ' + S);
  Same(Problem('{"c":"abd"}', '{"c":"regex:^abc$"}'), '422 {"c":["c format is invalid"]}', 'not as the pattern says');
  Same(Problem(LynObj([LynStr('c'), LynStr(StringOfChar('a', 1001))]).ToJson, '{"c":"regex:a"}'), '422 {"c":["c is too long"]}', 'too long for a pattern');
  Check(Pos('needs a number', Problem('{"a":"1"}', '{"a":"min:x"}')) > 0, 'min without a number is an error of the app');

  LynSessionReset;
  LynPermRegister('doc.delete', 'Delete', 'Documents');
  Same(LynH('button', LynObj([LynStr('permission'), LynStr('doc.delete')]), [LynNodeText('x')]).Html, '', 'without the permission an element isn''t sent');
  LynPermGrantRole('editor', 'doc.delete');
  LynAuthLogin(LynObj([LynStr('id'), LynInt(7), LynStr('role'), LynStr('editor'), LynStr('password_hash'), LynStr('secret')]));
  Same(LynH('button', LynObj([LynStr('permission'), LynStr('doc.delete')]), [LynNodeText('x')]).Html, '<button>x</button>', 'with it, it is');
  Check(can('doc.delete') and not can('doc.other'), 'and can() says so');
  Check(Pos('secret', LynAuthUser.ToJson) = 0, 'H-11: the hash of the password isn''t in the session', LynAuthUser.ToJson);
  LynPermRevokeRole('editor', 'doc.delete');
  Check(not can('doc.delete'), 'a permission that is taken away is gone at once');
  LynAuthLogout;
  Check(not LynAuthCheck, 'signed out');

  Same(LynOAuthEmail(LynJsonDecode('{"email":"A@example.com","email_verified":true}')), 'a@example.com', 'H-20: a verified address');
  Same(LynOAuthEmail(LynJsonDecode('{"email":"a@example.com","email_verified":false}')), '', 'H-20: one that isn''t');
  Same(LynOAuthEmail(LynJsonDecode('{"email":"a@example.com"}')), '', 'H-20: one nobody says anything about');

  Same(LynOAuthId(LynJsonDecode('{"sub":"abc","id":5}')), 'abc', '21: who somebody is at the provider');
  Same(LynOAuthId(LynJsonDecode('{"id":9007199254740993}')), '9007199254740993', '21: also by a number');
  for S in TStringArray.Create('{}', '{"id":null}', '{"id":""}', '{"id":" "}', '{"id":true}', '{"id":{"a":1}}', '{"id":[1]}', '{"id":1.5}', '{"sub":"","id":5}', '[]', 'null') do
  begin
    V := LynNull;
    try LynOAuthId(LynJsonDecode(S)); except on E: ELynRpcError do V := LynInt(E.StatusCode); end;
    Same(V.AsInt, 502, '21: nobody without an id: ' + S);
  end;

  GLynConfig.AppEnv := 'production';
  Check(LynDemoPassword('demo') <> 'demo', 'the demo password that everybody knows isn''t one in production');
  for S in TStringArray.Create('', 'short', 'change-me', StringOfChar('a', 40), 'your-secret-key-your-secret-key-1234') do
  begin
    GLynConfig.AppKey := S;
    V := LynNull;
    try LynValidateProductionConfig(GLynConfig); except V := LynBool(True); end;
    Check(V.AsBool, 'H-03: production doesn''t start with APP_KEY ' + S);
  end;
  GLynConfig.AppEnv := 'development';
  GLynConfig.AppKey := KEY;
end;

{ ---- cache, queue, schedule, mail, storage, services ---- }

function EchoJob(JobId: Int64; const Payload: TLynVal): TLynVal;
begin
  LynQueueUpdateProgress(JobId, 50, 'half');
  Result := LynObj([LynStr('echo'), Payload['x']]);
end;

function BadJob(JobId: Int64; const Payload: TLynVal): TLynVal;
begin
  if JobId > 0 then raise Exception.Create('secret detail ' + Payload.ToJson);
  Result := LynNull;
end;

procedure StoreOutside; begin LynStoragePut('../out.txt', 'x'); end;
procedure StoreHidden; begin LynStoragePut('.env', 'x'); end;
procedure StoreAbsolute; begin LynStoragePut('/tmp/lyn-pascal-outside.txt', 'x'); end;

procedure Batteries;
var
  Id: Int64;
  Content: RawByteString;
  Tok: AnsiString;
  Info, Claims: TLynVal;
begin
  LynCachePut('k', LynObj([LynStr('n'), LynInt(1)]), 60);
  Same(LynCacheGet('k').ToJson, '{"n":1}', 'the cache keeps');
  LynCachePut('gone', LynInt(1), 1);
  Sleep(2100);
  Check(LynCacheGet('gone').IsNull, 'as long as it should');
  LynCacheFilePut(GTmp + '/cache', '../k', LynInt(9), 60);
  Same(LynCacheFileGet(GTmp + '/cache', '../k', LynNull).AsInt, 9, 'in a file as well');
  Check(not FileExists(GTmp + '/k'), 'H-30: which the key can''t place elsewhere');

  LynQueueRegister('echo', @EchoJob);
  LynQueueRegister('bad', @BadJob);
  Id := LynQueueDispatch('echo', LynObj([LynStr('x'), LynInt(7)]), '1');
  Check(LynQueueOwnsJob(Id, '1') and not LynQueueOwnsJob(Id, '2') and not LynQueueOwnsJob(Id, ''), 'H-19: a job belongs to who started it');
  Same(LynQueueWork(5), 1, 'it runs');
  Info := LynQueueProgress(Id);
  Same(Info.GetStr('status') + Info['result'].ToJson, 'completed{"echo":7}', 'and gives its result');
  Id := LynQueueDispatch('echo', LynNull);
  Check(not LynQueueOwnsJob(Id, '') and not LynQueueOwnsJob(Id, '1'), 'H-19: a job of nobody belongs to nobody');
  LynQueueWork(5);
  GLynConfig.AppDebug := False;
  Id := LynQueueDispatch('bad', LynObj([LynStr('p'), LynStr('w')]), '1');
  while LynQueueWork(5) > 0 do ;
  Check(Pos('secret detail', LynQueueProgress(Id).ToJson) = 0, 'H-40: why a job failed isn''t for the visitor', LynQueueProgress(Id).ToJson);
  GLynConfig.AppDebug := True;

  Check(LynCronMatches('*/5 * * * *', EncodeDateTime(2026, 12, 21, 10, 15, 0, 0)), 'every five minutes');
  Check(not LynCronMatches('*/5 * * * *', EncodeDateTime(2026, 12, 21, 10, 13, 0, 0)), 'not in between');
  Check(LynCronMatches('0 9 * * 1-5', EncodeDateTime(2026, 12, 21, 9, 0, 0, 0)), 'Monday at nine');
  Check(not LynCronMatches('0 9 * * 1-5', EncodeDateTime(2026, 12, 20, 9, 0, 0, 0)), 'not on Sunday');

  LynMailClear;
  try LynMailSend('ada@example.com', 'Hi'#13#10'Bcc: other@example.com', 'Text'); except end;
  Check((LynMailSent.Len = 0) or (Pos(#10, LynMailSent.At[0].GetStr('subject')) = 0), 'H-28: a subject has one line');
  LynMailClear;
  try LynMailSend('ada@example.com'#13#10'Bcc: other@example.com', 'Hi', 'Text'); except end;
  Same(LynMailSent.Len, 0, 'H-28: an address with two lines isn''t one');

  LynStoragePut('notes/a.txt', 'hello');
  Check(LynStorageGet('notes/a.txt', Content) and (Content = 'hello'), 'a stored file');
  Check((Raised(@StoreOutside) <> '') and (Raised(@StoreHidden) <> '') and not FileExists(GTmp + '/out.txt'), 'H-30: only in the storage folder');
  LynStoragePut('notes/b.txt', '');
  Check(LynStorageExists('notes/b.txt') and LynStorageGet('notes/b.txt', Content) and (Content = '') and not LynStorageExists('notes') and not LynStorageExists('../lyn.json'), 'which are there');
  Same(Length(LynStorageList('notes')) * 10 + Length(LynStorageList('nowhere')) + Length(LynStorageList('..')), 20, 'the files of a folder');
  LynStorageDelete('notes/b.txt');
  LynStorageDelete('notes/b.txt');
  LynStorageDelete('../lyn.json');
  Check(not LynStorageExists('notes/b.txt') and LynStorageExists('notes/a.txt') and not LynStorageGet('notes/b.txt', Content), 'one is deleted');
  Raised(@StoreAbsolute);
  Check(not FileExists('/tmp/lyn-pascal-outside.txt'), 'H-30: nor at an address of its own');

  Tok := LynServiceSignToken('billing', 'charge', '{"amount":10}', KEY);
  Check(LynServiceVerify(Tok, KEY, 'billing', 'charge', '{"amount":10}', Claims), 'H-18: a call of another service');
  Check(not LynServiceVerify(Tok, KEY, 'billing', 'charge', '{"amount":10}', Claims), 'H-18: counts once');
  Tok := LynServiceSignToken('billing', 'charge', '{"amount":10}', KEY);
  Check(not LynServiceVerify(Tok, KEY, 'billing', 'charge', '{"amount":99}', Claims), 'H-18: with what it was signed for');
  Check(not LynServiceVerify(LynServiceSignToken('billing', 'charge', '{}', KEY + 'x'), KEY, 'billing', 'charge', '{}', Claims), 'H-18: by who has the key');
end;

{ ---- the app of LynHandleRequest ---- }

function HomePage(const Props: TLynVal): TLynNode;
begin
  LynPageTitle('Home');
  Result := LynH('h1', LynObj, [LynNodeText('Hello ' + GCurrentRequest.Query.GetStr('name', 'you'))]);
  if Props.IsNull then ;
end;

function PrivatePage(const Props: TLynVal): TLynNode;
begin
  Result := LynH('p', LynObj, [LynNodeText('private')]);
  if Props.IsNull then ;
end;

function BrokenPage(const Props: TLynVal): TLynNode;
begin
  Result := LynNodeEmpty;
  if not Props.IsNull or Props.IsNull then raise Exception.Create('secret detail');
end;

function AddRpc(const Args: TLynVal): TLynVal;
begin
  Result := LynInt(LynArgInt64(Args.At[0], 'a') + LynArgInt64(Args.At[1], 'b'));
end;

function PrivateRpc(const Args: TLynVal): TLynVal;
begin
  Result := LynStr('private');
  if Args.IsNull then ;
end;

procedure App;
var
  C: TLynTestClient;
  R: TLynResponse;
begin
  LynAppReset;
  LynDbOpen(':memory:');
  LynRegisterPage('/', 'Home', '', @HomePage);
  LynRegisterPage('/private', 'PrivatePage', '', @PrivatePage, True);
  LynRegisterPage('/broken', 'BrokenPage', '', @BrokenPage);
  LynRegisterRpc('add', @AddRpc, True);
  LynRegisterRpc('hidden', @PrivateRpc, False, True);
  LynRegisterRpcMeta('add', ['a', 'b'], ['Int64', 'Int64'], 'x.lynpa', 1);
  LynRegisterRpcMeta('hidden', [], [], 'x.lynpa', 1);
  C := TLynTestClient.Create;
  try
    R := C.Get('/?name=%3Cscript%3E');
    Same(R.StatusCode, 200, 'a page');
    Check(Pos('Hello &lt;script&gt;', R.Body) > 0, 'what a visitor sends is escaped', R.Body);
    Same(Length(R.Cookies), 0, 'H-11: who only looks gets no cookie');
    Check((C.Get('/private').StatusCode = 302) or (C.Get('/private').StatusCode = 401), 'isn''t shown to others', IntToStr(C.Get('/private').StatusCode));
    Same(C.Get('/nowhere').StatusCode, 404, 'a page that isn''t there');
    Same(LynJsonDecode(C.Rpc('add', LynJsonDecode('[2,3]')).Body).GetInt('result'), 5, 'a function');
    Same(C.Rpc('add', LynJsonDecode('[2,3]'), 'https://other.example').StatusCode, 403, 'H-07: not from another site');
    Same(C.Rpc('add', LynJsonDecode('["2;",3]')).StatusCode, 422, 'H-24: with the types it declares');
    Same(C.Rpc('add', LynJsonDecode('[2,3,4]')).StatusCode, 422, 'H-24: and no more');
    Same(C.Rpc('hidden', LynArr).StatusCode, 401, 'H-13: one for signed-in visitors');
    Same(C.Rpc('nothing', LynArr).StatusCode, 404, 'one that isn''t there');
    Same(C.PostJson('/_lyn/rpc', LynJsonDecode('{"fn":"add","args":[1,2]}')).StatusCode, 403, 'H-07: a form of another site can''t send the header');
    Same(C.PostForm('/', LynObj([LynStr('a b'), LynStr('c&d'), LynStr('e'), LynInt(1)])).StatusCode, 405, 'a form for a page that takes none');
    GLynConfig.AppDebug := False;
    GLynConfig.AppEnv := 'production';
    R := C.Get('/broken');
    Same(R.StatusCode, 500, 'an error of the app');
    Check(Pos('secret detail', R.Body) = 0, 'H-02: isn''t shown in production');
    GLynConfig.AppEnv := 'development';
    GLynConfig.AppDebug := True;
    Check(Pos('secret detail', C.Get('/broken').Body) > 0, 'while developing it is');
    Check(Pos('secret detail', C.Get('/broken', '203.0.113.9').Body) = 0, 'H-02: to who is at this computer only');
    R := C.Get('/broken', '192.0.2.7');
    Same(R.StatusCode, 500, '17: a visitor from elsewhere gets the status');
    Check((Pos('secret', R.Body) = 0) and (Pos('Exception', R.Body) = 0) and (Pos('.pas', R.Body) = 0) and (Pos('in the terminal', R.Body) > 0), '17: and only where the details are', R.Body);
  finally
    C.Free;
  end;
end;

{ ---- a request asks for nothing that its answer doesn't need ---- }

var
  GAsked: Integer = 0;
  GLastSql: AnsiString;

procedure CountQuery(const Sql: AnsiString; const Params: array of TLynVal; DurationMs: Double; Rows: Int64);
begin
  Inc(GAsked);
  GLastSql := Sql;
end;

function VisitsRpc(const Args: TLynVal): TLynVal;
begin
  Result := LynInt(LynSessionGet('visits').AsInt + 1);
  LynSessionSet('visits', Result);
  if Args.IsNull then ;
end;

function PlainRoute(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResText(Req.Path);
end;

procedure Unneeded;
var
  C: TLynTestClient;
  R: TLynResponse;
  Made: AnsiString;

  procedure Costs(const What: AnsiString; const Answer: TLynResponse; Queries: Integer);
  begin
    Same(Answer.StatusCode, 200, What);
    Same(GAsked, Queries, What + ': questions to the database' + IfThen(GAsked > 0, ' (' + GLastSql + ')'));
    GAsked := 0;
  end;

begin
  LynAppReset;
  Made := LynJoinPath(GTmp, 'unneeded.sqlite');
  DeleteFile(Made);
  LynDbPrepare(Made);
  LynRegisterPage('/', 'Home', '', @HomePage);
  LynRegisterRpc('add', @AddRpc, True);
  LynRegisterRpcMeta('add', ['a', 'b'], ['Int64', 'Int64'], 'x.lynpa', 1);
  LynRegisterRpc('visits', @VisitsRpc, True);
  LynRegisterRpcMeta('visits', [], [], 'x.lynpa', 1);
  LynRegisterApiRoute('GET', '/api/plain', 'plain', @PlainRoute);
  GLynConfig.AppEnv := 'production';
  GLynConfig.AppDebug := False;
  C := TLynTestClient.Create;
  try
    LynDbOnQuery := @CountQuery;
    Costs('a plain page', C.Get('/'), 0);
    Costs('a route', C.Get('/api/plain'), 0);
    Costs('a function', C.Rpc('add', LynJsonDecode('[2,3]')), 0);
    Check(not FileExists(Made), 'none of them opens the database: the file isn''t even there');
    // A session begins when something is kept in it, and is read when somebody asks
    R := C.Rpc('visits', LynArr);
    Same(Length(R.Cookies), 1, 'a cookie comes with the first thing to remember');
    GAsked := 0;
    Costs('with a session, a function that asks for it', C.Rpc('visits', LynArr), 2);
    Costs('with a session, a page that doesn''t', C.Get('/'), 0);
    Costs('nor a function', C.Rpc('add', LynJsonDecode('[2,3]')), 0);
  finally
    LynDbOnQuery := nil;
    C.Free;
    GLynConfig.AppEnv := 'development';
    GLynConfig.AppDebug := True;
    LynDbOpen(':memory:');
  end;
end;

{ ---- the compiler's own tools ---- }

procedure Tools;
var
  B: TLynBdd;
  X, Y: TBddId;
  M: TLynSourceMap;
begin
  B := TLynBdd.Create;
  try
    X := B.BddVarByName('x');
    Y := B.BddVarByName('y');
    Check(B.IsFalse(B.BddAnd(X, B.BddNot(X))) and B.IsTrue(B.BddOr(X, B.BddNot(X))), 'x and not x is never, x or not x always');
    Check(B.BddAnd(X, Y) = B.BddNot(B.BddOr(B.BddNot(X), B.BddNot(Y))), 'De Morgan');
    Check(B.IsFalse(B.BddRestrict(B.BddAnd(X, Y), B.InternVar('x'), False)), 'with x false it is false');
  finally
    B.Free;
  end;
  Same(LynEncodeVlq(0) + LynEncodeVlq(1) + LynEncodeVlq(-1) + LynEncodeVlq(16), 'ACDgB', 'numbers of a source map');
  M := TLynSourceMap.Create('a.js', 'a.lynpa', 'src');
  try
    M.AddMapping(0, 0, 0, 0);
    M.AddMapping(1, 2, 5, 4);
    Same(LynJsonDecode(M.ToJson).GetStr('mappings'), 'AAAA;EAKI', 'a source map');
  finally
    M.Free;
  end;
end;

{ What the arguments of a function for the browser may be: the text of the refusal, or what became of the value }
procedure Arguments;

  function Got(const Kind, Json: AnsiString): AnsiString;
  var
    V: TLynVal;
  begin
    V := LynJsonDecode(Json);
    try
      case Kind of
        'int': Result := IntToStr(LynArgInteger(V, 'n'));
        'int64': Result := IntToStr(LynArgInt64(V, 'n'));
        'float': Result := LynFloat(LynArgFloat(V, 'n')).AsStr;
        'str': Result := LynArgStr(V, 'n');
        'bool': Result := LynBool(LynArgBool(V, 'n')).ToJson;
      end;
    except
      on E: ELynRpcError do Result := IntToStr(E.StatusCode) + ' ' + E.Message;
    end;
  end;

begin
  Same(Got('int64', '5') + Got('int64', '5.0') + Got('int64', '" 5 "') + Got('int64', 'null'), '5550', 'H-24: a whole number');
  Same(Got('int64', '5.5') + Got('int64', '"0x5"') + Got('int64', '1e300') + Got('int64', 'true') + Got('int64', '[1]'), StringReplace('*****', '*', '422 n must be a whole number', [rfReplaceAll]), 'H-24: what is none');
  Same(Got('int', '2147483648') + Got('int', '-2147483648'), '422 n is too large-2147483648', 'H-24: one that doesn''t fit');
  Same(Got('float', '2') + Got('float', '"2.5"') + Got('float', '-1e3') + Got('float', 'null'), '22.5-10000', 'a number');
  Same(Got('float', '"nan"') + Got('float', '""') + Got('float', '{}') + Got('float', '"1e999"'), StringReplace('****', '*', '422 n must be a number', [rfReplaceAll]), 'H-24: what is none');
  Same(Got('str', '5') + Got('str', 'null') + Got('str', '["x"]'), '5422 n must be a text', 'a text');
  Same(Got('bool', 'true') + Got('bool', '"1"') + Got('bool', '0') + Got('bool', 'null') + Got('bool', '"yes"'), 'truetruefalsefalse422 n must be true or false', 'true or false');
end;

{ Old and full: what is kept in memory and in the tables doesn't grow for ever }
procedure Upkeep;
var
  I: Integer;
  Id: Int64;
  V: TLynVal;
  Events: TLynVal;
begin
  LynDbOpen(':memory:');
  Id := LynQueueDispatch('nobody-knows', LynObj);
  LynQueueWork(1);
  Same(LynQueueProgress(Id).GetStr('status'), 'failed', 'a job without a function');
  Check(LynQueueHasFailed(IntToStr(Id)) and not LynQueueHasFailed('x'), 'it can be looked up');
  Same(LynQueueRetryAll, 1, 'and tried again');
  Same(LynQueueProgress(Id).GetStr('status'), 'pending', 'then it waits');
  LynQueueWork(1);
  LynQueueRetry(Id);
  Same(LynQueueStats.GetInt('pending'), 1, 'or by itself');
  LynDbInstance.Exec('UPDATE _lyn_jobs SET status = ''running'', attempts = 99, updated_at = datetime(''now'', ''-1 day'')');
  LynQueueWork(1);
  Check(Pos('times without finishing', LynQueueShow.ToJson) > 0, 'one whose worker keeps ending is given up', LynQueueShow.ToJson);
  Check(LynQueueForget(Id) and not LynQueueForget(Id), 'and forgotten');

  for I := 1 to 10050 do LynCachePut('k' + IntToStr(I), LynInt(I), 60);
  Same(LynCacheGet('k10050').AsInt, 10050, 'the cache takes what is new');
  Check(LynCacheGet('k1').IsNull, 'and lets go of what is old when it is full');
  for I := 1 to 1100 do LynLivePublish('c', LynObj([LynStr('n'), LynInt(I)]));
  Events := LynLiveKept(5);
  Check(Pos('1100', Events.ToJson) > 0, 'the newest events are there', Copy(Events.ToJson, 1, 300));
  LynLiveClear;
  Check(Pos('1100', LynLiveKept(5).ToJson) = 0, 'and gone after clearing');

  LynServiceRegister('billing', 'https://billing.example', KEY);
  V := LynServiceRegistry;
  Check(Pos('billing.example', V.ToJson) > 0, 'another service by its name', V.ToJson);
end;

{ What Studio and the logs may show }
procedure Masks;
const
  M = LYN_MASKED;
var
  Name, All: AnsiString;
  Cut: Boolean;
begin
  All := '';
  for Name in TStringArray.Create('password', 'apiKey', 'API_KEY', 'user_salt', 'pin', 'otp', 'jwt', 'DATABASE_URL', 'SMTP_URL', 'key', 'app_key', 'encryptionKey', 'accessToken') do
    if not LynIsSecretName(Name) then All := All + ' ' + Name;
  Same(All, '', 'names of secrets');
  for Name in TStringArray.Create('name', 'tone_salty', 'pinned', 'monkey', 'public_url', 'author', 'passage', 'row_key') do
    if LynIsSecretName(Name) then All := All + ' ' + Name;
  Same(All, '', 'names that only look like it');
  Check(LynIsSecretSetting('MAPS_KEY', 'x') and LynIsSecretSetting('QUEUE', 'amqp://u:p@host') and not LynIsSecretSetting('SITE', 'https://example.com') and
    not LynIsSecretSetting('PLACE', 'http://example.com:80/x'), 'settings');
  Same(LynMaskSecrets('at http://u:p@h/x and u:p@h or a@b.example'), 'at http://' + M + '@h/x and ' + M + '@h or a@b.example', 'addresses');
  Same(LynMaskSecrets('password=abc; pwd = "a b" passwd=''x''&password: y'), 'password=' + M + '; pwd = ' + M + ' passwd=' + M + '&password: y', 'password= and the like');
  Same(LynMaskSecrets('my_password=abc password'), 'my_password=abc password', 'only whole words');
  Same(LynMaskUrl('/a?token=x&b=1#c'), '/a?token=' + M + '&b=1#c', 'addresses with a token');
  Same(LynMaskUrl('/a?next=%2Freset%3Ftoken%3Dx&b=1'), '/a?next=' + M + '&b=1', 'also inside another address');
  Same(LynMaskUrl('/a?b=%2525252525252525252541&c'), '/a?b=' + M + '&c', 'and what is written too deep to be read');
  Same(LynCutText('äöü', 2) + LynCutText('äö', 2), 'äö…äö', 'texts are cut between characters');
  Same(LynCutBytes('aäö', 2, Cut) + BoolToStr(Cut, 'y', 'n') + LynCutBytes('ab', 2, Cut) + BoolToStr(Cut, 'y', 'n'), 'a…yabn', 'also by bytes');
  Same(LynMaskMiddle('short') + ' ' + LynMaskMiddle('0123456789') + ' ' + LynMaskMiddle('0123456789abcdefgh'), M + ' 01' + M + '89 0123' + M + 'efgh', 'the middle of a secret');
end;

procedure CommitNothing; begin LynDbInstance.CommitTx; end;

procedure Within;
var
  Db: TLynDb;
begin
  LynDbOpen(':memory:');
  Db := LynDbInstance;
  Db.Exec('CREATE TABLE t (n INTEGER)');
  Db.BeginTx; Db.Exec('INSERT INTO t VALUES (1)');
  Db.BeginTx; Db.Exec('INSERT INTO t VALUES (2)'); Db.RollbackTx;
  Db.BeginTx; Db.Exec('INSERT INTO t VALUES (3)'); Db.CommitTx;
  Check(Db.InTx, 'the outer transaction goes on');
  Db.CommitTx;
  Same(DbQuery('SELECT group_concat(n) AS n FROM t', []).ToJson, '[{"n":"1,3"}]', 'a transaction in another is undone by itself');
  Check(Pos('No transaction', Raised(@CommitNothing)) > 0, 'nothing to commit');
  Db.RollbackTx;
  Db.BeginTx; Db.BeginTx; Db.Exec('INSERT INTO t VALUES (4)');
  Db.EndRequest;
  Same(DbQuery('SELECT count(*) AS n FROM t', []).ToJson + BoolToStr(Db.InTx, 'y', 'n'), '[{"n":2}]n', 'what a request leaves open is undone');
end;

{ Roles and groups that Lyn Admin keeps in the tables }
procedure Roles;
var
  Role, Other, Group, None_: TLynVal;

  function Refusal(const Id: TLynVal; const Name: AnsiString; const Perms, Members: TLynVal; Grp: Boolean): AnsiString;
  begin
    Result := '';
    try
      if Grp then LynPermSaveGroup(Id, Name, '', '', Perms, Members) else LynPermSaveRole(Id, Name, '', '', Perms);
    except
      on E: ELynRpcError do Result := IntToStr(E.StatusCode);
    end;
  end;

begin
  LynDbOpen(':memory:');
  LynPermEnsureTables;
  None_ := LynNull;
  Role := LynPermSaveRole(None_, 'Night Editor', '', 'Edits', LynJsonDecode('["posts.edit","posts.view"]'));
  Same(Role.GetStr('slug') + Role['permissions'].ToJson, 'night-editor["posts.edit","posts.view"]', 'a role');
  Role := LynPermSaveRole(Role['id'], 'Night Editors', 'night-editors', 'Edit', LynJsonDecode('["posts.edit"]'));
  Same(Role.GetStr('name') + Role.GetStr('slug') + Role['permissions'].ToJson, 'Night Editorsnight-editors["posts.edit"]', 'with another name and fewer permissions');
  Other := LynPermSaveRole(None_, 'Reader', '', '', LynJsonDecode('["posts.view"]'));
  Same(Refusal(Other['id'], 'Night Editors', LynArr, LynNull, False) + Refusal(LynInt(999), 'X', LynArr, LynNull, False), '422422', 'no two with one name, and none that isn''t there');
  Group := LynPermSaveGroup(None_, 'Night Shift', '', '', LynArr([Role['id']]), LynArr([LynInt(7)]));
  Group := LynPermSaveGroup(Group['id'], 'Day Shift', '', 'By day', LynArr([Role['id'], Other['id']]), LynArr([LynInt(7), LynStr('8')]));
  Same(Group.GetStr('name') + Group['effectivePermissions'].ToJson, 'Day Shift["posts.edit","posts.view"]', 'a group with two roles');
  Same(Refusal(LynInt(999), 'X', LynArr, LynArr, True) + Refusal(None_, ' ', LynArr, LynArr, True), '422422', 'no group that isn''t there, none without a name');
  Same(LynPermUserKeys(LynJsonDecode('{"id":8,"role":"member"}')).ToJson, '["posts.edit","posts.view"]', 'its members have what its roles allow');
  Same(LynPermUserKeys(LynJsonDecode('{"id":9,"role":"night-editors","permissions":["own.one"]}')).ToJson, '["own.one","posts.edit"]', 'somebody with the role, and with a permission of the account');
  LynPermRevokeRole('night-editors', 'posts.edit');
  Same(LynPermUserKeys(LynJsonDecode('{"id":9,"role":"night-editors"}')).ToJson, '[]', 'code takes it back, in the table as well');
  LynPermSaveCustom('posts.print', 'Print', 'Posts', '');
  Check(Pos('posts.print', LynPermDiscoverAll.ToJson) > 0, 'a permission that was added is in the list');
  Check(LynPermDeleteGroup(Group['id']) and not LynPermDeleteGroup(Group['id']) and LynPermDeleteRole(Role['id']) and LynPermDeleteCustom('posts.print'), 'deleted');
end;

{ ---- components from a repository on GitHub, which answers from GHub here ---- }

const
  SHA = '0123456789abcdef0123456789abcdef01234567';

var
  GHub: TLynVal;
  GHubAsked: Integer = 0;

function Hub(const Url: AnsiString; out Body: AnsiString): Integer;
begin
  Inc(GHubAsked);
  Body := '';
  if not GHub.Has(Url) then Exit(404);
  if GHub[Url].Kind = lvInt then Exit(GHub[Url].AsInt);
  Body := GHub[Url].AsStr;
  Result := 200;
end;

procedure RemoteUi;
var
  Raw, Api, Card, Dir: AnsiString;
  Cfg: TLynConfig;
  L, P: TLynVal;
  I: SizeInt;

  function Refusal(What: Integer; const A, B, C: AnsiString): AnsiString;
  begin
    Result := '';
    try
      case What of
        0: LynUiRemote(Cfg, A, B, True);
        1: LynUiRemotePreview(A, B, C);
        2: LynUiRemoteInstall(Cfg, A, B, 'main', C, False);
      end;
    except
      on E: ELynRpcError do Result := IntToStr(E.StatusCode) + ' ' + E.Message;
    end;
  end;

begin
  Dir := GTmp + '/remote-ui';
  LynEnsureDir(Dir + '/ui/components');
  for Raw in TStringArray.Create('ui/components/Card.lynpa', 'ui/components/Listing.lynpa', 'lyn-components.lock.json') do DeleteFile(Dir + '/' + Raw);
  LynWriteFileText(Dir + '/lyn.json', '{"name":"remote-ui"}');
  Cfg := GLynConfig;
  Cfg.RootDir := Dir;
  Raw := 'https://raw.githubusercontent.com/some/kit/' + SHA + '/';
  Api := 'https://api.github.com/repos/some/kit/';
  Card := '// @Component'#10'function Card(props: TLynVal): TLynNode;'#10'begin'#10'  Result := (<p class="card">{props[''children'']}</p>);'#10'end;'#10;
  LynUiFetch := @Hub;
  try
    GHub := LynObj([LynStr(Api + 'commits/main'), LynStr('{"sha":"' + UpperCase(SHA) + '"}'),
      LynStr(Raw + 'registry.json'), LynStr('{"components":[{"name":"Card","file":"/ui/Card.lynpa","description":"A box","category":"Layout","tags":["Box",7,null],"contributor":{"name":"Ada","website":"javascript:alert(1)"},"image":"card.png","docs":"docs/card.md","faq":"../secret.md"},' +
        '{"file":"../../etc/passwd.lynpa"},{"file":"readme.txt"},{"file":"ui/List.lyn-ui.json","author":"Bob","website":"https://example.com"}]}'),
      LynStr(Raw + 'ui/Card.lynpa'), LynStr(Card),
      LynStr(Raw + 'docs/card.md'), LynStr('# Card'),
      LynStr(Raw + 'ui/List.lyn-ui.json'), LynStr('{"schema":"lyn-ui/v1","name":"Listing","version":"2.0.0","source":' + LynStr(StringReplace(Card, 'Card', 'Listing', [rfReplaceAll])).ToJson + '}')]);
    L := LynUiRemote(Cfg, 'some/kit', '', False);
    Same(L.GetStr('source') + ' ' + L.GetStr('commit') + ' ' + IntToStr(L['items'].Len), 'registry.json ' + SHA + ' 2', 'a repository with a list of its components, without the paths that lead out of it');
    P := L['items'].At[0];
    Same(P.GetStr('name') + P.GetStr('author') + P['website'].ToJson + P.GetStr('docs') + P['faq'].ToJson + P['tags'].ToJson, 'CardAdanulldocs/card.mdnull["Box","7"]', 'H-25: what it says about one, without addresses that run code or leave the repository');
    Same(P.GetStr('imageUrl'), Raw + 'card.png', 'its picture');
    Same(L['categories'].ToJson + L['tags'].ToJson, '["General","Layout"]["7","box"]', 'to filter by');
    GHubAsked := 0;
    Check(LynUiRemote(Cfg, 'some/kit', 'main', False).GetBool('cached') and (GHubAsked = 0), 'it is kept for ten minutes');
    LynUiRemote(Cfg, 'some/kit', 'main', True);
    Check(GHubAsked > 0, 'or asked for again');

    P := LynUiRemotePreview('ui/Card.lynpa', 'some/kit', 'main');
    Same(P.GetStr('kind') + P.GetStr('source') + P.GetStr('sha256'), 'lyn' + Card + LynSha256Hex(Card), 'its source before it is installed');
    Same(LynUiRemotePreview('docs/card.md', 'some/kit', SHA).GetStr('kind'), 'markdown', 'and its guide, at one commit');
    P := LynUiRemoteInstall(Cfg, 'ui/Card.lynpa', 'some/kit', 'main', SHA, False);
    Check(FileExists(Dir + '/ui/components/Card.lynpa') and (LynReadFileText(Dir + '/ui/components/Card.lynpa') = Card), 'it is installed', P.ToJson);
    L := LynJsonDecode(LynReadFileText(Dir + '/lyn-components.lock.json'))['components']['ui/components/Card.lynpa'];
    Same(L.GetStr('repo') + L.GetStr('commit') + L.GetStr('sourceSha256'), 'some/kit' + SHA + LynSha256Hex(Card), 'the lock file says where it is from');
    Check(LynUiRemote(Cfg, 'some/kit', 'main', False)['items'].At[0].GetBool('installed'), 'the list says that it is installed');
    Check(Pos('409', Refusal(2, 'ui/Card.lynpa', 'some/kit', SHA)) = 1, 'an existing file isn''t overwritten', Refusal(2, 'ui/Card.lynpa', 'some/kit', SHA));
    P := LynUiRemoteInstall(Cfg, 'ui/List.lyn-ui.json', 'some/kit', 'main', '', False);
    Check(FileExists(Dir + '/ui/components/Listing.lynpa'), 'a bundle, too', P.ToJson);
    GHub[Raw + 'ui/Card.lynpa'] := LynStr(Card + '// changed');
    Check(Pos('409', Refusal(2, 'ui/Card.lynpa', 'some/kit', SHA)) = 1, 'another file under the same commit is refused');

    GHub := LynObj([LynStr(Api + 'commits/dev'), LynStr('{"sha":"' + SHA + '"}'), LynStr(Api + 'git/trees/' + SHA + '?recursive=1'),
      LynStr('{"tree":[{"type":"tree","path":"components"},{"type":"blob","path":"components/data_view/Table/component/Table.lynpa"},{"type":"blob","path":"components/data_view/Table/docs/table.md"},{"type":"blob","path":"components/data_view/Table/preview/t.png"},' +
        '{"type":"blob","path":"components/Menu/component/Menu.lpas"},{"type":"blob","path":"Tip/component/Tip.lynpa"},{"type":"blob","path":"Tip/faq/tip.md"},{"type":"blob","path":"extra/one/Alone.lynpa"},{"type":"blob","path":"Root.lynpa"},{"type":"blob","path":"components/x/Empty/docs/a.md"},{"type":"blob","path":"README.md"}]}')]);
    L := LynUiRemote(Cfg, 'some/kit', 'dev', True);
    Dir := '';
    for I := 0 to L['items'].Len - 1 do Dir := Dir + L['items'].At[I].GetStr('category') + '/' + L['items'].At[I].GetStr('name') + ' ';
    Same(L.GetStr('source') + ' ' + Dir, 'github-tree DataView/Table Components/Menu Components/Tip One/Alone General/Root ', 'a repository without a list: its folders say it');
    Same(L['items'].At[0].GetStr('docs') + ' ' + L['items'].At[0].GetStr('image') + ' ' + L['items'].At[2].GetStr('faq'), 'components/data_view/Table/docs/table.md components/data_view/Table/preview/t.png Tip/faq/tip.md', 'with their guides and pictures');

    GHub := LynObj([LynStr(Api + 'commits/gone'), LynInt(404), LynStr(Api + 'commits/moved'), LynInt(301), LynStr(Api + 'commits/busy'), LynInt(500), LynStr(Api + 'commits/odd'), LynStr('{"sha":"x"}'),
      LynStr(Raw + 'big.lynpa'), LynStr(StringOfChar(' ', 1048577)), LynStr(Api + 'git/trees/' + SHA + '?recursive=1'), LynInt(500)]);
    Check(LynUiRemote(Cfg, 'some/kit', 'gone', True).GetBool('empty'), 'a branch that isn''t there is an empty list');
    Check(Pos('502 some/kit has moved', Refusal(0, 'some/kit', 'moved', '')) = 1, 'a repository that moved isn''t followed');
    Check((Pos('502', Refusal(0, 'some/kit', 'busy', '')) = 1) and (Pos('502', Refusal(0, 'some/kit', 'odd', '')) = 1) and (Pos('502', Refusal(0, 'some/kit', SHA, '')) = 1), 'GitHub answers something else');
    Check(Pos('422', Refusal(0, 'some/kit/../other', 'main', '')) = 1, 'no name of a repository');
    Check(Pos('422', Refusal(0, 'some/kit', 'a..b', '')) = 1, 'no name of a branch');
    Check((Pos('400', Refusal(1, '', 'some/kit', 'main')) = 1) and (Pos('422', Refusal(1, '../x.lynpa', 'some/kit', SHA)) = 1), 'no file of a repository');
    Check((Pos('502', Refusal(1, 'none.lynpa', 'some/kit', SHA)) = 1) and (Pos('larger', Refusal(1, 'big.lynpa', 'some/kit', SHA)) > 0) and (Pos('502', Refusal(1, 'a.lynpa', 'some/kit', 'gone')) = 1), 'one that isn''t there, one that is too large');
    Check((Pos('422', Refusal(2, 'a.lynpa', 'some/kit', 'abc')) = 1) and (Pos('422', Refusal(2, 'a.md', 'some/kit', SHA)) = 1) and (Pos('400', Refusal(2, '', 'some/kit', SHA)) = 1), 'nothing that could be installed');
  finally
    LynUiFetch := nil;
    GHub := LynNull;
  end;
end;

{ ---- a value that contains itself, and records given by value ---- }

var
  GLoop: TLynVal;

procedure LoopJson; begin GLoop.ToJson; end;
procedure LoopSafe; begin GLoop.ToSafeJson; end;
procedure LoopClone; begin GLoop.Clone; end;
procedure LoopNode; begin LynNodeVal(GLoop); end;
procedure LoopText; begin GLoop.AsStr; end;
procedure LoopSame; begin LynBool(GLoop = LynStr('x')); end;
procedure LoopJoin; begin join(GLoop); end;

procedure Loops;
const
  SAYS = 'This value contains itself, or is nested more than 500 deep';
var
  M, V: TLynVal;
  I: Integer;
begin
  GLoop := LynArr([LynInt(1)]);
  GLoop.Push(GLoop);
  Same(Raised(@LoopJson), SAYS, 'a list in itself, as JSON');
  Same(Raised(@LoopSafe), SAYS, 'for a page');
  Same(Raised(@LoopClone), SAYS, 'copied');
  Same(Raised(@LoopNode), SAYS, 'in markup');
  Same(Raised(@LoopText), SAYS, 'as a text');
  Same(Raised(@LoopSame), SAYS, 'compared');
  Same(Raised(@LoopJoin), SAYS, 'joined');
  Check(GLoop.Truthy and (GLoop.Len = 2) and (GLoop.At[1].At[1].At[0] = 1), 'and it can still be read');
  GLoop.SetIdx(1, LynNull); // (or it is never freed)
  M := LynObj;
  M['a'] := LynObj(['back', M]);
  GLoop := M;
  Same(Raised(@LoopJson), SAYS, 'a map in itself');
  Same(Raised(@LoopClone), SAYS, 'copied');
  M['a'] := LynNull;
  GLoop := LynNull;
  V := LynInt(1);
  for I := 1 to 500 do V := LynArr([V]);
  Same(Length(V.ToJson), 1001, '500 deep is written');
  Same(V.Clone.ToJson, V.ToJson, 'and copied');
  Same(V.Clone.At[0].Len, 1, 'whole');
  GLoop := LynArr([V]);
  Same(Raised(@LoopJson), SAYS, '501 deep is not');
  Same(Raised(@LoopClone), SAYS, 'nor copied');
  GLoop := LynNull;
end;

procedure ByValue;

  procedure One(const Code, Want, What: AnsiString);
  begin
    Same(LynCopyValueParams(Code), Want, What);
  end;

var
  H: TStringArray;
  F: TLynValueParamArray;
  Rules: TLynParamRules;
begin
  One('function F(A, B: TLynVal; N: Integer): Boolean;'#10'begin'#10'  A.Push(B);'#10'end;',
    'function F(const lyn_v_A, lyn_v_B: TLynVal; N: Integer): Boolean; var A: TLynVal; B: TLynVal;'#10'begin A := lyn_v_A; B := lyn_v_B;'#10'  A.Push(B);'#10'end;', 'two in a group');
  One('procedure P(const A: TLynVal; var B: TLynVal; out C: TLynVal; const L: array of TLynVal; N: TLynNode; D: TLynDb); begin end;',
    'procedure P(const A: TLynVal; var B: TLynVal; out C: TLynVal; const L: array of TLynVal; N: TLynNode; D: TLynDb); begin end;', 'what isn''t copied stays');
  One('function A(X: TLynVal): Integer; inline;'#10'const K = 1;'#10'  function B(Y: tlynval): Integer; begin case K of 1: begin end; end; Result := 1; end;'#10'begin Result := B(X); end;'#10'function C: Integer; begin end;',
    'function A(const lyn_v_X: TLynVal): Integer; inline; var X: TLynVal;'#10'const K = 1;'#10'  function B(const lyn_v_Y: tlynval): Integer; var Y: tlynval; begin Y := lyn_v_Y; case K of 1: begin end; end; Result := 1; end;'#10'begin X := lyn_v_X; Result := B(X); end;'#10'function C: Integer; begin end;',
    'a function in a function');
  One('{ function F(A: TLynVal); }'#10'// function F(A: TLynVal);'#10'procedure P; begin X := ''function F(A: TLynVal); begin end;''; end;',
    '{ function F(A: TLynVal); }'#10'// function F(A: TLynVal);'#10'procedure P; begin X := ''function F(A: TLynVal); begin end;''; end;', 'texts and comments');
  One('type TF = function(A: TLynVal): Integer; TR = record S: string; procedure M(A: TLynVal); end;'#10'procedure P(R: TR; G: TF); begin end;',
    'type TF = function(A: TLynVal): Integer; TR = record S: string; procedure M(A: TLynVal); end;'#10'procedure P(const lyn_v_R: TR; G: TF); var R: TR; begin R := lyn_v_R; end;', 'a record of the file, and types of functions');
  One('procedure P(A: TLynVal); forward;'#10'procedure P(A: TLynVal); begin end;', 'procedure P(A: TLynVal); forward;'#10'procedure P(A: TLynVal); begin end;', 'a header that stands twice');
  One('procedure P(A: TLynVal); external ''c'';', 'procedure P(A: TLynVal); external ''c'';', 'a function of C');
  One('procedure P(A: TLynVal); begin end;'#10'procedure Q(A: TLynVal); begin G := @P; H := @u.R; end;'#10'procedure R(A: TLynVal); begin end;',
    'procedure P(A: TLynVal); begin end;'#10'procedure Q(const lyn_v_A: TLynVal); var A: TLynVal; begin A := lyn_v_A; G := @P; H := @u.R; end;'#10'procedure R(A: TLynVal); begin end;', 'one whose address is taken');
  Rules := TLynParamRules.Create;
  Rules.Look('x := @P; { @Q } y := ''@Q''; me@q.example;', False);
  Rules.Look('type TS = record end; TT = packed record end;', True);
  Rules.Look('type TU = record end;', False);
  Same(Rules.Addressed.CommaText + ' ' + Rules.Records.CommaText, 'p ts,tt', 'what the other files say');
  Same(LynCopyValueParams('procedure P(A: TLynVal); begin end; procedure Q(A: TS); begin end;', Rules),
    'procedure P(A: TLynVal); begin end; procedure Q(const lyn_v_A: TS); var A: TS; begin A := lyn_v_A; end;', 'an address taken in another file, and its record');
  F := LynLeftValueParams('procedure P(A: TLynVal); begin end; procedure Q(A: TS); begin end;', Rules);
  Check((Length(F) = 1) and (F[0].Routine = 'P'), 'the one left as it is', IntToStr(Length(F)));
  Rules.Free;
  SetLength(H, 2);
  H[0] := 'function F(A: TLynVal): Integer;';
  H[1] := 'procedure P(R: TR);';
  LynCopyValueHeaders(H, 'type TR = record end;');
  Same(H[0] + H[1], 'function F(const lyn_v_A: TLynVal): Integer;procedure P(const lyn_v_R: TR);', 'headers alone');
  F := LynFindValueParams('unit u;'#10'interface'#10'procedure P(A: TLynVal);'#10'implementation'#10'procedure P(A: TLynVal);'#10'begin'#10'end;'#10'procedure TX.M(const B: TLynVal; C: TLynVal); begin end;'#10'end.');
  Check((Length(F) = 3) and (F[0].Name = 'A') and (F[0].Routine = 'P') and (F[2].Name = 'C'), 'those of a unit', IntToStr(Length(F)));
end;

procedure Run(const Name: AnsiString; P: TPart);
begin
  GPart := Name;
  try
    P();
  except
    on E: Exception do Check(False, 'stopped by ' + E.ClassName + ': ' + E.Message);
  end;
end;

begin
  if ParamCount < 1 then
  begin
    WriteLn('units <an empty folder for the test>');
    Halt(2);
  end;
  GTmp := ExcludeTrailingPathDelimiter(ExpandFileName(ParamStr(1)));
  LynEnsureDir(GTmp);
  LynLoadConfig(GTmp);
  GLynConfig.AppEnv := 'development';
  GLynConfig.AppDebug := True;
  GLynConfig.AppKey := KEY;
  Run('language', @Language);
  Run('layers', @Layers);
  Run('values', @Values);
  Run('markup', @Markup);
  Run('crypto', @Crypto);
  Run('database', @Database);
  Run('requests', @Requests);
  Run('accounts', @Accounts);
  Run('batteries', @Batteries);
  Run('app', @App);
  Run('unneeded work', @Unneeded);
  Run('tools', @Tools);
  Run('arguments', @Arguments);
  Run('upkeep', @Upkeep);
  Run('masks', @Masks);
  Run('transactions', @Within);
  Run('roles', @Roles);
  Run('components from GitHub', @RemoteUi);
  Run('values in themselves', @Loops);
  Run('records by value', @ByValue);
  WriteLn('units: ', GPassed, ' passed, ', GFailed, ' failed');
  if GFailed > 0 then ExitCode := 1;
end.
