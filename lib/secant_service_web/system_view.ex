defmodule SecantServiceWeb.SystemView do
  @moduledoc """
  The view of a whole SECoP system (RFC-104), as a system definition gives it
  for one schema version (`c:SecantServiceWeb.SystemDefinition.view/1`).

  A view declares what it reads and runs, and gives a body:

    * `required`: `%{role_path => [parameter]}`, the roles the view needs and
      the parameters each must have. A system matches the view only when
      every required role resolves to a module with all of them.
    * `optional`: `%{role_path => [parameter]}`, read when the role resolves
      and the module has the parameter, and shown as missing otherwise.
    * `commands`: `%{role_path => [command]}`, the commands the body may run.
    * `body`: a 1-arity function component. Its only assign is `sys`, a
      `SecantServiceWeb.SystemView.Context`; build it from the widgets in
      `SecantServiceWeb.SystemView.Widgets`.

  ## Role paths

  A role path is a role of the system (`"current"`) or a path of roles into
  its subsystems, joined with `.`: `"X.current"` is role `current` of the
  subsystem in role `X`.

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

  @enforce_keys [:body]
  defstruct required: %{}, optional: %{}, commands: %{}, body: nil

  @type role_path :: String.t()

  @type t :: %__MODULE__{
          required: %{role_path() => [String.t()]},
          optional: %{role_path() => [String.t()]},
          commands: %{role_path() => [String.t()]},
          body: (map() -> Phoenix.LiveView.Rendered.t())
        }

  @doc "Splits a role path into its roles (`\"X.current\"` → `[\"X\", \"current\"]`)."
  def split_role_path(role_path) when is_binary(role_path), do: String.split(role_path, ".")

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
