# Pi Roam whole-stack gap matrix

Status date: 2026-12-27. Pi Roam 1.12.0 (build 202612251826) and Superego `main` docs inspected from source.

Question: what does a good Pi Roam setup look like across backend, UI, extensions and operations, and which parts of a Superego-style setup are already available in Pi Roam's extension surfaces?

## Verdict

Pi Roam already has the runtime, session model, plugin substrate, extension points, roles, hosting and browser/PWA surface. It is on par with or ahead of Superego in those layers. The real deltas are product layers that sit on top of the session API:

1. Inline typed agent UI ("blocks") instead of only full HTML widgets.
2. Named agent profiles.
3. Worktree-per-session lanes with a board and explicit land action.
4. An embedded browser pane the agent can drive.
5. User-facing schedules and daemon-level process wake-on-finish.
6. Optional native mobile wrapper if browser/PWA is not enough.

Most of these should be plugins or apps using Pi Roam's existing extension points, not backend rewrites.

## Matrix

| Layer | Superego pattern | Pi Roam 1.12 today | Status | Next step |
| --- | --- | --- | --- | --- |
| Durable runtime | pi-durable harness on SQLite per daemon; headless; survives UI close | Server + worker per session, Chord + Durable, start pass and sweep, worker stays while runs or sleeps are active | Covered | Keep. Do not rewrite |
| Protocol | Own typed method table, generation + features, snapshots then ops | Chord contracts/facets across server, worker and page; typed things and holds; URL address carries state | Covered, different model | Formalize only where a stable public plugin contract needs it |
| Session object | Thread = durable conversation + folder + profile + worktree + panes | `pi.sessions.session` workspace kind + agent thing; main conversation, subagents, model, location, archive, read marks, session defaults, search | Covered except profile and worktree | Add profile/worktree as plugin layer first; core only for atomic make fields |
| Subagents and agent-to-agent | Threads start threads; parent/child reports | Subagents with per-conversation tool allowlist, one-shot reply, model, archive; `pi.agent-to-agent` send/answer/stop/inbox; `SessionControl` for server-driven input | Covered, stronger | Build lanes on existing session + agent-to-agent APIs |
| Questions and inbox | `ask_user`, forms, waiting question state | Requests kinds, `Question`, Inbox, resolve rules, action cards, transcript notices, `RequestSettled`, approval gates | Covered | Reuse requests for approvals; add richer request forms via blocks if needed |
| Agent-rendered UI | Typed JSON blocks inline in transcript: markdown, table, card, list, choice, inputs, tuning sliders/previews, buttons, open pane | HTML widgets (sandboxed iframe, shared state, presence, agent `run` in frame), Markdown documents with comments, Canvas boards, `entryRenderer`, `toolCard`, request forms | Partial | Build a blocks plugin: compact inline renderer + `show_ui`/`ask_ui` tools; fall back to HTML widgets for free-form pages |
| Coding workbench | Sidebar of projects/threads/lanes; thread + panes; diff/editor/terminal/browser/canvas | Coding app (`pi.coding.app`), rail sections/rows/actions, session frame, tabbed pane grid (`PaneLayout`), File/Changes/Terminals/Steps/Canvas/Files panes, transcript detail levels, command menu, server-persisted target, phone layouts | Covered | Reuse coding app tokens and `SessionParts`/`sidePart`; do not fork the app |
| Pane model | Panes attached to thread and persisted | `sidePart` entries in session area with address pieces, placements, tabs, keep-mounted; apps can host `SessionFrame` | Covered | Add browser and board as side parts |
| Commands and keys | Universal command palette dispatches actions; layout file | Commands plugin, command menu, keybindings, page-level commands, plugin-contributed commands | Covered | Use command registry for lane/profile actions |
| Mobile | Same web window; native iOS WKWebView wrapper around one Web access origin | Responsive phone layouts, phone bar/drawer/sheets, Radius shell, installable/offline PWA; hosted apps | Covered as web/PWA | Native wrapper optional only |
| Themes | Built-ins + import; OKLCH derivation with WCAG AA; extension themes | System/light/dark plus web kit tokens; `rcarmo.themes` catalogue installed locally | Partial/optional | Add importable derivation only if theme variety matters |
| Extensibility | Extension API for conversation, board, browser, canvas; daemon + UI halves; profiles load on request | Plugin repo, `plugin.json`, facets, kinds/things, workspaces, apps, server/web/worker bundles, page and chrome registries, config files, policy hooks, tests | Covered, stronger | Keep |
| Agent tools and context | Extensions loaded on request per thread; profiles choose MCP/tools | All tools switchable per place; code mode hides most tools behind `api()`; docs tool; skill/MCP/AGENTS.md kinds; session defaults | Covered differently | No lazy-load work needed unless prompt budget proves otherwise |
| Profiles | File-defined profiles: prompt, model, tools, extensions, MCP, panes; user or project scope | No first-class profile; composition by override things (instructions, skills, session defaults, coding tools, model provider, MCP) and subagent tool allowlists | Partial | Add profile kind (bundle over existing things) + apply at make; core field only if needed |
| Capacity and routing | Superego does not route; model choice per thread/profile | AgentQ owns subscription ROI, quota, capacity, model catalog, routing tiers, track records; `local.agentq` exposes owner-only read-only snapshot and an app; `local.usage` shows windows; `local.blended` pools providers | Existing control plane, shallow Roam integration | Decide AgentQ as authority for routing advice; expose tools/profile hints and avoid duplicate capacity logic |
| Task queue and dispatch | Lead lanes, worktrees, land | AgentQ has SQLite queue, approval, worktrees, pi/Claude/Jules executors, verification, commit policy, MCP/HTTP/CLI; not linked to Roam sessions or lanes UI | Overlapping external product | Bridge AgentQ tasks to Roam sessions/lane board rather than reimplementing worktrees
| MCP | Per-machine list, OAuth/API key/env auth, allow command, per-thread selection | MCP plugin, `mcp.json`, servers as things, OAuth flows, agent tools switches | Covered; OAuth some providers still user-gated | No structural gap |
| Worktrees and lanes | Lead profile starts lanes in worktrees; board as git graph; land fast-forward; cross-machine lanes | Session location can be any folder; VCS/git plugin; no documented worktree creation, lane graph, board or land workflow | Missing product layer | Build `lanes` plugin/app: worktree kind, session make in worktree, lane tools, board side part, land action |
| Browser pane | Embedded browser agent opens, clicks, screenshots; annotation canvas; consent before off-machine | HTML widget frames and file page viewer exist; no built-in interactive browser pane with agent control | Partial/optional | Add browser side part plus worker tools; reuse port forwards and permission prompts |
| Processes and schedules | Daemon-supervised jobs per thread/folder, wake thread on exit; schedules (CI every 30 min, reminders) | Terminals plugin, PTYs, Durable sleeps underneath, session start/sweep keeps work; no documented user-facing schedule UI or wake-on-process-end | Partial | Add process registry and schedule kind; use `SessionControl` to wake sessions |
| Remote machines | Daemon per machine over SSH/stdio; hub relays calls; project identity across machines; localhost forwarding | Machines (This device, SSH, Radius, plugin machine kinds), session location on machine, ExecutionEnv, port forwards, model/provider auth per worker; `pi-roam-rex` runs workers in Rex sessions and adds `rex` host machines as a plugin | Covered, extensible | Per-machine Pi daemon not needed; worker placement can be wrapped by a plugin (Rex does this) |
| Multi-user and roles | Single-user daemon per machine | Persons, groups, invites, roles and ticks, shared sessions, presence, multi-user editing in docs/widgets/canvas | Covered, stronger | Keep |
| Auth and hosting | Pairing, own web access, Tailscale, phone wrapper | Sign-in providers, owner links, device links, Radius, public address, tailnet-host, reverse proxy/Caddy docs | Covered | Keep |
| Config and policy | Files in `~/.superego` and project `.superego`; profile files | `pi.json`, plugin files, device policy layers, policy hooks, Nix-friendly read-only config, overrides at places | Covered, stronger | Model profiles as config files/things using same policy rules |
| Ops and update | Service unit, login-shell env, atomic writes, update with resume | Supervisor, start pass, plugin apply/build/rollout, sources update, shell-env plugin, logs/status/config check, Windows notes | Covered | Add process/schedule supervision only |
| Testing | Unit, model, daemon, UI tests in SDK | Plugin check, server tests, component page tests, harness tests, end-to-end server tests; browser test fixtures | Covered | Use existing tiers per plugin |

