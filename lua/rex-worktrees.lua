-- rex-worktrees: open a Git worktree or JJ workspace in a Rex session, on any
-- machine Rex is connected to.
--
-- Install on every machine: put this file next to init.lua and add
--
--     require("rex-worktrees").setup{ roots = { "~/Code" } }
--
-- Settings, all optional. Each machine reads its own.
--
--     roots        folders whose repositories, one level down, are listed
--     projects     more repositories: paths, or { path = ..., worktreeRoot = ... }
--     worktreeRoot new checkouts go in <worktreeRoot>/<project>/<name>;
--                  without it, in <project>.worktrees/<name>
--     cloneRoot    where clones go; defaults to the first root, then home
--     path         PATH for git and jj when the Rex server's own lacks them
--     label        this machine's name in the picker; defaults to its host name
--     key          a key for Open Worktree…
--
-- worktrees_open asks the questions. worktrees_data answers them on the
-- machine that holds the repositories, so git and jj always run where the
-- files are. Creating and cloning run in the new tab, where their output
-- and any password prompt can be seen.

local M = {}

local config = { roots = {}, projects = {} }
local bound_key = nil

---------------------------------------------------------------------------
-- Helpers
---------------------------------------------------------------------------

local home = os.getenv("HOME") or ""

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- expand writes a leading ~ as the home folder and drops trailing slashes.
local function expand(path)
  path = trim(path)
  if path == "~" then path = home
  elseif path:sub(1, 2) == "~/" then path = home .. path:sub(2) end
  local stripped = path:gsub("/+$", "")
  return stripped ~= "" and stripped or path
end

local function basename(path)
  return (path:gsub("/+$", ""):match("([^/]+)$")) or path
end

