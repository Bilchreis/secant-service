defmodule SecantServiceWeb.SystemDefinition do
  @moduledoc """
  A SECoP system schema (RFC-104), defined in code: the system's name, the
  versions this definition handles and, per version, a role module
  (`SecantServiceWeb.SystemRole`) for each role it customises. Modules bound in
  such a role get its dashboard card and module plot; all others stay generic.

      defmodule SecantServiceWeb.Systems.PowerSupply do
        @behaviour SecantServiceWeb.SystemDefinition

        def system, do: "PowerSupply"
        def versions, do: [0]
        def roles(0), do: %{"current" => SecantServiceWeb.Systems.PowerSupply.Current}

        def view(0) do
          %SecantServiceWeb.SystemView{
            required: %{"current" => ["value", "target"]},
            body: &body/1
          }
        end
      end

  `SecantServiceWeb.Systems` finds definitions under `SecantServiceWeb.Systems.`
  and, under any namespace the service does not use, in the definitions
  directory (`SECANT_SYSTEMS_DIR`). Those of the directory are checked when it
  loads: every callback, also of the role modules, is called for each version
  and must return the documented shape without raising.
  """

  @doc "The system schema's name, as in a node's `systems` entry (`\"PowerSupply\"`)."
  @callback system() :: String.t()

  @doc "The schema versions this definition handles."
  @callback versions() :: [non_neg_integer()]

  @doc "The role modules of `version`, by role name."
  @callback roles(version :: non_neg_integer()) :: %{String.t() => module()}

  @doc "The view of the whole system in `version` (`/systems`), or nil for none."
  @callback view(version :: non_neg_integer()) :: SecantServiceWeb.SystemView.t() | nil

  @doc """
  A small drawing that stands for the system in lists, or nil for none: a
  function component without assigns that gives the shapes of an SVG with the
  view box `0 0 48 36`. They are outlines in the colour of the text unless they
  have the class `sv-thumb-fill` (what the system is about) or `sv-thumb-soft`
  (a tint of it).
  """
  @callback thumbnail(version :: non_neg_integer()) ::
              (map() -> Phoenix.LiveView.Rendered.t()) | nil

  @optional_callbacks view: 1, thumbnail: 1
end