## Prior art: aranw/pi-roam-rex

`pi-roam-rex` 0.3.0 is a current Pi Roam 1.12 plugin that is useful as both capability and architecture reference.

What it adds:

- Two machine kinds implementing `pi.environments.machine`: `aranw.rex.host` (a remote Rex host by label) and `aranw.rex.local` (Rex on This device, seeded once per Pi). They appear in the normal machine picker, have place-level roles/ticks, settings pages and problem/reconnect state.
- Session workers on Rex: a session located on a Rex machine runs its worker inside a terminal block of the plugin's `pi-roam-rex` session on that machine. The agent tools, model calls, worker store and transcript live on that machine; Files pane and terminals use the normal machine relay.
- Remote runtime bootstrap: deploys a worker runtime and Node per Pi version on remote hosts, starts a relay, uses `rex forward -L` and `-R` for server and worker tunnels, and runs the worker entry under the Rex block.
- Worker placement as a plugin: contributes to `WorkerRunnerWraps`, wrapping the local `WorkerRunner` for sessions located on Rex machines while everything else stays local. Worker data stays on the machine that ran it; moving a session between machines is currently refused rather than silently losing state.
- Agent tools as an ordinary Pi Roam tools kind (`aranw.rex.tools`): sessions, tabs, panes, blocks, capture, forwards, run, send, rename, close, copy to/from host. Behind code mode, one switch per tool in Settings, place overrides, and the normal machine Work rule checked per call.
- Server-side tool execution: Rex tools call the server's `rex` command rather than going through the session worker, so they work regardless of which machine the session runs on and need no relay first.
- UI surface: host make form, host and local settings pages, messages, and a documented plugin layout with server, worker, web and tests.

