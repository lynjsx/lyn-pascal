# Components and state

A component is a function that gives back markup. Its name starts with a capital letter, and it is used like an element:

```pascal
// ui/Parts/Greeting.lynpa
// @Unit('greeting_ui')

// @Component
function Greeting(props: TLynVal): TLynNode;
begin
  Result := (
    <div class="card">
      <h2>Hello, {props.GetStr('name', 'World')}!</h2>
      {props['children']}
    </div>
  );
end;
```

```pascal
// ui/pages/Index.lynpa
uses greeting_ui;

// @Page('/')
function Index(props: TLynVal): TLynNode;
begin
  Result := (
    <main>
      <Greeting name="Ada"><p>Welcome back.</p></Greeting>
      <Greeting />
    </main>
  );
end;
```

A file needs no `unit`, `interface` or `implementation`: those are made for you. Give a file whose components other files use a name with `// @Unit('greeting_ui')` at its top; the others write `uses greeting_ui;`, as in any Pascal unit. (`greeting` alone would be the function's own name.) Your own `.pas` units go there too, from `app/`, `app/Models/` or `src/`.

`props` holds all that a component is given. A component without state can also name what it takes, with the type and what holds when it isn't given: `function Badge(text: AnsiString; count: Integer = 0): TLynNode;` for `<Badge text="New" />`. A component that the browser draws again takes `props: TLynVal`.

Every function starts at the left edge of the file, and so does its `end;`. The names of components, pages and functions for the browser are there once per app. Pascal knows no capital letters: a function `Orders` can't have a variable `orders`, so call it `OrdersPage`.

## Markup

- `{ ... }` shows a value. It is always text: `<b>` in a name is shown, not obeyed. For markup of your own making there is `LynRaw(...)` and the attribute `html={...}`; never give them something that a visitor wrote.
- Attributes are texts (`class="card"`) or values (`class={kind}`). In a text a backslash is only that, as in HTML: `pattern="\d+"`. `disabled`, `checked`, `hidden` and the like are there or not: `disabled={count = 0}`. `className` and `htmlFor` work too.
- `<>...</>` puts elements together without one around them.
- `<script>` and `<base>` aren't allowed, nor are addresses with `javascript:`; an address in a value is checked when the page is made and becomes `about:blank` if it isn't a safe one.
- A line break in the markup isn't a space. Where one is needed: `{' '}`.
- A text can have the usual entities (`&nbsp;`, `&copy;`, `&#8212;`, ...). One that Lyn doesn't know is an error.

Conditions and lists are values in the markup:

```pascal
// ui/Parts/Board.lynpa
// @Unit('board_ui')

// @Component
function Board(props: TLynVal): TLynNode;
var
  cards, urgentOnly: TLynVal;
begin
  cards := props['cards'];
  urgentOnly := state(False);
  Result := (
    <section>
      <label>
        <input type="checkbox" checked={urgentOnly} onChange={procedure(e) begin urgentOnly := e.target.checked; end} />
        Only urgent ones ({count(filter(cards, c => c['urgent']))})
      </label>
      <ul>
        {map(filter(cards, c => (not urgentOnly) or c['urgent']), (card, i) =>
          <li key={card['id']} class={classes(['card', ['is-urgent', card['urgent']]])}>
            {i + 1}. {card['title']}{' '}
            {if card['urgent'] then <em>urgent</em> else null}
          </li>
        )}
      </ul>
    </section>
  );
end;
```

- `if a then b else c`, also `a ? b : c`. Only the side that counts is worked out. `cond and <p>...</p>` isn't allowed: use `if`.
- `map(list, x => ...)` or `map(list, (x, i) => ...)`, and `filter`, `find`, `some`, `every`. Give the element in a `map` a `key`, so that a row keeps its state when the list changes.
- What else can be used there is in [What works in the browser](browser-stdlib.md).

## State

Only `state()` makes a variable reactive, and what is worked out from it follows:

```pascal
// ui/Parts/Counter.lynpa
// @Unit('counter_ui')

// @Component
function Counter(props: TLynVal): TLynNode;
var
  step: Integer;
  clicks, total: TLynVal;
begin
  step := 5;
  clicks := state(props['start']);
  total := clicks * step;
  Result := (
    <p class="counter">
      <output>{clicks} x {step} = {total}</output>
      <button onClick={procedure begin clicks := clicks + 1; end}>+</button>
    </p>
  );
end;
```

- `step` is an ordinary variable. The page gets its value once; changing it in a handler is an error when you compile, because nothing would happen.
- `total` is worked out again when `clicks` changes. It can't be set.
- Each use of a component has a state of its own, also in a list.
- The page gets the values that its markup and handlers use, and no others. They are then visible to the visitor, so don't use a secret in the markup or in a handler.

[context()](context.md) is state that several components share. [live() and call()](live.md) are state that comes from the server.

## Handlers

```pascal
// ui/pages/Notes.lynpa
uses counter_ui, board_ui;

// @Page('/notes')
function Notes(props: TLynVal): TLynNode;
var
  text, items, problem: TLynVal;
begin
  text := state('');
  problem := state('');
  items := state(LynArr);
  Result := (
    <main>
      <form onSubmit={procedure(e) begin
        e.preventDefault();
        let title := trim(text);
        try
          items := push(items, check_note(title));
          text := '';
          problem := '';
        except
          on E: Exception do problem := E.Message;
        end;
      end}>
        <input value={text} onInput={procedure(e) begin text := e.target.value; end} />
        <button>Add</button>
      </form>
      {if problem <> '' then <p class="problem">{problem}</p> else null}
      <ol>{map(items, (note, i) => <li key={i}>{note}</li>)}</ol>
      <Counter start={1} />
      <Counter start={10} />
      <Board cards={LynArr([
        LynObj([LynStr('id'), LynInt(1), LynStr('title'), LynStr('Water the plants'), LynStr('urgent'), LynBool(True)]),
        LynObj([LynStr('id'), LynInt(2), LynStr('title'), LynStr('Read a book'), LynStr('urgent'), LynBool(False)])
      ])} />
    </main>
  );
end;

// @Rpc
// @Public
function check_note(const title: AnsiString): AnsiString;
begin
  if title = '' then LynThrow(422, 'A note needs a text.');
  Result := title;
end;
```

- A handler is `procedure begin ... end`, `procedure(e) begin ... end`, or `(e) => ...`. Any `on...` attribute works.
- In it: assignments, `if`, `case`, `for`, `while`, `repeat`, `try`, `let` for a value of the handler's own, functions of the server with a guard, and `navigate('/address')`. `window`, `document`, `localStorage`, `setTimeout` and `fetch` are the browser's.
- A function of the server is waited for, and the handler goes on with its answer. What it refuses with `LynThrow` can be caught as shown.
- `push`, `slice`, `merge` and the like give back a new list or map: `items := push(items, x)`.

## Pages without JavaScript

A component without state and without handlers is markup and nothing else. With `"navigation": "mpa"` in `lyn.json`, a page of only such components has no `<script>` at all; with `"spa"` every page has Lyn's own scripts for [going from page to page](pages.md#going-from-page-to-page), but none for these components. (`lynpa dev` adds the one that follows your changes.) A branch that can never be shown, such as `if false then ...`, isn't sent to the browser either.
