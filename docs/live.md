# Values from the server: live() and call()

## live(): what others changed

`live('channel', first)` is state that the server can change, on every page that shows it:

```pascal
// ui/pages/Orders.lynpa
function latest_orders: TLynVal;
begin
  Result := DbTable('orders').OrderBy('id', 'DESC').Limit(20).Get;
end;

// @Page('/orders')
function OrdersPage(props: TLynVal): TLynNode;
var
  orders: TLynVal;
begin
  orders := live('orders', latest_orders);
  Result := (
    <main>
      <h1>{count(orders)} orders</h1>
      <ul>{map(orders, o => <li key={o['id']}>{o['customer']}</li>)}</ul>
      <button onClick={procedure begin add_order('Ada'); end}>Order</button>
    </main>
  );
end;

// @Rpc
// @Public
// @RateLimit(20, 60)
procedure add_order(const customer: AnsiString);
begin
  DbTable('orders').Insert(LynObj([LynStr('customer'), LynStr(customer)]));
  LynLivePublish('orders', latest_orders);
end;
```

```pascal
// app/boot.pas
unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses lyn_db;
procedure BootstrapInit;
begin
  DbExec('CREATE TABLE IF NOT EXISTS orders (id INTEGER PRIMARY KEY, customer TEXT NOT NULL)');
end;
end.
```

The page asks for news with one request for all its channels: every second and a half at first, up to every ten seconds when nothing happens, at once after the page itself called a function, and not at all while its tab is hidden. It is not a push: the server keeps no connection open.

- What `LynLivePublish` sends is the new value, seen by every page that shows the channel. Don't publish what not all of them may see.
- A page can only ask for channels that the server put on it. Which ones is signed and tied to the visitor's account, so a channel with a private name, such as `'inbox:' + LynAuthId.AsStr`, stays private.
- The signed name is good until the end of the next day (UTC). A page that stays open longer hears no more until it is loaded again.
- The last 500 events are kept for an hour. Their numbers follow the clock, so a page that is open goes on hearing them after the app was started again or got a new database. With a database file they are in it, so a job in another process can publish too.

Long jobs publish their progress by themselves: see [Jobs](queue-and-schedule.md#show-how-far-it-is).

## call(): an address that is loaded by the page

```pascal
// ui/pages/Weather.lynpa
// @Page('/weather')
function WeatherPage(props: TLynVal): TLynNode;
var
  city, res: TLynVal;
begin
  city := state('Oslo');
  res := call('/api/weather?city=' + urlencode(city));
  Result := (
    <main>
      <input value={city} onInput={procedure(e) begin city := e.target.value; end} />
      <button onClick={procedure begin refetch(res); end}>Ask</button>
      {if res['loading'] then <p>One moment</p> else null}
      {if res['error'] <> null then <p class="error">{res['error']}</p> else null}
      {if res['data'] <> null then <p class="answer">{res['data']['city']}: {res['data']['degrees']} degrees</p> else null}
    </main>
  );
end;

// @Route('GET', '/api/weather')
function ApiWeather(const Req: TLynRequest): TLynResponse;
var
  city: AnsiString;
begin
  city := Req.Query.GetStr('city');
  if city = '' then LynThrow(422, 'Which city?');
  Result := LynResJson(LynObj([LynStr('city'), LynStr(city), LynStr('degrees'), LynInt(Length(city))]));
end;
```

The request is made when the page is ready, and again with `refetch(res)`. If one is on its way already, it is dropped: the last one counts.

`res` has `'data'`, `'loading'`, `'error'` (a text or null), `'status'` (`idle`, `loading`, `success`, `error`), `'code'` (the HTTP status), `'errorData'` and `'progress'` (0 to 100 for an upload).

Options: `call(url, LynObj([LynStr('method'), LynStr('POST'), LynStr('body'), form, LynStr('lazy'), LynBool(True)]))`. There are `method`, `body`, `headers`, `credentials`, `initial` (the first `'data'`) and `lazy` (only with `refetch`).

In most cases a function with `@Rpc` is simpler. `call()` is for addresses that exist anyway, and for showing how far an upload is.
