require("dotfiles-worktree-config").setup()
require("dotfiles-rift-config").setup()

local function terminal_cwd(block_id)
  local creator = "com.superlogical.terminal"
  local args = { block_id = block_id }
  local proc = rex.block.call(creator, "process", args) or {}
  local function absolute(path)
    return type(path) == "string" and path:sub(1, 1) == "/" and not path:find("%z")
  end
  local foreground = (proc.foreground or {}).cwd
  if absolute(foreground) then return foreground end
  local child = (proc.child or {}).cwd
  if absolute(child) then return child end

  -- Process inspection can omit cwd. Fall back to the shell integration's
  -- last reported directory, but don't use remote OSC 7 paths as local paths.
  local reported = rex.block.call(creator, "pwd", args)
  local pwd = reported and reported.pwd
  if absolute(pwd) then return pwd end
  if type(pwd) ~= "string" then return nil end
  local host, path = pwd:match("^file://([^/]*)(/[^?#]*)$")
  if not path then return nil end
  host = host:lower()
  if host ~= "" and host ~= "localhost" then
    local hostname = rex.exec({ "/bin/hostname" })
    local name = hostname and hostname.ok and hostname.stdout:match("^%s*(%S+)")
    if not name or host ~= name:lower() then
      local localname = rex.exec({ "/usr/sbin/scutil", "--get", "LocalHostName" })
      local alias = localname and localname.ok and localname.stdout:match("^%s*(%S+)")
      if not alias or host ~= alias:lower() .. ".local" then return nil end
    end
  end
  path = path:gsub("%%(%x%x)", function(hex) return string.char(tonumber(hex, 16)) end)
  if absolute(path) then return path end
end

rex.action{
  name = "project_backlog",
  title = "Project: open todos",
  description = "Open a live, read-only RexPad view of the current checkout’s todos.",
  category = "Project",
  run = function(ctx)
    if not ctx.block_id then error("Focus a terminal in the project first.") end
    local cwd = terminal_cwd(ctx.block_id)
    if not cwd then error("Rex couldn't detect this pane's working directory.") end
    local home = os.getenv("HOME")
    for _, name in ipairs({ "project-todo", "rexpad" }) do
      local found = rex.exec({ "/bin/test", "-x", home .. "/.local/bin/" .. name })
      if not found or not found.ok then error("Install " .. name .. " in ~/.local/bin first.") end
    end
    local pane, err = rex.session.new_split{
      anchor_id = ctx.block_id,
      direction = "horizontal", side = "after", ratio = 0.60, focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell", label = "Project todos",
        options = { cwd = cwd, command = { home .. "/.local/bin/project-todo", "view" } },
      },
    }
    if not pane then error(err or "Could not open the todo split.") end
    return pane
  end,
}
rex.bind("ctrl+b>t", "project_backlog")

-- Optional Mac-side browser, terminal palettes and launcher from the local collection.
local available, collection = pcall(require, "rex-extensions")
if not available then
  local message = tostring(collection)
  if not (message:find("module rex-extensions not found:", 1, true)
      or message:find("module 'rex-extensions' not found:", 1, true)) then
    error(collection, 0)
  end
else
  collection.setup{}
  rex.bind("ctrl+b>w", "ladybird_open")
  rex.bind("ctrl+b>l", "ladybird_new")
  rex.bind("ctrl+b>u", "ladybird_url")
  rex.bind("ctrl+b>k", "ladybird_links")
  rex.bind("ctrl+b>n", "ladybird_tab_new")
  rex.bind("ctrl+b>b", "ladybird_tabs")
  rex.bind("ctrl+b>x", "ladybird_tab_close")

  -- TUI launcher: pick a program you run often (from atuin history) and run it
  -- in this pane's folder. See tui-launcher/init.lua.
  rex.bind("ctrl+b>a", "tui_launcher")
end

-- Pi resume. PI_CODING_AGENT_DIR points at the dotfiles agent dir, so Pi reports
-- `pi --agent-dir … --session-dir … --session <uuid>`, which the built-in
-- `pi --session <uuid>` rule rejects (no_rule): every Pi pane came back as a
-- shell after a server restart. Trust exactly that command, with only the
-- session ID left open. The `_local` name keeps the built-in rule beside it.
-- Check with: rex do resume_doctor quiet=true --json (rex-extensions).
do
  local agent_dir = os.getenv("HOME") .. "/dotfiles/pi/agent"
  rex.set("resume.trust.pi_local", {
    command = { "pi", "--agent-dir", agent_dir, "--session-dir", agent_dir .. "/sessions",
                "--session", rex.match.uuid },
  })
end

-- `just` never reports a resume command, so a long-running recipe came back as
-- a shell. Detect the bare command and run it again in the saved directory;
-- a `just` with flags or extra words is left alone. Keep this rule beside the
-- same one in config/rex/init.lua, which Linux hosts load instead of this file.
rex.set("resume.trust.just_local", { command = { "just" }, detect = true })
