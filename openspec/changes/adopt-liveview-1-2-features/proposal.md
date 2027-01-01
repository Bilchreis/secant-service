# Proposal

## Why

The app runs on LiveView 1.2.18, but issue #330 asks which of its features it should use. Two independent reviews of the code found few new features worth adopting now. They did find two places where an update of a page undoes what the user just did, lists that are re-sent whole when one entry is added, and project rules for agents that still describe a freshly generated app.

## What Changes

- **Opened details stay open.** "Description JSON" of a module and "Argument datatype" of a command close by themselves when the page updates, the second one with every character typed. They get the protection the app's three other foldable parts already have.
- **"Copied!" stays for its two seconds.** An update of the page resets the button's feedback at once today.
- **The button of a plot's time range slider shows whether the slider is open**, also after another plot was loaded.
- **Lists that grow and shrink send only what changed**: the dashboard's nodes, the rail of systems and the Systems page.
- **Development reloads the page** after edits in `system_view/` and `session_interval/`, which hold five files with templates and are not watched today.
- **Tests fail for a form with `phx-change` and no id**, which LiveView only warns about. Such a form loses its input after a reconnect.
- **`mix.exs` requires LiveView `~> 1.2`**, as the test setting needs it.
- **The hand-written part of `AGENTS.md` describes this app**: its real module names, no rules for things it does not have, and short rules for the points above. The generated part is current: `mix usage_rules.sync` changes nothing, and its configuration stays.

### Out of scope

- **Colocated CSS**, and the newer Tailwind it needs. It builds correctly, but the CSS watcher in development breaks on it (see design.md). It gets an issue of its own.
- **A warning before leaving with unsent input.** It needs a decision on how it should behave, and belongs to #327.
- **`<.portal>`** for the module panel in system views: to be decided in #328.
- **Other 1.2 features** without a use here; design.md lists them with the reason.
- **A database migration.** Nothing stored changes.

## Capabilities

### New Capabilities

- `live-page-state`: what a user has opened or triggered on a page stays while the page updates.

### Modified Capabilities

None.

## Impact

- **Pages:** the dashboard and the historical view of a node (module details, commands, node list), the Recordings page (copying a UUID), the system views (rail) and the Systems page. They look the same.
- **Code:** `ModuleDetail`, `CommandDisplay`, `NodeTabs`, `SystemNav` (component), `SystemsLive.Index`, `assets/js/app.js`, `assets/js/charts/echarts_chart.js`.
- **Setup:** `mix.exs`, `config/dev.exs`, `config/test.exs`, `AGENTS.md`. The locked dependency versions do not change.
- **secant-systems:** not affected.
