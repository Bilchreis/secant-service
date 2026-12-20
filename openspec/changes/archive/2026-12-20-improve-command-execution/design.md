# Design

## Context

See `proposal.md` for motivation and scope.

Today:
- `SecantServiceWeb.DashboardComponents.ModuleDetail` renders `Header -> Channels -> Plot -> Parameters -> Commands -> Module properties`. Each command in the bottom section is a `CommandDisplay` LiveComponent (`variant: :row`, `location: "inspector"`).
- `SecantServiceWeb.Components.CommandDisplay` renders either a direct submit button (no-arg commands) or a button opening a modal (commands with `datainfo["argument"] != nil`). That modal currently displays raw datainfo JSON in a `<pre>` and a single text input validated via `NodeControl.validate/3`.
- `SecantServiceWeb.Components.ParameterValueDisplay` already has a structured modal for `struct`/`tuple` parameters using `SecantServiceWeb.Components.ParameterFormFieldComponents` and `NodeControl.validate_modal/3`, seeded from `flattened_form_map/6`. However, `validate_modal/3` assumes a pre-existing valid JSON composite in `params["value"]`, calls `Jason.decode/1` directly on nested fields (breaking unquoted strings and blank optional fields), never reverse-syncs edits from the JSON preview back to member fields, and `ParameterFormFieldComponents` lacks `step="any"` for `double`, `"choose..."` prompts on `enum`/`bool`, and optional-member styling.

No database migrations are needed (hypertables and existing data are untouched), and no plot or database queries are changed (zero additional query count or payload on long recordings).

## Goals / Non-Goals

**Goals:**
- Put all live module commands within one click right under the Plot in `ModuleDetail` without losing the detailed grouped Commands list below Parameters.
- Reuse one shared, bug-free recursive SECoP value-form implementation (`ParameterFormFieldComponents` + `NodeControl` modal helpers) for both `CommandDisplay` (all argument types) and `ParameterValueDisplay` (composite parameters).
- Guarantee safety-first blank initialization for command arguments while preserving entered values across runs within a session.

**Non-Goals:**
- Changing generic dashboard module cards or `sv_command` in custom system views.
- Adding a live sync bus between separate `CommandDisplay` instances (e.g., card vs inspector bar vs bottom list); `InFlight` already prevents concurrent duplicate runs, and each instance shows flash feedback + local result/highlight where clicked.
- Building dynamic add/remove row UIs for arbitrary-length `array` items, `blob`, or `matrix`.

## Decisions

### 1. Inspector quick command bar uses `CommandDisplay` (`:button` variant) with a distinct `location`
- In `ModuleDetail.module_detail/1`, when `@mode == :live` and `@module.commands != []`, render a compact flex-wrap section directly between the Plot section and Parameters sections.
- Sort buttons with `"stop"` first, `"go"` second, then remaining commands in their existing order.
- Pass `location="inspector_bar"`, `variant={:button}`, and `id={"inspector_bar:" <> @node_id_str <> ":" <> @module.name <> ":" <> command.name}` (with matching `id_str`). Because `CommandDisplay` namespaces modal and input DOM IDs by `@location`, the quick bar and bottom `:row` list never collide on LiveComponent IDs or DOM IDs.
- Add `title={@command.description}` on the `:button` variant of `CommandDisplay` so hovering a quick command button explains what it does.
- *Alternative considered*: Moving the entire Commands section above Parameters. Rejected because modules with many commands (or verbose descriptions) would push `value`/`target` parameters far down the panel; keeping compact buttons up top and full rows at the bottom gives the best of both.

### 2. Extract shared modal form state & two-way sync into `NodeControl`
Currently `flattened_form_map/6` lives in `ParameterValueDisplay` and uses `String.to_existing_atom/1`, while `validate_modal/3` only patches into an existing JSON string in `params["value"]`.

