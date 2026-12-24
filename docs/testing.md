# Testing

## Your app

```bash
lynpa check my-app                    # everything compiles; ends with 1 if not
lynpa build my-app --out=dist
./dist/server --oneshot GET /         # one request without a server: STATUS:200, then the page
```

Beyond that, test an app from outside: start it on a free port with a database of its own (`DB_DSN=sqlite:test.sqlite lynpa serve my-app --port=8099`) and send requests. A function for the browser is called like this:

```bash
curl -s http://127.0.0.1:8099/_lyn/rpc \
  -H 'Content-Type: application/json' -H 'X-Lyn-Rpc: 1' \
  -d '{"fn":"order_tickets","args":[3]}'
# {"ok":true,"result":...}
```

What a page does in the browser can be tried with jsdom or a real browser. `tests/lib.mjs` in Lyn Pascal's own tests opens pages that way, clicks and types; it is not a package that you can install.

Functions in units of your own (`app/*.pas`) can be tested like any Pascal code. `TLynTestClient` in `src/Testing/lyn_test.pas` sends requests without a network, to pages and functions which the test registers itself; `tests/units.lpr` shows how. There is no way yet to load a whole app into such a test.

## Lyn Pascal itself

```bash
npm ci
make test          # everything below
make test-units    # the parts by themselves, with range checks and the heap trace: a leak fails
make test-same     # what the server and the browser make of the same expression
make test-language # what markup and handlers can say, and what is refused
make test-secrets # what a visitor may not see is nowhere in the page's data
make test-core     # the rules of components, state, functions and pages
make test-cli      # lynpa new, dev, build, migrations, jobs
make test-new_app  # what lynpa new makes, step by step as it is printed, and each command in it and outside an app
make test-project  # folders, lyn.json, .env, the two file extensions, lynpa's makers
make test-contract # what all ports of Lyn promise: live events, details of errors, redirects, work per request
make test-studio   # each action of Lyn Studio: its guard and its answer
make test-admin    # the same for Lyn Admin
make test-demos    # the examples, in development and in production
make test-security # requests that should be refused
make test-outbound # what the app sends to others: sign-in services, mail, addresses
make test-load     # many visitors at once
make test-tools    # each tab of Lyn Studio and Lyn Admin in a simulated browser (jsdom), and the language server
make test-docs     # these guides: every sample is compiled and run
make check-demos   # only compiles the examples
node tests/coverage.mjs                    # how many lines of src/ all of this runs (macOS, Apple silicon)
node tests/coverage.mjs --keep --missing=lyn_auth   # and which lines of a unit it doesn't
```
