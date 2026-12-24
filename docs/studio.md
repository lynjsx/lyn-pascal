# Lyn Studio

A page about your app while you develop it: `/_lyn/studio`, when `lynpa dev` or `lynpa serve` runs. It looks the same in every port of Lyn.

| | |
|---|---|
| Overview | what the app has, and its settings with the middle of secrets hidden |
| Routes & RPC | pages, routes and functions, and a place to call them |
| Components | which component draws which, with their props, and who reads or writes each shared value |
| Auth & Middleware | act as another account; which guards stand before each address |
| Database | tables, a place for SQL, [migrations](database.md), jobs, the cache |
| UI & Generator | add a [ready-made component](ui-components.md) or one of a GitHub repository, make a page for a table, save a component as a file for another app |
| Activity | live events, scheduled functions, mail |
| Profiler | the last hundred requests, with their questions to the database |
| Diagnostics | what `lynpa check` finds |

## Who can open it

Only a visitor at this computer, and never in production, where the address doesn't exist. "At this computer" means all of these:

- the connection comes from a loopback address (`127.0.0.1`, `::1`),
- the `Host` is `localhost`, `*.localhost` or a loopback address, or a name in `LYN_STUDIO_HOSTS` (`shop.test`),
- no header of a proxy says that the request came from somewhere else,
- it doesn't come from a page of another site.

Everything Lyn Pascal does only while developing asks this same question. Some tunnels can't be told apart from you: `ssh -R`, `ngrok tcp`, and a web server with nothing but `proxy_pass`. **Don't use a tunnel to an app in development.** If there is a web server in front of it, let it pass on the host and the visitor's address:

```nginx
proxy_set_header Host $host;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
```

(Apache: `ProxyPreserveHost On`; it adds the address by itself.)

What changes something also needs the header `X-Lyn-Studio: 1`, which only Studio's own page can send.

## Secrets

A setting whose name has `secret`, `pass`, `token`, `key`, `private`, `credential` or `auth` in it shows only its ends. **Unmask** shows it, and gives only what `.env` sets, not what the terminal has. A column that is called a password, a token or a secret shows `[hidden]`, in the tables and in answers to SQL, and the sessions aren't shown at all. Passwords, tokens and cookies are hidden in the profiler and in messages of errors too, also inside addresses. Of the cache you see the keys, not the values.

## The database

SQL only reads: one statement at a time, and SQLite itself refuses anything that would change something, or read another file. "Allow write queries" lifts that for one statement. The first 200 rows are shown.

## Activity

**Live Hub** shows the last events of `LynLivePublish`, and can send one. **Schedules** shows each scheduled function, when it runs next and how its last run went; one whose time can't be read is there with the reason. **Run now** runs it in a process of its own, so one that crashes doesn't take the server along; it is refused while the function is running. **Sent Mail** shows the last 50 mails, for 24 hours. They hold links and addresses of people, so they are kept in `.lyn-cache/studio`, which only you can read, and none are kept in production.

## A page for a table

The generator, or `lynpa make:crud`, writes a page with a table's rows, a form that adds one and **Delete** on each. If there is no such table, it also writes a migration that makes it. Columns that hold secrets (`password`, `remember_token`) or say who may do what (`role`, `is_admin`) are left out, unless you name them. Whole numbers that JavaScript can't hold exactly go to the page as text. The page is yours from then on; with the sign-in option it is for who is signed in, and the page of the accounts (`users`) is for the role `admin`.

## Components of others

**Online Explorer** lists the components of a GitHub repository, shows their code and copies one into `ui/components`, from the commit that you saw. It is code of somebody else that will run in your app: read it first. Lyn Pascal doesn't run their demos. There is no repository of components for Lyn Pascal yet, so name one of your own.

## Signing in as somebody

"Impersonate" makes you one of the accounts of the app; a bar on the page of Studio brings you back. This, and the demo buttons of an app (`LynAuthDemo`), work only as long as there is no `LYN_ADMIN_PASSWORD`: whoever sets a password wants it to be asked. A session that was made this way ends as soon as it couldn't be made any more.
