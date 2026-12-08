# Tasks

## 1. Running a command from a component

- [x] 1.1 Add a sample view with a LiveView component to `test/support/systems/` (a counter of clicks as its state, a button that runs a declared command with an argument the component builds, and the command's write state shown); verify it loads with the other test definitions and its page renders in the live and the historical view
- [x] 1.2 Add `SecantServiceWeb.SystemView.run_command/4` (design decision 1) with its doc; verify unit tests: in a live context the caller receives `{:sv_command, role, command, arg}`, in a historical one nothing
- [x] 1.3 Move the `sv_command` event's body into one function and add the `handle_info` clause (design decision 2); verify the existing `sv_command` tests still pass and new tests in `system_view_live_test.exs` cover the scenarios of the `system-view-widgets` delta: declared command sent, undeclared refused, invalid argument not sent with its error rendered by the component, node error rendered, second run while pending not sent, node disconnected not sent
- [x] 1.4 Verify with tests on the sample view the scenarios of the `system-views` delta: the component keeps its click count across a value update, starts anew after a definitions load, and in the historical view its button sends nothing and nothing fails
- [x] 1.5 Add a test that a value update re-sends nothing of the sample component (as the widget update-size tests do); verify it passes

## 2. Documentation

- [x] 2.1 Write the "Views with state" section of `guides/system-views.md` (design decision 3), with the sample view's component as the example, and add the sentence to `Context`'s moduledoc and `run_command/4` to `SystemView`'s; verify the example in the guide compiles as written (it is the sample view's code) and `mix docs` builds without warnings

## 3. Checks

- [x] 3.1 Run `mix precommit` and fix what it reports; verify it passes