Architecture lessons for the Pi Roam stack:

1. Machine kinds and worker placement are already plugin extension points. A pid-local or remote execution backend does not need core changes to Pi Roam.
2. Execution can be delegated to an existing host daemon (Rex) instead of installing a Pi Roam daemon per machine. The plugin owns bootstrap, tunnel and lifecycle.
3. Keep durable worker state on the execution machine and treat placement as recorded state; handle lost links, retries and reloads through the runner interface.
4. Expose host capability to agents as normal switchable tools with place policy, not as hidden prompt text.
5. Keep the machine UI and settings in the plugin's own kinds so normal place Settings and roles apply.

What it does not add to the stack: profiles, inline blocks, worktrees/lanes/board, schedules, or an embedded browser pane. The gap list above remains.

## Where AgentQ fits

AgentQ is an adjacent control plane, not a Pi Roam backend component. It owns subscription ROI, quota and capacity observation, model catalog and routing policy, a SQLite task queue, worktree creation, verification gates, approval and dispatch through pi/Claude/Jules, and exposes all of that via CLI, HTTP orchestrator and MCP. Personal data stays in `$AGENTQ_HOME`.

Current Roam integration is deliberately narrow: `local.agentq` is an owner-only, read-only plugin with one snapshot remote object and one app showing recommendations, capacity, queue counts and ROI, plus Refresh. It reads AgentQ core modules, opens the queue read-only and never writes the AgentQ home. It has no tools, no session integration and no lane linkage.

AgentQ fits the stack in four roles:

