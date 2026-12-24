# Pages

A page is a function with `// @Page('/address')` that gives back markup:

```pascal
// ui/pages/Shop.lynpa
// @Page('/shop/:id::int')
function ShopItem(props: TLynVal): TLynNode;
var
  id: Int64;
begin
  id := props.GetInt('id');
  if id > 100 then LynPageNotFound('There is no such item.');
  LynPageTitle('Item ' + IntToStr(id));
  LynPageMeta('description', 'Item ' + IntToStr(id) + ' of the shop');
  Result := (<main><h1>Item {id}</h1><p>Sorted by {props.GetStr('sort', 'name')}</p></main>);
end;
```

`props` holds the parts of the address and what comes after the `?`; a part of the address goes before a query value of the same name.

| Pattern | Matches |
|---|---|
| `/about` | this address |
| `/users/:name`, `/users/[name]`, `/users/{name}` | `/users/ada`; `props['name']` is `'ada'` |
| `/jobs/:id::int`, `/jobs/[id:int]` | only a whole number; `props['id']` is a number |

If several match, the one with fixed text wins: `/users/new` before `/users/[name]`. An address with `%2F` or a backslash is refused.

## Pages by their file

A file in `ui/pages` ("pages" in `lyn.json`) whose component has no `@Page` is a page by its name:

```pascal
// ui/pages/blog/[slug].lynpa
function BlogPost(props: TLynVal): TLynNode;
begin
  LynPageTitle('Post');
  Result := (<article><h1>{props['slug']}</h1><a href="/">Home</a></article>);
end;
```

| File | Address |
|---|---|
| `ui/pages/Index.lynpa` | `/` |
| `ui/pages/About.lynpa` | `/about` |
| `ui/pages/blog/[slug].lynpa` | `/blog/[slug]` |
| `ui/pages/orders/[id:int].lynpa` | `/orders/[id:int]` |

## Layouts and "not found"

A layout goes around every page of its folder and of the folders in it. With several, the outer one is around the inner one.

```pascal
// ui/pages/Layout.lynpa
// @Layout
function Layout(props: TLynVal): TLynNode;
begin
  LynPageHead('<link rel="stylesheet" href="/style.css">');
  Result := (
    <div class="site">
      <nav><a href="/">Home</a> <a href="/shop/7">Shop</a> <a href="/account">Account</a></nav>
      {props['children']}
    </div>
  );
end;

// @NotFound
function NotFound(props: TLynVal): TLynNode;
begin
  LynPageTitle('Not found');
  Result := (<main><h1>Not here</h1><p>There is nothing at {LynPagePath}.</p></main>);
end;
```

```css
/* public/style.css is served at /style.css */
nav { display: flex; gap: 1rem; }
```

## What a page can say

- `LynPageTitle('...')`, `LynPageMeta(name, content)`
- `LynPageHead('<link ...>')`: into the head as it is, so never with something from a visitor
- `LynPageStatus(410)`: another status
- `LynPageRedirect('/login')`: ends the page and sends the visitor there. Only within the site: anything else becomes `/`.
- `LynPageNotFound('...')`: ends the page with a 404
- `LynPagePath`: the address of this page

## Who may see it

```pascal
// ui/pages/Account.lynpa
// @Page('/account')
// @Auth
function Account(props: TLynVal): TLynNode;
begin
  Result := (<main><h1>{LynAuthUser['name']}</h1></main>);
end;

// @Page('/reports')
// @Permission('reports.view', 'See reports', 'Reports')
// @RateLimit(30, 60)
function Reports(props: TLynVal): TLynNode;
begin
  Result := (<main><h1>Reports</h1></main>);
end;
```

Without a sign-in the visitor is sent to `/login` if the app has such a page, and gets a 401 otherwise; without the permission it is a 403. More in [Sign-in and permissions](auth-and-middleware.md).

A guard belongs on a page, a route or a function for the browser. On a layout or a part of a page nobody would ask it, so there it is an error when you compile.

## Going from page to page

With `"navigation": "spa"` (the default) a link gets the next page and puts it into the one that is open. The layouts that both have stay as they are, with their state, and so does what is shared with [context()](context.md). With `"mpa"` links are ordinary links, and a page without state has no script. Give a link the attribute `data-reload` to make it an ordinary one.

In a handler: `navigate('/shop/7')`. After signing in or out, `navigate('/', { reload: true })` loads the page anew, so that the layout is right too.

## What answers a request

1. Lyn's own addresses, below `/_lyn/`
2. a `@Route` function or a page without variable parts
3. a file in `public/`; names that start with a dot are never served
4. a `@Route` function, then a page, with variable parts
5. the `@NotFound` page, or a plain one
