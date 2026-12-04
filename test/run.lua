-- Tests for lua/rex-worktrees.lua inside Rex's own Lua, with real git and jj
-- and a stand-in for the prompts and the server API. Run:
--
--     rex do test/run.lua
--
-- It makes and removes repositories in a temporary folder.

local here = debug.getinfo(1, "S").source:match("^@(.*)/test/[^/]+$") or "."
local tmp = (os.getenv("TMPDIR") or "/tmp") .. "/rex worktrees test " .. os.time()
local env = { JJ_USER = "t", JJ_EMAIL = "t@t", GIT_AUTHOR_NAME = "t", GIT_AUTHOR_EMAIL = "t@t",
  GIT_COMMITTER_NAME = "t", GIT_COMMITTER_EMAIL = "t@t", SHELL = "/usr/bin/true" }

local function sh(cwd, ...)
  local r = rex.exec({ ... }, { cwd = cwd, env = env })
  assert(r and r.ok, "failed: " .. table.concat({ ... }, " ") .. "\n" .. (r and r.stderr or ""))
  return r.stdout
end

-- Fixtures: a Git project with a worktree, a JJ project with a workspace,
-- and a repository two levels down that roots must not list.
local root = tmp .. "/code"
sh(nil, "mkdir", "-p", root .. "/app", root .. "/deep/nested")
sh(root .. "/app", "git", "init", "-q", "-b", "main")
sh(root .. "/app", "git", "commit", "-q", "--allow-empty", "-m", "init")
sh(root .. "/app", "git", "worktree", "add", "-q", "-b", "old", root .. "/app.worktrees/old")
sh(root .. "/deep/nested", "git", "init", "-q")
sh(root, "jj", "git", "init", "lib")
sh(root .. "/lib", "jj", "workspace", "add", "--name", "side", root .. "/lib.ws")

-- Stand-ins for the prompts and the server API.
local answers, calls, queued, pwd, servers = {}, {}, {}, nil, {}
local function answer(t)
  local a = table.remove(answers, 1)
  assert(a ~= nil, "unexpected prompt: " .. t.title)
  if type(a) == "function" then return a(t) end
  return a
