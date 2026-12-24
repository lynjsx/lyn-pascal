# Shared state

`context('name', first)` is state that every component with the same name shares, wherever it is on the page:

```pascal
// ui/Shop.lynpa
// @Unit('shop_ui')

// @Component
function CartBadge(props: TLynVal): TLynNode;
var
  cart: TLynVal;
begin
  cart := context('cart', LynArr);
  Result := (<a href="/cart" class="badge">Cart ({count(cart)})</a>);
end;

// @Component
function AddToCart(props: TLynVal): TLynNode;
var
  cart, item: TLynVal;
begin
  item := props['item'];
  cart := context('cart', LynArr);
  Result := (<button onClick={procedure begin cart := push(cart, item); end}>Add {item}</button>);
end;
```

```pascal
// ui/pages/Index.lynpa
uses shop_ui;

// @Page('/')
function Index(props: TLynVal): TLynNode;
begin
  Result := (
    <main>
      <header><CartBadge /></header>
      <AddToCart item="Tea" />
      <AddToCart item="Cake" />
      <a href="/cart">To the cart</a>
    </main>
  );
end;

// @Page('/cart')
function CartPage(props: TLynVal): TLynNode;
var
  cart: TLynVal;
begin
  cart := context('cart', LynArr);
  Result := (<main><ul>{map(cart, (item, i) => <li key={i}>{item}</li>)}</ul></main>);
end;
```

- The first component on the page says what the value is at the start; the others get the same one.
- It is changed like other state, and every component that uses it follows.
- It stays when the visitor goes to another page of the site without a reload (see [Pages](pages.md#going-from-page-to-page)), and is gone after a reload. To keep it longer, store it: on the server, or with `localStorage` in a handler.
- It belongs to the page of one visitor. Nothing is shared between visitors; for that there is [live()](live.md).
