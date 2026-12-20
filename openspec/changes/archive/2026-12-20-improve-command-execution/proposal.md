# Proposal

## Why

Running non-standard SECoP commands in the live dashboard is awkward today: in the module inspector, all commands are buried below the parameter list, and commands that take arguments force users to type raw JSON by hand into a single text field even for structured (`struct`/`tuple`) or typed (`enum`, `bool`, numeric, `string`) arguments (GitHub issue #25). At the same time, the shared composite-value modal used for parameter change requests has several form and validation bugs that also affect structured command arguments.

## What Changes

- Add a quick-action row of clickable command buttons in the live module inspector directly between the Plot and Parameters sections, ordered with standard commands (`stop`, `go`) first and showing command descriptions on hover, while keeping the full grouped Commands section at the bottom of the inspector.
- Replace the raw JSON-only argument input in `CommandDisplay` with generated typed form inputs for all SECoP argument types (`struct`, `tuple`, `double`, `int`, `scaled`, `bool`, `enum`, `string`, `array`), using safety-first blank initial values, omitting unfilled `optional` struct members, and remembering entered values in the modal across runs during the session.
- Keep an editable two-way-synced JSON preview in the command argument modal and move the raw Argument datatype JSON into a collapsed `<details>` disclosure.
- Fix shared composite-value form and validation bugs in `ParameterFormFieldComponents`, `ParameterValueDisplay`, and `NodeControl` so both command argument modals and composite parameter change modals handle:
  - `double` decimal inputs (`step="any"`) vs integer/scaled inputs (`step="1"`),
  - plain unquoted text in `string` fields inside `struct`/`tuple`,
  - optional `struct` members (marked optional in the UI and omitted from JSON when left blank),
  - explicit `true`/`false` selects with a `"choose..."` prompt for `bool` and a `"choose..."` prompt for `enum` when unset,
  - assembling composite values cleanly when starting from an empty/blank or `null` base value,
  - reverse-syncing edits made in the JSON preview back into the individual form fields, and
  - reading struct members without calling `String.to_existing_atom/1`.

Out of scope:

- Adding non-standard commands to generic dashboard module cards (generic cards continue to show only `stop`/`go`, and acquisition cards `prepare`/`go`/`hold`/`stop`; custom system cards already opt into arbitrary commands via `card_command/1`).
- Changing `sv_command` or other widgets in custom system views (`SecantServiceWeb.SystemView.Widgets`).
- Showing the quick command button row in read-only history/data-browser mode.
- Interactive element builders for `blob`, `matrix`, or variable-length `array` items beyond the existing text/JSON input.
- Database schema changes, recording changes, or `secant_client` protocol changes.

## Capabilities

### New Capabilities
- `command-execution`: Live inspector quick-action command bar and ergonomic, safety-first command argument modal for running SECoP commands.
- `structured-value-forms`: Shared recursive SECoP datainfo form inputs and two-way JSON validation/sync used by command argument modals and composite parameter change modals.

### Modified Capabilities

None.

## Impact

- `SecantServiceWeb.DashboardComponents.ModuleDetail`: adds the live quick-action command bar between Plot and Parameters while keeping the bottom Commands section.
- `SecantServiceWeb.Components.CommandDisplay`: replaces raw argument input with shared typed form fields, blank-start initialization, session value persistence, two-way JSON preview, and collapsible datatype disclosure.
- `SecantServiceWeb.Components.ParameterFormFieldComponents`, `SecantServiceWeb.Components.ParameterValueDisplay`, and `SecantService.NodeControl`: shared form rendering, blank/optional-aware flattening and assembly, and two-way JSON/field validation fixes.
- Tests covering `NodeControl`, `CommandDisplay`, `ParameterValueDisplay`, and `DashboardLive`.
- No database migrations, no changes to recording or node supervision, and no new dependencies.
