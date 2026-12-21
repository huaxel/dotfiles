-- Vendored from haxybaxy/rex-worktrunk (MIT), based on
-- 88a17ef6d4d3c252edde86cae1c7b1153bcd3fc5 plus the local native picker changes.
-- Rex-native worktree pickers powered by Worktrunk (wt).
-- Rex presents choices with rex.ui.pick; Worktrunk performs worktree operations.
--
--   require("rex-worktrunk").setup{ base = "@" }
--   rex.bind("ctrl+b>g", "worktree")
--   rex.bind("ctrl+b>d", "worktree_remove")
--
-- Actions:
--   worktree         Pick in the focused repo; typed text creates a branch.
--   worktree_project Browse configured roots, then pick/create a worktree.
--   session_rename   Rename the session that invoked the action.
--   worktree_remove  Rex picker plus confirmation. Worktrunk keeps its dirty
--                    and unmerged safety checks; the worktree's Rex session closes.
--   worktree_go      Open the session for a worktree directory:
--                      rex do worktree_go path=/path/to/repo.feature
--                    The pickers also pass from, branch and main (see M.go).
--   worktree_close   Close the session of a removed worktree:
--                      rex do worktree_close path=/path/to/repo.feature main=/path/to/repo
--
-- How sessions are tracked:
--   Each worktree has one session, remembered by the worktree's path in a
--   registry file (see Registry below). Sessions are never found by label: a
--   label is only what a new session is called, and renaming it changes nothing.
--     * A session the plugin creates for a worktree is opened again on the next
--       pick and closed when the worktree is removed. It remembers its origin,
--       the session it was opened from; closing the session you are in takes
--       the app back there.
--     * The session a picker is used from is adopted for the worktree its
--       terminal was in, unless that worktree or that session is already
--       remembered. Picking that worktree later goes back to it instead of
--       opening a second session. An adopted session is never closed.
--
-- Both pickers run in the action and use Rex's native prompt UI.
--
-- Sections: options · paths and strings · Rex queries · session registry ·
-- worktree sessions · the app · native pickers · actions and setup.

local M = {}

M.version = "0.4.0"

--------------------------------------------------------------------------------
-- Options
--------------------------------------------------------------------------------

M.options = {
  wt_executable = "wt",
  -- What a new branch starts from: "@" the current branch, "^" the default
  -- branch, a branch name, or false for worktrunk's own default.
  base = "@",
  -- Offer remote-tracking branches (origin/foo) in the switch picker too.
  remotes = false,
  -- Turn a typed "Fix Login Bug" into fix-login-bug before creating it.
  slugify = false,
  -- Directories containing project repositories for the project picker.
  project_roots = { "~/projects" },
  -- Specific repositories outside the scanned roots.
  project_paths = {},
  -- Rex picker icon overrides, keyed by project path or directory name.
  project_icons = {},
  -- function(label, path, worktree) returning the layout for a new session,
  -- built with rex.layout. The default is one shell started in the worktree.
  layout = nil,
  -- function(path, worktree) returning the label of a new session. It is only
  -- called when a session is created, and never used to find one. The default,
  -- and the fallback for a nil, empty, failing or refused result, is the
  -- directory's name.
  label = nil,
}

-- The worktree table given to label and layout:
--   path    the worktree's directory
--   branch  its branch, or nil when the request didn't say
--   main    the repo's main checkout, or nil when the request didn't say
-- The pickers always say; `rex do worktree_go path=…` alone doesn't.

-- Every option setup accepts, and the types its value may have.
local OPTION_TYPES = {
  wt_executable = { "string" },
  base    = { "string", "boolean" },
  remotes = { "boolean" },
  slugify       = { "boolean" },
  project_roots = { "table" },
  project_paths = { "table" },
  project_icons = { "table" },
  layout        = { "function" },
  label   = { "function" },
}

local SHELL_FLAVOR     = "com.superlogical.terminal.shell"
local TERMINAL_CREATOR = "com.superlogical.terminal"

