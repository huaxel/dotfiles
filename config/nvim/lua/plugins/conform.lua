-- Extra formatters only: the prettier extra covers css/html/js/json/markdown/scss/ts/yaml,
-- and the php and sql extras register php_cs_fixer and sqlfluff themselves.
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
