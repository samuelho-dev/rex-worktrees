# Rex Worktrees

A [Rex](https://www.superlogical.com/rex/docs) Lua script that adds **Open Worktree…**: open or create a **Git worktree** or **JJ workspace**, or clone a repository, in a Rex session on any machine Rex is connected to.

The flow follows [almonk/rex-projects](https://github.com/almonk/rex-projects), extended to other machines, JJ, and cloning.

## Use

Run **Open Worktree…** from the palette or a key. It needs a Rex app to ask its questions, so `rex do` from a shell can't open it. It starts from the pane you are in: its machine, project, checkout, and session.

- **Type a name and press Return** to create a worktree (a new branch from the current checkout) or JJ workspace (on the current change's parents) and open it.
- **Type a clone URL and press Return** to clone into the clone root and open it.
- **Pick a checkout** to open it. The main checkout is listed first; the one you are in is marked *current*.
- **New worktree… / New workspace…** asks for a name, then what it starts from. An existing Git branch skips that question.
- **Project, Machine, Session** change where it opens. A typed session name makes a new session. On a machine without the project, the picker offers to clone it from the same origin.

Each open adds a tab to the chosen session, which defaults to the session you are in, matched by name on whichever machine you pick. A session that doesn't exist there yet is created.

Creating and cloning run in the new tab, so their output and any password prompt show there. Existing checkouts are never switched, reset, or deleted. New worktrees go in `<project>.worktrees/<name>`.

## Install

Rex control API revision 17 or newer. Git, and JJ for JJ repositories, on each machine.

On **every** machine, save `lua/rex-worktrees.lua` next to its `init.lua` (`~/.config/rex/`) and add:

```lua
require("rex-worktrees").setup{
  roots = { "~/Code" },
}
```

Then `rex config reload`. Other machines answer through Rex's own connection to them, so nothing else needs to run there.

## Configure

All settings are optional, and each machine reads its own.

```lua
require("rex-worktrees").setup{
  roots        = { "~/Code" },             -- repositories one folder down are listed
  projects     = { "~/src/deep/repo",      -- more repositories
                   { path = "~/big", worktreeRoot = "/scratch/big" } },
  worktreeRoot = "~/worktrees",            -- new checkouts in <dir>/<project>/<name>
  cloneRoot    = "~/Code",                 -- defaults to the first root
  path         = "/opt/homebrew/bin:/usr/bin:/bin", -- when Rex's PATH lacks git or jj
  label        = "Homelab",                -- this machine's name; defaults to its host name
  key          = "ctrl+alt+w",
}
```

Only folders one level under a root are searched. That keeps worktree folders and scratch repositories out of the list; add deeper repositories to `projects`, or type a path in the Project picker.

## Test

```sh
rex do test/run.lua
```

It needs git and jj, and makes and removes repositories in a temporary folder.

## Contribute

This repository lives on [Tangled](https://tangled.org/samuelho.tngl.sh/rex-worktrees). [GitHub](https://github.com/samuelho-dev/rex-worktrees) has a copy, updated every 5 minutes. Issues and pull requests are welcome on both. Pull requests are merged on Tangled.

## License

[MIT](LICENSE)
