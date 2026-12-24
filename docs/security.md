# Security

Lyn Pascal is **incubating: early, not security-reviewed, may change**. It follows the rules that all ports of Lyn share, and each has a test here, but nobody from outside has looked at it. Don't put it where a mistake would be expensive.

Report a problem privately: see `SECURITY.md`.

## Before the app is on the internet

1. `APP_ENV=production`, and an `APP_KEY` from `openssl rand -hex 32`. The app doesn't start with a missing or weak key, or with `APP_DEBUG=true`.
2. TLS, from a web server in front of the app, and `TRUSTED_PROXIES` for its address.
3. `LYN_ADMIN_PASSWORD_HASH`, if somebody should use [Lyn Admin](admin.md) with a password.
4. `lynpa list`: who may use which page, route and function? A route without a guard is open to all.
5. A user of its own for the server. The database, `storage` and `.env` can be read by that user only.

### Behind a web server

The app listens on `127.0.0.1` and speaks plain HTTP. The web server has to tell it who asks for what:

```nginx
location / {
  proxy_pass http://127.0.0.1:8080;
  proxy_set_header Host $host;
  proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
  proxy_set_header X-Forwarded-Proto $scheme;
}
```

With `TRUSTED_PROXIES=127.0.0.1` the app believes these headers, and only from there: cookies become `Secure`, limits count for the visitor and not for the proxy. Without it everybody is `127.0.0.1` for the limits.

## What Lyn does, and what is yours

- **Text on a page** is escaped, and addresses in attributes are checked. Yours: `LynRaw`, `html={...}`, `LynPageHead` and `LynResHtml` take what you give them.
- **Every function for the browser** says who may call it. Yours: whether *this* order is one of *this* customer. Use `LynAuthorize`, or ask the database for `id` and `user_id` together.
- **Arguments** have the type that you declared. Yours: what is inside a `TLynVal`, and whether a number makes sense.
- **SQL values** are sent apart from the statement in all functions with `?`. Yours: never put a value into the text of a statement.
- **A page of another site** can't make a visitor's browser change something here. Yours: a `GET` must not change anything.
- **What a page gets** can be read by its visitor: state, props, and what markup and handlers use that changes in the browser. What a condition of the server rules out isn't sent: with `{if admin and (n > 0) then <b>{secret}</b> else null}` a guest gets no `secret`, whatever `n` is, and the same goes for `if` and `exit` in statements and handlers. Of the rows in `map(rows, r => ...)` only the fields that are read go to the page. Yours: the condition has to stand there as it is, not inside a function that also takes state (`{if may_see(admin, n) then ...}`), and all of a *state* is sent, so put the condition into its first value. Fields called `password_hash`, `remember_token` or `totp_secret` never go to a page.

## The rules, and their tests

The numbers are those of the list that all ports of Lyn share. "Tests" are in `tests/`; each of them names its rule.

| Rule | What is done here | Tests |
|---|---|---|
| H-01 Tools for developing | Studio, hot reload and quick sign-in only while developing and for a visitor at this computer, asked in one function (`LynIsDevVisitor`); quick sign-in not with an admin password | `visitor`, `security`, `demos` |
| H-02 Details of errors | in production neither text nor class, only in the log; while developing only for a visitor at this computer, with passwords masked | `contract`, `security`, `units` |
| H-03 Key for signing | no start without a good one | `security`, `units` |
| H-04 Version | not in headers or `/_lyn/health` | `security` |
| H-05 Headers | CSP with a new nonce for every answer, `nosniff`, no frames, HSTS over HTTPS | `security` |
| H-06 Sizes | request line 8 KB, headers 32 KB and 100, body 10 MB, JSON 1 MB and 64 deep, 100 calls in one request, time limits | `security`, `units`, `load` |
| H-07 Other sites | `Origin`, `Sec-Fetch-Site`, JSON and a header of its own for functions; no token | `security` |
| H-08 Lines in headers | taken out of names and values | `units`, `security` |
| H-09 Redirects | only within the site; letters outside ASCII go out as `%XX` | `contract`, `units`, `security` |
| H-10 Files | only below `public/`, none with a dot, no links that lead out | `security` |
| H-11 Sessions | random and signed, `HttpOnly`, `SameSite=Lax`, new after signing in, ended on the server; seven days idle, 30 at most | `units`, `security` |
| H-12, H-37 Address of the visitor | from a header only if the proxy is trusted | `visitor`, `security` |
| H-13 Guards | a function without one isn't compiled; a guard nobody would ask is an error; the same in a batch | `core`, `security` |
| H-14, H-47 Limits | per visitor, sign-in also per account; exact when all come at once | `units`, `security` |
| H-15 Passwords | PBKDF2-SHA-256 with 600,000 rounds; as slow without an account | `units`, `cli` |
| H-16 Secrets | from `/dev/urandom`, compared in constant time | `security` |
| H-17 Signed texts | for one purpose, with an end; JWT only HS256 | `units` |
| H-18, H-42 Other services | a token for one service, action and body, once. There is no gateway | `units`, `docs` |
| H-19 Live channels | only those that the server put on the page, for that account | `security` |
| H-20 Sign-in with others | state per browser and once, PKCE, verified addresses, nobody without an id | `outbound`, `units` |
| H-21 Fields | only those with a rule, or in a list | `units`, `docs` |
| H-22 SQL | values apart, names and operators checked | `units` |
| H-23, H-24 Checks of input | lists, types and ranges, no argument too many | `units`, `core`, `security` |
| H-25 Addresses in attributes | known schemes only, on the server and in the browser; `<script>` and `<base>` refused | `units`, `same`, `security` |
| H-26 Keys such as `__proto__` | only keys | `core` |
| H-27 JSON in a page | can't end its script; broken UTF-8 becomes a sign | `units`, `security` |
| H-28 Mail | one line per header, encrypted connection, no password in errors | `outbound`, `units` |
| H-29 Uploads | kind by content, random names; HTML and SVG only as downloads | `units`, `security`, `docs` |
| H-30 Stored files | only below their folder, only for their owner (0600, 0700); sessions and secrets not in Studio | `units`, `security`, `cli` |
| H-31 Requests to others | not to this computer or its network, checked at the connection; no redirects, limits | `outbound`, `units` |
| H-32 to H-35, H-52 The project | `SECURITY.md`, updates proposed, `.gitignore`, no packages at run time, workflow with fixed actions | `security`, `cli` |
| H-36 Long input | no pattern that takes ever longer | `units` |
| H-39 Spellings of an address | decoded once, before anything looks at it; pages of accounts in no cache | `security` |
| H-40 Log and jobs | no lines of a visitor's in the log; why a job failed isn't told | `units`, `security` |
| H-44 CSV | no formulas | `units` |
| H-45, H-46 Admin and Studio | permissions hold there too; passwords and tokens are never shown; SQL only reads | `security` |
| H-50 Temporary files | none outside the app's folder | `security` |
| H-53 End of sessions | a new password, a role taken away, an account deleted | `security`, `units` |

A number that isn't in the table is about something that Lyn Pascal doesn't have, such as a gateway between services. H-48 is about the browser's part, which is the same as in lyn-php and tested there.

Range and overflow checks of Free Pascal are on in every build: a number or an index that doesn't fit ends the request with an error instead of going on with a wrong value.
