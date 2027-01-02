defmodule SecantService.SecNodes.Changes.ResolveSchemata do
  @moduledoc """
  Stores where the node's SECoP systems are defined (`SecantService.Schemata`)
  in `schemata`, so the recorded node shows the schema links it had, without
  fetching its repositories again.

  When a repository or one of its files failed in a way a later attempt may
  get past (a 408, 429 or 5xx, a timeout), the action fails so its job is
  retried, unless this was its last attempt: then what did load is stored, the
  rest marked as not loaded. A final failure (a 404, a file that does not
  parse) is stored at once. Only the systems the node uses are stored, which
  also bounds the row. The stored index is broadcast on
  `SecantService.Topics.schemata/0` as `{:schemata, uuid, schemata}`.

  This is the only place the repositories are fetched for a node (the pages
  show what it stored), so the requests to them stay few.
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

      # a value the column does not take would fail every attempt, and the
      # scheduler would queue the node again and again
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