-- short writes the home folder at the start of path as ~.
local function short(path, dir)
  if dir and dir ~= "" and path:sub(1, #dir + 1) == dir .. "/" then
    return "~" .. path:sub(#dir + 1)
  end
  return path
end

-- run runs a command and returns what it printed, or nil and a message.
-- Arguments go as a list, never through a shell.
local function run(argv, cwd)
  local r, err = rex.exec(argv, {
    cwd = cwd,
    timeout = 15,
    env = { PATH = config.path, LC_ALL = "C", GIT_TERMINAL_PROMPT = "0" },
  })
  if r == nil then return nil, err end
  if not r.ok then
    local message = trim(r.stderr)
    return nil, message ~= "" and message or (argv[1] .. " exited with status " .. tostring(r.code))
  end
  return r.stdout
end

local function git(dir, ...)
  return run({ "git", "-C", dir, ... })
end

-- jj reads without snapshotting the working copy, so listing never changes it.
local function jj(dir, ...)
  return run({ "jj", "-R", dir, "--no-pager", "--color=never", "--ignore-working-copy", ... })
end

---------------------------------------------------------------------------
-- Data: runs on the machine that holds the repositories
---------------------------------------------------------------------------

local data = {}

local function worktree_root(project)
  for _, p in ipairs(config.projects) do
    if type(p) == "table" and p.path and expand(p.path) == project and p.worktreeRoot then
      return expand(p.worktreeRoot)
    end
  end
  if config.worktreeRoot then return expand(config.worktreeRoot) .. "/" .. basename(project) end
  return project .. ".worktrees"
end

function data.info()
  local host = config.label or trim(run({ "uname", "-n" }) or "this machine"):gsub("%..*$", "")
  return {
    host = host,
    home = home,
    path = config.path,
    cloneRoot = expand(config.cloneRoot or config.roots[1] or home),
  }
end

-- data.checkouts lists a repository's checkouts, the main one first.
function data.checkouts(req)
  local list = {}
  if req.vcs == "jj" then
    local out, err = jj(req.project, "workspace", "list", "-T", 'name ++ "\\t" ++ self.root() ++ "\\n"')
    if out == nil then error(err, 0) end
    for line in out:gmatch("[^\n]+") do
      local name, path = line:match("^(.-)\t(.*)$")
      if name then
        local item = { name = name, path = path, main = name == "default" }
        if item.main then table.insert(list, 1, item) else list[#list + 1] = item end
      end
    end
  else
    local out, err = git(req.project, "worktree", "list", "--porcelain")
    if out == nil then error(err, 0) end
    -- Take gsub's result into a local first: gsub inside a ".." expression,
    -- followed by :gmatch, panics gopher-lua (the Lua in Rex).
    local text = out:gsub("\r", "")
    text = text .. "\n"
    for entry in text:gmatch("(.-)\n\n") do
      local path = entry:match("^worktree ([^\n]+)")
      if path and not entry:find("\nbare", 1, true) and not entry:find("\nprunable", 1, true) then
        local branch = entry:match("\nbranch refs/heads/([^\n]+)")
        list[#list + 1] = { name = branch or basename(path), path = path, main = #list == 0 }
      end
    end
  end
  return { checkouts = list }
end

-- data.repo describes the repository that holds req.dir: its main checkout
-- (the project), the checkout req.dir is in, and its origin. It is empty for
-- a folder outside any repository.
function data.repo(req)
  local dir = expand(req.dir)
  local root = run({ "jj", "--no-pager", "--ignore-working-copy", "workspace", "root" }, dir)
  if root then
    root = trim(root)
    local project = data.checkouts({ project = root, vcs = "jj" }).checkouts[1]
    project = project and project.main and project.path or root
    local remote = (jj(project, "git", "remote", "list") or ""):match("^origin%s+(%S+)") or ""
    return { vcs = "jj", project = project, checkout = root, worktreeRoot = worktree_root(project), remote = remote }
  end
  local top = git(dir, "rev-parse", "--show-toplevel")
  if top == nil then return {} end
  top = trim(top)
  local main = data.checkouts({ project = top, vcs = "git" }).checkouts[1]
  local project = main and main.path or top
  return {
    vcs = "git",
    project = project,
    checkout = top,
    worktreeRoot = worktree_root(project),
    remote = trim(git(project, "remote", "get-url", "origin") or ""),
  }
end

-- data.projects lists the configured repositories and those one level
-- under each root.
function data.projects()
  local seen, list = {}, {}
  local function add(path)
    if path == nil then return end
    path = expand(path)
    if not seen[path] then
      seen[path] = true
      list[#list + 1] = { path = path, name = basename(path) }
    end
  end
  for _, p in ipairs(config.projects) do add(type(p) == "table" and p.path or p) end
  for _, root in ipairs(config.roots) do
    root = expand(root)
    -- Only a .git folder or a .jj/repo folder marks a repository. A Git
    -- worktree's .git and a JJ workspace's .jj/repo are files.
    local hits = (run({ "find", root, "-mindepth", "2", "-maxdepth", "2", "-name", ".git", "-type", "d", "-print0" }) or "")
      .. (run({ "find", root, "-mindepth", "3", "-maxdepth", "3", "-path", "*/.jj/repo", "-type", "d", "-print0" }) or "")
    for hit in hits:gmatch("[^%z]+") do
      add(hit:match("^(.*)/%.git$") or hit:match("^(.*)/%.jj/repo$"))
    end
  end
  table.sort(list, function(a, b) return a.name:lower() < b.name:lower() end)
  return { projects = list }
end

-- data.bases lists what a new checkout can start from, and for Git the
-- branches that exist already.
function data.bases(req)
  local bases, seen = {}, {}
  local function add(id, subtitle)
    if id and id ~= "" and not seen[id] then
      seen[id] = true
      bases[#bases + 1] = { id = id, title = id, subtitle = subtitle, icon = "branch" }
    end
  end
  local names = {}
  if req.vcs == "jj" then
    add("@", "current change")
    add("trunk()", "trunk")
    for line in (jj(req.project, "bookmark", "list", "-T", 'name ++ "\\n"') or ""):gmatch("[^\n]+") do
      add(line)
    end
  else
    local branch = trim(git(req.checkout, "symbolic-ref", "--short", "-q", "HEAD") or "")
    if branch ~= "" then add(branch, "current branch") else add("HEAD", "detached") end
    add(trim(git(req.project, "symbolic-ref", "--short", "-q", "refs/remotes/origin/HEAD") or ""), "remote default")
    local out = git(req.project, "for-each-ref", "--sort=-committerdate", "--format=%(refname:short)", "refs/heads")
    for line in (out or ""):gmatch("[^\n]+") do
      names[#names + 1] = line
      add(line)
    end
  end
  return { bases = bases, branches = names }
end

local function handle(req)
  local fn = type(req) == "table" and data[req.op]
  if not fn then return { error = "unknown request " .. tostring(type(req) == "table" and req.op) } end
  local ok, out = pcall(fn, req)
  if not ok then return { error = tostring(out) } end
  return out
end

---------------------------------------------------------------------------
-- Machines and sessions
---------------------------------------------------------------------------

-- A machine is { label = ..., home = true } for the server running this
-- action, or { label = ... } for one reached through rex.server.
local function machines()
  local list = { { label = data.info().host, home = true } }
  for _, label in ipairs(rex.servers and rex.servers() or {}) do
    list[#list + 1] = { label = label }
  end
  return list
end

-- ask runs a data request on machine m.
local function ask(m, op, req)
  req = req or {}
  req.op = op
  local out
  if m.home then
    out = handle(req)
  else
    local r, err = rex.server(m.label).call("client.action", {
      action = "worktrees_data",
      args = { request = rex.json.encode(req) },
    })
    if r == nil then
      error(m.label .. ": " .. tostring(err) .. " (is rex-worktrees installed there?)", 0)
    end
    out = type(r.result) == "string" and rex.json.decode(r.result) or nil
    if type(out) ~= "table" then error(m.label .. " sent an unreadable answer", 0) end
  end
  if out.error then error(out.error, 0) end
  return out
end

-- api calls a server method on machine m.
local function api(ctx, m, method, args)
  local r, err
  if not m.home then
    r, err = rex.server(m.label).call(method, args)
  elseif ctx.server == nil then
    r, err = rex.call(method, args)
  else
    -- shortcut: an action serving a session elsewhere has no Lua handle on
    -- its own server, so use the CLI; needs rex on that server's PATH.
    -- -s attaches the CLI's connection to the session it changes.
    local argv = { "rex", "api", "call", method, rex.json.encode(args) }
    if args.session_id then table.insert(argv, 4, "-s"); table.insert(argv, 5, args.session_id) end
    local out
    out, err = run(argv)
    r = out and rex.json.decode(out)
  end
  if r == nil then error(method .. " on " .. m.label .. ": " .. tostring(err), 0) end
  return r
end

local function sessions(ctx, m)
  return api(ctx, m, "session.list", {}).sessions or {}
end

-- Each script gets its values as $1, $2, …, never spliced into its text.
-- A failure leaves the tab open with git's or jj's message.
local GIT_ADD = [[
if git -C "$1" show-ref --verify --quiet "refs/heads/$2"; then
  git -C "$1" worktree add "$3" "$2"
else
  git -C "$1" worktree add -b "$2" "$3" "$4"
fi && cd "$3" && exec "${SHELL:-/bin/sh}" -l]]
local JJ_ADD = [[
mkdir -p "$(dirname "$3")" || exit
if [ -n "$4" ]; then
  jj -R "$1" workspace add --name "$2" -r "$4" "$3"
else
  jj -R "$1" workspace add --name "$2" "$3"
fi && cd "$3" && exec "${SHELL:-/bin/sh}" -l]]
local CLONE = [[mkdir -p "$(dirname "$2")" && git clone "$1" "$2" && cd "$2" && exec "${SHELL:-/bin/sh}" -l]]

-- open adds a tab to the chosen session on the chosen machine, making the
-- session when there is none by that name, and shows it.
local function open(ctx, s, cwd, label, script, ...)
  local options = { cwd = cwd }
  if script then
    local argv = { "/bin/sh", "-c", script, "sh", ... }
    if s.info.path then
      table.insert(argv, 1, "PATH=" .. s.info.path)
      table.insert(argv, 1, "/usr/bin/env")
    end
    options.command, options.shell, options.exit = argv, "none", { on_completion = false }
  end
  local layout = rex.layout.block{ flavor = "com.superlogical.terminal.shell", options = options }
  local name = s.session or label
  local session_id, window_id
  for _, x in ipairs(sessions(ctx, s.machine)) do
    -- Prefer the session the action came from when two share a name.
    if x.label == name and (session_id == nil or x.session_id == ctx.session_id) then
      session_id = x.session_id
    end
  end
  if session_id then
    -- A connection must be attached to a session to add to it.
    pcall(api, ctx, s.machine, "session.attach", { session_id = session_id })
    window_id = api(ctx, s.machine, "session.new_window",
      { session_id = session_id, window_label = label, layout = layout, focus = true }).window_id
  else
    local created = api(ctx, s.machine, "session.create",
      { label = name, initial_windows = { { window_label = label, layout = layout } } })
    session_id = created.session_id
    window_id = created.initial_windows and created.initial_windows[1] and created.initial_windows[1].window_id
  end
  if session_id ~= ctx.session_id then
    rex.client.queue("session.select", { session_id = session_id, window_id = window_id })
  end
  return true
end

---------------------------------------------------------------------------
-- The questions
---------------------------------------------------------------------------

local function is_url(text)
  return text:match("^%a[%w+.-]*://") ~= nil or text:match("^[%w._-]+@[%w._-]+:") ~= nil
end

local function create(ctx, s, name, base)
  -- A branch name may hold slashes; a folder name may not.
  local dir = s.repo.worktreeRoot .. "/" .. (name:gsub("[/\\:]", "-"))
  if s.repo.vcs == "jj" then
    return open(ctx, s, s.repo.project, name, JJ_ADD, s.repo.checkout, name, dir, base or "")
  end
  return open(ctx, s, s.repo.project, name, GIT_ADD, s.repo.checkout, name, dir, base or "HEAD")
end

local function clone(ctx, s, url)
  local trimmed = url:gsub("/+$", "")
  trimmed = trimmed:gsub("%.git$", "")
  local name = trimmed:match("([^/:]+)$") or "repository"
  return open(ctx, s, s.info.home, name, CLONE, url, s.info.cloneRoot .. "/" .. name)
end

-- new_checkout asks for a name and what it starts from. An existing Git
-- branch needs no start.
local function new_checkout(ctx, s)
  local is_jj = s.repo.vcs == "jj"
  local name = rex.ui.input{
    title = (is_jj and "New workspace in " or "New worktree in ") .. basename(s.repo.project),
    placeholder = is_jj and "Workspace name" or "Branch name",
    confirm = "Next",
  }
  if name == nil or trim(name) == "" then return end
  name = trim(name)
  local b = ask(s.machine, "bases", { project = s.repo.project, checkout = s.repo.checkout, vcs = s.repo.vcs })
  for _, existing in ipairs(b.branches or {}) do
    if existing == name then return create(ctx, s, name, nil) end
  end
  local base = rex.ui.pick{ title = "Start " .. name .. " from", placeholder = "Choose a start", items = b.bases }
  if base == nil then return end
  return create(ctx, s, name, base)
end

local function pick_project(s)
  local items = {}
  for _, p in ipairs(ask(s.machine, "projects").projects) do
    items[#items + 1] = { id = p.path, title = p.name, subtitle = short(p.path, s.info.home), icon = "folder" }
  end
  local picked = rex.ui.pick{
    title = "Project on " .. s.machine.label,
    placeholder = "Filter, or type a repository path",
    allow_other = true,
    items = items,
  }
  if picked == nil then return end
  local dir = type(picked) == "table" and trim(picked.text or "") or picked
  if dir == "" then return end
  local repo = ask(s.machine, "repo", { dir = dir })
  if repo.project == nil then
    s.notice = "Not a repository on " .. s.machine.label .. ": " .. dir
    return
  end
  s.repo, s.clone = repo, nil
end

local function pick_machine(s)
  local items, by_label = {}, {}
  for _, m in ipairs(machines()) do
    if not by_label[m.label] then
      by_label[m.label] = m
      items[#items + 1] = {
        id = m.label, title = m.label, icon = "server",
        detail = m.label == s.machine.label and "current" or nil,
      }
    end
  end
  local picked = rex.ui.pick{ title = "Machine", placeholder = "Choose a machine", items = items }
  if picked == nil or picked == s.machine.label then return end
  local m = by_label[picked]
  local ok, info = pcall(ask, m, "info")
  if not ok then
    s.notice = tostring(info)
    return
  end
  local previous = s.repo
  s.machine, s.info, s.repo, s.clone = m, info, nil, nil
  -- Keep the project when this machine has one by the same name; otherwise
  -- offer to clone it here.
  if previous then
    for _, p in ipairs(ask(m, "projects").projects) do
      if p.name == basename(previous.project) then s.repo = ask(m, "repo", { dir = p.path }) end
    end
    if s.repo == nil and previous.remote ~= "" then s.clone = previous.remote end
  end
end

local function pick_session(ctx, s)
  local items, seen = {}, {}
  for _, x in ipairs(sessions(ctx, s.machine)) do
    if x.label and not seen[x.label] then
      seen[x.label] = true
      items[#items + 1] = {
        id = x.label, title = x.label, icon = "terminal",
        detail = x.label == s.session and "current" or nil,
      }
    end
  end
  local picked = rex.ui.pick{
    title = "Session on " .. s.machine.label,
    placeholder = "Choose a session, or type a new name",
    allow_other = true,
    items = items,
  }
  if picked == nil then return end
  if type(picked) == "table" then picked = trim(picked.text or "") end
  if picked ~= "" then s.session = picked end
end

-- detect fills in the machine, session, and repository of the pane the
-- action came from.
local function detect(ctx)
  local s = { machine = machines()[1] }
  if ctx.server then s.machine = { label = ctx.server } end
  local ok, info = pcall(ask, s.machine, "info")
  if not ok then
    s.notice = tostring(info)
    s.machine = machines()[1]
    info = ask(s.machine, "info")
  end
  s.info = info
  if ctx.session_id then
    for _, x in ipairs(sessions(ctx, s.machine)) do
      if x.session_id == ctx.session_id then s.session = x.label end
    end
  end
  -- The shell reports its folder as a file:// URL.
  local pwd = ctx.block_id and rex.block.call("com.superlogical.terminal", "pwd", { block_id = ctx.block_id })
  local dir = pwd and type(pwd.pwd) == "string" and (pwd.pwd:match("^file://[^/]*(/.*)$") or pwd.pwd:match("^/.*"))
  if dir and not s.notice then
    dir = dir:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end)
    local found, repo = pcall(ask, s.machine, "repo", { dir = dir })
    if found and repo.project then s.repo = repo end
  end
  return s
end

local function main_rows(s)
  local rows = {}
  if s.repo then
    for _, c in ipairs(ask(s.machine, "checkouts", { project = s.repo.project, vcs = s.repo.vcs }).checkouts) do
      rows[#rows + 1] = {
        id = "open:" .. c.path,
        title = c.main and "Main checkout" or c.name,
        subtitle = (c.main and (c.name .. " · ") or "") .. short(c.path, s.info.home),
        detail = c.path == s.repo.checkout and "current" or nil,
        icon = "branch",
      }
    end
    rows[#rows + 1] = {
      id = "new",
      title = s.repo.vcs == "jj" and "New workspace…" or "New worktree…",
      subtitle = "Choose a name and where it starts",
      icon = "plus",
    }
  elseif s.clone then
    rows[#rows + 1] = { id = "clone", title = "Clone " .. s.clone, subtitle = "into " .. short(s.info.cloneRoot, s.info.home), icon = "globe" }
  end
  rows[#rows + 1] = { id = "project", title = "Project: " .. (s.repo and basename(s.repo.project) or "none"), icon = "folder" }
  rows[#rows + 1] = { id = "machine", title = "Machine: " .. s.machine.label, icon = "server" }
  rows[#rows + 1] = { id = "session", title = "Session: " .. (s.session or "new"), icon = "terminal" }
  return rows
end

local function open_worktree(ctx)
  ctx = ctx or {}
  -- rex.ui exists only when a Rex app (revision 17 or newer) runs the action.
  if type(rex.ui) ~= "table" then error("Run Open Worktree… from a Rex app's palette or a key", 0) end
  local s = detect(ctx)
  -- Each answer either opens a tab or comes back here; the cap keeps a
  -- broken loop from asking forever.
  for _ = 1, 100 do
    local choice, why = rex.ui.pick{
      title = s.notice or ((s.repo and basename(s.repo.project) or "Open Worktree") .. " · " .. s.machine.label),
      placeholder = "Type a worktree name or GitHub URL",
      confirm = s.repo and "Create & open" or "Clone & open",
      allow_other = true,
      items = main_rows(s),
    }
    if choice == nil then
      if why ~= "cancelled" then rex.log("warn", "worktrees_open: " .. tostring(why)) end
      return
    end
    s.notice = nil
    if type(choice) == "table" then
      local text = trim(choice.text or "")
      if is_url(text) then return clone(ctx, s, text) end
      if text ~= "" and s.repo then return create(ctx, s, text, nil) end
      s.notice = "Choose a project first, or type a clone URL"
    elseif choice:sub(1, 5) == "open:" then
      local path = choice:sub(6)
      return open(ctx, s, path, basename(s.repo.project) .. " · " .. basename(path))
    elseif choice == "new" then
      if new_checkout(ctx, s) then return end
    elseif choice == "clone" then
      return clone(ctx, s, s.clone)
    elseif choice == "project" then
      pick_project(s)
    elseif choice == "machine" then
      pick_machine(s)
    elseif choice == "session" then
      pick_session(ctx, s)
    end
  end
end

rex.action{
  name = "worktrees_open",
  title = "Open Worktree…",
  description = "Open or create a Git worktree or JJ workspace, or clone a repository, on any machine",
  category = "Worktrees",
  keywords = "worktree workspace branch jj git clone project session machine",
  run = open_worktree,
}

rex.action{
  name = "worktrees_data",
  title = "Worktrees: Answer Another Machine",
  description = "Lists this machine's repositories and checkouts for Open Worktree… on another machine",
  category = "Worktrees",
  args = { request = "string" },
  run = function(_, args)
    local req = rex.json.decode(args.request or "")
    return rex.json.encode(handle(req))
  end,
}

---------------------------------------------------------------------------
-- Setup
---------------------------------------------------------------------------

local function bind_key(key)
  if bound_key ~= nil then pcall(rex.unbind, bound_key) end
  bound_key = nil
  if key then
    rex.bind(key, "worktrees_open")
    bound_key = key
  end
end

-- M.setup changes the settings it is given and leaves the rest as they were.
function M.setup(opts)
  opts = opts or {}
  for _, k in ipairs({ "roots", "projects", "worktreeRoot", "cloneRoot", "path", "label" }) do
    if opts[k] ~= nil then config[k] = opts[k] end
  end
  if opts.key ~= nil then bind_key(opts.key) end
  return M
end

M._internal = { handle = handle, open_worktree = open_worktree, config = config }

return M
