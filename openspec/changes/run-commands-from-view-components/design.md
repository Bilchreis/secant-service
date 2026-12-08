# Design

## Context

See proposal.md. In `SystemsLive.Show` the event `sv_command` (`role`, `command`, optional `arg` text) checks `sys.writable?`, looks the command up with `Widgets.command/3` (nil unless the view declares it), turns the text into JSON with `NodeControl.command_payload/2` against the argument datainfo, and sends through `start_write/4`, which keeps one pending run per target, claims the node-wide in-flight key and arms the timeout. The result arrives as `{:sv_write_result, …}` and lands in `sys.writes`; an invalid argument lands in `sys.drafts`.

A LiveView component runs in the process of the LiveView that renders it. Both pages already ignore messages they do not know (`handle_info(_message, socket)`).

Already true today and only to be written down: the definitions build compiles every `.ex` of the directory, so a component module defined there is loaded; a definitions load re-mounts open pages; LiveView 1.2 registers runtime colocated hooks in the browser without the bundler, and the pages set no `script-src` policy.

## Goals / Non-Goals

**Goals:**

- One code path for a command, whether a widget or a component asked for it.
- A function a view can call without knowing the page (`sys` is all it has).

**Non-Goals:**

- A general channel from components to the page. One message, for commands.

## Decisions

### 1. `SystemView.run_command/4` sends the page a message

```elixir
@spec run_command(Context.t(), String.t(), String.t(), String.t() | nil) :: :ok
def run_command(%Context{mode: :live}, role, command, arg \\ nil)
    when is_binary(role) and is_binary(command) and (is_nil(arg) or is_binary(arg)) do
  send(self(), {:sv_command, role, command, arg})
  :ok
end

def run_command(%Context{}, _role, _command, _arg), do: :ok
```

It takes `sys` only to tell a live view from a historical one, so the historical page needs no change and a component need not check the mode itself. Everything else is decided by the page from its own `sys` when the message arrives: a component cannot pass a `sys` that widens what it may run.

`arg` is JSON text, as the widget's field sends it, so `command_payload/2` validates both alike. nil is a command without argument.

*Alternatives.* Returning the outcome to the caller (`{:ok, ref}`): the page's state would have to be reachable from the component; the outcome is in `sys.writes` on the next render anyway. Letting the component push `sv_command` through a hook: works without this change, but makes every command depend on a script. Passing a function in `sys`: `sys` is compared on every update (`derive/3`), and a closure in it would differ each time.

### 2. The page handles the message with the event's code

The body of `handle_event("sv_command", …)` moves into `run_declared_command(socket, role, name, arg)`; the event and `handle_info({:sv_command, role, name, arg}, socket)` both call it. The `handle_info` clause has the same guards as the event (binaries, `arg` binary or nil) and comes before the catch-all; anything else is ignored as before.

The draft is written as for the widget (`put_draft/4` with the argument text): a component that wants the validation error reads `sys.drafts[Widgets.command_target(role, command)].error`. A command widget for the same role and command on the page would show the component's argument in its field; a view that has both accepts that.

### 3. What the guide promises

A section "Views with state" in `guides/system-views.md`:

- a body may render `<.live_component module={…} id={Widgets.dom_id(@sys, […])} sys={@sys} …>` with a module from the definitions directory;
- its `update/2` should assign from `sys` only what it shows, each piece separately, so a value update sends nothing for it (the "Keeping views fast" rules);
- `run_command/4`, and where the outcome is (`sys.writes`, `sys.drafts`, `Widgets.command_target/2`, the three shapes of a write state);
- a script comes as a runtime colocated hook, in plain browser JavaScript; a view should work without it where it can;
- a component that raises fails the page like a body that raises.

`Context`'s moduledoc already describes `writes` and `drafts`; it gets one sentence that components may read them.

## Risks / Trade-offs

- [`{:sv_command, …}` is a message any code in the page process can send] → The page checks it exactly like the browser's event, which is already untrusted; nothing new can be run.
- [A component gets `sys` on every value update] → Documented in the guide; a test of the sample view asserts that a value update re-sends nothing of the component.
- [Promising runtime hooks constrains a later script policy] → The guide says a view should work without its script where it can; a policy would come with a nonce in `sys`.
- No database migration and no effect on hypertable data. No plot or query changes.
