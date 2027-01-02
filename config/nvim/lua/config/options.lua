-- Options are automatically loaded before lazy.nvim startup
-- Default options that are always set: https://github.com/LazyVim/LazyVim/blob/main/lua/lazyvim/config/options.lua
-- Add any additional options here

-- Clipboard: OSC 52 over SSH, pbcopy on macOS, OSC 52 again when Neovim finds no
-- clipboard provider at all (e.g. wl-copy present but not picked up). OSC 52 rides
-- through any terminal emulator, so copy/paste keeps working without a local tool.
local is_ssh = vim.env.SSH_CONNECTION ~= nil or vim.env.SSH_CLIENT ~= nil or vim.env.SSH_TTY ~= nil
local has_provider = vim.fn.has("clipboard") == 1

local function osc52()
  local osc = require("vim.ui.clipboard.osc52")
  return {
    name = "OSC 52",
    copy = {
      ["+"] = osc.copy("+"),
      ["*"] = osc.copy("*"),
    },
    paste = {
      ["+"] = osc.paste("+"),
      ["*"] = osc.paste("*"),
    },
  }
end

if is_ssh then
  vim.g.clipboard = osc52()
elseif vim.fn.has("mac") == 1 then
  vim.g.clipboard = {
    name = "MacClipboard",
    copy = {
      ["+"] = "pbcopy",
      ["*"] = "pbcopy",
    },
    paste = {
      ["+"] = "pbpaste",
      ["*"] = "pbpaste",
    },
    cache_enabled = 0,
  }
elseif not has_provider then
  -- Local host with no clipboard tool Neovim could find: let the terminal carry it.
  vim.g.clipboard = osc52()
end

-- Terminal title: `[host] dir/file` over SSH, `dir/file` otherwise.
-- The icon helper is evaluated lazily on every title refresh, so icon
-- providers (mini.icons) are loaded by the time it actually runs.
vim.o.title = true
local ssh_prefix = is_ssh and ("[" .. vim.fn.hostname() .. "] ") or ""
function _G.nvim_title_icon()
  local name = vim.fn.expand("%:t")
  if name == "" then
    return ""
  end
  local ok, icons = pcall(require, "mini.icons")
  if ok then
    return icons.get("file", name) .. " "
  end
  return ""
end
vim.o.titlestring = ssh_prefix .. '%{fnamemodify(getcwd(), ":t")} %{v:lua.nvim_title_icon()}%{expand("%:t")}'
