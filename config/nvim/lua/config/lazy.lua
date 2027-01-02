local lazypath = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
if not (vim.uv or vim.loop).fs_stat(lazypath) then
  local lazyrepo = "https://github.com/folke/lazy.nvim.git"
  local out = vim.fn.system({ "git", "clone", "--filter=blob:none", "--branch=stable", lazyrepo, lazypath })
  if vim.v.shell_error ~= 0 then
    vim.api.nvim_echo({
      { "Failed to clone lazy.nvim:\n", "ErrorMsg" },
      { out, "WarningMsg" },
      { "\nPress any key to exit..." },
    }, true, {})
    vim.fn.getchar()
    os.exit(1)
  end
end
vim.opt.rtp:prepend(lazypath)

-- LazyVim keeps its extras list in lazyvim.json next to the config, but this config
-- is deployed read-only from the Nix store, so `:LazyExtras` wrote into a store path
-- and every toggle was silently dropped. Read and write the checkout's copy instead:
-- it is the file under version control, and a generation switch no longer owns it.
vim.g.lazyvim_json = vim.fn.expand("~/dotfiles/config/nvim/lazyvim.json")

require("lazy").setup({
  -- The lock records what is installed on this machine, so it belongs in state, not
  -- config: Home Manager deploys this config read-only from the Nix store, where the
  -- default `stdpath("config")/lazy-lock.json` makes `:Lazy update` fail with
  -- "Read-only file system" instead of recording what it just installed.
  lockfile = vim.fn.stdpath("state") .. "/lazy-lock.json",
  spec = {
    -- LazyVim itself, then local overrides (later wins).
    { "LazyVim/LazyVim", import = "lazyvim.plugins", version = false },
    { import = "plugins" },
  },
  -- Keep lazy's fallback theme from flashing before tokyonight is installed.
  install = { colorscheme = { "tokyonight" } },
  performance = {
    rtp = {
      -- Not needed here, and each one costs startup time.
      disabled_plugins = { "gzip", "tarPlugin", "tohtml", "tutor", "zipPlugin" },
    },
  },
})
