# Getting started

Lyn Pascal turns `.lynpa` (or `.lpas`) files (Object Pascal with markup in it) into Free Pascal units, and those into one server program. The parts of a page that change in the browser also become JavaScript; the others are only markup.

It is version 0.1.0 and **incubating: early, not security-reviewed, may change**. What isn't there yet is in [Limits](limits.md).

## What you need

- Free Pascal 3.2.4 (`fpc -iV`); 3.2.2 should do, but hasn't been tried
- SQLite and libcurl as shared libraries. macOS has both; on Ubuntu: `apt install fpc libsqlite3-0 libcurl4`
- Node.js 20 or later only for the tests of Lyn Pascal itself (`make test`) and for `make runtime`. Your app doesn't need it.

The compiler has to be there where you build the app, not where you run it.

## Build lynpa

```bash
make          # bin/lynpa, and the units that apps are compiled with
```

## A new app

```bash
./bin/lynpa new my-app        # sign-in, dashboard, database
./bin/lynpa new my-app --minimal   # one page
./bin/lynpa new my-app --api       # JSON routes
./bin/lynpa new my-app --saas      # sign-in, teams and plans to start from
```

You get:

```text
my-app/
  lyn.json              the app's settings
  .env                  APP_KEY and other secrets; only you can read it, and git leaves it out
  .gitignore
  app/boot.pas          runs when the app starts: tables, permissions, jobs
  database/migrations/
  public/               files that are served as they are
  ui/components/
  ui/pages/             the pages: Index.lynpa is /, Login.lynpa is /login
```

(`--minimal` has only the first page, without sign-in.) What each folder and setting is for: [Project structure](project-structure.md).

## The first page

```pascal
// ui/pages/Index.lynpa
// @Page('/')
function Tickets(props: TLynVal): TLynNode;
var
  price: Integer;
  quantity, answer: TLynVal;
begin
  LynPageTitle('Tickets');
  price := 25;
  quantity := state(2);
  answer := state('');
  Result := (
    <main>
      <button disabled={quantity = 0} onClick={procedure begin quantity := quantity - 1; end}>less</button>
      <b>{quantity}</b>
      <button onClick={procedure begin quantity := quantity + 1; end}>more</button>
      <p>Total: {quantity * price}</p>
      <button onClick={procedure begin answer := order_tickets(quantity); end}>Order</button>
      <p>{answer}</p>
    </main>
  );
end;

// @Rpc
// @Public
function order_tickets(quantity: Integer): AnsiString;
begin
  if (quantity < 1) or (quantity > 20) then
    LynThrow(422, 'Order between 1 and 20 tickets.');
  Result := 'Ordered: ' + IntToStr(quantity);
end;
```

- `state(2)` makes `quantity` a value that the page follows. The function itself runs on the server, once per request.
- `order_tickets` runs on the server too. `@Rpc` lets the browser call it, and `@Public` says that anybody may: a function that doesn't say who may call it isn't compiled.

## While you work

```bash
./bin/lynpa dev my-app --port=8080
```

`dev` compiles the app, serves it on this computer, and does it again when a file changes; the page in the browser follows and keeps its state. An error is shown in the terminal and on the page. [Lyn Studio](studio.md) is at `/_lyn/studio`.

```bash
./bin/lynpa check my-app             # everything that is wrong, with file and line
./bin/lynpa list my-app              # pages, routes, functions, and who may use them
./bin/lynpa compile my-app/ui/pages/Index.lynpa   # the Pascal and JavaScript that a file becomes
```

## Put it on a server

```bash
./bin/lynpa build my-app --out=dist
```

`my-app/dist` is all that the server needs: the program `server`, `lyn.json`, `public/`, the migrations, and `assets/` with the browser's files. The program is for the kind of computer you built it on.

```bash
export APP_ENV=production
export APP_KEY="$(openssl rand -hex 32)"   # keep it: with another one everybody is signed out
./dist/server --port 8080
```

In production the app doesn't start without a good `APP_KEY`. Put a web server with TLS in front of it, and tell the app about it: see [Security](security.md#behind-a-web-server).