--------------------------------------------------------------------------------
-- Paths and strings
--------------------------------------------------------------------------------

-- Fail the running action with a message for whoever ran it.
local function raise(message)
  error("worktrunk: " .. message, 0)
end

local function warn(message)
  rex.log("warn", "rex-worktrunk: " .. message)
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

local function expand_home(path)
  if path:sub(1, 2) == "~/" then return (os.getenv("HOME") or "") .. path:sub(2) end
  return path
end

-- A worktree directory as the registry knows it: ~ expanded, surrounding
-- whitespace and trailing slashes removed.
local function normalize_path(path)
  path = expand_home(trim(path or ""))
  if #path > 1 then path = path:gsub("/+$", "") end
  return path
end

-- Whether a normalized path can be a registry key: absolute, and without the
-- characters that separate the registry's fields and lines.
local function is_trackable(path)
  return path:sub(1, 1) == "/" and not path:find("%c")
end

local function basename(path)
  return path:match("([^/]+)/*$") or path
end

local function is_shortcut(name)
  return name == "^" or name == "-" or name == "@" or name:find(":", 1, true) ~= nil
end

local function branch_slug(name)
  local slug = name:lower():gsub("[^a-z0-9%._/]+", "-")
    :gsub("%.%.+", "."):gsub("/+", "/"):gsub("^[-%./]+", ""):gsub("[-%./]+$", "")
  local checked = rex.exec({ "git", "check-ref-format", "refs/heads/" .. slug })
  if slug == "" or not checked or not checked.ok then return nil end
  return slug
end

--------------------------------------------------------------------------------
-- Rex queries
--------------------------------------------------------------------------------

local function is_directory(path)
  local result = rex.exec{ "test", "-d", path }
  return result ~= nil and result.ok
end

-- The working directory of a terminal block: its foreground process's, else
-- the one it was started in. nil when it can't be told; never a guess, since
-- acting on the wrong repo is worse than refusing.
local function focused_terminal_cwd(block_id)
  if not block_id then return nil end
  local process = rex.block.call(TERMINAL_CREATOR, "process", { block_id = block_id })
  if not process then return nil end
  local foreground, child = process.foreground or {}, process.child or {}
  local cwd = foreground.cwd or child.cwd
  if cwd and cwd ~= "" then return cwd end
  return nil
end

-- The IDs of the sessions that exist right now, as a set.
local function live_session_ids()
  local list, err = rex.call("session.list")
  if list == nil then raise(tostring(err)) end
  local ids = {}
  for _, s in ipairs(list.sessions or {}) do ids[s.session_id] = true end
  return ids
end

--------------------------------------------------------------------------------
-- Session registry
--
-- Which session belongs to which worktree. Rex keeps no data of its own on a
-- session, and a key-bound action runs in the app while `rex do` runs on the
-- server, so the plugin keeps it in a file both can read:
--
--   $XDG_STATE_HOME/rex-worktrunk/sessions        (~/.local/state by default)
--
-- One line per worktree, tab-separated: the worktree's path, its session, the
-- session it was opened from (its origin, may be empty), and "adopted" when
-- the plugin didn't create the session:
--
--   /src/app.fix-login<TAB>session:0193…<TAB>session:0192…
--   /src/app<TAB>session:0192…<TAB><TAB>adopted
--
-- In memory the registry is
--   { [path] = { session = id, origin = id or nil, adopted = true or nil } }.
--------------------------------------------------------------------------------

local Registry = {}

function Registry.file()
  local base = os.getenv("XDG_STATE_HOME")
  if not base or base == "" then base = (os.getenv("HOME") or "") .. "/.local/state" end
  return base .. "/rex-worktrunk/sessions"
end

