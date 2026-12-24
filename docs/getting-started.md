# Getting started

Lyn Pascal turns `.lynpa` (or `.lpas`) files (Object Pascal with markup in it) into Free Pascal units, and those into one server program. The parts of a page that change in the browser also become JavaScript; the others are only markup.

It is version 0.2.0 and **incubating: early, not security-reviewed, may change**. What isn't there yet is in [Limits](limits.md).

## What you need

Free Pascal 3.2.2 or 3.2.4 (`fpc -iV`), and SQLite and libcurl as shared libraries, which macOS has already:

```bash
sudo apt-get update && sudo apt-get install -y git make fpc libsqlite3-0 libcurl4   # Ubuntu 24.04, Debian 12
xcode-select --install; brew install fpc                                            # macOS
```

The compiler has to be there where you build the app, not where you run it. Node.js 20 or later is only for the tests of Lyn Pascal itself (`make test`) and for `make runtime`. Your app doesn't need it.

## The first app

```bash
git clone https://github.com/lynjsx/lyn-pascal
make -C lyn-pascal                         # lyn-pascal/bin/lynpa, and the units that apps are compiled with
export PATH="$PWD/lyn-pascal/bin:$PATH"    # for this terminal; with the whole path also into ~/.profile or ~/.zprofile
lynpa new my-app
cd my-app
lynpa dev
```

Open http://127.0.0.1:8080. Sign up at `/register`, and you see your `/dashboard`. Lyn Studio, the developer's tools, is at `/_lyn/studio`. `lynpa new` prints the last steps too.

Other kinds of app: `--minimal` is one page, `--api` has JSON routes only, `--saas` adds projects that belong to each account.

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
  ui/pages/             the pages: Index.lynpa is /, Login.lynpa is /login; Register and Dashboard too
```

(`--minimal` has only the first page, without sign-in.) What each folder and setting is for: [Project structure](project-structure.md).

## The first page

Put this into the new app in place of its `ui/pages/Index.lynpa`:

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
lynpa dev --port=8080
```

`dev` compiles the app, serves it on this computer, and does it again when a file changes; the page in the browser follows and keeps its state. An error is shown in the terminal and on the page. [Lyn Studio](studio.md) is at `/_lyn/studio`.

```bash
lynpa check                          # everything that is wrong, with file and line
lynpa list                           # pages, routes, functions, and who may use them
lynpa compile ui/pages/Index.lynpa   # the Pascal and JavaScript that a file becomes
```

## A page for a table

```bash
lynpa make:crud Product name:string price:float
lynpa migrate
```

makes the table `products` and the page `/products`, where who is signed in sees its rows, adds and deletes them: [make:crud](cli.md#lynpa-makecrud).

## Put it on a server

```bash
lynpa build
```

`dist` is all that the server needs: the program `server`, `lyn.json`, `public/`, the migrations, and `assets/` with the browser's files. The program is for the kind of computer you built it on.

```bash
export APP_KEY="$(openssl rand -hex 32)"   # keep it: with another one everybody is signed out
./dist/server --port 8080
```

It is in production unless `APP_ENV` says otherwise, and then it doesn't start without a good `APP_KEY`. Put a web server with TLS in front of it, and tell the app about it: see [Security](security.md#behind-a-web-server).
