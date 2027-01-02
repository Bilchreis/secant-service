defmodule SecantService.SecNodes.Changes.ResolveSchemata do
  @moduledoc """
  Stores in `schemata` where the systems of a node are defined (`SecantService.Schemata`), so a
  recorded session keeps its links, and announces it on `SecantService.Topics.schemata/0`.

  When a later attempt may get what failed to load (after a 429 or a timeout, say), the
  action fails so that its job is retried. The last attempt stores what did load, with the
  rest marked as not loaded. Only the systems the node uses are stored, which bounds the row.
  """

  use Ash.Resource.Change
  require Logger

  alias SecantService.Schemata

  @impl true
  def change(changeset, _opts, _context) do
    changeset
    |> Ash.Changeset.before_action(&resolve/1)
    |> Ash.Changeset.after_action(fn _changeset, node ->
      Phoenix.PubSub.broadcast(
        SecantService.PubSub,
        SecantService.Topics.schemata(),
        {:schemata, node.uuid, node.schemata}
      )

      {:ok, node}
    end)
  end

  defp resolve(changeset) do
    node = changeset.data
    urls = Schemata.urls(node)
    index = Schemata.resolve(urls)

    if last_attempt?(changeset.context) or not Schemata.retry?(index) do
      stored = index |> Schemata.only(SecantService.Systems.references(node)) |> Schemata.dump()

      # A value that the column does not take would fail every attempt, and the scheduler
      # would queue the node again and again.
      stored =
        case Jason.encode(stored) do
          {:ok, _json} -> stored
          {:error, _reason} -> urls |> Schemata.unavailable() |> Schemata.dump()
        end

      Ash.Changeset.force_change_attribute(changeset, :schemata, stored)
    else
      failed = for %{retry?: true, url: url} <- index.repositories, do: url
      Logger.info("Schemata of #{node.equipment_id} will be resolved again: #{inspect(failed)}")
      Ash.Changeset.add_error(changeset, "schemata will be resolved again: #{inspect(failed)}")
    end
  end

  # the job as AshOban passes it to the action
  defp last_attempt?(%{ash_oban: %{job: job}}), do: job.attempt >= job.max_attempts
  defp last_attempt?(_context), do: false
end
