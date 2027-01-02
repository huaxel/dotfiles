-- Extra formatters only: the prettier extra covers css/html/js/json/markdown/scss/ts/yaml,
-- and the sql extra registers sqlfluff itself.
return {
  {
    "stevearc/conform.nvim",
    optional = true,
    opts = {
      formatters_by_ft = {
        python = { "ruff_format", "ruff_fix" },
      },
    },
  },
}
