-- Checks Rift workspace pickers, branch mapping, removal safety and Rex
-- session handling against fake_rex.lua.

local here = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path

local t = require("helper")
local fake = require("fake_rex").install()

local SOURCE = "/src/app"
local FIX = "/src/.rifts/app/fix"
local NESTED = "/src/.rifts/app/nested"
local BETA = "/src/beta"
local PROJECTS = "/src/projects"
local ctx = { origin = "key", session_id = "session:here", block_id = "block:focused" }

local function add_workspace(path, parent)
  fake.dirs[path] = true
  fake.files[path .. "/.rift"] = true
  fake.tree_parent[path] = parent
  fake.tree_children[parent] = fake.tree_children[parent] or {}
  fake.tree_children[parent][#fake.tree_children[parent] + 1] = path
  fake.tree_children[path] = fake.tree_children[path] or {}
end

local function setup_model(opts)
  opts = opts or {}
  fake.tree_children = {}
  fake.tree_parent = {}
  fake.created = {}
  fake.removed = {}
  fake.statuses = opts.statuses or {}
  fake.heads = opts.heads or {}
  fake.refs = opts.refs or {}
  fake.known_commits = opts.known_commits or { abc123 = true }
  fake.existing_branches = opts.existing_branches or {}
  fake.dir_missing = {}
  fake.files = {}
  fake.dirs = {}

  fake.dirs[SOURCE] = true
  fake.files[SOURCE .. "/.rift"] = true
  fake.tree_children[SOURCE] = {}
  if opts.workspaces ~= false then
    if opts.nested then
      add_workspace(FIX, SOURCE)
      add_workspace(NESTED, FIX)
    else
      add_workspace(FIX, SOURCE)
    end
  end
  if opts.projects then
    fake.dirs[PROJECTS] = true
    fake.dirs[PROJECTS .. "/alpha"] = true
    fake.files[PROJECTS .. "/alpha/.rift"] = true
    fake.dirs[PROJECTS .. "/beta"] = true
    fake.project_dirs = PROJECTS .. "/alpha\n" .. PROJECTS .. "/beta\n"
    fake.git_roots[PROJECTS] = nil
    fake.git_roots[PROJECTS .. "/alpha"] = PROJECTS .. "/alpha"
    fake.git_roots[PROJECTS .. "/beta"] = PROJECTS .. "/beta"
    if opts.workspaces ~= false then
      fake.tree_children[SOURCE] = {}
      fake.tree_parent[FIX] = PROJECTS .. "/alpha"
      fake.tree_children[PROJECTS .. "/alpha"] = { FIX }
    end
  end
  if opts.beta_repo then
    fake.dirs[BETA] = true
    fake.git_roots[BETA] = BETA
  end
end

local function make_git_handler()
  return function(command, opts)
    local path, sub = command[3], command[4]
    if command[2] == "-C" and sub == "rev-parse" and command[5] == "--show-toplevel" then
      local root = fake.git_roots[path]
      return { ok = root ~= nil, code = root and 0 or 128,
        stdout = root and (root .. "\n") or "", stderr = root and "" or "not a git repository" }
    end
    if command[2] == "-C" and sub == "status" then
      return { ok = true, code = 0, stdout = fake.statuses[path] or "", stderr = "" }
    end
    if command[2] == "-C" and sub == "rev-parse" and command[5] == "--verify" and command[6] == "HEAD" then
      local head = fake.heads[path] or "abc123"
      return { ok = true, code = 0, stdout = head .. "\n", stderr = "" }
    end
    if command[2] == "-C" and sub == "for-each-ref" then
      local refs = fake.refs[path] or {}
      return { ok = true, code = 0,
        stdout = table.concat(refs, "\n") .. (#refs > 0 and "\n" or ""), stderr = "" }
    end
    if command[2] == "-C" and sub == "cat-file" then
      local sha = command[6] or ""
      sha = sha:gsub("%^%{commit}$", "")
      if fake.known_commits[sha] then
        return { ok = true, code = 0, stdout = "", stderr = "" }
      end
      return { ok = false, code = 128, stdout = "", stderr = "Not a valid object name" }
    end
    if command[2] == "-C" and sub == "show-ref" then
      local ref = command[#command]
      local slug = ref:match("refs/heads/(.+)$")
      local branches = fake.existing_branches[path] or {}
      if branches[slug] then return { ok = true, code = 0, stdout = "", stderr = "" } end
      return { ok = false, code = 1, stdout = "", stderr = "" }
    end
    if command[2] == "-C" and sub == "switch" then
      return { ok = true, code = 0, stdout = "", stderr = "" }
    end
    return { ok = true, code = 0, stdout = "", stderr = "" }
  end
end

local function make_rift_handler()
  return function(command, opts)
    local sub = command[2]
    local cwd = opts and opts.cwd
    if sub == "list" then
      local children = fake.tree_children[cwd] or {}
      return { ok = true, code = 0,
        stdout = table.concat(children, "\n") .. (#children > 0 and "\n" or ""), stderr = "" }
    end
    if sub == "ancestors" then
      local lines, parent = {}, fake.tree_parent[cwd]
      while parent do
        lines[#lines + 1] = parent
        parent = fake.tree_parent[parent]
      end
      return { ok = true, code = 0,
        stdout = table.concat(lines, "\n") .. (#lines > 0 and "\n" or ""), stderr = "" }
    end
    if sub == "create" then
      local name
      for i = 3, #command do
        if command[i] == "--name" then name = command[i + 1] end
      end
      local dest = "/src/.rifts/app/" .. name
      if fake.dir_missing[dest] then
        return { ok = false, code = 1, stdout = "", stderr = "create failed" }
      end
      local parent = (cwd == SOURCE and SOURCE) or cwd
      fake.dirs[dest] = true
      fake.files[dest .. "/.rift"] = true
      fake.tree_parent[dest] = parent
      fake.tree_children[parent] = fake.tree_children[parent] or {}
      fake.tree_children[parent][#fake.tree_children[parent] + 1] = dest
      fake.tree_children[dest] = {}
      fake.created[#fake.created + 1] = { name = name, cwd = cwd, path = dest }
      return { ok = true, code = 0, stdout = dest .. "\n", stderr = "" }
    end
    if sub == "remove" then
      local target = command[#command]
      local function remove_tree(path)
        fake.dirs[path] = false
        fake.files[path .. "/.rift"] = false
        for _, child in ipairs(fake.tree_children[path] or {}) do remove_tree(child) end
        fake.tree_children[path] = nil
      end
      local parent = fake.tree_parent[target]
      remove_tree(target)
      if parent and fake.tree_children[parent] then
        for i = #fake.tree_children[parent], 1, -1 do
          if fake.tree_children[parent][i] == target then
            table.remove(fake.tree_children[parent], i)
          end
        end
      end
      fake.removed[#fake.removed + 1] = { path = target, cwd = cwd }
      return { ok = true, code = 0, stdout = "", stderr = "" }
    end
    return { ok = true, code = 0, stdout = "", stderr = "" }
  end
end

local function fresh(opts, model)
  fake:reset()
  setup_model(model)
  fake.cwd = SOURCE
  fake.git_handler = make_git_handler()
  fake.rift_handler = make_rift_handler()
  local M = t.load_plugin(opts or {})
  ctx.session_id = fake:add_session("app")
  return M
end

local function exec_with(subcommand)
  local found = {}
  for _, call in ipairs(fake:calls_to("exec")) do
    local argv = call.args.argv
    if argv[1] == "git" then
      for _, arg in ipairs(argv) do
        if arg == subcommand then found[#found + 1] = argv end
      end
    end
  end
  return found
end

local function rift_calls(sub)
  local found = {}
  for _, call in ipairs(fake:calls_to("exec")) do
    local argv = call.args.argv
    if argv[1] == "rift" and argv[2] == sub then found[#found + 1] = call end
  end
  return found
end

--------------------------------------------------------------------------------
t.section("actions and options")
--------------------------------------------------------------------------------

do
  local M = fresh()
  t.check("registers the prototype actions",
    fake.actions.rift ~= nil and fake.actions.rift_project ~= nil
      and fake.actions.rift_remove ~= nil and fake.actions.rift_go ~= nil
      and fake.actions.rift_close ~= nil)
  t.check("actions are categorized under Rift",
    fake.actions.rift.category == "Rift" and fake.actions.rift_remove.category == "Rift")
  t.check("rift_go exposes path/from/branch/main args",
    fake.actions.rift_go.args.path == "string" and fake.actions.rift_go.args.main == "string?")
  t.check("setup returns the module", type(M.open) == "function" and M.version ~= nil)
  fake.pick_answers = { { reason = "cancelled" } }
  M.open(ctx)
  t.check("cancellation creates nothing",
    #fake.created == 0 and #exec_with("switch") == 0 and #fake.removed == 0)
  M.setup({ nope = 1 })
  local warned = false
  for _, message in ipairs(fake:warnings()) do
    if message:find("ignoring unknown option nope", 1, true) then warned = true end
  end
  t.check("unknown setup options are warned about", warned)
end

--------------------------------------------------------------------------------
t.section("picker lists source and workspaces")
--------------------------------------------------------------------------------

do
  local M = fresh()
  fake.pick_answers = { FIX }
  local result = fake.actions.rift.run(ctx, {})
  local prompt = fake.ui_picks[1]
  t.check("uses a searchable native picker with allow_other",
    prompt ~= nil and prompt.title == "Rift: switch or create" and prompt.allow_other == true)
  local source_item, fix_item
  for _, item in ipairs(prompt and prompt.items or {}) do
    if item.id == SOURCE then source_item = item end
    if item.id == FIX then fix_item = item end
  end
  t.check("offers source and child workspace with paths as subtitles",
    source_item ~= nil and source_item.title == "source"
      and fix_item ~= nil and fix_item.title == "fix" and fix_item.subtitle == FIX)
  local lists = rift_calls("list")
  t.check("lists workspaces through Rift in the focused repo",
    #lists >= 1 and lists[1].args.opts.cwd == SOURCE)
  t.check("opens the workspace session and adopts the source session",
    result ~= nil and result.created == true and result.path == FIX)
  local labels = fake:labels()
  t.check("names the new session after the workspace",
    #labels == 2 and labels[2] == "fix")
  local lines = fake:registry_lines()
  local adopted, owned = false, false
  for _, line in ipairs(lines) do
    if line:find(SOURCE .. "\t" .. ctx.session_id .. "\t\tadopted", 1, true) then adopted = true end
    if line:find(FIX .. "\t" .. result.session_id, 1, true) then owned = true end
  end
  t.check("records both adopted source session and new workspace session",
    adopted and owned, table.concat(lines, " | "))
  t.check("selects the new session in the app",
    #fake:selected() >= 1 and fake:selected()[#fake:selected()] == result.session_id)
  t.check("does not create branches when only picking an existing workspace",
    #exec_with("switch") == 0)
end

--------------------------------------------------------------------------------
t.section("typed name creates snapshot and branch")
--------------------------------------------------------------------------------

do
  local M = fresh()
  fake.pick_answers = { { text = "Fix Login" } }
  local result = M.open(ctx)
  local create = rift_calls("create")[1]
  local argv = create and create.args.argv or {}
  local has_name, has_no_hooks
  for i = 1, #argv do
    if argv[i] == "--name" and argv[i + 1] == "fix-login" then has_name = true end
    if argv[i] == "--no-hooks" then has_no_hooks = true end
  end
  t.check("calls rift create with a slug and --no-hooks in the source cwd",
    has_name and has_no_hooks and create.args.opts.cwd == SOURCE)
  local switch
  for _, call in ipairs(fake:calls_to("exec")) do
    local a = call.args.argv
    if a[1] == "git" and a[2] == "-C" and a[3] == "/src/.rifts/app/fix-login"
        and a[4] == "switch" then
      switch = a
    end
  end
  t.check("attaches a new branch named after the workspace in the copy",
    switch ~= nil and switch[5] == "-c" and switch[6] == "fix-login")
  t.check("returns the created workspace path and opens its session",
    result ~= nil and result.path == "/src/.rifts/app/fix-login" and result.created == true)
end

do
  local M = fresh(nil, { existing_branches = { ["/src/.rifts/app/main"] = { main = true } } })
  fake.pick_answers = { { text = "Main" } }
  local result = M.open(ctx)
  local switch
  for _, call in ipairs(fake:calls_to("exec")) do
    local a = call.args.argv
    if a[1] == "git" and a[2] == "-C" and a[3] == "/src/.rifts/app/main"
        and a[4] == "switch" then
      switch = a
    end
  end
  t.check("switches to an existing branch instead of recreating it",
    switch ~= nil and switch[5] == "main" and switch[6] == nil and result.path == "/src/.rifts/app/main")
end

do
  local M = fresh()
  fake.pick_answers = { { text = "???" } }
  local err = t.error_of(M.open, ctx)
  t.check("invalid typed workspace names are refused",
    err ~= nil and err:find("valid workspace name", 1, true) ~= nil and #fake.created == 0)
end

do
  local M = fresh()
  fake.cwd = FIX
  fake.pick_answers = { { text = "Nested" } }
  local result = M.open(ctx)
  local create = rift_calls("create")[1]
  t.check("creating from inside a workspace snapshots that workspace",
    create ~= nil and create.args.opts.cwd == FIX
      and result ~= nil and result.path == "/src/.rifts/app/nested")
end

--------------------------------------------------------------------------------
t.section("project picker")
--------------------------------------------------------------------------------

do
  local M = fresh({ project_roots = { PROJECTS } }, { projects = true, beta_repo = true })
  fake.cwd = BETA
  fake.pick_answers = { PROJECTS .. "/alpha", FIX }
  local result = fake.actions.rift_project.run(ctx, {})
  local first, second = fake.ui_picks[1], fake.ui_picks[2]
  local alpha, beta
  for _, item in ipairs(first and first.items or {}) do
    if item.id == PROJECTS .. "/alpha" then alpha = item end
    if item.id == PROJECTS .. "/beta" then beta = item end
  end
  t.check("offers repositories from configured project roots",
    first ~= nil and first.title == "Project: choose a repository"
      and alpha ~= nil and beta ~= nil)
  t.check("then picks a workspace in the chosen initialized repository",
    second ~= nil and second.title == "Rift: switch or create"
      and result ~= nil and result.path == FIX)
end

do
  local M = fresh({ project_roots = { PROJECTS } }, { projects = true })
  fake.cwd = BETA
  fake.pick_answers = { PROJECTS .. "/beta" }
  local err = t.error_of(M.open_project, ctx)
  t.check("uninitialized repositories get an explicit rift init message",
    err ~= nil and err:find("Rift is not initialized in", 1, true) ~= nil
      and err:find("rift init", 1, true) ~= nil)
end

do
  local M = fresh({ project_roots = { PROJECTS } }, { projects = true })
  fake.cwd = BETA
  fake.pick_answers = { { reason = "cancelled" } }
  local result = M.open_project(ctx)
  t.check("project picker cancellation creates nothing",
    result == nil and #fake.created == 0)
end

--------------------------------------------------------------------------------
t.section("uninitialized repo and missing cwd")
--------------------------------------------------------------------------------

do
  local M = fresh(nil, { beta_repo = true })
  fake.cwd = BETA
  local err = t.error_of(M.open, ctx)
  t.check("uninitialized focused repo is refused with rift init guidance",
    err ~= nil and err:find("Rift is not initialized in " .. BETA, 1, true) ~= nil
      and err:find("rift init", 1, true) ~= nil)
end

do
  local M = fresh()
  fake.cwd = nil
  local err = t.error_of(M.open, ctx)
  t.check("unknown focused terminal cwd is refused",
    err ~= nil and err:find("can't tell the working directory", 1, true) ~= nil)
end

--------------------------------------------------------------------------------
t.section("removal safety")
--------------------------------------------------------------------------------

do
  local M = fresh(nil, { workspaces = false })
  local result = M.open_remove(ctx)
  t.check("no workspaces means nothing removable", result ~= nil and result.removed == false
    and result.reason == "no_workspaces" and #fake.ui_picks == 0)
end

do
  local M = fresh()
  fake.statuses[FIX] = " M app.txt\n"
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("dirty workspace removal is refused before rift remove",
    err ~= nil and err:find("uncommitted changes", 1, true) ~= nil and #fake.removed == 0
      and fake.dirs[FIX] == true)
  t.check("source checkout is never offered for removal",
    (function()
      for _, item in ipairs(fake.ui_picks[1] and fake.ui_picks[1].items or {}) do
        if item.id == SOURCE then return false end
      end
      return true
    end)())
end

do
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" }, known_commits = { abc123 = true } })
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("HEAD commit absent from the source repo is refused",
    err ~= nil and err:find("HEAD commit deadbeef is not in", 1, true) ~= nil
      and err:find(SOURCE, 1, true) ~= nil and #fake.removed == 0)
end

do
  local M = fresh(nil, { refs = { [FIX] = { "cafe123" } }, known_commits = { abc123 = true } })
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("branch tip absent from the source repo is refused",
    err ~= nil and err:find("branch tip cafe123 is not in", 1, true) ~= nil
      and #fake.removed == 0)
end

do
  local M = fresh(nil, { nested = true, statuses = { [NESTED] = "?? secret.txt\n" } })
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("dirty descendant refuses parent removal",
    err ~= nil and err:find("uncommitted changes", 1, true) ~= nil
      and err:find(NESTED, 1, true) ~= nil and #fake.removed == 0)
end

do
  local M = fresh(nil, { nested = true, statuses = {
    [FIX] = "?? .rift\n",
    [NESTED] = "?? .rift\n",
  } })
  fake.pick_answers = { FIX, "remove" }
  local result = M.open_remove(ctx)
  local confirm = fake.ui_picks[2]
  local remove_item = confirm and confirm.items[2]
  t.check("confirmation mentions descendant workspaces moved to trash",
    remove_item ~= nil and remove_item.subtitle:find("1 child workspace", 1, true) ~= nil)
  t.check("clean subtree moves to Rift trash without hooks",
    result ~= nil and result.removed == true
      and #fake.removed == 1 and fake.removed[1].path == FIX
      and fake.removed[1].cwd == SOURCE)
  local argv = rift_calls("remove")[1] and rift_calls("remove")[1].args.argv or {}
  local no_hooks = false
  for _, arg in ipairs(argv) do if arg == "--no-hooks" then no_hooks = true end end
  t.check("removal never calls rift gc and suppresses hooks",
    no_hooks and #rift_calls("gc") == 0
      and result.workspaces ~= nil and #result.workspaces == 2)
  t.check("both workspace directories are gone afterwards",
    fake.dirs[FIX] == false and fake.dirs[NESTED] == false)
end

do
  local M = fresh()
  fake.pick_answers = { FIX, { reason = "cancelled" } }
  local result = M.open_remove(ctx)
  t.check("cancelled confirmation removes nothing",
    result == nil and #fake.removed == 0 and fake.dirs[FIX] == true)
end

--------------------------------------------------------------------------------
t.section("session lifecycle")
--------------------------------------------------------------------------------

do
  local M = fresh()
  local first = M.go(ctx, FIX, { from = SOURCE, main = SOURCE })
  local second = M.go(ctx, FIX, { from = SOURCE, main = SOURCE })
  t.check("reuses the session remembered for a workspace",
    first.created == true and second.created == false
      and second.session_id == first.session_id and #fake.sessions == 2)
end

do
  local M = fresh()
  fake.cwd = FIX
  local existing = fake:add_session("existing")
  ctx.session_id = existing
  fake.pick_answers = { FIX }
  local result = M.open(ctx)
  t.check("adopts the session a picker is used from for its workspace",
    result ~= nil and result.created == false and result.session_id == existing
      and #fake.sessions == 2)
  local line
  for _, candidate in ipairs(fake:registry_lines()) do
    if candidate:find(FIX .. "\t" .. existing, 1, true) then line = candidate end
  end
  t.check("marks an adopted session in the registry",
    line ~= nil and line:find("\tadopted", 1, true) ~= nil)
end

do
  local M = fresh()
  local main = fake:add_session("app")
  local sid = main
  ctx.session_id = sid
  local opened = M.go(ctx, FIX, { from = SOURCE, main = SOURCE })
  fake.pick_answers = { FIX, "remove" }
  local result = M.open_remove(ctx)
  t.check("removing a workspace closes its Rex session",
    result ~= nil and result.removed == true and result.session_closed == true
      and fake:session(opened.session_id) == nil)
  t.check("the triggering session survives removal",
    fake:session(main) ~= nil)
end

do
  local M = fresh()
  local adopted_id = fake:add_session("adopted")
  ctx.session_id = adopted_id
  M.go(ctx, FIX, { from = FIX, main = SOURCE })
  local closed = M.close(ctx, FIX, SOURCE)
  t.check("closing an adopted workspace session forgets it without destroying it",
    closed.closed == false and fake:session(adopted_id) ~= nil)
end

t.done(function() fake:cleanup() end)
