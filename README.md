# Lyn Pascal (incubating)

Web pages with state, written in Object Pascal: markup in a Pascal function, handlers beside it, and functions of the server that the page calls like any other. Free Pascal makes one server program of it.

**[Lyn Pascal on lynjsx.com](https://lynjsx.com/pascal)** · [Guides](https://lynjsx.com/pascal/docs) · [Live demos](https://lynjsx.com/pascal/demo)

**Version 0.1.1, incubating: early, not security-reviewed, may change.** It is the Free Pascal port of [Lyn](https://lynjsx.com). What isn't there yet is in [docs/limits.md](docs/limits.md).

```pascal
// ui/pages/Index.lynpa
// @Page('/')
function Tickets(props: TLynVal): TLynNode;
var
  quantity, answer: TLynVal;
begin
  LynPageTitle('Tickets');
  quantity := state(2);
  answer := state('');
  Result := (
    <main>
      <button disabled={quantity = 0} onClick={procedure begin quantity := quantity - 1; end}>less</button>
      <b>{quantity}</b>
      <button onClick={procedure begin quantity := quantity + 1; end}>more</button>
      <p>Total: {quantity * 25}</p>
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

- The page is drawn on the server. The browser gets JavaScript only for the parts that change.
- `state()` makes a value that the page follows. Nothing else does.
- A function for the browser says who may call it, or it isn't compiled.
- Pages, layouts, shared state, sign-in and permissions, SQLite with migrations, jobs, uploads, mail; Lyn Studio while developing and Lyn Admin for those who run the app.
- No packages besides those of Free Pascal. The app needs SQLite, and libcurl if it talks to other servers.

## Start

You need Free Pascal 3.2.2 or 3.2.4, SQLite and libcurl. It is tested on macOS and on Linux.

```bash
sudo apt-get update && sudo apt-get install -y git make fpc libsqlite3-0 libcurl4   # Ubuntu 24.04, Debian 12
xcode-select --install; brew install fpc                                            # macOS
```

```bash
git clone https://github.com/lynjsx/lyn-pascal
make -C lyn-pascal                         # lyn-pascal/bin/lynpa, and the units that apps are compiled with
export PATH="$PWD/lyn-pascal/bin:$PATH"    # for this terminal; with the whole path also into ~/.profile or ~/.zprofile
lynpa new my-app
cd my-app
lynpa dev
```

Open http://127.0.0.1:8080 and sign up at `/register`. Lyn Studio, the developer's tools, is at `/_lyn/studio`. `lynpa new` makes an app with a sign-in; `--saas` adds projects that belong to an account, `--minimal` is one page, `--api` has routes only. In the app's folder:

```bash
lynpa make:crud Product name:string price:float   # a page for a table, with its migration
lynpa check
lynpa build                                       # the server, in dist/
```

Then read [Getting started](docs/getting-started.md), or all [guides](docs/README.md).

## Examples

`examples/` has one file (`examples/app.lynpa`), a small site, two boards, a rota for a café, a cooperative and a forum. In the folder of Lyn Pascal, `./bin/lynpa dev examples/kanban` starts one. They are there to read and to test with, not to run a business with.

## Working on Lyn Pascal

```bash
npm ci                # jsdom and terser, for the tests and the browser's files
make test
make check-demos
make runtime          # after a change in runtime/
```

| | |
|---|---|
| `src/Compiler` | from `.lynpa` and `.lpas` to Pascal and JavaScript |
| `src/Runtime` | values, markup, state, the functions that both sides have |
| `src/Http`, `src/Auth`, `src/Db` | server, sessions and permissions, SQLite |
| `src/Dev`, `src/Admin` | Lyn Studio and Lyn Admin |
| `src/Cli`, `src/Lsp` | `lynpa` and the language server |
| `runtime` | the browser's part; `runtime/dist` is made from it and belongs into git |

`runtime/pascal.js` is this port's own. The other files there are the same in all ports of Lyn: change them in lyn-php.

Report security problems privately: [SECURITY.md](SECURITY.md). Licence: MIT.
