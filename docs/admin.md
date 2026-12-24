# Lyn Admin

`/_lyn/admin` is a site for those who run the app, while developing and in production. It lists functions and routes, draws what they answer, and makes a form for what they take. It looks the same in every port of Lyn.

```pascal
// ui/Admin.lynpa
// @Rpc
// @Auth('admin')
// @Admin(group='Shop', type='table', title='Latest orders', order=1)
function latest_orders: TLynVal;
begin
  Result := DbQuery('SELECT 1 AS id, ''Ada'' AS customer');
end;

// @Rpc
// @Permission('orders.cancel', 'Cancel orders', 'Shop')
// @Admin(group='Shop', type='action', title='Cancel an order', confirm='Cancel this order?', danger=true)
function cancel_order(id: Int64; const reason: AnsiString): TLynVal;
begin
  if id < 1 then LynThrow(422, 'Which order?');
  Result := LynObj(['cancelled', id]);
end;

// @Admin(group='Shop', type='stats', title='Today', description='Since midnight', order=2)
function orders_today: TLynVal;
begin
  Result := LynObj(['orders', 12, 'returns', 1]);
end;

// @Admin(group='Shop', type='form', title='Add a tea', submitLabel='Add')
// @Field('kind', label='Kind', options='black=Black, green=Green')
// @Field('price', min=0, step=0.1)
function add_tea(const name, kind: AnsiString; price: Double): AnsiString;
begin
  if name = '' then LynThrow(422, 'A tea needs a name');
  Result := 'Added ' + name;
end;
```

A function with `@Rpc` can be called by pages as well, and needs a guard for that. One with only `@Admin` has no address outside the console: nobody but the console calls it. The console's own **Documentation**, at the left, has more examples, and says for each item of your app why it is there.

| `type` | shows |
|---|---|
| `table` | a list of rows, to search, sort and save as CSV |
| `stats` | `{"orders": 12}`: a figure for each field |
| `detail` | one row, or an object: a line for each field |
| `chart` | `[{"label": "Mon", "value": 5}]` |
| `log` | rows as lines |
| `form` | a field for each parameter, and a button |
| `action` | a button |
| `import` | a CSV file, given to the function as a list of rows |
| `custom` | the answer as it is, as JSON |

Without `type` the name decides: `list_...` is a table, `import_...` an import, `delete_...` an action. Any type can have parameters: a table with `const role: AnsiString` has a field above it.

## What @Admin takes

| | |
|---|---|
| `title`, `description`, `icon` | the heading, a line under it, a picture |
| `group`, `order`, `groupOrder` | the tab, the place in it, the place of the tab |
| `type` | see above |
| `columns='id, name'` | which columns of a table come first; those of an import's example file |
| `confirm`, `danger`, `submitLabel` | ask first, a red button, its text |
| `autoLoad=false` | don't load it before somebody asks |
| `ability='shop.prices'` | who may see and run it: a permission, or a role |
| `hidden=true` | leave it out |

`@Field('name', ...)` on a line of its own says more about a parameter: `label`, `input` (`text`, `number`, `date`, `textarea`, `select`, ...), `options`, `placeholder`, `help`, `default`, `required`, `min`, `max`, `step`.

## Routes

A route has no Pascal parameters, so `params` names what it reads. `:sku` in the address is a field by itself:

```pascal
// ui/api/Notes.lynpa
// @Route('GET', '/api/admin/teas/:sku/notes')
// @Auth('admin')
// @Admin(title='Notes of a tea', type='log', group='Shop', params='limit:int')
function tea_notes(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResJson(LynArr([LynObj(['tea', Req.Params.GetStr('sku'), 'limit', Req.Query.GetInt('limit', 20)])]));
end;
```

Some are there without `@Admin`: routes below `/api/admin` or `/admin`, functions for the browser whose name begins with `admin_`, and those with `@Auth('admin')`. In `lyn.json`, `"admin": {"title": "Tea office", "autoDiscover": false, "includeAll": false}` gives the console a name, leaves these out, or takes in everything.

## Tabs, and functions without a note

In `BootstrapInit`: `LynAdminGroup('Shop', 'database', 1, 'Teas and prices')` says how a tab looks (name, icon, place, text). `LynAdminRegister('forget', LynObj(['title', 'Forget a cached value', 'type', 'action', 'params', 'name, dry_run:bool']), @Forget)` puts a function of your own in the console; it gets its values as an object.

## Who can sign in

- An account of the app's table `users`, `members` or `staff` with the role `admin`, `super`, `superadmin`, `super_admin` or `owner`, by its address or user name, with a password that `LynHashPassword` made.
- Whoever is signed in to the app with such a role, or with the permission `admin.access`. With the permission alone they see and call only what their permissions allow.
- With `LYN_ADMIN_PASSWORD_HASH` (what `LynHashPassword` gives) or `LYN_ADMIN_PASSWORD`, one name: `LYN_ADMIN_EMAIL` or `LYN_ADMIN_USER`, otherwise `admin`. While it is set, no other account signs in at the console.

**While developing, an app that has neither accounts nor such a password is open to a browser on this computer.** An app with accounts asks, also there; as long as no password is set, one click on an administrator's account signs in. That is only for `localhost` and this computer: see [Lyn Studio](studio.md#who-can-open-it).

In production an app without accounts and without a password has no console. `LYN_ADMIN_HOSTS=office.example.com` makes it answer to that name only.

When the accounts can't be read, because the database doesn't answer, the console stays closed for everybody and says so (403, its API 503). Only `LYN_ADMIN_PASSWORD_HASH` still lets you in.

The guards of each function count here too: `@Auth`, `@Permission`, `@RateLimit` and `ability`. What somebody may not run they don't see. A function without any of them is for administrators only.

Ten attempts in a minute from one address, or twenty in five minutes for one account, are too many. A new password or another role ends the session at once.

## Roles and permissions

The tab **Access Control** shows and changes roles, permissions, groups of accounts and exceptions for single accounts, and says why an account may do something. It is for administrators and for accounts with the permission `admin.rbac`; these can't give away what they don't have. The permissions are those that the code names, and more that you add. Changes count at once, are kept in the tables that begin with `_lyn_`, and come on top of what the code grants.

If you write a CSV file yourself, put every cell through `LynSafeCsvCell`: a spreadsheet takes a text that starts with `=` for a formula.