end
local function fake(where, method, args)
  calls[#calls + 1] = { where = where, method = method, args = args }
  if method == "session.list" then
    return { sessions = { { label = "AI DEV ENV", session_id = "session:1" } } }
  elseif method == "session.new_window" then
    return { window_id = "window:new" }
  elseif method == "session.create" then
    return { session_id = "session:2", initial_windows = { { window_id = "window:first" } } }
  end
  return {}
end

rex.ui = { pick = answer, input = answer }
rex.servers = function() return servers end
rex.call = function(method, args) return fake("home", method, args) end
rex.block = { call = function() return pwd and { pwd = "file://host" .. pwd:gsub(" ", "%%20") } end }
rex.client = { queue = function(name, args) queued[#queued + 1] = { name = name, args = args } end }

local P = dofile(here .. "/lua/rex-worktrees.lua").setup{ roots = { root }, cloneRoot = tmp .. "/clones" }
local I = P._internal
rex.server = function(label)
  return { call = function(method, args)
    if method == "client.action" then
      assert(args.action == "worktrees_data")
      return { result = rex.json.encode(I.handle(rex.json.decode(args.args.request))) }
    end
    return fake(label, method, args)
  end }
end

local function last_window()
  for i = #calls, 1, -1 do
    local c = calls[i]
    if c.method == "session.new_window" then return c, c.args.layout.block.options end
    if c.method == "session.create" then return c, c.args.initial_windows[1].layout.block.options end
  end
end

-- run_tab runs the command a tab was opened with, as the terminal would.
local function run_tab(options)
  sh(options.cwd, unpack(options.command))
end

local function go(dir, ctx)
  calls, queued, pwd = {}, {}, dir
  I.open_worktree(ctx or { session_id = "session:1", block_id = "block:1" })
end

-- Projects: one level down, no worktrees, workspaces, or nested repositories.
local names = {}
for _, p in ipairs(I.handle({ op = "projects" }).projects) do names[#names + 1] = p.name end
assert(table.concat(names, ",") == "app,lib", "projects: " .. table.concat(names, ","))

-- Detection from inside a worktree names the main checkout as the project.
local repo = I.handle({ op = "repo", dir = root .. "/app.worktrees/old" })
assert(repo.vcs == "git" and repo.project == root .. "/app" and repo.checkout == root .. "/app.worktrees/old", "git repo")
assert(repo.worktreeRoot == root .. "/app.worktrees")
repo = I.handle({ op = "repo", dir = root .. "/lib.ws" })
assert(repo.vcs == "jj" and repo.project == root .. "/lib" and repo.checkout == root .. "/lib.ws", "jj repo")
assert(I.handle({ op = "repo", dir = tmp }).project == nil, "not a repo")

-- The first prompt: main checkout labelled as such, no ids, current marked.
answers = { function(t)
  assert(t.title == "app · " .. I.handle({ op = "info" }).host, "title: " .. t.title)
  assert(t.items[1].title == "Main checkout" and t.items[1].subtitle:find("^main · "), "main row")
  assert(t.items[2].title == "old" and t.items[2].detail == "current", "worktree row")
  assert(t.items[3].title == "New worktree…")
  assert(t.items[#t.items].title == "Session: AI DEV ENV")
  for _, item in ipairs(t.items) do
    assert(not (item.subtitle or ""):find("session:"), "no ids")
  end
  return "open:" .. root .. "/app"
end }
go(root .. "/app.worktrees/old")
local c, options = last_window()
assert(c.method == "session.new_window" and c.args.session_id == "session:1", "opens in current session")
assert(options.cwd == root .. "/app" and options.command == nil)
assert(#queued == 0, "same session needs no switch")

-- Typing a name creates a worktree from the current checkout in one step.
answers = { { text = "feat/one" } }
go(root .. "/app.worktrees/old")
c, options = last_window()
run_tab(options)
assert(sh(root .. "/app.worktrees/feat-one", "git", "branch", "--show-current") == "feat/one\n", "worktree made")

-- New worktree… with an existing branch skips the start prompt.
sh(root .. "/app", "git", "branch", "kept")
answers = { "new", "kept" }
go(root .. "/app")
c, options = last_window()
run_tab(options)
assert(sh(root .. "/app.worktrees/kept", "git", "branch", "--show-current") == "kept\n", "existing branch")

-- JJ: New workspace… asks for a start.
answers = { function(t)
  assert(t.items[1].title == "Main checkout" and t.items[2].title == "side")
  return "new"
end, "fresh", function(t)
  assert(t.items[1].id == "@" and t.items[2].id == "trunk()", "jj bases")
  return "trunk()"
end }
go(root .. "/lib")
c, options = last_window()
run_tab(options)
assert(sh(root .. "/lib", "jj", "workspace", "list"):find("fresh:"), "jj workspace made")

-- A typed URL clones into the clone root, in the chosen session.
answers = { "session", { text = "Scratch" }, { text = "https://example.com/acme/tool.git" } }
go(root .. "/app")
c, options = last_window()
assert(c.method == "session.create" and c.args.label == "Scratch", "new session by name")
assert(options.command[#options.command] == tmp .. "/clones/tool", "clone destination")
assert(queued[1].name == "session.select" and queued[1].args.session_id == "session:2", "switches")

-- Another machine: the project carries over by name, and calls go there.
servers = { "Other" }
answers = { "machine", "Other", function(t)
  assert(t.title == "app · Other", "title: " .. t.title)
  return "open:" .. root .. "/app"
end }
go(root .. "/app")
c = last_window()
assert(c.where == "Other" and c.args.session_id == "session:1", "remote session by name")

-- Escape at the first prompt does nothing.
answers = { function() return nil, "cancelled" end }
go(root .. "/app")
assert(last_window() == nil, "cancel opens nothing")

sh(nil, "rm", "-rf", tmp)
return "ok"
