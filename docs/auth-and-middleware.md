# Sign-in and permissions

`lynpa new` makes an app with accounts, a sign-in page and a dashboard. This is how it works.

## Signing in

```pascal
// ui/pages/Login.lynpa
// @Page('/login')
function Login(props: TLynVal): TLynNode;
var
  email, password, problem: TLynVal;
begin
  email := state('');
  password := state('');
  problem := state('');
  Result := (
    <form onSubmit={procedure(e) begin
      e.preventDefault();
      try
        navigate(sign_in(email, password), { reload: true });
      except
        on E: Exception do problem := E.Message;
      end;
    end}>
      <input type="email" value={email} onInput={procedure(e) begin email := e.target.value; end} />
      <input type="password" value={password} onInput={procedure(e) begin password := e.target.value; end} />
      <button>Sign in</button>
      <p class="problem">{problem}</p>
    </form>
  );
end;

// @Rpc
// @Public
// @RateLimit(10, 60)
function sign_in(const email, password: AnsiString): AnsiString;
var
  user: TLynVal;
begin
  user := DbTable('users').Where('email', LowerCase(Trim(email))).First;
  // Without an account it takes as long, so that the time doesn't tell who has one
  if not LynVerifyPassword(password, user.GetStr('password')) or user.IsNull then
    LynThrow(401, 'Wrong address or password.');
  LynAuthLogin(LynObj(['id', user['id'], 'name', user['name'], 'role', user['role']]));
  Result := '/account';
end;

// @Rpc
// @Auth
function change_password(const old_one, new_one: AnsiString): Boolean;
var
  user: TLynVal;
begin
  user := DbTable('users').Where('id', LynAuthId).First;
  if not LynVerifyPassword(old_one, user.GetStr('password')) then LynThrow(422, 'That is not your password.');
  if Length(new_one) < 8 then LynThrow(422, 'At least eight characters.');
  DbTable('users').Where('id', LynAuthId).Update(LynObj(['password', LynHashPassword(new_one)]));
  // Whoever is signed in elsewhere has to sign in again
  LynInvalidateUserSessions(LynAuthId.AsStr, True);
  Result := True;
end;
```

- `LynHashPassword` is PBKDF2 with SHA-256 and 600,000 rounds. `LynPasswordNeedsRehash` says when an old hash has fewer.
- `LynAuthLogin` starts a new session, `LynAuthLogout` ends it. `LynAuthUser` is what `LynAuthLogin` got, or null; `LynAuthId` its `id`; `LynAuthCheck` whether there is one.
- The cookie holds only a signed number. What belongs to it is in the table `_lyn_sessions`; it ends after a week without a visit and after 30 days at the latest. A visitor who isn't signed in gets no cookie.
- `LynSessionSet`, `LynSessionGet` and `LynSessionDelete` keep other things for the visit.
- If roles can change while somebody is signed in, tell Lyn how to look an account up, with `LynAuthProvider(@FindUser)`: it is then asked once per request, and who is gone is signed out. Without it, use `LynInvalidateUserSessions` when you change a role.

## Who may do what

```pascal
// app/boot.pas
unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses SysUtils, lyn_db, lyn_types, lyn_auth, lyn_http, lyn_runtime, lyn_crypto;

function FindUser(const Id: TLynVal): TLynVal;
begin
  Result := DbTable('users').Select('id, name, role').Where('id', Id).First;
end;

function OwnsPost(const User, Post: TLynVal): Boolean;
begin
  Result := User['id'] = Post['author_id'];
end;

function OfficeHours(const Req: TLynRequest; var Res: TLynResponse): Boolean;
begin
  Result := LynHeaderGet(Req, 'x-closed') = '';
  if not Result then Res := LynResText('We are closed.', 503);
end;

procedure BootstrapInit;
begin
  DbExec('CREATE TABLE IF NOT EXISTS users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, email TEXT NOT NULL UNIQUE, password TEXT NOT NULL, role TEXT NOT NULL)');
  if not DbTable('users').Exists then
  begin
    DbTable('users').Insert(LynObj(['name', 'Ada', 'email', 'ada@example.com', 'password', LynHashPassword(LynDemoPassword('ada password')), 'role', 'editor']));
    DbTable('users').Insert(LynObj(['name', 'Bo', 'email', 'bo@example.com', 'password', LynHashPassword(LynDemoPassword('bo password')), 'role', 'member']));
  end;
  LynAuthProvider(@FindUser);
  LynPermGrantRole('editor', 'posts.delete');
  LynGateDefine('post.edit', @OwnsPost);
  LynMiddleware('office', @OfficeHours);
end;
end.
```

