defmodule SecantServiceWeb.SystemDefinition do
  @moduledoc """
  A SECoP system schema (RFC-104), defined in code: the system's name, the
  versions this definition handles and, per version, a role module
  (`SecantServiceWeb.SystemRole`) for each role it customises.

  Modules bound to the system in one of those roles (see
  `SecantService.Systems`) can get a custom dashboard card and module plot.
  Roles without a role module, and versions not listed, stay generic.

  Put a system module under `SecantServiceWeb.Systems.` and
  `SecantServiceWeb.Systems` finds it; no registration is needed (see there
  for the settings that list or disable systems explicitly).

  A deployment can also keep definitions as source files in a directory of
  its own (`SECANT_SYSTEMS_DIR`), which the running service compiles and
  reloads (`SecantServiceWeb.Systems.Loader`). They are written the same way,
  under any namespace the service does not use, and are tried before the
  built-in ones. A definition there is checked when it loads: every callback
  of the definition and of its role modules is called for each listed
  version, and must return the documented shape without raising.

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

  A definition may also give a view of the whole system per version
  (`view/1`, optional; see `SecantServiceWeb.SystemView`). A system entry
  whose required roles and parameters are present then opens in the system
  views (`/systems`). A definition without `view/1` works as before. With
  `thumbnail/1`, optional too, it gives a small drawing for lists of systems.
  """

  @doc "The system schema's name, as in a node's `systems` entry (`\"PowerSupply\"`)."
  @callback system() :: String.t()

  @doc "The schema versions this definition handles."
  @callback versions() :: [non_neg_integer()]

  @doc "The role modules of `version`, by role name."
  @callback roles(version :: non_neg_integer()) :: %{String.t() => module()}

  @doc "The view of the whole system in `version`, or nil for none."
  @callback view(version :: non_neg_integer()) :: SecantServiceWeb.SystemView.t() | nil

  @doc """
  A small drawing that stands for the system in `version`, or nil for none: a
  function component without assigns that gives the shapes of an SVG with the
  view box `0 0 48 36`. They are outlines in the colour of the text unless
  they have the class `sv-thumb-fill` (what the system is about) or
  `sv-thumb-soft` (a tint of it). It leads the system's name in lists, and is
  all that is left of it in the collapsed list of systems.
  """
  @callback thumbnail(version :: non_neg_integer()) ::
              (map() -> Phoenix.LiveView.Rendered.t()) | nil

  @optional_callbacks view: 1, thumbnail: 1
end
