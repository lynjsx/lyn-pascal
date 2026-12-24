# Editors

`lynpa lsp` is a language server for any editor that has a client for one. It reads and writes on stdin and stdout.

- **Errors** in the markup, in handlers and in the lines with `@`, as you type. What only Free Pascal finds is not there: use `lynpa check`, or `lynpa dev`.
- **An outline** of the pages, components and functions of a file
- **Words** to complete: the notes with `@` and the functions of Lyn
- **A line about** `state`, `context`, `live`, `call`, `navigate`, `is_allowed` and `LynClasses` under the pointer

It doesn't go to a definition, rename or format.

## Neovim

```lua
vim.filetype.add({ extension = { lynpa = 'lynpa', lpas = 'lynpa' } })
vim.api.nvim_create_autocmd('FileType', {
  pattern = 'lynpa',
  callback = function(args)
    vim.lsp.start({
      name = 'lynpa',
      cmd = { '/path/to/lyn-pascal/bin/lynpa', 'lsp' },
      root_dir = vim.fs.root(args.buf, { 'lyn.json', '.git' }),
    })
  end,
})
```

## Helix

```toml
[language-server.lynpa]
command = "/path/to/lyn-pascal/bin/lynpa"
args = ["lsp"]

[[language]]
name = "lynpa"
scope = "source.lynpa"
file-types = ["lynpa", "lpas"]
language-servers = ["lynpa"]
```

## VS Code

Lyn's extension ([lynjsx/lyn-editors](https://github.com/lynjsx/lyn-editors)) doesn't know `.lynpa` and `.lpas` yet. Colours, icons and snippets will come with it; until then an extension that starts any language server can start `lynpa lsp`.
