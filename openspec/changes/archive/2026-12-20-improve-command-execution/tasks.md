# Tasks

## 1. Shared Modal Validation and Two-Way Form Sync

- [x] 1.1 Add `NodeControl.flatten_value/3` (using string/atom-safe member lookup without `String.to_existing_atom/1`, unquoted string values, and blank maps for `nil` top-level values) and verify with unit tests in `test/secant_service/node_control_test.exs` (`mix test test/secant_service/node_control_test.exs`).
- [x] 1.2 Update `NodeControl.validate_modal/3` (and submit-validation helper) to support blank/`null`-start composite assembly, plain unquoted `string` fields, omitting blank `optional` struct members, clearing/reporting missing required members, top-level scalar `"arg"` field mapping, and reverse-syncing valid JSON preview edits back into form fields; verify all paths with unit tests in `test/secant_service/node_control_test.exs` (`mix test test/secant_service/node_control_test.exs`).

## 2. Shared SECoP Form Field Components and Parameter Modal Fixes

- [x] 2.1 Update `SecantServiceWeb.Components.ParameterFormFieldComponents` to add `step="any"` for `double` and `step="1"` for `int`/`scaled` with unit/limit placeholders, replace `input_bool` checkbox with an explicit `true`/`false` select with `"choose…"` prompt, add optional `prompt` support to `input_enum`, sort `struct` members (required first, optional after) with an `(optional)` indicator, and support top-level scalar `path` (e.g. `["arg"]`); verify component rendering with tests in `test/secant_service_web/parameter_value_display_test.exs` (`mix test test/secant_service_web/parameter_value_display_test.exs`).
- [x] 2.2 Update `SecantServiceWeb.Components.ParameterValueDisplay` to use `NodeControl.flatten_value/3`, refresh untouched modal state when opening the modal after a `nil` initial value, and keep inline `enum`/`bool` set forms working; verify with tests in `test/secant_service_web/parameter_value_display_test.exs` (`mix test test/secant_service_web/parameter_value_display_test.exs`).

## 3. Ergonomic Command Argument Modal (`CommandDisplay`)

- [x] 3.1 Update `SecantServiceWeb.Components.CommandDisplay` to render `<.input_parameter>` for any non-null command `argument` datainfo, add an editable two-way-synced JSON preview, move the raw Argument datatype JSON into a collapsed `<details>` block, start all fields blank (no pre-filled defaults), preserve entered values across runs and modal close/reopen within the session, add hover `title={@command.description}` on `:button` variant, and validate via `NodeControl.validate_modal/3` before executing; verify all command argument scenarios (struct with required/optional fields, tuple, scalar enum/bool/double/string, blank-submit blocking, session persistence, JSON preview sync) in `test/secant_service_web/command_display_test.exs` (`mix test test/secant_service_web/command_display_test.exs`).

## 4. Inspector Quick Command Bar (`ModuleDetail`)

- [x] 4.1 Add the live-mode quick-action command button row to `SecantServiceWeb.DashboardComponents.ModuleDetail` directly between the Plot section and the Parameters section (ordered with `stop`, `go` first, using `CommandDisplay` `:button` variant with `location="inspector_bar"`, hidden when a module has no commands or in non-live history mode) while keeping the full grouped Commands section below Parameters; verify DOM ordering, presence/absence in live vs history mode, command ordering, and generic-card isolation in `test/secant_service_web/live/dashboard_live_test.exs` (`mix test test/secant_service_web/live/dashboard_live_test.exs`).

## 5. Final Verification

- [x] 5.1 Run `mix precommit` and verify formatting, compilation, and the full test suite pass with zero warnings or failures.
