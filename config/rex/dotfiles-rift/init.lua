-- Rex-native Rift snapshot workspace pickers (prototype).
-- Rift (github.com/anomalyco/rift) creates copy-on-write snapshots of a working
-- tree. Each snapshot is an independent copy with its own .git, not a shared
-- Git worktree. This module maps a new workspace name to a branch created
-- inside the copy and refuses removal when data would be lost.
--
--   require("dotfiles-rift").setup{ rift_executable = "rift" }
--
-- Actions:
--   rift           Pick a workspace of the repo in the focused terminal, or
--                  type a new name to snapshot and create a branch in it.
--   rift_project   Browse configured roots, choose an initialized repo, then
--                  pick/create a workspace.
--   rift_remove    Pick a non-source workspace, confirm, check its subtree for
--                  uncommitted changes and commits absent from the source
--                  repo, move it to Rift trash, and close its Rex sessions.
--   rift_go        Open the session for a workspace directory:
--                    rex do rift_go path=/path/to/.rifts/app/name
--   rift_close     Close the session remembered for a removed workspace.
--
-- Registry: $XDG_STATE_HOME/rex-rift/sessions (same tab-separated format as
-- dotfiles-worktrunk, separate file). Rift's registry and trash are left
-- alone; this plugin never calls `rift gc`.
--
-- Sections: options · paths and strings · Rex queries · registry · sessions ·
-- app · pickers · actions and setup.

local M = {}

M.version = "0.1.0"

local SHELL_FLAVOR     = "com.superlogical.terminal.shell"
local TERMINAL_CREATOR = "com.superlogical.terminal"
local MAX_TREE_DEPTH   = 16
local MAX_PROJECT_DEPTH = 6

M.options = {
  rift_executable = "rift",
  -- Directories containing project repositories for the project picker.
  project_roots = { "~/projects" },
  -- Specific repositories outside the scanned roots.
  project_paths = {},
  -- Rex picker icon overrides, keyed by project path or directory name.
  project_icons = {},
  -- function(label, path, workspace) returning the layout for a new session.
  layout = nil,
  -- function(path, workspace) returning the label of a new session.
  label = nil,
}

local OPTION_TYPES = {
  rift_executable = { "string" },
  project_roots  = { "table" },
  project_paths  = { "table" },
  project_icons  = { "table" },
  layout         = { "function" },
  label          = { "function" },
}

--------------------------------------------------------------------------------
-- Paths and strings
--------------------------------------------------------------------------------

local function raise(message)
  error("rift: " .. tostring(message), 0)
end

local function warn(message)
  rex.log("warn", "dotfiles-rift: " .. tostring(message))
end

local function trim(s)
  if type(s) ~= "string" then return "" end
  return s:match("^%s*(.-)%s*$") or ""
end

local function expand_home(path)
  if type(path) ~= "string" then return "" end
  if path == "~" then return os.getenv("HOME") or "~" end
  if path:match("^~/") then return (os.getenv("HOME") or "~") .. path:sub(2) end
  return path
end

local function normalize_path(path)
  path = expand_home(trim(path or ""))
  if #path > 1 then path = path:gsub("/+$", "") end
  return path
end

local function parent_dir(path)
  if path == "/" then return nil end
  path = path:gsub("/+$", "")
  local parent = path:match("^(.*)/[^/]*$")
  if parent == nil or parent == "" then return "/" end
  return parent
end

local function basename(path)
  return path:match("([^/]+)/*$") or path
end

local function is_trackable(path)
  return type(path) == "string" and path:sub(1, 1) == "/" and not path:find("%c")
end

