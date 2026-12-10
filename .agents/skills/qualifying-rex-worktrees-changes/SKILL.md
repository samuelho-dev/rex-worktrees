---
name: qualifying-rex-worktrees-changes
description: Qualifies Rex Worktrees changes by running the Lua suite, then proving the Open Worktree flow live in an isolated Rex server with real Git and JJ fixtures and cloning, and cleaning up only owned fixtures. Use when changing or reviewing lua/rex-worktrees.lua.
---

# Qualifying Rex Worktrees changes

## Suite first

Run `rex do test/run.lua`. It needs git and jj, uses a temporary folder and stands in for the prompts and the server API, so it does not prove the native prompts, other machines or cloning.

## Live qualification

Never install a candidate into, or reload, the user's Rex configuration to test it.

1. Record the task, candidate commit, fixture roots, and the session, window and block IDs that exist before you start. Read `rex whoami --json` on each host: the UI host and the destination can run different versions, and the flow needs control API revision 17 or newer.
2. Start an owned Rex server for the test with its own Unix socket, explicit config and state paths, `--restore=false`, no Tailscale enrollment and the updater disabled. Load the candidate there with fixture roots.
3. `rex do` runs Lua where the CLI runs, even with `-S`. To prove behavior on another machine, open a native terminal on that machine and run the probe there.
4. Rex embeds Lua 5.1 without POSIX modules, and `io.open(path, 'wx')` is unsupported. Native terminals started without a shell can lack git and jj on PATH; that is what the `path` setting is for. BSD `stat -L` exits 0 for a dangling link.
5. Exercise the palette action through a real Rex app: create a worktree and a JJ workspace, pick an existing checkout, switch project, machine and session (including a new session name), cancel without filesystem changes, and confirm each open adds one tab in the chosen session. `rex do` cannot open the prompts, and a protocol test client proves the prompt protocol, not the UI.
6. Clone from a typed URL and from a machine that lacks the project. Creating and cloning run in the new tab: watch credential prompts and progress there, then verify the cloned revision and the shell handoff. A slow clone is not a failure; inspect the owned tab before relaunching anything.

## Cleanup

Stop owned writers first. Remove fixtures with a normal (non-force) `git worktree remove`, or `jj workspace forget` plus the directory, and keep any unexpectedly dirty fixture for review. Destroy only owned sessions, stop the test server, and verify that the original terminals and installed settings are unchanged.
