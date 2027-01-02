-- Markdown: markview renders, one global markdownlint config feeds both the linter
-- (nvim-lint) and the formatter (conform). Per-project .markdownlint-cli2.* still applies.

local config_root = vim.fn.fnamemodify(vim.fn.stdpath("config"), ":h")
local lint_config = config_root .. "/markdownlint/.markdownlint-cli2.yaml"
local lint_args = vim.fn.filereadable(lint_config) == 1 and { "--config", lint_config } or {}

-- Quiet tables and headings: one border colour, no decoration.
local quiet = "Comment"
local function fill(n)
  local out = {}
  for i = 1, n do
    out[i] = quiet
  end
  return out
end

local table_hl = {
  top = fill(4),
  header = fill(3),
  separator = fill(4),
  row = fill(3),
  bottom = fill(4),
  overlap = fill(4),
  align_left = quiet,
  align_right = quiet,
  align_center = fill(2),
}

local function fg(group)
  return vim.api.nvim_get_hl(0, { name = group, link = false }).fg
end

local function quiet_markdown_highlights()
  local normal = fg("Normal")
  for level, group in ipairs({ "Title", "Constant", "Keyword", "Identifier", "String", "Comment" }) do
    local name = "@markup.heading." .. level .. ".markdown"
    vim.api.nvim_set_hl(0, name, { fg = fg(group) or normal, bold = true })
  end
  local code = fg("Identifier") or normal
  vim.api.nvim_set_hl(0, "MarkdownInlineCode", { fg = code })
  for _, raw in ipairs({
    "@markup.raw.inline",
    "@markup.raw.inline.markdown",
    "@markup.raw.inline.markdown_inline",
  }) do
    vim.api.nvim_set_hl(0, raw, { fg = code })
  end
end

return {
  {
    "stevearc/conform.nvim",
    optional = true,
    opts = { formatters = { ["markdownlint-cli2"] = { prepend_args = lint_args } } },
  },
  {
    "mfussenegger/nvim-lint",
    optional = true,
    opts = { linters = { ["markdownlint-cli2"] = { prepend_args = lint_args } } },
  },
  {
    -- marksman is Mason's self-contained .NET build and aborts on this host with
    -- "Couldn't find a valid ICU package"; invariant globalization lets it run.
    "neovim/nvim-lspconfig",
    optional = true,
    opts = { servers = { marksman = { cmd_env = { DOTNET_SYSTEM_GLOBALIZATION_INVARIANT = "1" } } } },
  },
  -- Markview is the renderer; skip the two the markdown extra would add.
  { "MeanderingProgrammer/render-markdown.nvim", enabled = false },
  { "iamcco/markdown-preview.nvim", enabled = false },
  {
    "OXY2DEV/markview.nvim",
    ft = { "markdown", "mdx" },
    dependencies = {
      {
        "gunasekar/markview-smart-tables.nvim",
        opts = { wrap_width = 0.9, wrap_minwidth = 8 },
        config = function(_, opts)
          require("markview-smart-tables").setup(opts)
        end,
      },
    },
    init = function()
      vim.api.nvim_create_autocmd("ColorScheme", { callback = quiet_markdown_highlights })
      vim.api.nvim_create_autocmd("FileType", {
        pattern = { "markdown", "mdx" },
        callback = function(args)
          quiet_markdown_highlights()
          -- Lint results stay available, but no squiggles while reading.
          vim.opt_local.spell = false
          vim.diagnostic.enable(false, { bufnr = args.buf })
        end,
      })
      vim.schedule(quiet_markdown_highlights)
    end,
    opts = function()
      -- presets is required lazily: markview is not on the rtp when this spec is read.
      return {
        -- Raw Markdown while typing, rendered text at rest.
        preview = { hybrid_modes = { "i" } },
        markdown = {
          headings = { enable = false },
          horizontal_rules = { enable = false },
          block_quotes = { enable = false },
          code_blocks = { sign = false, style = "simple", min_width = 0 },
          list_items = {
            marker_minus = { text = "•", hl = "@markup.list.markdown" },
            marker_plus = { text = "+", hl = "@markup.list.markdown" },
            marker_star = { text = "*", hl = "@markup.list.markdown" },
          },
          tables = { parts = require("markview.presets").tables.single.parts, hl = table_hl },
        },
        markdown_inline = {
          checkboxes = { enable = false },
          inline_codes = { padding_left = "", padding_right = "", hl = "MarkdownInlineCode" },
          hyperlinks = { default = { icon = "", hl = "Underlined" } },
          internal_links = { default = { icon = "", hl = "Underlined" } },
          uri_autolinks = { default = { icon = "", hl = "Underlined" } },
        },
        renderers = {
          markdown_table = function(bufnr, item)
            require("markview-smart-tables").render(bufnr, item)
          end,
        },
      }
    end,
  },
}
