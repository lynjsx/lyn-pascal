# While you work: lynpa dev

`lynpa dev my-app` looks at the app's files several times a second. When one changes, it compiles the app, and if that went well, it starts the new program in place of the old one.

- **A page that is open** asks the server for changes twice a second. After a change of code it gets the new page and puts it in place of the old one; the state of parts that are still there is kept. After a change of a stylesheet only that is loaded again.
- **An error in the code** is shown in the terminal, with file and line, and on the page. The old program goes on answering until the next change.
- **The first compile** has to go well: otherwise `lynpa dev` ends.

## Errors while the app runs

A page or function that raises an exception answers with 500. The terminal has the class, the text, and the file and line of your statement in the `.lynpa` or `.pas` file. A browser on this computer shows the same, with the lines around it; a function's answer has it in `error`. Passwords and keys in it are masked everywhere: also in an address such as `mysql://ann:...@db/shop`.

A visitor from elsewhere, also one who comes through a proxy or a tunnel that says so, reads only that something went wrong, and that the details are in the terminal. Errors that you raise for visitors (`LynThrow`) are the same for everybody. `LynIsDevVisitor` decides who is at this computer, as for [Lyn Studio](studio.md#who-can-open-it).

The line is found with `atos` on macOS, which comes with Xcode's command line tools, and by Free Pascal itself on Linux. What `lynpa build` makes knows no lines.

## Who gets the script

The script for this is only in pages for a visitor at this computer (see [Lyn Studio](studio.md#who-can-open-it)), and never in what `lynpa build` makes.

How long a change takes is what Free Pascal needs: a changed file and what uses it are compiled, the others aren't. A small app takes about a second.

## What is in .lyn-cache

```text
.lyn-cache/
  gen/     the Pascal and JavaScript that your files became
  units/   what Free Pascal made of it
  bin/     the last five programs; a name is made of everything that went into it
  app-key  a key for signing while developing, if .env has none
```

You can delete the folder at any time. It doesn't belong into git.
