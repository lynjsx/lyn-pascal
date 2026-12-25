# New versions

```bash
git -C lyn-pascal pull
make -C lyn-pascal
lynpa check my-app
```

The program in `dist/` has its own copy of Lyn: build it again. Before 1.0 a version may change how something is written; this page says what and how.

## 0.2.2

- **On ARM64 (Apple silicon, ARM servers) a value given by value could be freed while it was in use.** With `function Row(Owner, Parts: TLynVal)`, `Row(LynNull, LynArr)` gave a list that contains itself, or a crash: Free Pascal copies a large record without counting what it refers to. Lyn now writes such parameters in `.lynpa` files so that it can't happen; nothing to change there. In your own units (`.pas`) write `const`: `function Row(const Owner, Parts: TLynVal)`. `lynpa check` names the places. A function whose address you take (`Pick := @Row`) keeps the header you wrote, because it has to match its type: write `const` in both, the check names these too.
- **A value that contains itself** (`List.Push(List)`), or is nested more than 500 deep, is an error where it is written as JSON, copied or shown. The program ended before.

## 0.2.1

- **Security: a server function that a handler names without brackets** (`onClick={procedure begin role := my_role; end}`) was called while the page was made,
  and what it gave stood in the page, whatever its guard says. Now the click calls it, as with `my_role()`, and the guard answers. A procedure without
  brackets works too. If you have such a handler, take this version; what the function gave was in the page's source for everybody who could open the page.

## 0.2.0

- **What `lynpa build` made is in production** when neither `APP_ENV` nor `LYN_ENV` is set, and doesn't start without an `APP_KEY`. It was in development mode before, with Lyn Studio and the details of errors. `APP_ENV=development` gives that again.
- **`make:crud` makes a page for who is signed in.** Before it was open to everybody without `--auth`, and with it only for the role `admin`. `--public` opens it to everybody. In Studio, too, the sign-in option means who is signed in, and the page of the accounts (`users`) is for the role `admin`. Pages that are there stay as they are: look at the lines `// @Public` and `// @Auth` in those that the generator made.
- **A folder without an app is refused**: one with no `lyn.json` in it or above it, and no source files.
- **`lynpa dev` ends when its port is taken**, and says so.
- **A page without a title** has the name in `lyn.json`, else `APP_NAME`, else the name of the folder.
