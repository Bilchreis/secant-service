defmodule SecantServiceWeb.SystemView do
  @moduledoc """
  The view of a whole SECoP system (RFC-104), as a system definition gives it
  for one schema version (`c:SecantServiceWeb.SystemDefinition.view/1`). The
  [System views](system-views.md) guide shows how to write one.

      def view(0) do
        %SecantServiceWeb.SystemView{
          required: %{"current" => ["value", "target", "status"]},
          optional: %{"voltage" => ["value"]},
          commands: %{"current" => ["stop"]},
          body: &body/1
        }
      end

    * `required`: `%{role_path => [parameter]}`. A system matches the view only
      when each of these roles resolves to a module with all its parameters.
    * `expected`: as `required`, for what belongs to a complete system but the
      view works without. An absent role is marked as missing.
    * `optional`: as `expected`, for what a system may well not have. An absent
      role is drawn faintly.
    * `commands`: `%{role_path => [command]}`, the commands the body may run.
    * `body`: a function component with the one assign `sys`, a
      `SecantServiceWeb.SystemView.Context`. Build it from
      `SecantServiceWeb.SystemView.Widgets` and
      `SecantServiceWeb.SystemView.Layout`.
    * `pages`: instead of a body, a list of pages with a tab each, of which one
      is on screen.

  A role path is a role of the system (`"current"`) or a path of roles into its
  subsystems: `"X.current"` is role `current` of the subsystem in role `X`. One
  named at several levels has the strictest of them.

  Only declared parameters are read and written, and only declared commands run;
  the server refuses anything else. Don't declare long arrays: the historical
  view reads every declared parameter whole at every chosen time. Show them with
  `sv_plot`, which loads its own.

  ## Pages

  A page is a map with

    * `key`: its name in the address, of lower case letters, digits, `-` and
      `_`, unique in the view;
    * `title`: the text of its tab;
    * `body`: as the `body` of a view;
    * `roles` (optional): the roles, or role paths of subsystems, that the page
      is about. Its tab is marked while the `status` of one of them, or of a role
      under it, is a warning or an error. The page is left out while the system
      has none of them, unless one is missing or the page is the first.

  All pages are rendered, so one that is not on screen keeps what was typed.

  ## Time stamps

  Recorded values carry the node's time stamps, but gaps the server's clock. If
  the node's clock is off, the gaps are marked off by as much.
  """

  alias SecantServiceWeb.SystemView.Context

  # `SecantServiceWeb.Systems.Build` checks that it is either `body` or `pages`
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
  The role path of `role` under the subsystem role path `at`, nil for the
  system itself: `role_path("mfc_1", "flow")` → `"mfc_1.flow"`. Widgets that take
  `at` do this themselves.
  """
  def role_path(at, role) when at in [nil, ""], do: role
  def role_path(at, role) when is_binary(at) and is_binary(role), do: at <> "." <> role

  @doc """
  The declarations (a view, or a map with `required`, `expected`, `optional` and
  `commands`) with every role path moved under the subsystem role path `at`.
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
  The declarations with everything required or expected made optional, for a
  part that a system may well not have.
  """
  def optional(declarations), do: weaken(declarations, [:required, :expected], :optional)

  @doc """
  The declarations with everything required made expected, for a part that
  belongs to a complete system but that the view works without.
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

  @doc "Merges a list of declarations into one, joining the names of a role path."
  def merge(list) do
    none = %{required: %{}, expected: %{}, optional: %{}, commands: %{}}

    Enum.reduce(list, none, fn declarations, acc ->
      Map.new(acc, fn {kind, paths} ->
        {kind, merge_names(paths, Map.get(declarations, kind, %{}))}
      end)
    end)
  end

  @doc "The strictest level that names `role_path`; `:optional` if only `commands` does."
  def level(declarations, role_path) do
    Enum.find([:required, :expected], :optional, fn level ->
      declarations |> Map.get(level, %{}) |> is_map_key(role_path)
    end)
  end

  @doc false
  def unrequired(view), do: merge_names(view.expected, view.optional)

  defp merge_names(a, b), do: Map.merge(a, b, fn _path, x, y -> Enum.uniq(x ++ y) end)

  @doc """
  Runs `command` of the role path `role` from a LiveView component in the body,
  as `sv_command` does, with `arg` as JSON text, or nil for a command without an
  argument. Call it in the component's `handle_event/3`, with the `sys` the body
  passed on.

  Always `:ok`: the outcome is in a later `sys`, under
  `SecantServiceWeb.SystemView.Widgets.command_target/2`. `writes` has the state
  of the run, `drafts` the error of an argument that was not valid. Only one run
  of a command goes at a time, except for `stop`. In a historical view nothing
  is run.
  """
  @spec run_command(Context.t(), role_path(), String.t(), String.t() | nil) :: :ok
  def run_command(sys, role, command, arg \\ nil)

  def run_command(%Context{mode: :live} = sys, role, command, arg)
      when is_binary(role) and is_binary(command) and (is_nil(arg) or is_binary(arg)) do
    # by the time the page reads this it may show another session of the node
    send(self(), {:sv_command, role, command, arg, Context.session(sys, role)})
    :ok
  end

  def run_command(%Context{}, role, command, arg)
      when is_binary(role) and is_binary(command) and (is_nil(arg) or is_binary(arg)),
      do: :ok

  @doc """
  The assigns a page calls a body with: `sys`, and whether it changed, so that
  an update re-sends only the widgets whose values did.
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
