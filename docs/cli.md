# The command line and the settings

## lynpa

The folder of the app is the last argument; without it, it is the one you are in.

| | |
|---|---|
| `new <dir>` | A new app; `--minimal`, `--api` or `--saas` for another start, `--ext=lpas` for the [other extension](project-structure.md#file-extensions) |
| `dev [dir]` | Serves the app and starts it again when a file changes. `--port=8080` (else the one in `lyn.json`), `--host=127.0.0.1` |
| `serve [dir]` | Serves the app |
| `check [dir]` | Compiles everything and says what is wrong; ends with 1 if something is. `--no-fpc` leaves out Free Pascal: faster, but it finds only errors in the markup, handlers and the lines with `@` |
| `build [dir]` | Makes a folder with the app's server and what it needs. `--out=dist` |
| `list [dir]`, `routes [dir]` | Pages, routes, functions and components. `--json` |
| `compile <file.lynpa>` | Prints the Pascal and JavaScript that a file becomes |
| `make:migration <name> [dir]` | A new file in `database/migrations/` |
| `make:model <Name> [dir]` | A unit with the usual questions for a table, in `app/Models/` |
| `make:crud <Name> [dir]` | A page that shows a table, adds rows and deletes them, with a migration if the table isn't there: `--fields='name:string, price:float'`. `--auth` asks for a sign-in, `--virtual` draws only the rows in sight, `--force` replaces the page |
| `ui:list [dir]` | The [ready-made components](ui-components.md) |
| `ui:add <Name> [dir]` | Copies one into the app; `--force` replaces it |
| `ui:install <file> [dir]` | Puts in a component that somebody exported from Studio (`.lyn-ui.json`): read it first, it is code |
| `migrate [dir]` | Does the migrations that aren't done yet |
| `migrate:rollback [dir]` | Takes the last one back; `--steps=3` the last three |
| `migrate:status [dir]` | Lists them |
| `queue:work [dir]` | Does jobs; `--once` ends when there are none left |
| `schedule:run [dir]` | Runs what is due this minute |
| `schedule:work [dir]` | Does that every minute, until it is stopped |
| `lsp` | The [language server](editors.md) |
| `version`, `help` | |

## The built server

`lynpa build` makes `server`, `lyn.json`, `public/`, `database/migrations/` and `assets/`. The program knows `--host`, `--port`, `migrate`, `migrate:rollback 3`, `migrate:status`, `queue:work`, `schedule:run`, `schedule:work` and `--oneshot GET /`. It listens on `127.0.0.1` unless you say otherwise, and ends on SIGTERM after the requests it has begun.

`.env` isn't copied: set the variables where the server runs, or put a `.env` that only its user can read next to it.

## lyn.json

The folders, the database, the port and the rest: [Project structure](project-structure.md#lynjson).

## Environment

Also from `.env` in the app's folder; what is set outside goes first. `LynEnv('NAME', 'otherwise')` reads one.

| | |
|---|---|
| `APP_ENV` (or `LYN_ENV`) | Where the app runs. `development` (without the variable), `dev`, `local`, `test` and `testing` are for developing; `production` and `prod` turn off everything that is only for that. Any other name counts as production, and the app says so |
| `APP_KEY` (or `LYN_SECRET`) | signs sessions and links. At least 32 characters that nobody can guess: `openssl rand -hex 32`. Production doesn't start without it |
| `APP_DEBUG` | `false`: no details of errors while developing either. In production the app refuses to start with `true` |
| `DB_DSN` | `sqlite:` and a file, instead of `database` in `lyn.json` |
| `LYN_ADMIN_PASSWORD`, `LYN_ADMIN_PASSWORD_HASH`, `LYN_ADMIN_USER`, `LYN_ADMIN_EMAIL` | the account of [Lyn Admin](admin.md) |
| `LYN_ADMIN_HOSTS`, `LYN_STUDIO_HOSTS` | names, with commas, by which this computer may be called while developing, such as `shop.test`: [Lyn Admin](admin.md) and [Lyn Studio](studio.md#who-can-open-it) then answer to them as to `localhost` |
| `DEMO_PASSWORD` | the password of an example's accounts in production |
| `DEMO_LOGIN` | `on`: an example is a public demo, whose sign-in page shows its accounts and their password in production too |
| `LYN_SMTP_URL`, `LYN_SMTP_USER`, `LYN_SMTP_PASSWORD` | [Mail](mail.md) |
| `TRUSTED_PROXIES` | addresses of the web servers in front of the app, with commas: `127.0.0.1,10.0.0.0/8` |
| `LYN_CORS_ORIGINS` | other sites that may call this one, with commas: `https://app.example.com` |
| `LYN_SESSION_COOKIE` | the name of the session's cookie |
| `LYN_MAX_BODY_BYTES`, `LYN_MAX_JSON_BYTES` | how much a request may have: 10 MB, of JSON 1 MB |
| `LYN_SERVICE` | the name of this app for [other services](microservices.md) |
| `LYN_PASCAL_ROOT` | where Lyn Pascal is, if `lynpa` was moved away from it |
| `LYN_RUNTIME_DIST` | another folder for the browser's files |
| `LYN_FPC_OPTIONS` | more options for Free Pascal, e.g. `-gh` for the heap trace |
| `LYN_DEV` | set by `lynpa dev` |
