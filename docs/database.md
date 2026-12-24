# Database

Lyn Pascal comes with SQLite, and only with it. The file is the `"database"` of `lyn.json`, or `DB_DSN=sqlite:/srv/app/app.sqlite` where the app runs. An empty text means no database.

```pascal
// app/boot.pas
unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses lyn_db, lyn_types;
procedure BootstrapInit;
begin
  if DbScalar('SELECT COUNT(*) FROM accounts').AsInt = 0 then
  begin
    DbTable('accounts').Insert(LynObj(['owner', 'Ada', 'cents', 5000]));
    DbTable('accounts').Insert(LynObj(['owner', 'Grace', 'cents', 100]));
  end;
end;
end.
```

## Migrations

`lynpa make:migration create_accounts my-app` makes a file in `database/migrations/`:

```sql
-- database/migrations/2026_12_23_100000_create_accounts.sql
-- up
CREATE TABLE accounts (
  id INTEGER PRIMARY KEY,
  owner TEXT NOT NULL,
  cents INTEGER NOT NULL DEFAULT 0 CHECK (cents >= 0)
);
CREATE TABLE entries (
  id INTEGER PRIMARY KEY,
  account_id INTEGER NOT NULL REFERENCES accounts(id),
  cents INTEGER NOT NULL
);

-- down
DROP TABLE entries;
DROP TABLE accounts;
```

`lynpa migrate`, `lynpa migrate:rollback --steps=1` and `lynpa migrate:status` do what they say, in the order of the names; each file is done in a transaction, or not at all. The server doesn't do it by itself: run `migrate` before you start a new version. (`boot.pas` runs before, too: the example above would fail without the table, which is why small apps often write `CREATE TABLE IF NOT EXISTS` there instead.)

## Questions with tables

```pascal
// ui/Accounts.lynpa
// @Unit('accounts_data')

function rich_accounts(least: Int64): TLynVal;
begin
  Result := DbTable('accounts')
    .Select('id, owner, cents')
    .Where('cents', '>=', least)
    .OrderBy('cents', 'DESC')
    .Limit(20)
    .Get;
end;

// Moves money; both sides or neither
procedure move_money(from_id, to_id, cents: Int64);
var
  db: TLynDb;
begin
  if cents <= 0 then LynThrow(422, 'How much?');
  db := LynDbInstance;
  db.BeginTx;
  try
    if DbExec('UPDATE accounts SET cents = cents - ? WHERE id = ? AND cents >= ?', [cents, from_id, cents]) = 0 then
      LynThrow(422, 'There is not enough on the account.');
    if DbExec('UPDATE accounts SET cents = cents + ? WHERE id = ?', [cents, to_id]) = 0 then
      LynThrow(404, 'There is no such account.');
    DbTable('entries').Insert(LynObj(['account_id', from_id, 'cents', -cents]));
    DbTable('entries').Insert(LynObj(['account_id', to_id, 'cents', cents]));
    db.CommitTx;
  except
    db.RollbackTx;
    raise;
  end;
end;
```

- **Which rows**: `Where(column, value)`, `Where(column, op, value)`, `OrWhere`, `WhereNull`, `WhereNotNull`, `WhereIn(column, list)`, `Join(table, left, right, 'LEFT')`, `GroupBy`, `OrderBy`, `Limit`, `Offset`
- **The answer**: `Get` (a list of maps), `First` (one, or null), `Value(column)`, `Count`, `Sum(column)`, `Exists`, `Paginate(page, per_page)` (`data`, `total`, `page`, `per_page`, `last_page`)
- **Changes**: `Insert(map)` gives back the new id, `Update(map)` and `Delete` how many rows. Without a `Where` they change every row. They take no `Limit`, `Offset`, `Join` or `GroupBy`: that is an error, because it would change more rows than it says.

Names of tables and columns, and operators, are checked, and values are always sent apart from the SQL. `Select` takes names, `COUNT(...)`-like functions and `AS`.

## Questions in SQL

```pascal
// ui/pages/Index.lynpa
uses accounts_data;

// @Page('/')
function Index(props: TLynVal): TLynNode;
var
  rows, total: TLynVal;
begin
  rows := state(rich_accounts(0));
  total := DbScalar('SELECT SUM(cents) FROM accounts WHERE cents > ?', [0]);
  Result := (
    <main>
      <p id="total">{formatmoney(total / 100)}</p>
      <ul>{map(rows, r => <li key={r['id']}>{r['owner']}: {formatmoney(r['cents'] / 100)}</li>)}</ul>
      <button onClick={procedure begin rows := send(1, 2, 1000); end}>Send ten</button>
    </main>
  );
end;

// @Rpc
// @Public
function send(from_id, to_id, cents: Int64): TLynVal;
begin
  move_money(from_id, to_id, cents);
  Result := rich_accounts(0);
end;
```

`DbQuery` gives the rows, `DbOne` the first, `DbScalar` its first value, `DbExec` how many rows changed, `DbInsert` the new id. Values go in place of `?`, never into the text: `DbQuery('... WHERE owner = ''' + name + '''')` lets a visitor write your SQL.

## More

- `LynDbInstance.AfterCommit(@Something)`: runs when the transaction is done, and not if it is rolled back. A good place for `LynLivePublish`.
- A transaction inside another one is a part of it that can be taken back by itself.
- `LynEagerLoad(LynDbInstance, users, 'posts', 'user_id', 'id', 'posts')` gives each of the users its posts with one question instead of one each.
- `LynFilterFillable(data, ['title', 'text'])` keeps only these keys. Use it, or `LynValidate`, before you store what a form sent: otherwise somebody sends `role` along.
- `lynpa make:model Post my-app` makes a unit with the usual questions for a table in `app/Models/`.

All requests share one connection to the database, so a transaction makes the others wait: keep it short, and never wait for another server in it. SQLite itself waits up to five seconds for another process.
