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
  fake.branches = opts.branches or { [SOURCE] = "main", [FIX] = "fix" }
  fake.source_branches = opts.source_branches or {}
  fake.worktrees = opts.worktrees or {}
  fake.pushes = {}
  fake.is_ancestor = opts.is_ancestor or false
  fake.push_fails = opts.push_fails or false
  fake.push_nonff = opts.push_nonff or false
  fake.push_noop = opts.push_noop or false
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
    if command[2] == "-C" and sub == "worktree" and command[5] == "list" then
      -- git lists the main worktree first, then every linked one; a linked
      -- worktree whose directory is gone carries a `prunable` line.
      local head = fake.heads[path] or "abc123"
      local own = fake.branches[path]
      local blocks = { "worktree " .. path .. "\nHEAD " .. head .. "\n"
        .. (own and ("branch refs/heads/" .. own .. "\n") or "detached\n") }
      for _, block in ipairs(fake.worktrees[path] or {}) do blocks[#blocks + 1] = block end
      return { ok = true, code = 0, stdout = table.concat(blocks, "\n"), stderr = "" }
    end
    if command[2] == "-C" and sub == "symbolic-ref" then
      local branch = fake.branches[path]
      if branch == nil then return { ok = false, code = 1, stdout = "", stderr = "" } end
      return { ok = true, code = 0, stdout = branch .. "\n", stderr = "" }
    end
    if command[2] == "-C" and sub == "check-ref-format" then
      local name = command[#command] or ""
      local ok = name ~= "" and name:sub(1, 1) ~= "-"
        and not name:find("[%s~%^:?%*%[]") and not name:find("..", 1, true)
        and not name:find("@{", 1, true) and name:sub(-1) ~= "/"
        and not name:find("//", 1, true)
      return { ok = ok, code = ok and 0 or 128, stdout = ok and (name .. "\n") or "",
        stderr = ok and "" or "fatal: invalid branch name" }
    end
    if command[2] == "-C" and sub == "rev-parse" and command[5] == "--verify"
      and command[6] == "--quiet" then
      local branch = (command[7] or ""):match("^refs/heads/(.+)$")
      local tip = branch and fake.source_branches[branch]
      if tip then return { ok = true, code = 0, stdout = tip .. "\n", stderr = "" } end
      return { ok = false, code = 1, stdout = "", stderr = "" }
    end
    if command[2] == "-C" and sub == "merge-base" then
      return { ok = fake.is_ancestor, code = fake.is_ancestor and 0 or 1, stdout = "", stderr = "" }
    end
    if command[2] == "-C" and sub == "push" then
      local branch = (command[#command] or ""):match("^HEAD:refs/heads/(.+)$")
      fake.pushes[#fake.pushes + 1] = { path = path, source = command[5], branch = branch }
      if fake.push_fails then
        return { ok = false, code = 1, stdout = "",
          stderr = "! [remote rejected] HEAD -> " .. tostring(branch) .. " (pre-receive hook declined)" }
      end
      if fake.push_nonff then
        return { ok = false, code = 1, stdout = "",
          stderr = "! [rejected]        HEAD -> " .. tostring(branch) .. " (non-fast-forward)" }
      end
      if branch and not fake.push_noop then
        fake.source_branches[branch] = fake.heads[path] or "abc123"
      end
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
      and fake.actions.rift_close ~= nil and fake.actions.rift_export ~= nil)
  t.check("rift_export exposes path and an optional branch",
    fake.actions.rift_export.args.path == "string"
      and fake.actions.rift_export.args.branch == "string?")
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
  t.check("the reachability refusal names the action that fixes it",
    err ~= nil and err:find("rex do rift_export path=" .. FIX, 1, true) ~= nil
      and err:find("push and fetch", 1, true) == nil)
end

do
  local M = fresh(nil, { refs = { [FIX] = { "cafe123" } }, known_commits = { abc123 = true } })
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("branch tip absent from the source repo is refused",
    err ~= nil and err:find("branch tip cafe123 is not in", 1, true) ~= nil
      and #fake.removed == 0)
  t.check("a missing branch tip is refused with the same export advice",
    err ~= nil and err:find("rex do rift_export path=" .. FIX, 1, true) ~= nil)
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

do
  -- Rift's copy filter omits dist/, target/, build/ … even when tracked, so the
  -- copy shows deletions the user never made. Committing them would record the
  -- removal, so the refusal must point at restoring instead.
  local M = fresh()
  fake.statuses[FIX] = " D dist/bundle.js\n D target/debug/app\n"
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("files omitted by the copy filter refuse removal with a restore hint",
    err ~= nil and err:find("copy filter", 1, true) ~= nil
      and err:find("checkout -- .", 1, true) ~= nil
      and err:find("stash", 1, true) == nil and #fake.removed == 0)
  t.check("the filter refusal leaves a deliberate deletion a way forward",
    err ~= nil and err:find("deleted them yourself", 1, true) ~= nil)
  t.check("the filter refusal names the missing file",
    err ~= nil and err:find("dist/bundle.js", 1, true) ~= nil)
end

do
  local M = fresh()
  fake.statuses[FIX] = " M src/app.ts\n"
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("real edits refuse removal with a stash hint",
    err ~= nil and err:find("uncommitted changes", 1, true) ~= nil
      and err:find("stash", 1, true) ~= nil and #fake.removed == 0)
end

do
  local M = fresh()
  fake.statuses[FIX] = " D dist/bundle.js\n M src/app.ts\n"
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("a deletion mixed with an edit keeps the stash advice",
    err ~= nil and err:find("uncommitted changes", 1, true) ~= nil
      and err:find("copy filter", 1, true) == nil and #fake.removed == 0)
end

do
  -- A staged deletion is the user's own action; restoring would not undo it.
  local M = fresh()
  fake.statuses[FIX] = "D  dist/bundle.js\n"
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("a staged deletion keeps the stash advice",
    err ~= nil and err:find("stash", 1, true) ~= nil
      and err:find("copy filter", 1, true) == nil and #fake.removed == 0)
end

do
  -- A child line this plugin cannot track would drop its whole subtree from the
  -- audit while `rift remove` still trashed it, so it has to fail loudly.
  local M = fresh()
  local base = fake.rift_handler
  fake.rift_handler = function(command, opts)
    if command[2] == "list" and (opts and opts.cwd) == SOURCE then
      return { ok = true, code = 0, stdout = "relative/child\n", stderr = "" }
    end
    return base(command, opts)
  end
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("rift list output this plugin cannot track is an error, not a skip",
    err ~= nil and err:find("cannot track", 1, true) ~= nil and #fake.removed == 0)
end

do
  -- Rift trashes the real subtree, so an audit that could not see all of it
  -- must refuse: the chain below is cut at level 16, and the chosen workspace
  -- contains that cut.
  local M = fresh()
  local parent = SOURCE
  local chosen
  for level = 1, 17 do
    local path = "/src/.rifts/app/level" .. level
    add_workspace(path, parent)
    if level == 1 then chosen = path end
    parent = path
  end
  fake.pick_answers = { chosen, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  t.check("a subtree deeper than the audit refuses removal",
    err ~= nil and err:find("deeper than 16", 1, true) ~= nil and #fake.removed == 0)
end

do
  -- A deep branch elsewhere in the source says nothing about this workspace;
  -- refusing here would make every sibling unremovable from Rex.
  local M = fresh()
  local parent = SOURCE
  for level = 1, 17 do
    local path = "/src/.rifts/app/level" .. level
    add_workspace(path, parent)
    parent = path
  end
  fake.pick_answers = { FIX, "remove" }
  local ok, result = pcall(M.open_remove, ctx)
  t.check("a deep branch outside the chosen workspace does not block removal",
    ok and result ~= nil and result.removed == true and #fake.removed == 1
      and fake.removed[1].path == FIX,
    not ok and tostring(result) or nil)
end

do
  local M = fresh()
  local deepest = SOURCE
  for level = 1, 16 do
    local path = "/src/.rifts/app/level" .. level
    add_workspace(path, deepest)
    deepest = path
  end
  fake.pick_answers = { deepest, "remove" }
  local ok, result = pcall(M.open_remove, ctx)
  t.check("a sixteen-deep tree still removes its leaf",
    ok and result ~= nil and result.removed == true and #fake.removed == 1
      and fake.removed[1].path == deepest,
    not ok and tostring(result) or nil)
end

--------------------------------------------------------------------------------
t.section("export to the source repository")
--------------------------------------------------------------------------------

do
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" } })
  local ok, result = pcall(M.export, ctx, FIX)
  local detail = (not ok) and tostring(result) or nil
  if not ok then result = nil end
  local push = fake.pushes[1] or {}
  t.check("a branch the source does not have is pushed there as a branch",
    result ~= nil and result.exported == true and result.branch == "fix"
      and result.commit == "deadbeef" and result.source == SOURCE, detail)
  t.check("the push names the source repository, not a remote",
    #fake.pushes == 1 and push.source == SOURCE and push.branch == "fix"
      and push.path == FIX, detail)
  t.check("the source really ends up with the branch at that commit",
    fake.source_branches.fix == "deadbeef", detail)
end

do
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" },
    source_branches = { fix = "deadbeef" } })
  local ok, result = pcall(M.export, ctx, FIX)
  local detail = (not ok) and tostring(result) or nil
  if not ok then result = nil end
  t.check("an already-exported branch is reported as unchanged and not pushed again",
    result ~= nil and result.exported == false and result.reason == "unchanged"
      and #fake.pushes == 0, detail)
end

do
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" },
    known_commits = { abc123 = true, aaa111 = true },
    source_branches = { fix = "aaa111" }, is_ancestor = true })
  local ok, result = pcall(M.export, ctx, FIX)
  local detail = (not ok) and tostring(result) or nil
  if not ok then result = nil end
  t.check("a second export after more commits fast-forwards the source branch",
    result ~= nil and result.exported == true and #fake.pushes == 1
      and fake.source_branches.fix == "deadbeef", detail)
end

do
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" },
    known_commits = { abc123 = true, aaa111 = true },
    source_branches = { fix = "aaa111" }, is_ancestor = false })
  local err = t.error_of(M.export, ctx, FIX)
  t.check("a diverged source branch is refused instead of force-pushed",
    err ~= nil and err:find("not an ancestor", 1, true) ~= nil
      and err:find("aaa111", 1, true) ~= nil and #fake.pushes == 0)
end

do
  local M = fresh()
  fake.statuses[FIX] = " M app.txt\n"
  local err = t.error_of(M.export, ctx, FIX)
  t.check("uncommitted work refuses export with a commit hint",
    err ~= nil and err:find("uncommitted changes", 1, true) ~= nil
      and err:find("Commit it first", 1, true) ~= nil and #fake.pushes == 0)
end

do
  local M = fresh()
  fake.statuses[FIX] = " D dist/bundle.js\n"
  local err = t.error_of(M.export, ctx, FIX)
  t.check("files omitted by the copy filter refuse export with the restore hint",
    err ~= nil and err:find("checkout -- .", 1, true) ~= nil
      and err:find("dist/bundle.js", 1, true) ~= nil and #fake.pushes == 0)
end

do
  local M = fresh(nil, { branches = { [SOURCE] = "main" } })
  local err = t.error_of(M.export, ctx, FIX)
  t.check("a detached copy is refused with the command that names a branch",
    err ~= nil and err:find("detached", 1, true) ~= nil
      and err:find("switch -c", 1, true) ~= nil and #fake.pushes == 0)
end

do
  local M = fresh(nil, { branches = { [SOURCE] = "main" }, heads = { [FIX] = "deadbeef" } })
  local ok, result = pcall(M.export, ctx, FIX, { branch = "task/one" })
  local detail = (not ok) and tostring(result) or nil
  if not ok then result = nil end
  t.check("an explicit branch name exports a detached copy",
    result ~= nil and result.exported == true and result.branch == "task/one"
      and fake.source_branches["task/one"] == "deadbeef", detail)
end

do
  local M = fresh()
  local err = t.error_of(M.export, ctx, FIX, { branch = "bad name" })
  t.check("an unusable branch name is refused before any push",
    err ~= nil and err:find("not a usable branch name", 1, true) ~= nil and #fake.pushes == 0)
end

do
  local M = fresh()
  local err = t.error_of(M.export, ctx, SOURCE)
  t.check("the source repository itself is refused with a git hint",
    err ~= nil and err:find("is the source repository", 1, true) ~= nil)
  local plain = t.error_of(function()
    fake.dirs["/src/plain"] = true
    return M.export(ctx, "/src/plain")
  end)
  t.check("a directory without a Rift marker is refused",
    plain ~= nil and plain:find("no .rift marker", 1, true) ~= nil)
end

do
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" } })
  local err = t.error_of(M.export, ctx, FIX, { branch = "main" })
  t.check("exporting onto the branch checked out in the source is refused",
    err ~= nil and err:find("checked out", 1, true) ~= nil and #fake.pushes == 0)
end

-- `git worktree list --porcelain` shapes, as the real binary prints them.
local function linked_worktree(path, branch)
  return "worktree " .. path .. "\nHEAD deadbeef\nbranch refs/heads/" .. branch .. "\n"
end
local function stale_worktree(path, branch)
  return "worktree " .. path .. "\nHEAD deadbeef\nbranch refs/heads/" .. branch
    .. "\nprunable gitdir file points to non-existent location\n"
end

do
  -- A `wt` checkout is a linked worktree, so the branch an export targets may be
  -- held somewhere other than the source's own HEAD. Git refuses the push there
  -- too, and the refusal has to name where the branch actually is.
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" },
    branches = { [SOURCE] = "main", [FIX] = "task" },
    worktrees = { [SOURCE] = { linked_worktree("/src/.worktrees/task", "task") } } })
  local err = t.error_of(M.export, ctx, FIX)
  t.check("a branch held by a linked worktree is refused and the worktree is named",
    err ~= nil and err:find("refusing to export", 1, true) ~= nil
      and err:find("/src/.worktrees/task", 1, true) ~= nil
      and err:find("another branch name", 1, true) ~= nil and #fake.pushes == 0)
end

do
  -- Git keeps refusing pushes into a worktree whose directory is gone until the
  -- entry is pruned, so that case needs the prune command rather than a switch.
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" },
    branches = { [SOURCE] = "main", [FIX] = "task" },
    worktrees = { [SOURCE] = { stale_worktree("/src/.worktrees/gone", "task") } } })
  local err = t.error_of(M.export, ctx, FIX)
  t.check("a stale worktree entry is refused with the prune command",
    err ~= nil and err:find("worktree prune", 1, true) ~= nil
      and err:find("/src/.worktrees/gone", 1, true) ~= nil and #fake.pushes == 0)
end

do
  -- The repair the previous refusal recommends has to be sufficient on its own.
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" },
    branches = { [SOURCE] = "main", [FIX] = "task" } })
  local ok, result = pcall(M.export, ctx, FIX)
  if not ok then result = nil end
  t.check("the same branch exports once no worktree holds it",
    result ~= nil and result.exported == true and result.branch == "task"
      and #fake.pushes == 1)
end

do
  -- The copy cannot see the source's newest commit, so ancestry is unknowable
  -- here; the push is the authority and its rejection must still be explained.
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" },
    source_branches = { fix = "aaa111" }, push_nonff = true })
  local err = t.error_of(M.export, ctx, FIX)
  t.check("a source branch newer than the copy is refused with the non-fast-forward reason",
    err ~= nil and err:find("non%-fast%-forward") ~= nil
      and err:find("another branch name", 1, true) ~= nil and #fake.pushes == 1)
end

do
  -- A workspace created from another workspace still belongs to the top-level
  -- source, so its work has to land there rather than in its parent copy.
  local M = fresh(nil, { nested = true, heads = { [NESTED] = "beef42" },
    branches = { [SOURCE] = "main", [FIX] = "fix", [NESTED] = "nested-task" } })
  local ok, result = pcall(M.export, ctx, NESTED)
  local detail = (not ok) and tostring(result) or nil
  if not ok then result = nil end
  t.check("a nested workspace exports into the top-level source, not its parent",
    result ~= nil and result.exported == true and result.source == SOURCE
      and result.branch == "nested-task" and fake.source_branches["nested-task"] == "beef42",
    detail)
end

do
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" }, push_fails = true })
  local err = t.error_of(M.export, ctx, FIX)
  t.check("a rejected push is reported, not swallowed",
    err ~= nil and err:find("git push", 1, true) ~= nil
      and err:find("remote rejected", 1, true) ~= nil)
end

do
  local M = fresh(nil, { heads = { [FIX] = "deadbeef" }, push_noop = true })
  local err = t.error_of(M.export, ctx, FIX)
  t.check("a push that reports success without moving the ref is an error",
    err ~= nil and err:find("reported success but", 1, true) ~= nil
      and err:find("deadbeef", 1, true) ~= nil)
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

do
  local M = fresh()
  fake.dirs["/src/app/src"] = true
  local err = t.error_of(M.go, ctx, "/src/app/src", {})
  t.check("rift_go refuses a directory without a Rift marker",
    err ~= nil and err:find("not a Rift workspace", 1, true) ~= nil
      and #fake.sessions == 1)
  local source = M.go(ctx, SOURCE, {})
  t.check("rift_go still opens the source root, which carries a marker",
    source ~= nil and source.created == true and source.path == SOURCE)
end

t.done(function() fake:cleanup() end)
