# What works in the browser

A `.lynpa` file has two kinds of Pascal in it:

- **The server's**: everything before the markup, and every function without a component. It is compiled by Free Pascal and can do whatever Free Pascal can.
- **The page's**: what is in `{ }` in the markup, handlers, and variables worked out from state. It runs on the server for the first page and in the browser after that, so it is the part of Pascal below. Anything else in it is an error when you compile, with its line.

Both give the same result: a test of Lyn Pascal draws several hundred expressions on both sides and compares them.

## Values

`TLynVal` is a value that can be anything JSON can: null, a Boolean, a number, a text, a list or a map. Texts, numbers and Booleans become one by themselves:

```pascal
// ui/pages/Index.lynpa
// @Page('/')
function Index(props: TLynVal): TLynNode;
var
  person, tags, name, n: TLynVal;
begin
  tags := LynArr(['new', 'sale']);
  person := LynObj(['name', 'Ada', 'age', 36, 'tags', tags]);
  name := state(person['name']);
  n := state(7);
  Result := (
    <main>
      <p id="a">{uppercase(copy(name, 1, 1)) + copy(name, 2)} has {length(name)} letters</p>
      <p id="b">{n div 2} {n mod 2} {n / 2} {formatfloat('#,##0.00', n * 1000)}</p>
      <p id="c">{join(map(person['tags'], t => '#' + t), ' ')}</p>
      <p id="d">{coalesce(person['email'], 'no address')}</p>
      <p id="e">{format('%s: %d', [name, n])}</p>
      <button onClick={procedure begin
        let total := 0;
        for i := 1 to 3 do total := total + i;
        case name of
          'Ada': name := 'grace';
          'grace': name := 'joan';
        else
          name := 'Ada';
        end;
        n := total;
      end}>Next</button>
    </main>
  );
end;
```

| | |
|---|---|
| `v['name']` | a part of a map; null when there is none |
| `v[0]` | in handlers and markup: an item of a list; null when there is none |
| `v.At[0]` | in the server's part: the same |
| `v.GetStr('name', 'none')`, `GetInt`, `GetBool`, `GetFloat` | in the server's part: a part as that type |
| `v.AsStr`, `AsInt`, `AsFloat`, `AsBool` | in the server's part: the value as that type |
| `v.Len`, `count(v)` | how many |
| `v.IsNull`, `v = null` | |
| `LynArr([1, 2])`, `LynObj(['name', 'Ada'])` | a list; a map of names and values |
| `LynStr`, `LynInt`, `LynFloat`, `LynBool`, `LynNull` | one value, where Pascal wants to know the type |

A map keeps its keys in the order in which they came, also in the browser and also when they are numbers. Two variables with the same list are the same list: `v.Clone` copies it.

## Operators

`+ - * / div mod`, `= <> < <= > >=`, `and or not xor`, `in`, `if a then b else c`, `a ? b : c`, `a ?? b` (`b` when `a` is null).

- `+` puts texts together if one side is a text, and adds otherwise.
- `div` and `mod` are those of whole numbers, as in Pascal.
- `'7' = 7` is true: a text that is a number equals the number.
- False, null, 0, `''`, `'0'` and an empty list or map count as no.

## Functions

They have the same names in the page's part, wherever that runs. Texts start at 1, as in Pascal; lists at 0.

- **Texts**: `length`, `copy`, `pos`, `lowercase` (`lower`), `uppercase` (`upper`), `trim` (`trimstr`), `trimleft`, `trimright`, `stringreplace`, `splitstring`, `join`, `containsstr`, `containstext`, `startswith`, `endswith`, `format`, `urlencode`
- **Numbers**: `round` (half to even, as in Pascal), `trunc`, `floor`, `ceil`, `abs`, `min`, `max`, `sum`, `formatfloat`, `formatmoney` (`1,234.50`)
- **From one to the other**: `inttostr`, `strtoint`, `strtointdef`, `floattostr`, `strtofloat`, `strtofloatdef`, `booltostr`, `str`, `num`, `asint`, `asstr`, `truthy`, `coalesce`
- **Lists**: `count`, `map`, `filter`, `find`, `some`, `every`, `sort`, `reverse`, `push`, `slice`, `concat`, `includes`, `range`
- **Maps**: `get`, `haskey`, `keys`, `values`, `entries`, `merge`, `json_encode`, `json_decode`
- **Markup**: `classes`, `z_index` and its relatives, see [Classes, styles and layers](ui-components.md); `is_allowed`

A function of your own can be called there too if it uses only what is on this page: it is then translated for the browser as well.

In the server's part these are the usual ones of Free Pascal, which want an `AnsiString` or a number: `UpperCase(v.AsStr)`. For a `TLynVal` there are `upper`, `lower`, `trimStr`, `str`, `num`, `count`, `join`, `keys` and most of the others of the lists and maps.

## In handlers

Besides these: `let x := ...` (a variable of the handler), `begin`, `if`, `case`, `for`, `while`, `repeat`, `break`, `continue`, `exit`, `try ... except`, `navigate(address)`, `refetch(res)`, functions of the server, and of the browser `window`, `document`, `console`, `localStorage`, `sessionStorage`, `navigator`, `Math`, `JSON`, `setTimeout`, `setInterval`, `await fetch(...)`, `alert`, `confirm`, `prompt`, `new FormData(...)`, `new Date(...)` and a few more classes.

A function of the server is waited for by itself; what the browser gives later needs `await`: `let res := await fetch('/api'); let data := await res.json();`.

In `procedure(e)`, `e` is the browser's event: `e.target.value`, `e.preventDefault()`.
