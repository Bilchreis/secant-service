# Tasks

## 1. What the user did stays

- [x] 1.1 Give "Description JSON" in `module_detail.ex` an id with the module's name and `phx-mounted={JS.ignore_attributes(["open"])}`; verify with a dashboard LiveView test that finds it by id with that attribute, and another id after selecting another module
- [x] 1.2 Do the same for "Argument datatype" in `command_display.ex`, with the command's id string; verify in `command_display_test.exs`
- [x] 1.3 Move the `CopyToClipboard` hook to `assets/js/copy_button.mjs`, using `this.js()` and a single timer that another click and `destroyed()` clear; verify with `copy_button.test.mjs`: copied, refused, pressed twice, destroyed before the two seconds are over, answered late
- [x] 1.4 Try both in a browser on the real dashboard (the test environment's app with a simulated node, if the dev server is not running): open the JSON and copy a UUID while the node loses its connection and comes back; verify that the JSON stays open and the feedback lasts two seconds, and that both fail with the old code
- [x] 1.5 Reset the button of the time range slider in `echarts_chart.js` with `this.js()`; verify in a browser that it is not pressed after another plot is loaded and the page updates, and that it is with the old code

## 2. Lists that send only what changed

- [x] 2.1 Add `:key` to the groups shown and hidden in `node_tabs.ex`; verify that the dashboard's group tests pass, including a node that connects and one that is closed
- [x] 2.2 Add `:key` to the groups and tabs of the rail in the `SystemNav` component; verify that `system_view_nav_live_test.exs` passes
- [x] 2.3 Add `:key` to the distributed systems, sections and rows in `SystemsLive.Index`; verify that `systems_index_live_test.exs` passes, with a test for a subsystem shared by two systems if there is none

## 3. Development and tests

- [x] 3.1 Add `system_view` and `session_interval` to the live reload pattern in `config/dev.exs`; verify that the pattern matches the path of all five files with templates there, and not that of `lib/secant_service_web/systems.ex`
- [x] 3.2 Require `{:phoenix_live_view, "~> 1.2"}` in `mix.exs`; verify that `mix deps.get` leaves `mix.lock` unchanged
- [x] 3.3 Set `test_warnings: [missing_form_id: :raise]` in `config/test.exs`; verify that the whole test suite passes, and that a form without an id fails a test when tried by hand

## 4. Rules for agents

- [x] 4.1 Rewrite the hand-written part of `AGENTS.md` as described in design.md; verify that it names `MyApp` only to explain the generated examples, and no `my_app` or `current_scope`, and that the modules and files it names exist
- [x] 4.2 Run `mix usage_rules.sync`; verify that it changes nothing below the marker and that `mix usage_rules.sync --check` passes

## 5. Final check

- [x] 5.1 Run `mix precommit` and fix what it reports

## Workflow follow-up

- Open an issue for colocated CSS, with the finding about the watcher and the Tailwind upgrade.
- Close #330 with the table "Not adopted" from design.md.
