# Ready-made components, classes, styles and layers

## Ready-made components

`lynpa ui:list` names them, `lynpa ui:add KitCard` copies one into `ui/components`; Studio's UI & Generator does the same. From then on it is a file of your app: change it as you like.

| | |
|---|---|
| `KitAlert` | a message in a box, which can be closed |
| `KitCard` | a box with a heading |
| `KitDialog` | a dialog over the page |
| `KitTable` | rows to search and sort |
| `KitTabs` | one of several parts at a time |

A component of another file needs its unit: `lynpa ui:add` says which (`uses ...;`). A component that somebody exported from Studio comes in with `lynpa ui:install card.lyn-ui.json`.

## Classes, styles and layers for your own

```pascal
// ui/pages/Index.lynpa
// @Page('/')
function Index(props: TLynVal): TLynNode;
var
  open, level: TLynVal;
begin
  open := state(False);
  level := state(0);
  Result := (
    <main class={classes(['page', ['has-menu', open]])}>
      <button aria-expanded={open} onClick={procedure begin open := not open; level := z_index_next('dropdown'); end}>Menu</button>
      {if open then <ul class="menu" style={'z-index:' + str(level)}><li><a href="/">Home</a></li></ul> else null}
      <p style={LynObj(['color', '#444', 'marginTop', '1rem'])}>Text</p>
      {LynUiBadge('new', 'success')}
      {LynUiPagination(2, 5, '/?q=tea')}
    </main>
  );
end;
```

## Classes

`classes(...)` puts names together: texts, lists, a name with its condition (`['has-menu', open]`), and maps of names and conditions. What is empty or false is left out. In the server's part it is called `LynClasses([...])`, because Pascal has a unit `Classes`.

## Styles

`style` takes a text, or a map of properties. Texts of CSS that could run something are left out.

## Layers

`z_index('modal')` is the number for a layer, so that a menu isn't above a dialog: `base` 0, `dropdown` 100, `sticky` 200, `drawer` 300, `modal` 400, `popover` 500, `toast` 600, `tooltip` 700. In a handler `z_index_next('modal')` gives the next number on that layer, for a dialog over a dialog, `z_index_current` the highest one in use, and `z_index_release` gives that number back when the dialog closes. `LynPageHead('<style>' + z_index_css_vars + '</style>')` makes them CSS variables: `var(--z-modal)`.

## Two that are there

- `LynUiBadge(text, tone)` is a `<span class="lyn-badge lyn-badge-success">`
- `LynUiPagination(page, pages, address)` is a `<nav>` with links to the page before and after

They have no styles of their own.
