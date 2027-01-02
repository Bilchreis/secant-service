defmodule SecantService.SecNodes.Actions.PurgeTrashed do
  @moduledoc """
  Deletes every trashed session now, whatever its age. Returns how many are gone
  (`success`) and how many are still there (`failure`): one that can't be deleted does not
  keep the others.
  """
  use Ash.Resource.Actions.Implementation

  require Logger

  alias SecantService.SecNodes.SecNode

  @impl true
  def run(_input, _opts, context) do
    trashed = Ash.Query.for_read(SecNode, :read_trashed, %{}, scope: context)
    total = Ash.count!(trashed)

    result =
      Ash.bulk_destroy(trashed, :destroy, %{},
        strategy: :stream,
        return_errors?: true,
        scope: context
      )

    remaining = Ash.count!(trashed)

    if remaining > 0 do
      Logger.warning(
        "Purge left #{remaining} trashed node(s): #{inspect(Enum.take(result.errors || [], 3))}"
      )
    end

    # a node trashed meanwhile can make the difference negative
    {:ok, %{success: max(total - remaining, 0), failure: remaining}}
  end
end
