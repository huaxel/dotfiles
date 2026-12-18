local M = {}

function M.setup()
  require("dotfiles-rift").setup{
    rift_executable = "rift",
    project_roots = { "~/projects" },
    project_paths = { "~/dotfiles" },
  }
  -- Prototype actions are intentionally unbound so the Worktrunk bindings
  -- (ctrl+b>g / p / d) stay intact. Invoke from the palette or `rex do rift`.
  -- To try a binding, add e.g. `rex.bind("ctrl+b>ctrl+g", "rift")` after
  -- reviewing which keys are free with `rex keymap`.
end

return M
