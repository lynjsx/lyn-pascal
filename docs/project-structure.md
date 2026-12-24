# Project structure and lyn.json

Every Lyn port uses the same folders and the same keys in `lyn.json`, so an app looks the same whatever language runs it. In Lyn Pascal the code that runs at the start is `app/boot.pas`, and a file says the name of its unit itself (`// @Unit('shop_ui')`).

## The folders

`lynpa new my-app` makes:

```text
my-app/
  lyn.json              the settings, below
  .env                  APP_ENV, a random APP_KEY and the app's name; only you can read it, never in git
  .gitignore            .env, the cache, storage/, SQLite files, dist/, build/, logs
  ui/pages/             pages: ui/pages/Index.lynpa is /, Layout.lynpa goes around them
  ui/components/        components for the pages
  public/               files that are served as they are
  app/boot.pas          runs once when the app starts: tables, permissions, jobs
  database/migrations/  SQL files, done in the order of their names
```

Made when they are needed: `database/app.sqlite`, `storage/` for what `LynStoragePut` writes, `.lyn-cache/` for what is compiled and what [Studio](studio.md) keeps.

Other folders below `ui/` are yours, such as `ui/api/` for routes. Every `.lynpa` and `.lpas` file in a folder of `"sources"` belongs to the app. Units without markup go into `app/`, `app/Models/` or `src/`: any file can use them.

## File extensions

A source file ends in `.lynpa` or in `.lpas`; both are the same kind of file. Use the one you like, or both in one app: components, pages, layouts and `lynpa dev` work across them. To change, rename the files. Addresses stay the same: `ui/pages/About.lpas` is still `/about`.

`"extension"` in `lyn.json` says which one new files get (`lynpa ui:add`, `lynpa make:crud`, Studio's UI Kit). `lynpa new my-app --ext=lpas` starts an app with it. A component in both `Card.lynpa` and `Card.lpas`, or two layouts or 404 pages in one folder, are errors that name both files.

Only these exact endings count: `Card.LPAS` isn't source.

## lyn.json

```json
{
    "name": "My App",
    "sources": ["ui"],
    "pages": "ui/pages",
    "components": "ui/components",
    "extension": "lynpa",
    "public": "public",
    "cache": ".lyn-cache",
    "navigation": "spa",
    "bootstrap": "app/boot.pas",
    "database": "database/app.sqlite",
    "migrations": "database/migrations",
    "port": 8080
}
```

Every key may be left out, and the file too. Folders are relative to the one `lyn.json` is in.

| Key | What it says | Without it |
|---|---|---|
| `name` | The app's name: the title of pages without one, and of Lyn Admin (`<name> Admin`) | `APP_NAME`, else the folder's name |
| `sources` | The folders with source files: a list, or an object as in other ports (`{"ui": ""}`) | the whole app |
| `pages` | The folder where a file is a page by its name; `false`: only `@Page` makes pages | `ui/pages` |
| `components` | Where `lynpa ui:add` and Studio put components | `ui/components` |
| `extension` | What new source files end in: `lynpa` or `lpas`. Both are always read | `lynpa` |
| `public` | Files that are served as they are, except those that start with a dot | `public` |
| `cache` | What is compiled, and what Studio keeps. Give it a folder of its own; a build deletes only what an earlier one made there | `.lyn-cache` |
| `navigation` | `spa` or `mpa`, see [Pages](pages.md#going-from-page-to-page) | `spa` |
| `bootstrap` | A unit with `procedure BootstrapInit`, which runs when the app starts | `app/boot.pas`, if it is there |
| `database` | The SQLite file; `false`: none | `database/app.sqlite` |
| `migrations` | The folder of the migrations | `database/migrations` |
| `port` | Where `lynpa dev` and `lynpa serve` listen, unless `--port` says otherwise | `8080` |
| `storage` | What `LynStoragePut` writes | `storage` |

`admin` is for [Lyn Admin](admin.md), `services` for [other services](microservices.md).

A value of the wrong kind, such as `"public": 7`, is an error for `lynpa check`. The built server says so, takes the value from the last column and goes on; only a wrong `sources` or `bootstrap` stops it, because without its start the app would run without its permissions. Keys that Lyn doesn't know are left alone.

The spelling of a folder counts, also on a disk that doesn't care: elsewhere the app wouldn't find it.

## Apps from before

They go on working. Lyn uses an old name when the key isn't in `lyn.json`, and says what it is called now:

| Before | Now |
|---|---|
| `ui/Pages`, `ui/Components` | `ui/pages`, `ui/components` |
| `bootstrap.pas` | `app/boot.pas` |
| `data/app.sqlite` | `database/app.sqlite` |
| `data/storage` | `storage` |