function Registry.load()
  local entries = {}
  local f = io.open(Registry.file(), "r")
  if not f then return entries end
  for line in f:lines() do
    local fields = {}
    for field in (line .. "\t"):gmatch("([^\t]*)\t") do fields[#fields + 1] = field end
    local path, session, origin, kind = fields[1], fields[2], fields[3], fields[4]
    if path ~= "" and session and session ~= "" then
      entries[path] = {
        session = session,
        origin  = origin ~= "" and origin or nil,
        adopted = kind == "adopted" or nil,
      }
    end
  end
  f:close()
  return entries
end

-- Write the registry atomically: a temporary file renamed over the old one.
function Registry.save(entries)
  local file = Registry.file()
  -- Unique per writer, so two actions saving at once can't mix their lines.
  local tmp = file .. ".tmp." .. os.time() .. "." .. tostring({}):match("(%x+)$")
  local f = io.open(tmp, "w")
  if not f then
    rex.exec{ "mkdir", "-p", (file:match("^(.*)/")) }
    local err
    f, err = io.open(tmp, "w")
    if not f then raise("can't save the session registry: " .. tostring(err)) end
  end
  local paths = {}
  for path in pairs(entries) do paths[#paths + 1] = path end
  table.sort(paths)
  for _, path in ipairs(paths) do
    local entry = entries[path]
    local line = { path, entry.session }
    if entry.origin or entry.adopted then line[3] = entry.origin or "" end
    if entry.adopted then line[4] = "adopted" end
    f:write(table.concat(line, "\t"), "\n")
  end
  f:close()
  local ok, err = os.rename(tmp, file)
  if not ok and package.config:sub(1, 1) == "\\" then
    -- Windows rename() refuses to replace an existing file, so a second save
    -- of the registry would fail; unlink the old one and retry.
    os.remove(file)
    ok, err = os.rename(tmp, file)
  end
  if not ok then
    os.remove(tmp)
    raise("can't save the session registry: " .. tostring(err))
  end
end

-- The registry without the worktrees whose session no longer exists, and the
-- set of live session IDs it was checked against.
function Registry.load_live()
  local entries, live, pruned = Registry.load(), live_session_ids(), false
  for path, entry in pairs(entries) do
    if not live[entry.session] then
      entries[path] = nil
      pruned = true
    end
  end
  if pruned then Registry.save(entries) end
  return entries, live
end

-- Remember session_id, a session the plugin didn't create, as the session of
-- the worktree at path. A worktree keeps the session it has, and a session
-- belongs to one worktree only. Returns whether anything changed.
function Registry.adopt(entries, path, session_id)
  if entries[path] then return false end
  for _, entry in pairs(entries) do
    if entry.session == session_id then return false end
  end
  entries[path] = { session = session_id, adopted = true }
  return true
end

--------------------------------------------------------------------------------
-- Worktree sessions
--------------------------------------------------------------------------------

-- The label of a new session: the label option's, else the directory's name.
local function session_label(worktree)
  local default = basename(worktree.path)
  if not M.options.label then return default end
  local ok, label = pcall(M.options.label, worktree.path, worktree)
  if not ok then
    warn("label function failed: " .. tostring(label))
    return default
  end
  if label == nil then return default end
  if type(label) ~= "string" then
    warn("label function returned a " .. type(label) .. ", not a string")
    return default
  end
  label = trim(label:gsub("%c+", " "))
  return label ~= "" and label or default
end

local function default_layout(_label, path)
  return rex.layout.block{ flavor = SHELL_FLAVOR, options = { cwd = path } }
end

local function session_layout(label, worktree)
  if not M.options.layout then return default_layout(label, worktree.path) end
  local ok, layout = pcall(M.options.layout, label, worktree.path, worktree)
  if not ok then raise("layout function failed: " .. tostring(layout)) end
  return layout
end

-- Create the session for a worktree and return its ID. A label Rex refuses,
-- one that is too long for instance, is replaced by the directory's name.
local function create_session(worktree)
  local label = session_label(worktree)
  local windows = { { layout = session_layout(label, worktree) } }
  local created, err = rex.call("session.create", { label = label, initial_windows = windows })
  local default = basename(worktree.path)
  if created == nil and label ~= default then
    warn("could not create a session labelled \"" .. label .. "\" (" .. tostring(err)
      .. "); trying \"" .. default .. "\"")
    created, err = rex.call("session.create", { label = default, initial_windows = windows })
  end
  if created == nil then raise(tostring(err)) end
  return created.session_id
end

-- Where the app goes when the session it is viewing is closed: the origin,
-- the session the worktree was opened from, else the main checkout's session.
-- nil when neither exists: a session is never created just to leave one.
local function return_destination(entry, main, entries, live)
  local function usable(id) return id ~= nil and id ~= entry.session and live[id] == true end
  if usable(entry.origin) then return entry.origin end
  local main_entry = main and entries[main]
  if main_entry and usable(main_entry.session) then return main_entry.session end
  return nil
end

-- Destroy a session. One that is already gone counts as destroyed: the picker
-- and worktrunk's post-remove hook may both close the same worktree.
local function destroy_session(session_id)
  -- A call only reaches a session the connection is attached to, which is the
  -- one the action runs in; attach to the target first.
  local _, err = rex.call("session.attach", { session_id = session_id })
  if err == nil then
    _, err = rex.call("session.destroy", { session_id = session_id })
  end
  if err ~= nil and live_session_ids()[session_id] then raise(tostring(err)) end
end

--------------------------------------------------------------------------------
-- The app
--------------------------------------------------------------------------------

-- Ask the Rex app to show a session. Raises when no app will.
local function show_session_in_app(ctx, session_id)
  if ctx.origin == "key" or ctx.origin == "palette" then
    -- The app ran this action, so it accepts the request as is.
    rex.client.queue("session.select", { session_id = session_id })
    return
  end
  -- Run from the CLI or a script: ask the app(s) viewing this session, else
  -- any app. The app accepts this only with Remote Control on.
  local apps = rex.call("client.list", { kinds = { "app" }, session_id = ctx.session_id })
  if apps == nil or #(apps.clients or {}) == 0 then
    apps = rex.call("client.list", { kinds = { "app" } })
  end
  local last_err
  for _, client in ipairs(apps and apps.clients or {}) do
    local _, err = rex.call("client.perform", {
      client_id = client.client_id,
      action    = "session.select",
      args      = { session_id = session_id },
      origin    = ctx.origin,
    })
    if err == nil then return end
    last_err = err
  end
  error(last_err or "no Rex app is connected", 0)
end

--------------------------------------------------------------------------------
-- Rex-native pickers
--------------------------------------------------------------------------------

-- Ask Worktrunk for structured candidates in the focused terminal's repo.
-- Worktrunk remains responsible for creating/switching/removing worktrees;
-- Rex only presents the choices and opens the resulting session.
local function run_login(program, args, opts)
  -- Rex server actions may have a narrower executable search path than Rex's
  -- interactive terminal. A login shell restores the user's configured PATH.
  local argv = { "/bin/sh", "-lc", 'exec "$@"', "rex-worktrunk", program }
  for _, arg in ipairs(args) do argv[#argv + 1] = arg end
  return rex.exec(argv, opts)
end

local function run_wt(args, opts)
  return run_login(M.options.wt_executable, args, opts)
end

local function git_root(path)
  local result = run_login("git", { "-C", path, "rev-parse", "--show-toplevel" },
    { cwd = path, timeout = 15 })
  if result and result.ok then return normalize_path(trim(result.stdout or "")) end
  return nil
end

local function add_project(choices, seen, root)
  root = normalize_path(root)
  if root == "" or seen[root] then return end
  seen[root] = true
  local name = basename(root)
  local icon = M.options.project_icons[root] or M.options.project_icons[name] or "code"
  choices[#choices + 1] = { id = root, title = name, subtitle = root, icon = icon }
end

local SKIP_PROJECT_DIRS = {
  [".git"] = true, [".worktrees"] = true, ["node_modules"] = true,
  ["vendor"] = true, ["target"] = true, ["dist"] = true,
  ["build"] = true, [".venv"] = true, ["venv"] = true,
  [".cache"] = true, [".direnv"] = true, ["Pods"] = true,
}
local MAX_PROJECT_DEPTH = 6

local function project_choices()
  local choices, seen = {}, {}
  local function scan(path, depth)
    -- Finding a repo owns this directory: add it and do not descend into its
    -- internals (or nested vendor/worktree directories).
    local repo = git_root(path)
    if repo then
      add_project(choices, seen, repo)
      return
    end
    if depth >= MAX_PROJECT_DEPTH then return end
    local result = run_login("find", { path, "-mindepth", "1", "-maxdepth", "1", "-type", "d" },
      { timeout = 15 })
    if not result or not result.ok then
      if depth == 0 then warn("could not scan project root " .. path) end
      return
    end
    local output = (result.stdout or ""):gsub("\r", "")
    for child in output:gmatch("([^\n]+)") do
      local name = basename(child)
      if name:sub(1, 1) ~= "." and not SKIP_PROJECT_DIRS[name] then
        scan(child, depth + 1)
      end
    end
  end

  for _, configured_path in ipairs(M.options.project_paths) do
    if type(configured_path) == "string" then
      local path = expand_home(configured_path)
      local repo = path:sub(1, 1) == "/" and git_root(path)
      if repo then add_project(choices, seen, repo) end
    end
  end

  for _, configured_root in ipairs(M.options.project_roots) do
    if type(configured_root) == "string" then
      local root = expand_home(configured_root)
      if root:sub(1, 1) == "/" then
        scan(root, 0)
      else
        warn("ignoring non-absolute project root " .. root)
      end
    end
  end
  table.sort(choices, function(a, b) return a.title:lower() < b.title:lower() end)
  return choices
end

local function worktrunk_items(cwd, include_remotes)
  local argv = { "list", "--branches" }
  if include_remotes then argv[#argv + 1] = "--remotes" end
  argv[#argv + 1] = "--format=json"
  local result, err = run_wt(argv, { cwd = cwd, timeout = 30 })
  if result == nil then raise("could not run wt list: " .. tostring(err)) end
  if not result.ok then raise("wt list failed: " .. (result.stderr or "unknown error")) end
  local data, decode_err = rex.json.decode(result.stdout)
  if data == nil or type(data.items) ~= "table" then
    raise("could not read wt list output: " .. tostring(decode_err or "missing items"))
  end
  local entries, choices, main = {}, {}, nil
  if #data.items > 2000 then raise("wt list returned more than Rex can show (2,000 items)") end
  for _, item in ipairs(data.items) do
    local worktree = item.worktree
    local path = type(worktree) == "table" and worktree.path or nil
    local branch = item.branch
    if type(worktree) == "table" and worktree.main then main = path end
    if path or branch then
      local id = path or branch
      local title = branch or basename(path)
      local subtitle = path or "Branch without a worktree"
      local detail = item.display and item.display.symbols or nil
      choices[#choices + 1] = {
        id = id, title = title, subtitle = subtitle,
        icon = path and "branch" or "plus", detail = detail,
      }
      entries[id] = { path = path, branch = branch, main = main, sha = item.head and item.head.sha }
    end
  end
  -- Main may appear before other candidates in Worktrunk's stable list.
  for _, item in ipairs(data.items) do
    if type(item.worktree) == "table" and item.worktree.main then main = item.worktree.path end
  end
  return choices, entries, main
end

local function run_switch(cwd, choice, entries)
  local name = choice
  local selected = entries[choice]
  local argv = { "switch" }
  if not selected and not is_shortcut(name) then
    if M.options.slugify then name = branch_slug(name) or "" end
    if name == "" then raise("please enter a valid branch name") end
    argv[#argv + 1] = "--create"
    if type(M.options.base) == "string" and M.options.base ~= "" then
      argv[#argv + 1] = "--base"
      argv[#argv + 1] = M.options.base
    end
  end
  argv[#argv + 1] = selected and selected.path or name
  argv[#argv + 1] = "--no-cd"
  argv[#argv + 1] = "--format=json"
  local result, err = run_wt(argv, { cwd = cwd, timeout = 300 })
  if result == nil then raise("could not run wt switch: " .. tostring(err)) end
  if not result.ok then raise("wt switch failed: " .. (result.stderr or "unknown error")) end
  local switched, decode_err = rex.json.decode(result.stdout)
  local path = switched and (switched.path or (switched.worktree and switched.worktree.path))
  if not path then raise("wt switch returned no worktree path: " .. tostring(decode_err or "")) end
  local current = selected or {}
  return path, switched.branch or current.branch, current.main
end

--------------------------------------------------------------------------------
-- Actions and setup
--------------------------------------------------------------------------------

-- Switch the app to the session for a worktree directory, creating it if
-- needed. request may hold, all optional:
--   from    the worktree the request was made in. The session the request
--           came from is adopted for it (see Registry.adopt).
--   branch  the worktree's branch, for the label and layout options.
--   main    the repo's main checkout, likewise.
-- A new session remembers the session the request came from as its origin; so
-- does an existing one whose origin no longer exists.
function M.go(ctx, path, request)
  request = request or {}
  path = normalize_path(path)
  if not is_trackable(path) then raise("not an absolute path: " .. path) end
  if not is_directory(path) then raise("not a directory: " .. path) end

  local entries, live = Registry.load_live()
  local here = live[ctx.session_id] and ctx.session_id or nil
  local changed, created = false, false

  local from = request.from and normalize_path(request.from)
  if here and from and is_trackable(from) then
    changed = Registry.adopt(entries, from, here)
  end

  local entry = entries[path]
  if entry == nil then
    local worktree = {
      path   = path,
      branch = request.branch,
      main   = request.main and normalize_path(request.main),
    }
    entry = { session = create_session(worktree), origin = here }
    entries[path] = entry
    changed, created = true, true
  elseif here and here ~= entry.session and not live[entry.origin] then
    entry.origin = here
    changed = true
  end
  if changed then Registry.save(entries) end

  local ok, err = pcall(show_session_in_app, ctx, entry.session)
  if not ok then
    raise("session for " .. path .. " is ready, but the app would not show it: " .. tostring(err))
  end
  return { session_id = entry.session, path = path, created = created }
end

-- Close the session this plugin created for a removed worktree. When the
-- request came from that session, the app is viewing it, so the app is first
-- moved to return_destination. main is the main checkout, a fallback for when
-- the origin is gone. An adopted session is forgotten, not closed.
function M.close(ctx, path, main)
  path = normalize_path(path)
  if main then main = normalize_path(main) end
  local entries, live = Registry.load_live()
  local entry = entries[path]
  if entry == nil then return { closed = false } end

  local moved_to
  if not entry.adopted then
    if ctx.session_id == entry.session then
      moved_to = return_destination(entry, main, entries, live)
      if moved_to then
        local ok, err = pcall(show_session_in_app, ctx, moved_to)
        if not ok then
          warn("could not move the app to " .. moved_to .. ": " .. tostring(err))
          moved_to = nil
        end
      end
    end
    -- Raises when the session survives; the worktree then stays remembered,
    -- so closing can be tried again.
    destroy_session(entry.session)
  end
  entries[path] = nil
  Registry.save(entries)
  return { closed = not entry.adopted, session_id = entry.session, moved_to = moved_to }
end

-- Pick a worktree in a repo, then switch/create and open its remembered Rex
-- session. `from` is a worktree root only when the source session belongs there.
local function pick_worktree(ctx, cwd, from)
  local choices, entries, main = worktrunk_items(cwd, M.options.remotes)
  local choice, why = rex.ui.pick{
    title = "Worktree: switch or create",
    placeholder = "Filter worktrees and branches",
    allow_other = true,
    items = choices,
  }
  if choice == nil then
    if why ~= "cancelled" then warn("worktree picker: " .. tostring(why)) end
    return
  end
  local name = type(choice) == "table" and choice.text or choice
  if type(name) ~= "string" or name == "" then return end
  local path, branch, mainpath = run_switch(cwd, name, entries)
  return M.go(ctx, path, { from = from, branch = branch, main = mainpath or main })
end

-- Switch within the repository containing the focused terminal.
function M.open(ctx)
  local cwd = focused_terminal_cwd(ctx.block_id)
  if cwd == nil then raise("can't tell the working directory of the focused terminal") end
  return pick_worktree(ctx, cwd, git_root(cwd))
end

-- Browse configured roots, choose a project, then choose its worktree.
function M.open_project(ctx)
  local projects = project_choices()
  if #projects == 0 then raise("no Git repositories found in the configured project roots") end
  local project, why = rex.ui.pick{
    title = "Project: choose a repository",
    placeholder = "Filter projects",
    items = projects,
  }
  if project == nil then
    if why ~= "cancelled" then warn("project picker: " .. tostring(why)) end
    return
  end
  local current = focused_terminal_cwd(ctx.block_id)
  local from = current and git_root(current) or nil
  if from ~= project then from = nil end
  return pick_worktree(ctx, project, from)
end

-- Rename the session that invoked the action. An empty label resets Rex's
-- generated label, matching session.set_label's documented behavior.
function M.rename_session(ctx)
  local view, err = rex.session.view{ session_id = ctx.session_id }
  if view == nil then raise("could not read the current session: " .. tostring(err)) end
  local label, why = rex.ui.input{
    title = "Rename session",
    placeholder = "Session name (empty restores Rex's generated label)",
    value = view.label,
    confirm = "Rename",
  }
  if label == nil then
    if why ~= "cancelled" then warn("session rename prompt: " .. tostring(why)) end
    return
  end
  local result, set_err = rex.session.set_label{ session_id = ctx.session_id, label = label }
  if result == nil then raise("could not rename the session: " .. tostring(set_err)) end
  return { label = trim(label), reset = trim(label) == "" }
end

-- Pick a non-main worktree and confirm its path. This picker never runs hooks
-- or forces removal. Worktrunk refuses dirty checkouts and retains unmerged branches.
function M.open_remove(ctx)
  local cwd = focused_terminal_cwd(ctx.block_id)
  if cwd == nil then raise("can't tell the working directory of the focused terminal") end
  local choices, entries, main = worktrunk_items(cwd, false)
  if not main then raise("could not identify the main checkout; cannot safely remove worktrees") end
  local removable, by_id = {}, {}
  for _, item in ipairs(choices) do
    local entry = entries[item.id]
    if entry and entry.path and item.id ~= main then
      removable[#removable + 1] = item
      by_id[item.id] = entry
    end
  end
  if #removable == 0 then return { removed = false, reason = "no_worktrees" } end
  local selected, why = rex.ui.pick{
    title = "Worktree: choose one to remove",
    placeholder = "Filter worktrees",
    items = removable,
  }
  if selected == nil then
    if why ~= "cancelled" then warn("worktree removal picker: " .. tostring(why)) end
    return
  end
  local entry = by_id[selected]
  if not entry then raise("selected worktree is no longer available") end
  local confirm, confirm_why = rex.ui.pick{
    title = "Confirm removal of " .. (entry.branch or basename(entry.path)),
    items = {
      { id = "cancel", title = "Cancel" },
      { id = "remove", title = "Remove checkout (keep branch if unmerged)", subtitle = entry.path, icon = "folder" },
    },
  }
  if confirm ~= "remove" then
    if confirm == nil and confirm_why ~= "cancelled" then warn("removal confirmation: " .. tostring(confirm_why)) end
    return
  end
  -- The picker might have been open while someone moved or switched the worktree.
  -- Start from main so the command never depends on the checkout it is removing.
  local _, current, current_main = worktrunk_items(main, false)
  local target = current[entry.path]
  if current_main ~= main or not target or target.path ~= entry.path or target.path == main
      or target.branch ~= entry.branch or target.sha ~= entry.sha then
    raise("the selected checkout changed; reopen the removal picker")
  end
  local result, err = run_wt({ "remove", "--no-hooks", "--foreground", "--format=json",
                               "--", target.path }, { cwd = main, timeout = 300 })
  if result == nil then raise("could not run wt remove: " .. tostring(err)) end
  if not result.ok then raise("wt remove refused or failed: " .. (result.stderr or "unknown error")) end
  local removed = rex.json.decode(result.stdout)
  local item = type(removed) == "table" and #removed == 1 and removed[1] or nil
  if type(item) ~= "table" or item.kind ~= "worktree" or type(item.path) ~= "string"
      or normalize_path(item.path) ~= normalize_path(target.path) then
    raise("wt remove succeeded but did not confirm the selected path; check Git before retrying (no Rex session closed)")
  end
  local ok, closed = pcall(M.close, ctx, item.path, main)
  if not ok then raise("removed " .. item.path .. " but could not close its Rex session: " .. tostring(closed)) end
  return { removed = true, path = item.path, branch_outcome = item.branch_outcome, session_closed = closed.closed }
end

function M.setup(opts)
  for name, value in pairs(opts or {}) do
    local types = OPTION_TYPES[name]
    local fits = false
    for _, t in ipairs(types or {}) do fits = fits or type(value) == t end
    if not types then
      warn("ignoring unknown option " .. tostring(name))
    elseif not fits then
      warn("ignoring option " .. name .. ": expected a " .. table.concat(types, " or ")
        .. ", got a " .. type(value))
    else
      M.options[name] = value
    end
  end

  rex.action{
    name        = "worktree",
    title       = "Worktree: switch / create…",
    description = "Pick a worktree or branch of the repo in the focused terminal, or type a new branch name to create one.",
    category    = "Worktree",
    keywords    = "git worktree branch worktrunk wt",
    run = function(ctx) return M.open(ctx) end,
  }

  rex.action{
    name        = "worktree_project",
    title       = "Project: open a worktree…",
    description = "Pick a Git repository from configured roots, then open or create one of its worktree sessions.",
    category    = "Worktree",
    keywords    = "project repository folder worktree branch",
    run         = function(ctx) return M.open_project(ctx) end,
  }

  rex.action{
    name        = "session_rename",
    title       = "Session: rename…",
    description = "Rename the current Rex session.",
    category    = "Session",
    keywords    = "session label title",
    run         = function(ctx) return M.rename_session(ctx) end,
  }

  rex.action{
    name        = "worktree_remove",
    title       = "Worktree: remove…",
    description = "Pick a worktree of the repo in the focused terminal to remove. The main checkout is never offered.",
    category    = "Worktree",
    keywords    = "git worktree delete remove worktrunk wt",
    run = function(ctx) return M.open_remove(ctx) end,
  }

  rex.action{
    name        = "worktree_go",
    title       = "Open Worktree Session",
    description = "Switch to the session for a worktree directory, creating it if needed.",
    category    = "Worktree",
    args        = { path = "string", from = "string?", branch = "string?", main = "string?" },
    run = function(ctx, args) return M.go(ctx, args.path, args) end,
  }

  rex.action{
    name        = "worktree_close",
    title       = "Close Worktree Session",
    description = "Close the session opened for a removed worktree. If the app is viewing it, it first goes back to the session the worktree was opened from.",
    category    = "Worktree",
    args        = { path = "string", main = "string?" },
    run = function(ctx, args) return M.close(ctx, args.path, args.main) end,
  }

  return M
end

return M