Instead, centralise the pure form-data logic in `NodeControl` (or a dedicated helper module under `SecantService.NodeControl` / `SecantServiceWeb` — keeping it in `NodeControl` keeps all datainfo validation and value assembly in one place):
- **`flatten_value(value, datainfo, max_depth \\ 1)`**: Produces a flat `%{"value.foo" => text, ...}` map from a decoded value (with atom or string keys via `ValueFormat.member/2`, never `String.to_existing_atom/1`):
  - For `string` leaves: store the plain unquoted string (so the input displays `sample_A`, not `"sample_A"`).
  - For `bool` leaves: store `"true"` / `"false"` (or `""` when `nil`/absent).
  - For `enum` leaves: store `Integer.to_string(code)` (or `""` when `nil`/absent).
  - For numeric / array / depth-capped composite leaves: store `Jason.encode!(val)` (or `""` when `nil`/absent).
  - For `nil` top-level value (e.g., fresh command argument): return `%{}` (all fields blank) rather than `%{"value" => "null"}`.
- **`validate_modal(unsigned_params, datainfo, form, opts \\ [])`**:
  - Two explicit edit directions based on `unsigned_params["_target"]`:
    1. **Raw JSON preview edited (`"value"` in `_target`)**: Decode `unsigned_params["value"]` with `decode_input/2` and validate against `datainfo`. When valid JSON decodes cleanly (even if partially valid for a composite), re-flatten the decoded value into `"value.<member>"` entries in `form.params`/`form.source` and clear stale member errors; when invalid JSON, record the parse error on `:value` and leave existing member inputs untouched.
    2. **One or more field inputs edited (`"value.<path>"` in `_target`, or scalar `"value"` for non-composite command args)**:
       - Validate each edited field using `decode_input(raw, field_info)` (so plain strings work unquoted!).
       - Treat blank (`""` or `nil`) on an **optional** `struct` member as valid and **remove** that key from the assembled struct map.
       - Treat blank on a **required** field as clearing that member (removing it from the struct map or setting `nil` in a tuple) and clearing any previous parse error while typing; on submit (or overall validation), `validate_against_datainfo/2` reports missing required fields cleanly.
       - **Assemble composite from base + fields**: Start from decoded existing `form.params["value"]` when it matches the expected container (`is_map` for `struct`, `is_list` for `tuple`), or initialize an empty container (`%{}` for `struct`, `List.duplicate(nil, length(members))` for `tuple`) when starting from blank/`null`. Apply every valid non-blank member from `unsigned_params` (and delete blank optional struct keys). Encode the assembled value into `form.params["value"]` (pretty JSON) whenever at least one field is filled; if all fields are blank, keep `form.params["value"]` as `""` (not `"null"`).
       - Note on tuples with partial blanks while typing: while the user has only filled item 1 of a 2-item tuple, keeping `[1, null]` in the preview (with an overall validation error until item 2 is filled) makes progress visible and blocks submission until every element validates.
  - **On submit (`validate_modal_submit` or validating all fields on submit)**: Re-validate every visible member field and the assembled `"value"` against `datainfo`; block submission if `"value"` is blank or any field/overall error exists.
- *Alternative considered*: Rebuilding the JSON preview purely on the client with a JS hook. Rejected because SECoP datainfo validation rules (scaled ints, ASCII vs UTF-8 strings, optional struct members, tuple arity, min/max) already live and are tested in `NodeControl` on the server, and LiveView's `phx-change` already drives validation cleanly.

