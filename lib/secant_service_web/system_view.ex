defmodule SecantServiceWeb.SystemView do
  @moduledoc """
  The view of a whole SECoP system (RFC-104), as a system definition gives it
  for one schema version (`c:SecantServiceWeb.SystemDefinition.view/1`).

  A view declares what it reads and runs, and gives a body:

    * `required`: `%{role_path => [parameter]}`, the roles the view needs and
      the parameters each must have. A system matches the view only when
      every required role resolves to a module with all of them.
    * `expected`: `%{role_path => [parameter]}`, what belongs to a complete
      system but the view works without. Read when the role resolves and the
      module has the parameter; an absent role is marked as missing.
    * `optional`: as `expected`, for what a system may well not have: an absent
      role is drawn faintly.
    * `commands`: `%{role_path => [command]}`, the commands the body may run.
    * `body`: a 1-arity function component. Its only assign is `sys`, a
      `SecantServiceWeb.SystemView.Context`; build it from the widgets in
      `SecantServiceWeb.SystemView.Widgets` and lay it out with
      `SecantServiceWeb.SystemView.Layout`.
    * `pages`: instead of a body, a list of pages that the header has tabs
      for, one of them on screen.

  ## Pages

  A page is a map with

    * `key`: its name in the address, of lower case letters, digits, `-` and
      `_`, unique in the view;
    * `title`: the text of its tab;
    * `body`: as the `body` of a view;
    * `roles` (optional): what the page is about, a list of roles or role paths
      of subsystems. Its tab is marked while the `status` of one of them, or of
      a role under it, is a warning or an error. A page is left out while the
      system has none of them, unless one is missing or the page is the first.

  The declarations are those of the view as a whole. All pages are rendered,
  also those not on screen, so a page keeps what was typed or edited in it.

      pages: [
        %{key: "overview", title: "Overview", body: &overview/1},
        %{key: "reactor", title: "Reactor", roles: ["heating"], body: &reactor/1}
      ]

  ## Role paths

  A role path is a role of the system (`"current"`) or a path of roles into
  its subsystems, joined with `.`: `"X.current"` is role `current` of the
  subsystem in role `X`.

  A role path named at several levels has the strictest of them.

  ## What the declarations bound

  The declared parameters are everything the view reads: only their live
  readings re-render the view, and the historical view reads only them at
  each chosen time. Parameters and commands are also everything the page may
  write or run: the server refuses any other target, whatever the browser
  sends.

  Don't declare long arrays (a spectrum with thousands of elements): the
  historical view reads every declared parameter whole at every chosen time.
  Show them with `sv_plot`, which loads its plot's own parameters.

  ## Updates

  A value update re-renders the body, and each widget sends only what
  changed for it, a few bytes however large the view. An expression in the
  body that reads `@sys` itself (rather than passing it to a widget) is
  re-sent on every update; keep those few.

  ## State

  A body keeps no state. A view that needs some renders a LiveView component
  from the definitions directory, passes it `sys`, and runs commands from it
  with `run_command/4`; see "Views with state" in the
  [System views](system-views.md) guide.

  ## Time stamps

  Recorded values carry the node's time stamps, while the recording gaps on
  the historical timeline use the server's clock. On a node whose clock is
  off, gap marks can be off by that skew; the values shown at a time are
  always the node's own last readings at or before it.

      def view(0) do
        %SecantServiceWeb.SystemView{
          required: %{"current" => ["value", "target", "status"]},
          optional: %{"voltage" => ["value"]},
          commands: %{"current" => ["stop"]},
          body: &body/1
        }
      end
  """

  alias SecantServiceWeb.SystemView.Context

  # either `body` or `pages`, which `SecantServiceWeb.Systems.Build` checks
  defstruct required: %{}, expected: %{}, optional: %{}, commands: %{}, body: nil, pages: []

  @type role_path :: String.t()

  @type t :: %__MODULE__{
          required: %{role_path() => [String.t()]},
          expected: %{role_path() => [String.t()]},
          optional: %{role_path() => [String.t()]},
          commands: %{role_path() => [String.t()]},
          body: (map() -> Phoenix.LiveView.Rendered.t()) | nil,
          pages: [
            %{
              required(:key) => String.t(),
              required(:title) => String.t(),
              required(:body) => (map() -> Phoenix.LiveView.Rendered.t()),
              optional(:roles) => [role_path()]
            }
          ]
        }

  @doc ~s|Splits a role path into its roles (`"X.current"` → `["X", "current"]`).|
  def split_role_path(role_path) when is_binary(role_path), do: String.split(role_path, ".")

  @doc """
  The role path of `role` under the subsystem role path `at`; `at` nil is
  the system itself (`role_path("mfc_1", "flow")` → `"mfc_1.flow"`). Every
  widget takes `at` and does this itself, so a subsystem's panel can pass
  its `at` on as it is.
  """
  def role_path(at, role) when at in [nil, ""], do: role
  def role_path(at, role) when is_binary(at) and is_binary(role), do: at <> "." <> role

  @doc """
  Declarations (a view, or a map with `required`, `expected`, `optional` and
  `commands`) with every role path moved under the subsystem role path `at`,
  for a system that shows a subsystem with that subsystem's own panel.
  """
  def at(declarations, nil), do: declarations

  def at(declarations, at) when is_binary(at) do
    Enum.reduce([:required, :expected, :optional, :commands], declarations, fn kind, acc ->
      Map.update(acc, kind, %{}, fn paths ->
        Map.new(paths, fn {path, names} -> {role_path(at, path), names} end)
      end)
    end)
  end

  @doc """
  Declarations for a part that a system may well not have: everything
  required or expected becomes optional, so the system matches without it
  and an absent part is drawn faintly.
  """
  def optional(declarations), do: weaken(declarations, [:required, :expected], :optional)

  @doc """
  Declarations for a part that belongs to a complete system but that the
  view works without: everything required becomes expected, so the system
  matches without it and an absent part is marked as missing. What is
  optional stays so.
  """
  def expected(declarations), do: weaken(declarations, [:required], :expected)

  defp weaken(declarations, from, to) do
    names =
      Enum.reduce(from, Map.get(declarations, to, %{}), fn level, acc ->
        merge_names(acc, Map.get(declarations, level, %{}))
      end)

    from
    |> Enum.reduce(declarations, &Map.put(&2, &1, %{}))
    |> Map.put(to, names)
  end

  @doc """
  Merges declarations into one map with `required`, `expected`, `optional`
  and `commands`, joining the names declared for a role path.
  """
  def merge(list) do
    none = %{required: %{}, expected: %{}, optional: %{}, commands: %{}}

    Enum.reduce(list, none, fn declarations, acc ->
      Map.new(acc, fn {kind, paths} ->
        {kind, merge_names(paths, Map.get(declarations, kind, %{}))}
      end)
    end)
  end

  @doc """
  How strictly the declarations name `role_path`: `:required`, `:expected`
  or `:optional`, which a role only named for its commands is as well.
  """
  def level(declarations, role_path) do
    Enum.find([:required, :expected], :optional, fn level ->
      declarations |> Map.get(level, %{}) |> is_map_key(role_path)
    end)
  end

  @doc false
  # every role read without being required, with its parameters
  def unrequired(view), do: merge_names(view.expected, view.optional)

  defp merge_names(a, b), do: Map.merge(a, b, fn _path, x, y -> Enum.uniq(x ++ y) end)

  @doc """
  Runs `command` of the role path `role` from a LiveView component that the
  view's body renders, as if an `sv_command` widget had been pressed. `arg`
  is the argument as JSON text, nil for a command without one. Call it in
  the component's `handle_event/3`, with the `sys` the body passed on.

  The page runs the command only if the view declares it for the role, the
  node is connected and the argument fits the command's datainfo, and only
  one run of a command at a time. Nothing is returned about that: the
  outcome is in the next `sys`, where the widget's is. `sys.writes` has the
  run's state under `Widgets.command_target(role, command)`, and
  `sys.drafts` the error of an argument that was not valid.

  In a historical view nothing is run.
  """
  @spec run_command(Context.t(), role_path(), String.t(), String.t() | nil) :: :ok
  def run_command(sys, role, command, arg \\ nil)

  def run_command(%Context{mode: :live} = sys, role, command, arg)
      when is_binary(role) and is_binary(command) and (is_nil(arg) or is_binary(arg)) do
    # the page may show another session of the node by the time it reads this
    send(self(), {:sv_command, role, command, arg, Context.session(sys, role)})
    :ok
  end

  def run_command(%Context{}, role, command, arg)
      when is_binary(role) and is_binary(command) and (is_nil(arg) or is_binary(arg)),
      do: :ok

  @doc """
  The assigns a page calls a view body with: the context `sys`, and the
  change tracking of the page's component that renders the body, so a value
  update re-sends only the widgets whose values changed. Pages re-mount when
  the definitions reload, so a changed body always renders in full.
  """
  def body_assigns(%{sys: sys} = assigns) do
    changed =
      case assigns do
        %{__changed__: nil} -> nil
        %{__changed__: changed} -> Map.take(changed, [:sys])
        %{} -> nil
      end

    %{__changed__: changed, sys: sys}
  end
end
