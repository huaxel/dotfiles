# Ladybird by hand

Every action is under `ctrl+b`:

| keys | action | what happens |
| --- | --- | --- |
| `ctrl+b w` | `ladybird_open` | pick from Chrome history or type an address, load it in the current pane |
| `ctrl+b l` | `ladybird_new` | new pane beside this one, at the picked address |
| `ctrl+b n` | `ladybird_tab_new` | new tab (a zoomed full-window block) |
| `ctrl+b b` | `ladybird_tabs` | switch tab |
| `ctrl+b x` | `ladybird_tab_close` | close a tab |
| `ctrl+b k` | `ladybird_links` | pick a link off the current page |
| `ctrl+b c` | `ladybird_click` | pick any control on the page — button, field, menu item — and click it |
| `ctrl+b u` | `ladybird_url` | copy the current address to the clipboard |

The everyday loop is `ctrl+b w` instead of `ctrl+l`: you get a Rex picker over
your own Chrome history, with fuzzy search, instead of a one-line prompt at the
bottom of the terminal. Inside the page, links open with the mouse; `ctrl+b k`
is for the pages that hide them behind something unclickable.

Panes and tabs are the same object. A pane is a block you can see tiled; a tab
is that block zoomed to fill the window. Both hold a browser, both appear in
`ctrl+b b`.
