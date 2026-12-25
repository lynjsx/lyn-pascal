# Limits

Lyn Pascal is version 0.2.2 and **incubating: early, not security-reviewed, may change**. It is tested, but few have used it. This page says what isn't there, and what behaves in a way you might not expect.

## Not there yet

- **Other databases** than SQLite
- **A repository of components** for Lyn Pascal; five come with it, see [Ready-made components](ui-components.md)
- **Demos of components** from a repository: Studio shows their code, but doesn't run them
- **Storage in S3** and the like: only the signature for a request
- **A shared cache** (Redis, Memcached) and shared limits: with several processes, each counts for itself
- **Mail** with HTML or attachments, or by other ways than SMTP
- **Ready-made settings** for signing in with particular services
- **A gateway** between services
- **Languages**: no translations, no other formats of numbers and dates; `formatfloat` always writes `1,234.50`
- **Push**: `live()` asks the server again and again (see [live()](live.md))
- **Tests that load a whole app** into a Pascal program
- **Windows**

It is built and tested on macOS (Apple silicon) with Free Pascal 3.2.4 and on Linux (Ubuntu 24.04, x86-64) with Free Pascal 3.2.2.

## The server

| | |
|---|---|
| Address of a request | 8 KB |
| Headers | 32 KB, 100 of them |
| Body | 10 MB, in memory (`LYN_MAX_BODY_BYTES`); JSON 1 MB (`LYN_MAX_JSON_BYTES`) and 64 levels deep |
| Requests at the same time | 200, then 503 |
| Time | 15 s for the headers, 120 s for the body, 10 s without a byte |
| Calls of functions in one request | 100 |
| Sessions | 7 days without a visit, 30 at most |
| Events of `live()` | the last 500, for an hour |
| Cache | 10,000 entries |

- HTTP/1.1, one request per connection. Bodies with `Transfer-Encoding: chunked` are refused with a 501 or 400: let the web server in front of the app take them whole. No TLS, no HTTP/2, no compression: that is the web server's work too.
- All requests share one connection to the database. A transaction makes the others wait.
- Requests to other servers, mail over SMTP and signing in with another service need libcurl on the computer.
- `ssh -R`, `ngrok tcp` and a web server with only `proxy_pass` make a visitor look like one at this computer. While developing they would open Studio to him: see [Lyn Studio](studio.md#who-can-open-it).

## The language

- Names of pages, components and functions for the browser are there once per app. Components of another file need its unit in `uses`.
- A function, its `begin` and its `end;` start at the left edge; helpers inside a function are indented.
- `if ... then ... else ...` as a value is only there in markup and handlers. In the server's part: `IfThen(...)`, or `LynIfVal(...)` for a `TLynVal`.
- As in Pascal, `and`, `or` and `not` come before comparisons: `a and n > 0` would be `(a and n) > 0`. Markup and handlers refuse it: write `a and (n > 0)` and `not (a = 1)`.
- `cond and <p>...</p>` is refused: write `{if cond then <p>...</p> else null}`.
- `push(items, x)` gives a new list: write `items := push(items, x)`, or `items.Push(x)`, which changes the one there is. In handlers both draw the page again.
- `new` works for the browser's usual classes only (`FormData`, `Date`, `URL`, `Blob`, `FileReader`, ...).
- `stringreplace` without flags replaces every match in markup and handlers. In the server's part it is Free Pascal's: only the first.
- Entities in markup: the usual ones, and all as numbers.
- A list has numbers from 0, a map has names: `list['name'] := x` is an error, not a change from one to the other. Null becomes a list with `Push` and a map with `v['name'] := x`.
- `null` or a missing argument is `0`, `''` or `False` for a function that declares one of these types. Use `TLynVal` to tell them apart.
- Range and overflow checks are on. Code that counts on numbers going over the edge, such as a hash, needs `Int64` and `and $FFFFFFFF`.
- In your own units (`.pas`), give `TLynVal` and other records with texts or lists as `const`: on ARM64, Free Pascal can free one that is given by value while it is in use. `lynpa check` names the places. In `.lynpa` files Lyn takes care of it, except for a function whose address is taken (`Pick := @Row`).
- A value may be nested 500 deep where it is written as JSON, copied or shown; one that contains itself is an error there.
- In an address, `%2F` and backslashes are refused.

## Errors

- `lynpa check` tells the file and line of errors in markup, handlers, the lines with `@`, and of Free Pascal's. For an error in code that was made out of markup, the line is that of the name the message is about, or else the one where the markup starts.
- An exception while the app runs is in the terminal and on the page with the line of your file, while developing. In what `lynpa build` makes it is in the log with its class and text only.
- `lynpa dev` ends if the very first compile fails.

## What was measured

The tests run 95 of 100 lines with code in `src/` (`node tests/coverage.mjs`, on macOS with Apple silicon: Free Pascal has no tool of its own for this). `make test` also compares the server's and the browser's result of several hundred expressions, and finds memory that isn't freed. On a live site a page, a route or a function that uses neither the database nor the session asks the database nothing and looks for no file; that is tested too.
