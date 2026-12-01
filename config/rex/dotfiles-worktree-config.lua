local M = {}

function M.setup()
  require("dotfiles-worktrunk").setup{
    wt_executable = "wt", -- Home Manager substitutes the store binary.
    base = "@",
    project_roots = { "~/projects" },
    project_paths = { "~/dotfiles" },
  }
  rex.bind("ctrl+b>g", "worktree")
  rex.bind("ctrl+b>p", "worktree_project")
  rex.bind("ctrl+b>d", "worktree_remove")
  rex.bind("ctrl+b>r", "session_rename")
  rex.bind("ctrl+b>ctrl+b", "pane.send_key", { key = "ctrl+b" })
end

return M