local function same_list(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

-- A safe Rift workspace name and Git branch name. Slashes are rejected by Rift
-- workspace names; they become separators only in branch names created
-- explicitly by someone else, so typed titles are flattened to one name.
local function workspace_slug(name)
  local slug = tostring(name or ""):lower()
    :gsub("%s+", "-")
    :gsub("[^a-z0-9%._/%-]+", "-")
    :gsub("/+", "-")
    :gsub("%-+", "-")
    :gsub("%.%.+", ".")
    :gsub("^[%-%._]+", "")
    :gsub("[%-%._]+$", "")
  if slug == "" or slug == "." or slug == ".." or slug:find("/", 1, true) then return nil end
  if slug:sub(-5) == ".lock" then return nil end
  if #slug > 80 then
    slug = slug:sub(1, 80):gsub("[%-%._]+$", "")
  end
  if slug == "" then return nil end
  return slug
end

--------------------------------------------------------------------------------
-- Rex queries
--------------------------------------------------------------------------------

local function is_directory(path)
  local result = rex.exec({ "test", "-d", path })
  return result ~= nil and result.ok
end

local function is_file(path)
  local result = rex.exec({ "test", "-f", path })
  return result ~= nil and result.ok
end

-- The working directory of a terminal block: its foreground process's, else
-- the one it was started in. Never a guess, since acting on the wrong repo is
-- worse than refusing.
local function focused_terminal_cwd(block_id)
  if not block_id then return nil end
  local process = rex.block.call(TERMINAL_CREATOR, "process", { block_id = block_id })
  if not process then return nil end
  local foreground, child = process.foreground or {}, process.child or {}
  local cwd = foreground.cwd or child.cwd
  if cwd and cwd ~= "" then return normalize_path(cwd) end
  return nil
end

local function live_session_ids()
  local list, err = rex.call("session.list")
  if list == nil then raise(tostring(err)) end
  local ids = {}
  for _, s in ipairs(list.sessions or {}) do ids[s.session_id] = true end
  return ids
end

-- Rex server actions may have a narrower executable search path than Rex's
-- interactive terminal. A login shell restores the user's configured PATH.
local function run_login(program, args, opts)
  local argv = { "/bin/sh", "-lc", 'exec "$@"', "rex-rift", program }
  for _, arg in ipairs(args or {}) do argv[#argv + 1] = arg end
  return rex.exec(argv, opts)
end

local function run_rift(args, opts)
  return run_login(M.options.rift_executable, args, opts)
end

local function run_git(args, opts)
  return run_login("git", args, opts)
end

-- The useful part of a failed command, or nil when the command succeeded.
local function command_error(label, result, err)
  if result == nil then return "could not run " .. label .. ": " .. tostring(err) end
  if not result.ok then
    local stderr = trim(result.stderr or "")
    if stderr ~= "" then return label .. " failed: " .. stderr end
    return label .. " failed (exit " .. tostring(result.code or "?") .. ")"
  end
  return nil
end

local function git_root(path)
  local result, err = run_git({ "-C", path, "rev-parse", "--show-toplevel" }, { cwd = path, timeout = 15 })
  if result == nil or not result.ok then return nil end
  local out = trim(result.stdout or "")
  if out == "" then return nil end
  return normalize_path(out:match("([^\r\n]+)") or out)
end

-- Walk up to the nearest .rift marker (a workspace or a source root).
local function find_marker_root(path)
  local current = normalize_path(path)
  if not is_directory(current) then current = parent_dir(current) or "/" end
  while current do
    local marker = current == "/" and "/.rift" or (current .. "/.rift")
    if is_file(marker) then return current end
    if current == "/" then break end
    current = parent_dir(current)
  end
  return nil
end

-- The source workspace of a Rift root: the last line of `rift ancestors`, or
-- the root itself when it has no parent.
local function source_root(path)
  local marker = find_marker_root(path)
  if not marker then
    local root = git_root(path)
    if root and is_file(root .. "/.rift") then marker = root end
  end
  if not marker then return nil end
  local result, err = run_rift({ "ancestors" }, { cwd = marker, timeout = 15 })
  local message = command_error("rift ancestors", result, err)
  if message then raise(message) end
  local last
  for line in (result.stdout or ""):gmatch("[^\r\n]+") do
    local candidate = normalize_path(line)
    if candidate ~= "" then last = candidate end
  end
  if last and is_directory(last) then return last end
  return marker
end

-- Returns source, root-or-git-root. The second value is the marker root for
-- adoption, or the uninitialized Git root for a useful error message.
local function locate_source(cwd)
  local root = find_marker_root(cwd)
  if not root then
    local gitroot = git_root(cwd)
    if gitroot and is_file(gitroot .. "/.rift") then root = gitroot end
    if not root then return nil, gitroot end
  end
  return source_root(root), root
end

local function require_source(cwd)
  local source, root_or_git = locate_source(cwd)
  if source then return source, root_or_git end
  if root_or_git then
    raise("Rift is not initialized in " .. root_or_git .. "; run `rift init` there first")
  end
  raise("not inside a Rift-initialized Git repository")
end

local function workspace_children(path)
  local result, err = run_rift({ "list" }, { cwd = path, timeout = 15 })
  local message = command_error("rift list", result, err)
  if message then raise(message) end
  local children = {}
  for line in (result.stdout or ""):gmatch("[^\r\n]+") do
    local child = normalize_path(line)
    if child ~= "" then
      -- Dropping a line here would leave its subtree out of every audit while
      -- `rift remove` still trashed it, so an unusable line is an error, not
      -- something to skip.
      if not is_trackable(child) then
        raise("rift list returned a path this plugin cannot track: " .. trim(line))
      end
      children[#children + 1] = child
    end
  end
  return children
end

-- Depth-first tree of a source root: the source itself first, then direct
-- child workspaces, then their children. `rift list` only lists direct children.
-- The second result is the set of nodes whose children the depth limit kept out
-- of the walk, so a caller can tell whether the part of the tree it cares about
-- was actually audited.
local function workspace_tree(source)
  local items = { { path = source, source = source, main = true, depth = 0 } }
  local seen = { [source] = true }
  local truncated = {}
  local function walk(path, depth)
    local children = workspace_children(path)
    -- Only a node that still has children loses something to the limit; a leaf
    -- at the last level is fully audited.
    if #children > 0 and depth > MAX_TREE_DEPTH then
      warn("workspace tree is deeper than " .. MAX_TREE_DEPTH .. " levels; stopping at " .. path)
      truncated[path] = true
      return
    end
    for _, child in ipairs(children) do
      if not seen[child] then
        seen[child] = true
        items[#items + 1] = { path = child, source = source, depth = depth, parent = path }
        walk(child, depth + 1)
      end
    end
  end
  walk(source, 1)
  return items, truncated
end

local function subtree_paths(path, items)
  local order, include = {}, {}
  local by_parent = {}
  for _, item in ipairs(items) do
    if item.parent then
      by_parent[item.parent] = by_parent[item.parent] or {}
      by_parent[item.parent][#by_parent[item.parent] + 1] = item.path
    end
  end
  local function walk(p)
    if include[p] then return end
    include[p] = true
    order[#order + 1] = p
    for _, child in ipairs(by_parent[p] or {}) do walk(child) end
  end
  walk(path)
  return order
end

--------------------------------------------------------------------------------
-- Session registry
--
-- Which session belongs to which Rift workspace, stored in
-- $XDG_STATE_HOME/rex-rift/sessions. One line per workspace, tab-separated:
-- workspace path, session, origin (may be empty), "adopted" when the plugin
-- did not create the session.
--------------------------------------------------------------------------------

local Registry = {}

function Registry.file()
  local base = os.getenv("XDG_STATE_HOME")
  if not base or base == "" then base = (os.getenv("HOME") or "") .. "/.local/state" end
  return base .. "/rex-rift/sessions"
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

function Registry.save(entries)
  local file = Registry.file()
  local tmp = file .. ".tmp." .. os.time() .. "." .. tostring({}):match("(%x+)$")
  local f = io.open(tmp, "w")
  if not f then
    rex.exec({ "mkdir", "-p", (file:match("^(.*)/")) })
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

function Registry.adopt(entries, path, session_id)
  if entries[path] then return false end
  for _, entry in pairs(entries) do
    if entry.session == session_id then return false end
  end
  entries[path] = { session = session_id, adopted = true }
  return true
end

--------------------------------------------------------------------------------
-- Workspace sessions
--------------------------------------------------------------------------------

local function session_label(workspace)
  local default = basename(workspace.path)
  if not M.options.label then return default end
  local ok, label = pcall(M.options.label, workspace.path, workspace)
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

local function session_layout(label, workspace)
  if not M.options.layout then return default_layout(label, workspace.path) end
  local ok, layout = pcall(M.options.layout, label, workspace.path, workspace)
  if not ok then raise("layout function failed: " .. tostring(layout)) end
  return layout
end

local function create_session(workspace)
  local label = session_label(workspace)
  local windows = { { layout = session_layout(label, workspace) } }
  local created, err = rex.call("session.create", { label = label, initial_windows = windows })
  local default = basename(workspace.path)
  if created == nil and label ~= default then
    warn("could not create a session labelled \"" .. label .. "\" (" .. tostring(err)
      .. "); trying \"" .. default .. "\"")
    created, err = rex.call("session.create", { label = default, initial_windows = windows })
  end
  if created == nil then raise(tostring(err)) end
  return created.session_id
end

local function return_destination(entry, main, entries, live)
  local function usable(id) return id ~= nil and id ~= entry.session and live[id] == true end
  if usable(entry.origin) then return entry.origin end
  local main_entry = main and entries[main]
  if main_entry and usable(main_entry.session) then return main_entry.session end
  return nil
end

local function destroy_session(session_id)
  local _, err = rex.call("session.attach", { session_id = session_id })
  if err == nil then
    _, err = rex.call("session.destroy", { session_id = session_id })
  end
  if err ~= nil and live_session_ids()[session_id] then raise(tostring(err)) end
end

--------------------------------------------------------------------------------
-- The app
--------------------------------------------------------------------------------

local function show_session_in_app(ctx, session_id)
  if ctx.origin == "key" or ctx.origin == "palette" then
    rex.client.queue("session.select", { session_id = session_id })
    return
  end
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

function M.go(ctx, path, request)
  request = request or {}
  path = normalize_path(path)
  if not is_trackable(path) then raise("not an absolute path: " .. path) end
  if not is_directory(path) then raise("not a directory: " .. path) end
  -- A workspace or source root always carries Rift's marker; without it a
  -- session would be registered for a directory no removal ever revisits.
  if not is_file(path .. "/.rift") then
    raise("not a Rift workspace: " .. path .. " (no .rift marker); run `rift init` in the repository root")
  end

  local entries, live = Registry.load_live()
  local here = live[ctx.session_id] and ctx.session_id or nil
  local changed, created = false, false

  local from = request.from and normalize_path(request.from)
  if here and from and is_trackable(from) then
    changed = Registry.adopt(entries, from, here)
  end

  local entry = entries[path]
  if entry == nil then
    local workspace = {
      path   = path,
      name   = basename(path),
      branch = request.branch,
      main   = request.main and normalize_path(request.main),
    }
    entry = { session = create_session(workspace), origin = here }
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
    destroy_session(entry.session)
  end
  entries[path] = nil
  Registry.save(entries)
  return { closed = not entry.adopted, session_id = entry.session, moved_to = moved_to }
end

--------------------------------------------------------------------------------
-- Project scanning and workspace pickers
--------------------------------------------------------------------------------

local SKIP_PROJECT_DIRS = {
  [".git"] = true, [".worktrees"] = true, [".rifts"] = true,
  ["node_modules"] = true, ["vendor"] = true, ["target"] = true,
  ["dist"] = true, ["build"] = true, [".venv"] = true, ["venv"] = true,
  [".cache"] = true, [".direnv"] = true, ["Pods"] = true,
}

local function add_project(choices, seen, root)
  root = normalize_path(root)
  if root == "" or seen[root] then return end
  seen[root] = true
  local name = basename(root)
  local icon = M.options.project_icons[root] or M.options.project_icons[name] or "code"
  choices[#choices + 1] = { id = root, title = name, subtitle = root, icon = icon }
end

local function project_choices()
  local choices, seen = {}, {}
  local function scan(path, depth)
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

local function workspace_choices(items)
  local choices, entries = {}, {}
  for _, item in ipairs(items) do
    entries[item.path] = item
    local title = item.main and "source" or basename(item.path)
    local subtitle = item.path
    local detail = item.depth > 1 and ("depth " .. item.depth) or nil
    choices[#choices + 1] = {
      id = item.path, title = title, subtitle = subtitle,
      icon = item.main and "folder" or "branch", detail = detail,
    }
  end
  return choices, entries
end

-- Create a snapshot named slug from origin, then make slug a branch inside the
-- copy. Rift has no branches of its own; the copy stays on detached HEAD until
-- this attaches it. Existing branch names in the copied repo are switched to
-- rather than recreated.
local function create_workspace(origin, slug)
  local result, err = run_rift({ "create", "--name", slug, "--no-hooks" }, { cwd = origin, timeout = 300 })
  local message = command_error("rift create", result, err)
  if message then raise(message) end
  local path
  for line in (result.stdout or ""):gmatch("[^\r\n]+") do
    local candidate = normalize_path(line)
    if candidate ~= "" then path = candidate end
  end
  if not path or not is_trackable(path) then
    raise("rift create did not print a workspace path")
  end
  if not is_directory(path) then
    raise("rift create reported a workspace that is not a directory: " .. path)
  end

  local exists = run_git({ "-C", path, "show-ref", "--verify", "--quiet", "refs/heads/" .. slug },
    { timeout = 15 })
  if exists and exists.ok then
    local switched, switch_err = run_git({ "-C", path, "switch", slug }, { timeout = 30 })
    local switch_msg = command_error("git switch " .. slug, switched, switch_err)
    if switch_msg then raise("created workspace " .. path .. " but " .. switch_msg) end
  else
    local switched, switch_err = run_git({ "-C", path, "switch", "-c", slug }, { timeout = 30 })
    local switch_msg = command_error("git switch -c " .. slug, switched, switch_err)
    if switch_msg then raise("created workspace " .. path .. " but " .. switch_msg) end
  end
  return path, slug
end

local function pick_workspace(ctx, source, origin, from)
  local items = workspace_tree(source)
  local choices, entries = workspace_choices(items)
  local choice, why = rex.ui.pick{
    title = "Rift: switch or create",
    placeholder = "Filter workspaces, or type a new name",
    allow_other = true,
    items = choices,
  }
  if choice == nil then
    if why ~= "cancelled" then warn("rift picker: " .. tostring(why)) end
    return nil
  end
  local selected
  if type(choice) == "table" then
    if choice.id and entries[choice.id] then selected = entries[choice.id] end
  elseif entries[choice] then
    selected = entries[choice]
  end
  if selected then
    return M.go(ctx, selected.path, { from = from, main = source })
  end
  local name = type(choice) == "table" and choice.text or choice
  if type(name) ~= "string" or trim(name) == "" then return nil end
  local slug = workspace_slug(name)
  if not slug then raise("please enter a valid workspace name") end
  local path, branch = create_workspace(origin, slug)
  return M.go(ctx, path, { from = from, branch = branch, main = source })
end

function M.open(ctx)
  local cwd = focused_terminal_cwd(ctx.block_id)
  if cwd == nil then raise("can't tell the working directory of the focused terminal") end
  local source, root = require_source(cwd)
  return pick_workspace(ctx, source, cwd, root)
end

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
    return nil
  end
  if not is_file(project .. "/.rift") then
    raise("Rift is not initialized in " .. project .. "; run `rift init` there first")
  end
  local current = focused_terminal_cwd(ctx.block_id)
  local from
  if current then
    local current_source, current_root = locate_source(current)
    if current_source == project then from = current_root end
  end
  return pick_workspace(ctx, project, project, from)
end

--------------------------------------------------------------------------------
-- Removal safety
--------------------------------------------------------------------------------

-- Status entries a removal must weigh, as { code, path } pairs. Rift's marker is
-- normally excluded through .git/info/exclude, but a plain-directory root keeps
-- it untracked, and it is not user work either way.
local function status_entries(stdout)
  local entries = {}
  for line in (stdout or ""):gmatch("[^\r\n]+") do
    if line ~= "?? .rift" and line ~= "?? .rift/" then
      entries[#entries + 1] = {
        code = line:sub(1, 2),
        path = line:sub(4),
      }
    end
  end
  return entries
end

-- Rift's copy filter omits regenerable directories (dist, build, target,
-- coverage, caches), so a tracked file under one of them is absent from the
-- copy and shows as a deletion. Restoring it is safe; committing it is not,
-- because the commit records its removal.
local function describe_dirty(entries)
  local shown = {}
  for i = 1, math.min(#entries, 3) do
    local entry = entries[i]
    shown[#shown + 1] = trim(entry.code) .. " " .. entry.path
  end
  local detail = table.concat(shown, ", ")
  if #entries > 3 then detail = detail .. ", and " .. (#entries - 3) .. " more" end
  return detail
end

local function verify_removable(source, path)
  local status, status_err = run_git({ "-C", path, "status", "--porcelain" }, { timeout = 15 })
  local status_msg = command_error("git status in " .. path, status, status_err)
  if status_msg then raise(status_msg) end
  local entries = status_entries(status.stdout)
  if #entries > 0 then
    -- Rift's filter leaves the file missing from the working tree only; a staged
    -- deletion ("D ") is someone's own doing and restoring would not undo it.
    local deletions_only = true
    for _, entry in ipairs(entries) do
      if entry.code ~= " D" then deletions_only = false end
    end
    local detail = describe_dirty(entries)
    if deletions_only then
      -- Files missing from the working tree but still in the index are almost
      -- always Rift's copy filter, which omits dist/, build/, target/ and other
      -- regenerable directories even when tracked. Committing them records the
      -- removal, so offer the non-destructive repair first; a deletion the user
      -- made on purpose is the one case where committing is right.
      raise("refusing to remove " .. path .. ": tracked files are missing from the"
        .. " working tree (" .. detail .. "). Rift's copy filter omits regenerable"
        .. " directories, which usually causes this, and `git -C " .. path
        .. " checkout -- .` restores them. Commit the deletion instead only if you"
        .. " deleted them yourself, or remove the workspace with the rift CLI")
    end
    raise("refusing to remove " .. path .. ": uncommitted changes (" .. detail
      .. "); stash them or remove it with the rift CLI")
  end

  local function require_known(sha, what)
    if sha == nil or sha == "" then return end
    local known, known_err = run_git({ "-C", source, "cat-file", "-e", sha .. "^{commit}" },
      { timeout = 15 })
    if known == nil or not known.ok then
      -- "push and fetch" was a dead end here: a Rift copy usually has no remote,
      -- so the only way to make this commit reachable is the export action.
      raise("refusing to remove " .. path .. ": " .. what .. " " .. sha
        .. " is not in " .. source .. "; copy it there with `rex do rift_export path="
        .. path .. "` (add `branch=<name>` for a detached copy) first")
    end
  end

  local head, head_err = run_git({ "-C", path, "rev-parse", "--verify", "HEAD" }, { timeout = 15 })
  local head_msg = command_error("git rev-parse in " .. path, head, head_err)
  if head_msg then raise(head_msg) end
  require_known(trim(head.stdout or ""), "HEAD commit")

  local refs, refs_err = run_git({ "-C", path, "for-each-ref", "--format=%(objectname)", "refs/heads" },
    { timeout = 15 })
  local refs_msg = command_error("git for-each-ref in " .. path, refs, refs_err)
  if refs_msg then raise(refs_msg) end
  for line in (refs.stdout or ""):gmatch("[^\r\n]+") do
    require_known(trim(line), "branch tip")
  end
end

function M.open_remove(ctx)
  local cwd = focused_terminal_cwd(ctx.block_id)
  if cwd == nil then raise("can't tell the working directory of the focused terminal") end
  local source = require_source(cwd)
  local items = workspace_tree(source)
  local removable = {}
  for _, item in ipairs(items) do
    if not item.main then
      removable[#removable + 1] = {
        id = item.path, title = basename(item.path), subtitle = item.path, icon = "branch",
      }
    end
  end
  if #removable == 0 then return { removed = false, reason = "no_workspaces" } end

  local choice, why = rex.ui.pick{
    title = "Rift: choose one to remove",
    placeholder = "Filter workspaces",
    items = removable,
  }
  if choice == nil then
    if why ~= "cancelled" then warn("workspace removal picker: " .. tostring(why)) end
    return nil
  end
  local target_path = type(choice) == "table" and choice.id or choice
  local target
  for _, item in ipairs(items) do
    if item.path == target_path then target = item break end
  end
  if not target then raise("selected workspace is no longer available") end

  local subtree = subtree_paths(target.path, items)
  local descendants = #subtree - 1
  local subtitle = target.path
  if descendants > 0 then
    subtitle = target.path .. " (" .. descendants .. " child workspace(s) also moved to trash)"
  end
  local confirm, confirm_why = rex.ui.pick{
    title = "Confirm removal of " .. basename(target.path),
    items = {
      { id = "cancel", title = "Cancel" },
      { id = "remove", title = "Move workspace to Rift trash", subtitle = subtitle, icon = "folder" },
    },
  }
  if confirm ~= "remove" then
    if confirm == nil and confirm_why ~= "cancelled" then
      warn("removal confirmation: " .. tostring(confirm_why))
    end
    return nil
  end

  -- The tree may have changed while the picker was open; re-list before
  -- acting and refuse if the selected subtree no longer matches.
  local fresh_items, truncated = workspace_tree(source)
  local fresh_subtree = subtree_paths(target.path, fresh_items)
  local fresh_target
  for _, item in ipairs(fresh_items) do
    if item.path == target.path then fresh_target = item break end
  end
  if not fresh_target or fresh_target.main or not same_list(subtree, fresh_subtree) then
    raise("the selected workspace changed; reopen the removal picker")
  end
  if truncated then
    -- Rift trashes the real subtree, which may be deeper than this audit could
    -- see. A deep branch elsewhere in the source does not affect this removal,
    -- so only refuse when the part that was cut off lies inside the target.
    for _, path in ipairs(fresh_subtree) do
      if truncated[path] then
        raise("refusing to remove " .. target.path .. ": its subtree is deeper than "
          .. MAX_TREE_DEPTH .. " levels, so some descendants could not be audited; check and"
          .. " remove it with the rift CLI")
      end
    end
  end

  -- Audit every workspace in the subtree: moving the parent to Rift trash also
  -- moves its children, so no dirty file or unpushed commit may hide there.
  for _, path in ipairs(subtree) do
    verify_removable(source, path)
  end

  local result, err = run_rift({ "remove", "--no-hooks", target.path },
    { cwd = source, timeout = 300 })
  local message = command_error("rift remove", result, err)
  if message then raise(message) end
  for _, path in ipairs(subtree) do
    if is_directory(path) then
      raise("rift remove reported success but " .. path
        .. " still exists; check Rift before retrying (no Rex session closed)")
    end
  end

  local any_closed = false
  for i = #subtree, 1, -1 do
    local path = subtree[i]
    local ok, closed = pcall(M.close, ctx, path, source)
    if not ok then
      raise("removed " .. target.path .. " but could not close the Rex session for "
        .. path .. ": " .. tostring(closed))
    end
    if closed and closed.closed then any_closed = true end
  end
  return { removed = true, path = target.path, session_closed = any_closed, workspaces = subtree }
end

--------------------------------------------------------------------------------
-- Export
--------------------------------------------------------------------------------

-- The branch HEAD is on, or nil when the copy is on Rift's detached HEAD.
local function current_branch(path)
  local result, err = run_git({ "-C", path, "symbolic-ref", "--short", "--quiet", "HEAD" },
    { timeout = 15 })
  if result == nil then return nil, "could not run git symbolic-ref: " .. tostring(err) end
  if not result.ok then return nil end
  local name = trim(result.stdout or "")
  if name == "" then return nil end
  return name
end

-- Every branch the source has checked out, mapped to the worktree holding it.
-- Git refuses a push into any of them, not only into the source's own HEAD, so
-- this reads what git reports instead of assuming a single checkout. An entry
-- whose directory is gone (not yet pruned) refuses too, but its repair is
-- `git worktree prune` rather than switching a branch, so the two are told apart.
local function checked_out_branches(source)
  local result, err = run_git({ "-C", source, "worktree", "list", "--porcelain" }, { timeout = 30 })
  if result == nil then
    return nil, "could not run git worktree list in " .. source .. ": " .. tostring(err)
  end
  if not result.ok then
    return nil, "git worktree list failed in " .. source .. ": " .. trim(result.stderr or "")
  end
  local held, current = {}, nil
  for line in (result.stdout or ""):gmatch("[^\r\n]+") do
    local path = line:match("^worktree (.*)$")
    if path ~= nil then
      current = { path = path, prunable = false }
    elseif current ~= nil then
      local name = line:match("^branch refs/heads/(.*)$")
      if name ~= nil then
        held[name] = current
      elseif line:match("^prunable") ~= nil then
        current.prunable = true
      end
    end
  end
  return held
end

-- Rift copies keep their own object store, so a commit made in a workspace is
-- invisible to the source repository: it cannot be reviewed, fetched or merged
-- from anywhere else, and `rift_remove` rightly refuses to trash it. This action
-- is that missing direction, and it only ever adds commits the source does not
-- have or fast-forwards a branch it already has. It never force-pushes.
function M.export(_ctx, path, request)
  request = request or {}
  path = normalize_path(path)
  if not is_trackable(path) then raise("not an absolute path: " .. path) end
  if not is_directory(path) then raise("not a directory: " .. path) end
  if not is_file(path .. "/.rift") then
    raise("not a Rift root: " .. path .. " (no .rift marker)")
  end

  local source = source_root(path)
  if source == nil then raise("could not find the source repository of " .. path) end
  source = normalize_path(source)
  if source == path then
    raise(path .. " is the source repository, not a workspace; push it with git as usual")
  end

  local branch
  if request.branch ~= nil then
    branch = trim(tostring(request.branch))
    local checked, check_err = run_git({ "-C", path, "check-ref-format", "--branch", branch },
      { timeout = 15 })
    if checked == nil then
      raise("could not run git check-ref-format: " .. tostring(check_err))
    end
    if not checked.ok then raise("not a usable branch name: " .. branch) end
  else
    local found, branch_err = current_branch(path)
    if branch_err then raise(branch_err) end
    if found == nil then
      raise("refusing to export " .. path .. ": its HEAD is detached, so there is no branch"
        .. " name to export it as; name one with `git -C " .. path .. " switch -c <name>` first")
    end
    branch = found
  end

  -- Export moves commits, not working-tree state, so anything uncommitted would
  -- silently stay behind while the action reported success.
  local status, status_err = run_git({ "-C", path, "status", "--porcelain" }, { timeout = 30 })
  local status_msg = command_error("git status in " .. path, status, status_err)
  if status_msg then raise(status_msg) end
  local entries = status_entries(status.stdout)
  if #entries > 0 then
    local detail = describe_dirty(entries)
    local deletions_only = true
    for _, entry in ipairs(entries) do
      if entry.code ~= " D" then deletions_only = false end
    end
    if deletions_only then
      raise("refusing to export " .. path .. ": tracked files are missing from the working tree ("
        .. detail .. "), which Rift's copy filter causes by omitting regenerable directories;"
        .. " `git -C " .. path .. " checkout -- .` restores them, then export again")
    end
    raise("refusing to export " .. path .. ": uncommitted changes (" .. detail
      .. "); export pushes commits, so this work would stay behind. Commit it first")
  end

  local head, head_err = run_git({ "-C", path, "rev-parse", "--verify", "HEAD" }, { timeout = 15 })
  local head_msg = command_error("git rev-parse in " .. path, head, head_err)
  if head_msg then raise(head_msg) end
  local sha = trim(head.stdout or "")
  if sha == "" then raise("git rev-parse in " .. path .. " printed nothing") end

  local existing, existing_err = run_git({ "-C", source, "rev-parse", "--verify", "--quiet",
    "refs/heads/" .. branch }, { timeout = 15 })
  if existing == nil then
    raise("could not run git rev-parse in " .. source .. ": " .. tostring(existing_err))
  end
  local tip = existing.ok and trim(existing.stdout or "") or ""

  if tip == sha then
    return { exported = false, reason = "unchanged", branch = branch, commit = sha, source = source }
  end

  if tip ~= "" then
    -- A second export after more work is a fast-forward, but proving that needs
    -- both commits in one object store. The copy never has the source branch's
    -- newest commits and the source never has the copy's, so this check runs only
    -- when the copy happens to know the source tip; everything else is left to
    -- the push, which rejects a non-fast-forward because nothing here is forced.
    local known, known_err = run_git({ "-C", path, "cat-file", "-e", tip .. "^{commit}" },
      { timeout = 15 })
    if known == nil then
      raise("could not run git cat-file in " .. path .. ": " .. tostring(known_err))
    end
    if known.ok then
      local ancestor, ancestor_err = run_git({ "-C", path, "merge-base", "--is-ancestor", tip, sha },
        { timeout = 30 })
      if ancestor == nil then
        raise("could not run git merge-base in " .. path .. ": " .. tostring(ancestor_err))
      end
      if ancestor.code ~= 1 and not ancestor.ok then
        raise("git merge-base --is-ancestor failed in " .. path .. ": "
          .. trim(ancestor.stderr or ""))
      end
      if not ancestor.ok then
        raise("refusing to export " .. branch .. ": " .. source .. " already has it at " .. tip
          .. ", which is not an ancestor of " .. sha
          .. ", so exporting would rewrite it; export under another branch name")
      end
    end
  end

  local held, held_err = checked_out_branches(source)
  if held == nil then raise(held_err) end
  local holder = held[branch]
  if holder ~= nil then
    if holder.prunable then
      raise("refusing to export " .. branch .. ": " .. source .. " still lists it in a worktree"
        .. " that no longer exists (" .. holder.path .. "), and git refuses pushes into it;"
        .. " `git -C " .. source .. " worktree prune` clears the stale entry, then export again")
    end
    local holder_of = holder.path == source and source or ("the worktree " .. holder.path)
    raise("refusing to export " .. branch .. ": " .. holder_of .. " has it checked out,"
      .. " and git will not update a branch that is checked out; switch that worktree to"
      .. " another branch, or export under another branch name")
  end

  local push, push_err = run_git({ "-C", path, "push", source, "HEAD:refs/heads/" .. branch },
    { timeout = 120 })
  local push_stderr = (push and push.stderr) or ""
  local push_msg = command_error("git push from " .. path .. " to " .. source, push, push_err)
  if push_msg then
    if push_stderr:find("non%-fast%-forward") or push_stderr:find("fetch first") then
      raise("refusing to export " .. branch .. ": git rejected the push into " .. source
        .. " as non-fast-forward, so that branch has commits this copy does not;"
        .. " fetch and merge them in the copy, or export under another branch name ("
        .. trim(push_stderr) .. ")")
    end
    raise(push_msg)
  end

  local after, after_err = run_git({ "-C", source, "rev-parse", "--verify", "--quiet",
    "refs/heads/" .. branch }, { timeout = 15 })
  if after == nil then
    raise("could not verify the export in " .. source .. ": " .. tostring(after_err))
  end
  if not after.ok or trim(after.stdout or "") ~= sha then
    raise("git push reported success but " .. source .. " does not have " .. branch .. " at "
      .. sha .. "; check the source repository before relying on it")
  end

  return { exported = true, branch = branch, commit = sha, source = source }
end

--------------------------------------------------------------------------------
-- Actions and setup
--------------------------------------------------------------------------------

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
    name        = "rift",
    title       = "Rift: switch / create…",
    description = "Pick a Rift workspace of the repo in the focused terminal, or type a new name to snapshot it and create a branch in the copy.",
    category    = "Rift",
    keywords    = "rift workspace snapshot branch",
    run = function(ctx) return M.open(ctx) end,
  }

  rex.action{
    name        = "rift_project",
    title       = "Project: open a Rift workspace…",
    description = "Pick a Rift-initialized Git repository from configured roots, then open or create one of its workspace sessions.",
    category    = "Rift",
    keywords    = "project repository folder rift workspace snapshot",
    run         = function(ctx) return M.open_project(ctx) end,
  }

  rex.action{
    name        = "rift_remove",
    title       = "Rift: remove workspace…",
    description = "Pick a non-source Rift workspace to move to trash. Refuses uncommitted changes and commits absent from the source repository; never runs gc.",
    category    = "Rift",
    keywords    = "rift workspace delete remove trash snapshot",
    run         = function(ctx) return M.open_remove(ctx) end,
  }

  rex.action{
    name        = "rift_export",
    title       = "Rift: export workspace branch",
    description = "Push a workspace's committed branch into its source repository, so a worktree, review or merge can see it. Refuses uncommitted changes and never force-pushes.",
    category    = "Rift",
    keywords    = "rift export push branch source review merge worktree",
    args        = { path = "string", branch = "string?" },
    run         = function(ctx, args) return M.export(ctx, args.path, args) end,
  }

  rex.action{
    name        = "rift_go",
    title       = "Open Rift Workspace Session",
    description = "Switch to the session for a Rift workspace directory, creating it if needed.",
    category    = "Rift",
    args        = { path = "string", from = "string?", branch = "string?", main = "string?" },
    run         = function(ctx, args) return M.go(ctx, args.path, args) end,
  }

  rex.action{
    name        = "rift_close",
    title       = "Close Rift Workspace Session",
    description = "Close the session opened for a removed Rift workspace. If the app is viewing it, it first goes back to the session the workspace was opened from.",
    category    = "Rift",
    args        = { path = "string", main = "string?" },
    run         = function(ctx, args) return M.close(ctx, args.path, args.main) end,
  }

  return M
end

return M
