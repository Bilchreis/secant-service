# Proposal

## Why

A view body has no state: it is a function of `sys`. A view that needs some (which technique of a potentiostat queue is chosen, which queue item is open for editing) can already render a LiveView component of its own, since the service compiles everything in the definitions directory and calls the body inside the page. But such a component cannot run a command: the page runs commands only on the `sv_command` event its widgets' forms send from the browser. secant-systems' `potentiostat-queue-editor` change needs this to build `_submit`, `_move` and `_edit` arguments on the server.

## What Changes

- `SecantServiceWeb.SystemView.run_command/4` (`sys`, role path, command, argument as JSON text or nil): called from a LiveView component that a view body renders, it has the page run the command as if an `sv_command` widget had been pressed. The same checks apply (declared by the view, live page of the node's current session, node connected, argument valid against the command's datainfo), the same limit of one pending run per command, and the same timeout.
- The outcome is reported where the widget's is: `sys.writes[{:cmd, role, command}]` and, for an invalid argument, `sys.drafts`. The component reads them from the `sys` it is given.
- In a historical view the function does nothing.
- The guide (`guides/system-views.md`) gets a section on views with state: a body may render a LiveView component defined in the definitions directory, pass it `sys`, run commands from it with `run_command/4`, read the feedback, and bring a script as a runtime colocated hook. The `Context` moduledoc names `writes` and `drafts` as readable by such components.

Out of scope:

- Writing a parameter from a component (`sv_write`'s counterpart). No view needs it yet; the widgets cover writes.
- New widgets (a schema form, a sortable list). The view that needs them builds them itself.
- Any change to matching, loading or checking definitions, to the historical view's page, or to how widgets send.
- A content security policy for scripts, and with it a nonce for runtime hooks.

## Capabilities

### New Capabilities

None.

### Modified Capabilities

- `system-view-widgets`: a command can also be run by a view's own component, under the rules that hold for a command widget.
- `system-views`: a view body may render a component with state of its own.

## Impact

- `lib/secant_service_web/system_view.ex`: `run_command/4`.
- `lib/secant_service_web/live/systems_live/show.ex`: the `sv_command` event and the new message share one function.
- `lib/secant_service_web/system_view/context.ex`: moduledoc.
- `guides/system-views.md`, and the moduledoc of `SecantServiceWeb.SystemView`.
- `test/support/systems/`: a sample view with a component; `test/secant_service_web/live/system_view_live_test.exs`.
- No database change, no change to recording or to node connections.