```pascal
// ui/pages/Account.lynpa
// @Page('/account')
// @Auth
// @Middleware('office')
function Account(props: TLynVal): TLynNode;
begin
  Result := (
    <main>
      <h1>{LynAuthUser['name']}</h1>
      <button permission="posts.delete" onClick={procedure begin delete_post(1); end}>Delete</button>
    </main>
  );
end;

// @Rpc
// @Permission('posts.delete', 'Delete posts', 'Posts')
function delete_post(id: Int64): Boolean;
begin
  Result := True;
end;

// @Rpc
// @Auth
function edit_post(id: Int64; const title: AnsiString): Boolean;
begin
  // (from the database in a real app)
  LynAuthorize('post.edit', LynObj(['id', id, 'author_id', 1]));
  Result := True;
end;
```

- **Roles**: `@Auth('editor')` lets `editor` and `admin` through.
- **Permissions** are finer. They are known from `@Permission(key, label, group)` and `permission="..."`, or from `LynPermRegister`. Give them to a role in code (`LynPermGrantRole`) or in [Lyn Admin](admin.md). `admin` has all; somebody without a sign-in has none.
- **On an element**, `permission="posts.delete"` leaves it out of the page for everybody else. That is for the eye: the function behind it needs its own guard, as above. `is_allowed('posts.delete')` asks in code.
- **For one thing**, such as "only the author": `LynGateDefine`, and `LynAuthorize`, which ends the call with a 403. A name that nobody defined is always a no.

## Limits

`@RateLimit(10, 60)` on a function, page or route: ten calls in 60 seconds from one visitor (by address; of IPv6 the network), then a 429 with `Retry-After`. In code, `LynRateLimitAllow('reset:' + email, 3, 3600, wait)`. The counts are in the memory of the process: two processes count separately, and a restart starts anew.

## Middleware

A function that is asked before a page, route or function, as `OfficeHours` above. `False` means that `Res` is the answer. A `@Middleware` name that nobody added stops the app when it starts.

## Checking what was sent

```pascal
// ui/Api.lynpa
// @Route('POST', '/api/people')
function ApiPeople(const Req: TLynRequest): TLynResponse;
var
  clean: TLynVal;
begin
  clean := LynValidate(Req.BodyJson, LynObj([
    'email', 'required|email|max:120',
    'age', 'required|int|min:18',
    'plan', 'in:free,pro',
    'site', 'url'
  ]));
  Result := LynResJson(clean, 201);
end;
```

The answer has only the fields with a rule, whole numbers as numbers. Otherwise it is a 422 with what is wrong with each. Rules: `required`, `nullable`, `string`, `int`, `numeric`, `bool`, `array` (a list), `email`, `url`, `date` (`2026-12-24`), `min:n` and `max:n` (of a number its value, of a text its length, of a list how many), `in:a,b`, and `regex:...` as the last one. A rule that doesn't exist is an error of the app, not a check that is left out.

## Signing in with another service

`LynOAuthStart(name, authorize_address, client_id, back_to, scope)` gives the address to send the visitor to; the page that `back_to` names calls `LynOAuthFinish(name, token_address, client_id, client_secret, back_to)` and gets the service's answer with its `access_token`. State and PKCE are taken care of. `LynOAuthId(user_info)` is that service's id of the person (`sub`, or `id`), the one to keep with the account; without one the sign-in is refused. Before you match an address with an account, ask `LynOAuthEmail(user_info)`: it is empty unless the service says that the address is verified. There are no ready-made settings for particular services.

## Signed texts

- `LynSignValue(text, GLynConfig.AppKey, 'invite', 86400)` makes a text that a visitor can see but not change, for one purpose and a day; `LynVerifySignedValue` reads it.
- `LynJwtSign(claims, secret, seconds, audience)` and `LynJwtVerify` are the same as JWT, with HS256 only. `LynJwtRevoke(jti)` withdraws one.