### 3. Unified `ParameterFormFieldComponents` improvements
Update [parameter_form_field.ex](file:///home/peter/git-repos/github/bilchreis/secant-service/lib/secant_service_web/components/parameter_form_field.ex) so both `CommandDisplay` and `ParameterValueDisplay` benefit:
- `input_numeric`: add `step={if @datainfo["type"] == "double", do: "any", else: "1"}` and pass `placeholder` showing unit and limits (via `ValueFormat.unit/1` and `ValueFormat.limits/1`) alongside the `(i)` tooltip.
- `input_bool`: replace the checkbox with `<.input type="select" options={[{"true", "true"}, {"false", "false"}]} prompt="choose…" ... />` so unset/omitted is distinct from `false`.
- `input_enum`: add `prompt="choose…"` (opt-outable if needed for inline non-modal parameter set where current value is already selected, or enabled whenever value may be unset) and sort options cleanly (by code or name; sorting by code matches `history_parameter`).
- `input_string`: accept plain text (`type="text"`), with placeholder showing length/ASCII hints if helpful.
- `input_struct`: sort members with required members first (alphabetically) and optional members after (alphabetically), and display a subtle `(optional)` tag next to optional member names.
- `input_parameter`: support `path: ["value"]` for **top-level scalar arguments** as well as `struct`/`tuple` (today `ParameterFormFieldComponents` already supports `path` defaulting to `["value"]` for every type!). When a command argument is a scalar (`double`, `int`, `scaled`, `bool`, `enum`, `string`, `array`), rendering `<.input_parameter>` directly gives the right control without needing a separate code path.
  - Note on top-level scalar + JSON preview: for composite (`struct`/`tuple`) command arguments, the editable JSON preview textarea is `name="value"` while fields are `name="value.<member>"`. For a top-level scalar command argument (`double`, `enum`, `bool`, `string`, `array`), the control itself already targets `"value"` — if we also show a separate editable JSON preview textarea, both inputs would share `name="value"` and conflict in HTML form submission!
  - **Resolution**: For **composite** (`struct`/`tuple`) arguments, render `<.input_parameter>` (which uses `value.<member>` names) plus the editable `name="value"` JSON preview textarea below it (same proven layout as `ParameterValueDisplay`). For **scalar** (`double`/`int`/`scaled`/`bool`/`enum`/`string`/`array`) arguments, render `<.input_parameter>` as the single `name="value"` control and show a compact read-only JSON payload preview (e.g. `<code>` line showing the normalised JSON that will be sent, or omit the redundant textarea) — OR give the preview a distinct name (`raw_json`) if editable. Actually, for a scalar `enum`/`bool`/`double`/`string`, the single typed control *is* already simpler and unambiguous, while for `array` the input *is* JSON text; keeping the editable JSON preview textarea for `struct`/`tuple` (and showing a compact live payload preview for scalars, or using `name="json_preview"` synced with `"value"`) avoids duplicate `name="value"` collisions completely! Let's use a distinct `json_preview` or render the editable textarea for composite arguments and a synced read-only/editable preview without duplicate `name` attributes. Wait — even cleaner: in `CommandDisplay`, for `struct`/`tuple` the fields are `value.<member>` and the editable textarea is `name="value"`; for scalar types the typed control is `name="value"` and a compact read-only preview line shows the exact JSON that will be sent (only when valid), while the raw Argument datatype lives in a collapsed `<details>` in both cases. Wait: let's check our spec requirement:
    > "The modal SHALL also include an editable JSON preview synced two-way with the form controls"
    If we give the JSON preview textarea `name="json_preview"` (or only use `name="value"` for the textarea and `name="scalar_value"` for top-level scalars, mapping `scalar_value` <-> `value` in `validate_modal`), then **even scalar commands** have a clean, non-colliding editable JSON preview if needed — OR even better, `name="value"` is ALWAYS the canonical JSON preview textarea (just like `ParameterValueDisplay`!), and `<.input_parameter>` uses `path: ["arg"]` (so fields are `arg`, `arg.target`, `arg.pos.f0`)!
    WAIT A SECOND! Think how clean that is:
    - If `ParameterFormFieldComponents` accepts `path: ["value"]` (existing default for `ParameterValueDisplay` where `value` is composite so children are `value.<member>`) OR for scalar top-level inputs uses `path: ["input"]`, then `name="value"` is ALWAYS the single canonical JSON textarea with zero name collision for ANY type (scalar OR composite)!
    - Let's verify: for `struct` with `path: ["value"]`, children are `value.target`, `value.rate` — never `"value"`. For `tuple` with `path: ["value"]`, children are `value.f0`, `value.f1` — never `"value"`. Only when `depth == 0` AND the top-level type is NOT `struct`/`tuple` would `path: ["value"]` collide with the textarea `name="value"`. So using `path: ["arg"]` for the form fields in `CommandDisplay` (or `path: ["field"]` in both modals) makes EVERY type uniform: form controls are always under `field` (`field` for scalar, `field.target` for struct, `field.f0` for tuple), and the JSON preview textarea is always `name="value"`!
    - Wait: check existing tests in `test/secant_service/node_control_test.exs`! Lines 120-165 test `validate_modal` with `_target: ["value.speed"]`, `"value.pos.f1"`, etc. Keeping `path: ["value"]` for `struct`/`tuple` preserves 100% compatibility with existing `validate_modal` tests and conventions, and for top-level scalar command arguments we simply use `path: ["arg"]` (mapping `"arg"` to the root path `[]` in `get_datainfo_by_path` / `put_validated`) while keeping `"value"` as the canonical JSON preview! That preserves full backwards compatibility AND avoids any duplicate `name="value"` HTML field!

### 4. `CommandDisplay` modal lifecycle & session memory
- On `init/9`, initialize `arg_form` with empty `"value" => ""` and no pre-filled member keys.
- When `open_arg_modal` / `close_arg_modal` runs, only toggle `show_arg_modal` — do NOT reset `arg_form`!
- When `update/2` runs on unrelated parent re-renders while `command.id` is unchanged (lines 34-38 of `command_display.ex`), `arg_form` is already preserved. Only when `command.id` changes (e.g., node reconnected with a new description) does `init/9` reset `arg_form`.
- When a command completes (`update(%{return_value: ...}, socket)`), keep `arg_form` intact so the user can tweak a field and click `Run` again immediately.
- In `CommandDisplay`, show the editable JSON preview inside the modal (for composite arguments right below the fields, collapsible or compact 4-row textarea) and wrap the raw Argument datatype `<pre>` in `<details class="mt-2 rounded border border-line"><summary ...>Argument datatype</summary>...</details>` (collapsed by default).

### 5. `ParameterValueDisplay` modal compatibility
- Update `ParameterValueDisplay` to use the shared `NodeControl.flatten_value/3` instead of its private `flattened_form_map/6` with `String.to_existing_atom/1`.
- When `open_parameter_value_modal` is clicked and the user hasn't edited the modal draft yet (or when `parameter_value` was `nil` on mount and later arrived via live updates), refresh the modal form from the current `parameter_value` if it was `nil`/untouched, so opening the modal on a parameter that loaded asynchronously shows its real live values instead of `"null"`.
- Inline `set_form` (`variant: :row` / `:target`) for `enum` keeps working as before (no `"choose..."` prompt needed when pre-populated with the live enum value, or `prompt` passed as an optional attr `prompt` to `input_enum`).

## Risks / Trade-offs

- **Two `CommandDisplay` LiveComponents for the same command in the inspector (`inspector_bar` + `inspector`)** → `InFlight` already prevents concurrent duplicate runs across both instances, and distinct `location` values prevent modal/input DOM ID collisions. Local `last_result` stays on the component where the user clicked (plus the global flash toast), which matches the existing card-vs-inspector behavior and avoids extra parent-LiveView coordination.
- **Browser `<input type="number">` quirk with scientific notation or partial typing** → Setting `step="any"` on `double` fixes standard decimal rejection (`2.5`, `-0.001`). Note that browsers still pass empty string `""` for partially typed invalid numbers like `"1e"`, which `NodeControl` handles safely without crashing; server-side validation remains the source of truth.
- **Deeply nested composites (`depth >= max_depth`)** → Beyond `max_depth` (default `1`, i.e., a struct/tuple inside a struct/tuple), `input_parameter` falls back to a JSON text input for that nested member, which still syncs with the overall JSON preview and validates recursively via `NodeControl.validate_against_datainfo/2`.
- **Existing `bool` checkbox styling in parameter modals changes to a `true`/`false` select** → Slightly wider than a checkbox, but eliminates the ambiguity between "unset/omitted" and `false` and matches the existing inline `bool` select in `ParameterValueDisplay`.

## Migration Plan

No database migration, config change, or deployment step required. Pure UI and validation code change; rolling back is a simple git revert.
