# New versions

```bash
git -C lyn-pascal pull
make -C lyn-pascal
lynpa check my-app
```

The program in `dist/` has its own copy of Lyn: build it again. Before 1.0 a version may change how something is written; this page says what and how.

## After 0.1.1

- **What `lynpa build` made is in production** when neither `APP_ENV` nor `LYN_ENV` is set, and doesn't start without an `APP_KEY`. It was in development mode before, with Lyn Studio and the details of errors. `APP_ENV=development` gives that again.
- **`make:crud` makes a page for who is signed in.** Before it was open to everybody without `--auth`, and with it only for the role `admin`. `--public` opens it to everybody. In Studio, too, the sign-in option means who is signed in, and the page of the accounts (`users`) is for the role `admin`. Pages that are there stay as they are: look at the lines `// @Public` and `// @Auth` in those that the generator made.
- **A folder without an app is refused**: one with no `lyn.json` in it or above it, and no source files.
- **`lynpa dev` ends when its port is taken**, and says so.
- **A page without a title** has the name in `lyn.json`, else `APP_NAME`, else the name of the folder.
