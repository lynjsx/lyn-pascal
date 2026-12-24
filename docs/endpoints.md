# Routes and functions for the browser

There are two ways for a browser or another program to reach your code on the server:

- a function with `// @Rpc` is called from a handler like any other function,
- a function with `// @Route` answers an address: JSON, a file, a webhook.

## Functions for the browser

```pascal
// ui/pages/Index.lynpa
// @Page('/')
function Index(props: TLynVal): TLynNode;
var
  answer: TLynVal;
begin
  answer := state(LynNull);
  Result := (
    <main>
      <button onClick={procedure begin answer := order_tickets(3, 'window'); end}>Order three</button>
      {if answer <> null then <p>{answer['count']} tickets, {answer['price']} in all</p> else null}
    </main>
  );
end;

// @Rpc
// @Public
// @RateLimit(30, 60)
function order_tickets(count: Integer; const seat: AnsiString): TLynVal;
begin
  if (count < 1) or (count > 20) then LynThrow(422, 'Order between 1 and 20 tickets.');
  Result := LynObj([LynStr('count'), LynInt(count), LynStr('price'), LynInt(count * 25), LynStr('seat'), LynStr(seat)]);
end;

// @Rpc
// @Auth('manager')
function close_sale: Boolean;
begin
  Result := True;
end;
```

Each has to say who may call it. Without one of these lines it isn't compiled:

| | |
|---|---|
| `// @Public` | anybody |
| `// @Auth` | whoever is signed in |
| `// @Auth('manager')` | this role, and `admin` |
| `// @Permission('sales.close', 'Close a sale', 'Sales')` | who has this permission |

`// @RateLimit(30, 60)` adds a limit: 30 calls in 60 seconds from one visitor, then 429. `// @Middleware('name')` adds a check of your own, see [Sign-in and permissions](auth-and-middleware.md#middleware).

A function without `@Rpc` can't be called from the browser, and what it is called isn't told.

### Arguments and answers

Parameters are `Integer`, `Int64`, `Double`, `Boolean`, `AnsiString` or `TLynVal`; the answer is one of these, a list of texts, or nothing (a `procedure`). The browser can send anything, so each argument is checked before your function runs: a text that is no number, half a number for an `Integer`, or an argument too many is a 422. A number may come as a text, as an input gives it. A missing one, or `null`, is `0`, `''` or `False`.

What is in a `TLynVal` is yours to check, best with `LynValidate`.

### Errors

`LynThrow(422, 'The text')` ends the function; the handler can catch it, and `E.Message` is the text. Any other exception is a 500: in production the visitor reads "Server error" and the log has the rest.

## Routes

```pascal
// ui/Api.lynpa
// @Route('GET', '/api/items/:id::int')
function ApiItem(const Req: TLynRequest): TLynResponse;
begin
  if Req.Params.GetInt('id') > 100 then
    Exit(LynResJson(LynObj([LynStr('error'), LynStr('Not found')]), 404));
  Result := LynResJson(LynObj([LynStr('id'), Req.Params['id'], LynStr('q'), Req.Query['q']]));
end;

// @Route('POST', '/api/items')
// @Permission('items.add', 'Add items', 'Shop')
function ApiAddItem(const Req: TLynRequest): TLynResponse;
var
  item: TLynVal;
begin
  item := LynValidate(Req.BodyJson, LynObj([LynStr('title'), LynStr('required|string|max:80')]));
  Result := LynResJson(item, 201);
end;

// @Route('GET', '/feed.xml')
function Feed(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResMake(200, 'application/rss+xml; charset=utf-8', '<rss version="2.0"></rss>');
  LynResSetHeader(Result, 'Cache-Control', 'public, max-age=300');
end;
```

The methods are `GET`, `POST`, `PUT`, `PATCH` and `DELETE`. A route without a guard is open to everybody: `lynpa list` shows them, and `lynpa check` doesn't complain, because feeds and webhooks are meant to be open.

What a request has:

| | |
|---|---|
| `Method`, `Path`, `QueryString` | |
| `Params`, `Query` | parts of the address, and what is after the `?` |
| `BodyJson` | the JSON that was sent; `BodyError` says why there is none |
| `Form`, `Files` | the fields and files of a form, see [Uploads](uploads-and-storage.md) |
| `BodyRaw` | the bytes, e.g. to check a webhook's signature |
| `Headers`, `Cookies` | or `LynHeaderGet(Req, 'user-agent')` |
| `RemoteIp`, `IsHttps` | of the visitor, see [Security](security.md#behind-a-web-server) |

What a route gives back:

| | |
|---|---|
| `LynResJson(value, status)` | |
| `LynResText`, `LynResHtml` | the text as it is: escape what comes from a visitor with `LynEscapeHtml` |
| `LynResMake(status, type, body)` | anything else |
| `LynResRedirect('/thanks')` | only within the site, unless the third argument says otherwise |
| `LynResFile(folder, name)` | a file of that folder, and of no other; HTML and SVG as downloads |

`LynResSetHeader` adds a header, `LynSetCookie(name, value, seconds)` a cookie.

## Who may send what

A request that changes something (`POST`, `PUT`, `PATCH`, `DELETE`, and every call of a function) is only taken from the site's own pages: `Origin` and `Sec-Fetch-Site` say where it comes from, and calls of functions need a header that a form of another site can't send. There is no token to add to your forms. A program that isn't a browser sends neither header and is let through to the guard. Other sites that may call yours are listed in `LYN_CORS_ORIGINS`.
