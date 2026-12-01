-- Checks native Rex pickers and Worktrunk command orchestration against fake_rex.lua.
local here = (debug.getinfo(1, "S").source or ""):gsub("^@", ""):match("^(.*)/[^/]*$") or "."
package.path = here .. "/?.lua;" .. package.path

local t = require("helper")
local fake = require("fake_rex").install()
local REPO, FIX = "/src/app", "/src/app.fix"
local ctx = { origin = "key", session_id = "session:here", block_id = "block:focused" }

local function fresh(opts)
  fake:reset()
  fake.cwd = REPO
  fake.dirs = { [REPO] = true, [FIX] = true }
  fake.list_data = { items = {
    { branch = "main", worktree = { path = REPO, main = true }, display = { symbols = "@" } },
    { branch = "fix/login", worktree = { path = FIX, main = false }, display = { symbols = "!" } },
    { branch = "feature/new", worktree = nil, display = { symbols = "" } },
  } }
  fake.switch_data = { path = FIX, branch = "fix/login" }
  fake.remove_data = { { kind = "worktree", path = FIX, branch_outcome = "retained_unmerged" } }
  return t.load_plugin(opts)
end

local function last_exec()
  local calls = fake:calls_to("exec")
  return calls[#calls] and calls[#calls].args
end

--------------------------------------------------------------------------------
t.section("native switch / create picker")
--------------------------------------------------------------------------------

do
  local M = fresh{ base = "@" }
  fake.pick_answers = { FIX }
  local result = fake.actions.worktree.run(ctx, {})
  local prompt = fake.ui_picks[1]
  t.check("asks Rex to show a native searchable project picker",
    prompt.title == "Worktree: switch or create" and prompt.allow_other == true
      and prompt.placeholder == "Filter worktrees and branches")
  t.check("offers worktree and branch candidates with paths as subtitles",
    #prompt.items == 3 and prompt.items[1].id == REPO and prompt.items[2].id == FIX
      and prompt.items[2].subtitle == FIX and prompt.items[3].id == "feature/new")
  local listed = false
  for _, call in ipairs(fake:calls_to("exec")) do
    local a = call.args.argv
    if a[1] == "wt" and a[2] == "list" then listed = call.args.opts.cwd == REPO end
  end
  t.check("lists through Worktrunk in the focused terminal's repository", listed)
  t.check("creates the associated Rex session for the selected worktree",
    result.created == true and result.path == FIX)
  local switches = fake:calls_to("exec")
  local found = false
  for _, call in ipairs(switches) do
    local a = call.args.argv
    if a[1] == "wt" and a[2] == "switch" then
      found = a[3] == FIX and a[4] == "--no-cd" and a[5] == "--format=json"
    end
  end
  t.check("uses wt switch on the selected worktree path", found)
  t.check("opens the worktree's Rex session", result and result.session_id ~= nil)
end

do
  local M = fresh()
  fake.pick_answers = { "feature/new" }
  fake.switch_data = { path = "/src/app.feature-new", branch = "feature/new" }
  fake.dirs["/src/app.feature-new"] = true
  M.open(ctx)
  local found = false
  for _, call in ipairs(fake:calls_to("exec")) do
    local a = call.args.argv
    if a[1] == "wt" and a[2] == "switch" then found = a[3] == "feature/new" end
  end
  t.check("switches to an existing branch-only candidate without creating it", found)
end

do
  local M = fresh{ base = "^" }
  fake.pick_answers = { { text = "Fix Login" } }
  fake.switch_data = { path = FIX, branch = "fix-login" }
  M.open(ctx)
  local found = false
  for _, call in ipairs(fake:calls_to("exec")) do
    local a = call.args.argv
    if a[1] == "wt" and a[2] == "switch" then
      found = a[3] == "--create" and a[4] == "--base" and a[5] == "^" and a[6] == "Fix Login"
    end
  end
  t.check("typed text creates a Worktrunk branch from the configured base", found)
end

do
  local M = fresh()
  fake.pick_answers = { { reason = "cancelled" } }
  local result = M.open(ctx)
  local switched = false
  for _, call in ipairs(fake:calls_to("exec")) do
    if call.args.argv[1] == "wt" and call.args.argv[2] == "switch" then switched = true end
  end
  t.check("cancellation creates or switches nothing", result == nil and not switched)
end

do
  local M = fresh{ remotes = true }
  fake.pick_answers = { { reason = "cancelled" } }
  M.open(ctx)
  local args = last_exec().argv
  t.check("can include remote branches in the candidate query", args[4] == "--remotes")
end

--------------------------------------------------------------------------------
t.section("project picker")
--------------------------------------------------------------------------------

do
  local root = "/src/projects"
  local alpha, group = root .. "/alpha", root .. "/team"
  local beta = group .. "/nested/beta"
  local alpha_fix = alpha .. ".fix"
  local M = fresh{
    project_roots = { root }, project_paths = { REPO, beta }, project_icons = { alpha = "folder" },
  }
  fake.project_dirs_by_path[root] = alpha .. "\n" .. group .. "\n"
    .. root .. "/.private\n" .. root .. "/node_modules\n"
  fake.project_dirs_by_path[group] = group .. "/nested\n"
  fake.project_dirs_by_path[group .. "/nested"] = beta .. "\n"
  fake.project_dirs_by_path[alpha] = alpha .. "/embedded-repo\n"
  fake.git_roots[alpha] = alpha
  fake.git_roots[beta] = beta
  fake.git_roots[alpha .. "/embedded-repo"] = alpha .. "/embedded-repo"
  fake.git_roots[REPO] = REPO
  fake.dirs[alpha_fix] = true
  fake.list_data = { items = {
    { branch = "main", worktree = { path = alpha, main = true } },
    { branch = "fix", worktree = { path = alpha_fix, main = false } },
  } }
  fake.switch_data = { path = alpha_fix, branch = "fix" }
  fake.pick_answers = { alpha, alpha_fix }
  local result = M.open_project(ctx)
  local project_prompt, worktree_prompt = fake.ui_picks[1], fake.ui_picks[2]
  local project_ids = {}
  for _, item in ipairs(project_prompt.items) do project_ids[#project_ids + 1] = item.id end
  t.check("combines explicit and scanned projects without duplicates or scanning internals",
    t.same_list(project_ids, { alpha, REPO, beta }), t.show(project_ids))
  local descended_into_repo = false
  for _, call in ipairs(fake:calls_to("exec")) do
    if call.args.argv[1] == "find"
      and (call.args.argv[2] == alpha or call.args.argv[2] == beta) then descended_into_repo = true end
  end
  t.check("stops descending once a Git repository is found", not descended_into_repo)
  t.check("shows the project picker before the worktree picker",
    project_prompt.title == "Project: choose a repository"
      and worktree_prompt.title == "Worktree: switch or create"
      and project_prompt.items[1].icon == "folder")
  t.check("opens the selected project's worktree session", result and result.path == alpha_fix)
end

--------------------------------------------------------------------------------
t.section("session rename")
--------------------------------------------------------------------------------

do
  local M = fresh()
  local id = fake:add_session("old-label")
  fake.input_answers = { "new-label" }
  local result = M.rename_session({ session_id = id })
  t.check("prompts with the current label and applies the new session label",
    fake.ui_inputs[1].value == "old-label" and fake:session(id).label == "new-label"
      and result.label == "new-label")
end

do
  local M = fresh()
  local id = fake:add_session("keep-me")
  fake.input_answers = { { reason = "cancelled" } }
  local result = M.rename_session({ session_id = id })
  t.check("cancelling rename leaves the session unchanged",
    result == nil and fake:session(id).label == "keep-me"
      and #fake:calls_to("session.set_label") == 0)
end

--------------------------------------------------------------------------------
t.section("native remove picker")
--------------------------------------------------------------------------------

do
  local M = fresh()
  fake.pick_answers = { FIX, "remove" }
  local result = M.open_remove(ctx)
  local prompt = fake.ui_picks[1]
  local contains_main = false
  for _, item in ipairs(prompt.items) do if item.id == REPO then contains_main = true end end
  t.check("never offers the main checkout for removal",
    not contains_main and #prompt.items == 1)
  t.check("requires an explicit second native confirmation",
    fake.ui_picks[2].title:find("Confirm removal", 1, true) ~= nil)
  local removed, lists = false, 0
  for _, call in ipairs(fake:calls_to("exec")) do
    local a = call.args.argv
    if a[1] == "wt" and a[2] == "list" then lists = lists + 1 end
    if a[1] == "wt" and a[2] == "remove" then
      removed = t.same_list(a, { "wt", "remove", "--no-hooks", "--foreground", "--format=json", "--", FIX })
        and call.args.opts.cwd == REPO
    end
  end
  t.check("defaults confirmation to cancel and identifies the path", fake.ui_picks[2].items[1].id == "cancel"
    and fake.ui_picks[2].items[2].subtitle == FIX)
  t.check("refreshes worktree identity before removing", lists == 2)
  t.check("removes the selected path with hooks disabled and no force or approval bypass", removed)
  t.check("reports successful removal and retained branch", result and result.removed == true
    and result.path == FIX and result.branch_outcome == "retained_unmerged")
end

do
  local M = fresh()
  fake.pick_answers = { FIX, "cancel" }
  local result = M.open_remove(ctx)
  local ran_remove = false
  for _, call in ipairs(fake:calls_to("exec")) do
    if call.args.argv[1] == "wt" and call.args.argv[2] == "remove" then ran_remove = true end
  end
  t.check("cancel on confirmation leaves the worktree alone", result == nil and not ran_remove)
end

do
  local M = fresh()
  fake.list_answers = { fake.list_data, { items = {
    { branch = "main", worktree = { path = REPO, main = true } },
    { branch = "fix/login", worktree = { path = "/src/app.moved", main = false } },
  } } }
  fake.pick_answers = { FIX, "remove" }
  local err = t.error_of(M.open_remove, ctx)
  local ran_remove = false
  for _, call in ipairs(fake:calls_to("exec")) do
    if call.args.argv[1] == "wt" and call.args.argv[2] == "remove" then ran_remove = true end
  end
  t.check("refuses a checkout that moved after the picker opened", err and err:find("selected checkout changed")
    and not ran_remove)
end

for _, reported in ipairs({ FIX, "/src/app.other" }) do
  local M = fresh()
  fake.pick_answers = { FIX, "remove" }
  fake.remove_data[1].path = reported
  local closed_path
  M.close = function(_, path) closed_path = path; return { closed = true } end
  local err = t.error_of(M.open_remove, ctx)
  if reported == FIX then
    t.check("closes the session using the confirmed Worktrunk result", not err and closed_path == reported)
  else
    t.check("does not close a session on a mismatched Worktrunk result", err and not closed_path)
  end
end

t.done(function() fake:cleanup() end)