1. **Routing and capacity authority.** AgentQ is the place that knows subscriptions, fees, ROI, headroom, reset times, track records and tier routing. A good Roam setup should consume it for model hints, profile routing and agent capacity tools instead of duplicating the logic in `local.usage` or `local.blended`. Existing local pieces already share parts of this space: `local.usage` shows provider windows, `local.blended` pools providers with quota-aware sticky routing, and the TUI has a `capacity` tool; none exposes AgentQ's ROI and tier routing inside Roam.
2. **Batch work queue.** AgentQ's queue is for asynchronous issue/spec work with approvals, dependencies, retries, verification and explicit commit policy. It complements interactive Roam sessions. A session or lead agent can enqueue a spec, dispatch a task, follow status and review results; humans can approve in the same flow.
3. **Worktree and lane backend.** AgentQ already creates per-job worktrees and runs verification. Rather than building lane worktrees anew, a Roam lanes plugin can either link AgentQ tasks to Roam sessions for visibility or let dispatch start Roam sessions through `SessionControl`/session APIs. Pi Roam remains the conversation/UI/roles layer; AgentQ remains the queue/routing/worktree runner.
4. **Operational dashboard.** The `local.agentq` app can gain views or actions later, but keep the clean read-only snapshot as the base. If it becomes interactive, use Plugin requests or an owner settings face and preserve the owner-only admission because fees and ROI are device-level private data.

Boundaries to keep:

- AgentQ owns its queue and AgentQ home; Pi Roam owns sessions, transcripts, roles and plugin state. Do not copy task state into Roam or session state into AgentQ.
- Link by explicit ids (AgentQ task id on a lane/session link, or Roam session id on a task link), because neither can reach the other's database.
- Use AgentQ's MCP or a small Roam server facet that calls AgentQ's core/CLI. Do not run `pi` from AgentQ and a nested Pi Roam session for the same task unless intended.
- `local.agentq` stays read-only until actions exist; if AgentQ's MCP writes are enabled, approval semantics must stay explicit (MCP tasks are untrusted by default).
- Multi-user Roam: AgentQ home is per server user, so owner-only snapshot is correct; other people see sessions, not fees or ROI unless policy changes.
- Model routing vs model provider: AgentQ recommends models for dispatch; Pi Roam sessions choose a provider/model from its providers. Treat AgentQ as a recommendation/policy source, not a replacement provider unless a plugin implements a routing provider.

Suggested AgentQ integration milestones:

1. Native AgentQ tools in Roam (read capacity/recommend/queue/review; optional write switches) rather than adding AgentQ as MCP if polymorphic tools suffice; expose AgentQ as MCP as the quick path.
2. Profile/pick hint from AgentQ recommendations and capacity, keeping explicit model overrides.
3. Lane bridge: enqueue/dispatch from a session, status cards/blocks, review/land actions, task id link on session metadata.
4. Later: choose whether AgentQ dispatch starts Roam sessions directly on machines, or keeps its own pi/Claude executors and only reports results into Roam.

## Build backlog

### 1. Blocks plugin (highest leverage)

Surface: inline UI that agents and extensions can draw in a transcript without an iframe.

- Schema: display (markdown, callout, code, table, image, kv), rows (list with status/thread links), layout (stack, row, card, divider), inputs (choice, select, switch, text, textarea, number, slider), tuning (length, color, preview), actions (buttons), links (open pane/thing/session).
- Reuse: Elanor components and design tokens; `entryRenderer` for committed blocks; `toolCard` for calls; request types for answers; `SessionControl` for sends; HTML widgets for complex HTML previews if needed.
- Tools: `show_ui`, `ask_ui`, `open_ui`, `update_ui`; answers correlated by request/task id; persist final blocks as a plugin entry kind so reload and other clients agree.
- Difference from HTML widgets: compact, native-themed, typed, no sandboxed document, no script requirement.
- Avoid: a second theming system or a general web app framework.

### 2. Profiles kind

Surface: a profile is a named bundle that can be applied to a session or subagent.

