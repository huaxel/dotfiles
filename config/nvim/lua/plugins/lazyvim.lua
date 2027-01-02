-- Pin LazyVim to the latest stable release instead of tracking main.
-- Stable tags are tested releases; updates only land when you run `:Lazy update`.
return {
  {
    "LazyVim/LazyVim",
    version = "*",
    -- No "What's new" changelog buffer on startup: it opens a Markdown float over the
    -- dashboard, which the renderer then paints as an unreadable overlay.
    opts = { news = { lazyvim = false } },
  },
}
