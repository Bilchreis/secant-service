# Tasks

## 1. Navigation builder

- [x] 1.1 Create `SecantServiceWeb.SystemNav` with `rows/2`, moved from `SystemsLive.Index.flatten/2` (rows in natural order, repeat leaves dropped, `ancestors`, `subsystems`, `view?`), and switch `SystemsLive.Index` to it; verify `mix test test/secant_service_web/live/systems_index_live_test.exs` passes unchanged
- [x] 1.2 Add `SystemNav.node_entries/4`: one entry per openable top-level system with `target` (itself if it has a view, else the first member with one) and `members` pruned to rows with a view or a descendant with one, each with `depth` and `view?`; verify with unit tests in `test/secant_service_web/system_nav_test.exs` for: top-level with a view, view only on a subsystem (`target` = first subsystem in natural order), no view anywhere (no entry), a container subsystem without a view kept as a label, a viewless leaf dropped, a shared subsystem listed once, two top-level systems on one node giving two entries with separate members
- [x] 1.3 Add `module_count` to each entry (distinct modules reached through the system's roles and its subsystems' at any depth, cycles and shared subsystems included) and `SystemNav.sort/1` (module count descending, then node address, then natural local name); verify unit tests for: the larger system first across two nodes, a module reached through two roles counted once, a shared subsystem's modules counted for both systems, a cycle terminating, and ties ordered by address then name (`cryo_2` before `cryo_10`)
- [x] 1.4 Add `SystemNav.current/3` (the entry whose members contain `address/local_name`); verify unit tests for a top-level system, a nested subsystem and an unknown name

## 2. Components

- [x] 2.1 Load the `daisyui` skill, then add `SecantServiceWeb.SystemViewComponents.SystemNav` with `system_tabs/1` (styled like `NodeTabs.node_tabs/1`: state dot, local name, `equipment_id · address`, `aria-current="page"` and `border-primary` on the current tab, `<.link navigate>` to each entry's `target`) and `subsystem_menu/1` (daisyUI dropdown, menu indented by depth, labels for members without a view, current member marked, scrollable at `max-h-[60vh]`), with the DOM ids from design.md; verify with component render tests (`rendered_to_string` + `LazyHTML`) for current marking, the tab link targets, label vs. link members, and no menu when fewer than two members have a view

## 3. Live view

- [x] 3.1 In `SystemsLive.Show`, compute the own node's entries in `load/1` (from the held description and `@connected`) and render `system_tabs` above `#system-header` and `subsystem_menu` inside it; verify in `system_view_live_test.exs` that the view of a top-level system shows `#system-tabs` with its tab marked current and `#subsystem-menu` listing its subsystems, that a subsystem's view marks its top-level tab and its own menu entry, and that a node with two top-level systems shows both tabs in the first render with the menu limited to the current one's tree
- [x] 3.2 On a connected mount, `start_async(:nav_nodes, …)` reading every other node in parallel (`Task.async_stream`, 1 s timeout, `:kill_task`, `client_state/2` with 500 ms), merging into `@nav_nodes` in `handle_async`, skipping failures and never replacing the own node's slot; verify with a test of two fake nodes showing both nodes' tabs, the one with more modules first even when its node's address sorts later, and that the existing "another node stuck in its handshake does not delay the mount" test still passes with the stuck node missing from the tabs
- [x] 3.3 Handle other nodes' `node_services_ready` (re-read that node with `start_async({:nav_node, id}, …)`), `node_services_stopped` (drop its entries, never the own node's) and `state_change` (update `connected?`); verify tests: a node starting its services adds its tab without reload, at the position its module count gives, stopping removes it, a disconnect marks its tab, and stopping the own node's services keeps the own tab marked
- [x] 3.4 Render the tabs (without menu) in the `:starting`, `:unknown_node` and `:no_view` states; verify a test that an unknown system's page shows the other nodes' tabs
- [x] 3.5 Verify switching: a test that clicking another node's tab and a subsystem menu entry navigates (`follow_redirect`/`assert_redirect`) to `/systems/<address>/<target>`, including a tab of a viewless top-level system landing on its first subsystem with a view; and that the existing definitions-load re-mount test still passes with the tabs rebuilt
- [x] 3.6 Update the `SystemsLive.Show` moduledoc with a "Navigation" section (own node synchronously, other nodes via `start_async`, what follows which message); verify it reads correctly in `mix docs`-style rendering of the moduledoc (no broken headings)

## 4. Integration

- [x] 4.1 Check the page in the running dev server (user-managed; do not start it) with the `run-app` skill: tabs and menu on `gas_dosing`, switching to a subsystem and back, light and dark themes, a 375 px wide viewport without horizontal scroll; verify with screenshots
- [x] 4.2 Run `mix precommit` and fix anything it reports; verify it exits 0

## Workflow follow-up

- Archive this change after review.