- Contents: instructions text, skills refs, tool switches, MCP refs, model default, thinking level, session defaults, pane preset, optional worktree policy, optional system prompt section additions.
- Storage: user/global and project-override thing; config file support via `defineConfigFile` if profiles should be committed to repos.
- Application: start-screen profile picker and agent `profile` tool. If applying after make is racy, add an optional profile field to session make in core rather than mutating after start.
- Relation to existing things: profile overrides existing instructions/skills/defaults/tool switches for its place or session; no duplicate truth.

### 3. Lanes plugin and board

Surface: lead session starts worker sessions in git worktrees, tracks status, lands results.

- Worktree creation: VCS/git operation before session make; branch `pi/lane/<slug>` or similar; worktree under a private data/temp worktree root; clean-up rule on archive.
- Lane tools: `lane_start`, `lane_list`, `lane_message`, `lane_stop`, `lane_land`; child session links; question routing to lead/person.
- Board: a side part or app drawing a git graph projection from session rows, branch state, worktree paths, status marks and requests. Not new durable state beyond lane metadata.
- Land: fast-forward only, refuse dirty checkout, optional approval request, never push unless asked.
- Cross-machine: later; session location on machine plus branch ref mirroring only if needed.
- Reuse: subagents for cheap in-session agents; child sessions for isolated worktrees; agent-to-agent for messaging.

### 4. Browser pane and process/schedule registry

- Browser side part with URL/address piece, navigation, screenshot, click/type/eval tools, off-machine consent, and localhost port-forward injection.
- Process registry per session/folder with start/list/stop/wait, exit status, and wake-on-finish through `SessionControl`.
- Schedule kind with cron/interval/once, owner session/place, next run, missed-run policy, and a scheduler owner; use Durable sleeps where a worker can hold the sleep, else server-side waking (see ERNDL-1414).

### 5. Optional

- Native mobile wrapper around one Pi origin if PWA share targets, push, or background notifications are needed.
- Theme import and WCAG derivation if the theme catalogue is not enough.
- Composer/transcript presentation variants via tokens if the coding app needs a focused mode.

## Plugin versus core boundary

Most work can live in plugins because Pi Roam exposes:

- Apps (`appView`), page views, side parts, session and composer parts, rail sections/rows/actions, transcript renderers and tool cards, chrome tokens, home tiles, settings and preference parts, modal routes, commands and keys.
- Kinds, workspaces, things, requests, agent tools, harness parts and hooks, server and worker facets, config files, policy hooks.
- Dock/address pieces, history, phone layouts and PWA support.

Core changes are justified only for:

1. Atomic session creation fields such as `profile` or `worktree` if plugin-side post-make configuration races.
2. A richer derived session status vocabulary if lanes need blocked/error distinct from existing marks.
3. Server-side waker for scheduled sessions if Durable sleeps in workers cost too much.

Do not fork the coding app or the web kit; contribute through tokens and registries so theme, phone layout and future upgrades keep working.

## What not to copy from Superego

- Electron as the primary shell.
- Own protocol generation if Chord contracts already cover the plugin surface.
- Delta-only Chord use; Pi Roam's full facet/thing model is the stronger part.
- Per-machine daemon unless offline or machine-local execution is a requirement; Pi Roam's server + machine environment model already covers remote work.
- Loading every extension eagerly; Pi Roam's switches plus code mode solve context size.
- Worktree/board as backend core; keep it a profile and plugin projection.

## Suggested first prototype

Build in this order, one plugin repo each:

1. `pi-blocks`: schema, transcript renderer, four tools, one request-backed answer path, component and harness tests.
2. `pi-lanes`: worktree helper, lane tools, board side part, land action; test on one repo with two lanes.
3. `pi-profiles`: profile kind and apply path; measure whether core make support is needed.
4. `pi-processes` / `pi-schedules`: start with a job kind and wake-on-exit, then schedules.

Each should ship with a README, docs topics for the docs tool, and tests at the plugin tiers.
