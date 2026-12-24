# Several services

Lyn Pascal has the tokens with which one service can trust another. It doesn't call the other service for you: you send the request and check it.

```pascal
// ui/Api.lynpa
// The service that asks
function ask_for_charge(member: Int64; cents: Int64; const secret: AnsiString): AnsiString;
var
  body: AnsiString;
begin
  body := LynObj(['member', member, 'cents', cents]).ToJson;
  Result := LynServiceSignToken('billing', 'charge', body, secret);
  // Then: LynFetch('POST', address, LynObj(['Authorization', 'Bearer ' + Result, 'Content-Type', 'application/json']), body, 5000, 1048576, True)
end;

// The service that is asked
// @Route('POST', '/internal/charge')
function Charge(const Req: TLynRequest): TLynResponse;
var
  token, secret: AnsiString;
  claims: TLynVal;
begin
  secret := LynEnv('BILLING_SECRET');
  token := StringReplace(LynHeaderGet(Req, 'authorization'), 'Bearer ', '', []);
  if (Length(secret) < 32) or not LynServiceVerify(token, secret, 'billing', 'charge', Req.BodyRaw, claims) then
    LynThrow(401, 'Not for you.');
  Result := LynResJson(LynObj(['charged', Req.BodyJson['cents']]));
end;

// @Route('GET', '/try')
function TryIt(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResText(ask_for_charge(7, 500, StringOfChar('k', 16) + 'example-only-1234'));
end;
```

A token says for which service and action it is, what the body was, and how many services the call has gone through (at most eight). It counts for a minute and once, also when what it is tried with doesn't fit; which ones were used is remembered in the memory of the process, so with several processes behind one address it can be used once in each.

`LynFetch` refuses addresses of this computer and of the network around it, because they often come from a visitor. For one of your own, in your settings, its last argument allows them.

The addresses of the others can stand in `lyn.json`, `"services": {"billing": "https://billing.example.com"}`, or be given in `BootstrapInit` with `LynServiceRegister('billing', address, secret)`. `LynServiceRegistry['billing']['url']` reads one, and Lyn Studio lists them. A secret belongs in `.env`, not in `lyn.json`.

`// @Service('billing')` on a function only says in Lyn Studio where it belongs. There is no gateway, no discovery of services and no retry.
