# Design

## Context

See proposal.md for the motivation. Two reviews were made independently, one by Claude and one by Gemini, and compared. Where they disagreed or had only inferred something, it was tried out: in Chrome with a small page on the project's own LiveView 1.2.18, or in a copy of the project.

LiveView removes attributes that the server did not render whenever it patches an element. `open` on `<details>`, and a class or `data-*` attribute set by a script, are such attributes. This happens when the page or component around them renders again, not with every value.

| Tried | Result |
|---|---|
| Open `<details>`, page updates | closes; with `JS.ignore_attributes(["open"])` it stays open |
| Script sets `data-tip` and a class, page updates | reset; set through `this.js()` they stay |
| 15 list entries, one added in front | 1488 bytes sent, with `:key` 228 |
| 15 list entries, first one removed | 1301 bytes sent, with `:key` 124 |
| One entry changed, or all replaced | the same with and without `:key` |
| Rail's CSS colocated, Tailwind 4.3.5 | same rules in the build, in another order |
| The same with the CSS watcher running | 4 of 5 edits did not reach the CSS |

No query and no plot changes, and there is no migration.

## Goals / Non-Goals

**Goals:**
- Use what LiveView offers in place of scripts that work against it.
- Small changes that can be reviewed and reverted one by one.

**Non-Goals:**
- Using a feature because it is new.
- Changing how a page looks.

## Decisions

### `JS.ignore_attributes` for details
Both `<details>` get an id and `phx-mounted={JS.ignore_attributes(["open"])}`, as in `system_links.ex`, `system_nav.ex` and `close_nodes.ex`. The ids contain the module's name or the command's id string, so another module starts closed. Keeping the state on the server instead would cost a round trip and an assign for something only the browser needs.

### The copy button uses `this.js()`
The hook sets its hint and classes with `this.js().setAttribute`, `addClass` and `removeClass`, which LiveView keeps when it patches, as `.ModuleFilter` in `module_rail.ex` does. It has one timer, cleared by another click and in `destroyed()`. An answer of the clipboard to an earlier press is ignored. The hook moves to `assets/js/copy_button.mjs`, so that `node --test` can cover it like the other scripts. `phx-update="ignore"` was the alternative, but it would also freeze the button's text.

### The slider's button is reset with `this.js()` too
The button of a plot's time range slider switches `aria-pressed` with `JS.toggle_attribute`, which LiveView remembers. The chart reset it directly when it loaded another plot, so the next update of the page showed the button pressed beside a closed slider. Other hooks that change such attributes directly do it again in `updated()` and stay as they are.

### `:key` only where entries come and go
| List | Key |
|---|---|
| `NodeTabs`: groups shown, groups hidden | `group.key` |
| `SystemNav` rail: groups, and tabs in a group | `group.key`, `tab.key` |
| `SystemsLive.Index`: distributed systems, sections, rows | `system.root`, `group.key`, `row.local_name` |

LiveView raises for a key that occurs twice, so a key has to be unique by construction. These are: they come from grouping by that very key, or are listed once (`SystemNav.rows/3` drops repeats).

Gemini also proposed the module cards, the module rail and the lanes of a history. They stay as they are: their entries change in place or are replaced together, where the measurement shows no gain.

### Live reload names the two folders
`config/dev.exs` gets `system_view` and `session_interval` added to its pattern. Watching all of `lib/secant_service_web` would also reload for modules without templates.

### Missing form ids raise
`config/test.exs` sets `test_warnings: [missing_form_id: :raise]`. LiveView checks forms with `phx-change`. All nine forms in `lib` have an id, so this only guards new ones. The other checks already raise by default.

### `AGENTS.md`
Only the part above the `usage-rules-start` marker changes. No dependency ships rules for LiveView 1.2 yet, neither `phoenix` nor `phoenix_live_view`, so the project's own part has to say:
- `<details>` in a live page needs an id and `JS.ignore_attributes(["open"])`;
- a hook changes attributes and classes of elements that LiveView patches with `this.js()`, unless it does so again in `updated()`;
- `:key` for lists whose entries come and go, with a unique key;
- widgets of system views use plain inputs instead of `<.input>`;
- where to read on: `guides/design.md` and `guides/system-views.md`.

Rules for `current_scope`, authenticated routes and `MyAppWeb` go.

### Not adopted

| Feature | Reason |
|---|---|
| Colocated CSS | LiveView deletes `colocated.css` at the start of every compile and writes it again at the end. The Tailwind watcher notices the deletion, fails with "Can't resolve", and often misses the new file. That would affect every edit of a component. A production build is not affected. Scoped CSS would also not fit: the rail's rules cross components. |
| Tailwind 4.2.3 or newer | only needed for colocated CSS. It writes many rules differently, so it needs a visual check of all pages. |
| `phx-patch-focused` | not needed for selects: one that has focus goes back when the node refuses a choice (tried in Chrome). In a text field it could overwrite what is being typed. |
| `phx-no-unused-field` | the forms that send such fields are small, so only a few bytes are saved. Of those, only the forms of system views have to filter them out (`form_fields` in `SystemsLive.Show`), and that check has to stay. |
| `JS` in `push_event` | nearly all events carry chart or timeline data; the other two scroll, which `JS` cannot do. |
| `TagFormatter` | makes Node and prettier necessary for `mix format`, for nine scripts. |
| `navigation_type/2` | returns `patch` between two systems, as they share a LiveView, which that then turns into a `navigate`: a wasted round trip. |
| `phx:before-navigate` | needs a decision first (#327): a question in the way of someone who wants to stop something elsewhere can do harm. |

## Risks / Trade-offs

- [A duplicate key takes the page down, where a duplicate DOM id only draws it wrongly] → only keys that are unique by construction, and a test with a subsystem shared by two systems.
- [The page of a dependency renders a form without an id in a test] → the whole test suite runs with the setting; a single form can opt out with `phx-ignore-missing-id`.
- [Open details and the copy feedback cannot be seen by LiveView tests, which have no browser] → tests check the attributes and the script, and both are tried once in a browser.
