defmodule SecantService.DataCase do
  @moduledoc """
  Case for database tests. Uses shared sandbox mode when `async: false` so
  spawned processes share the connection.
  """

  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      alias SecantService.Repo

      import Ecto
      import Ecto.Changeset
      import Ecto.Query
      import SecantService.Generators
    end
  end

  setup tags do
    pid = Sandbox.start_owner!(SecantService.Repo, shared: not tags[:async])

    on_exit(fn -> Sandbox.stop_owner(pid) end)

    :ok
  end
end
