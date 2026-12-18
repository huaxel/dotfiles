-- Shared worktree actions; Mac-only extensions are loaded by the Mac config.
require("dotfiles-worktree-config").setup()
require("dotfiles-rift-config").setup()

-- Pi reports its non-default directories before the session UUID. Keep the
-- built-in rule for default installations; trust only our two fixed paths here.
local agent_dir = os.getenv("HOME") .. "/dotfiles/pi/agent"
rex.set("resume.trust.pi_local", {
  command = { "pi", "--agent-dir", agent_dir, "--session-dir", agent_dir .. "/sessions",
              "--session", rex.match.uuid },
})

-- `just` never reports a resume command, so a long-running recipe came back as
-- a shell. Detect the bare command and run it again in the saved directory;
-- a `just` with flags or extra words is left alone.
rex.set("resume.trust.just_local", { command = { "just" }, detect = true })
