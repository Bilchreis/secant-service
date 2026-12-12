defmodule SecantService.SecNodes.Changes.RecalculateSecNodeStorage do
  @moduledoc """
  Recounts the stored datapoints and disk size of every parameter of a sec
  node. Used by `:finish_archiving` and `:refresh_storage`; the work runs when
  the action runs, not while the changeset is built.
  """

  use Ash.Resource.Change
  require Logger

  alias SecantService.Repo
  alias SecantService.SecNodes

  @stats_sql """
  SELECT r.parameter_id, COUNT(*)::bigint, COALESCE(SUM(pg_column_size(r)), 0)::bigint
  FROM readings r
  WHERE r.parameter_id = ANY($1)
  GROUP BY r.parameter_id
  """

  @update_sql """
  UPDATE parameters AS p
  SET datapoint_count = v.cnt, disk_size_bytes = v.bytes, updated_at = NOW()
  FROM unnest($1::bigint[], $2::bigint[], $3::bigint[]) AS v(id, cnt, bytes)
  WHERE p.id = v.id
  """

  @impl true
  def change(changeset, _opts, context) do
    Ash.Changeset.before_action(changeset, fn changeset ->
      recalculate_all_parameter_storage(changeset.data.uuid, scope: context)
      changeset
    end)
  end

  defp recalculate_all_parameter_storage(sec_node_uuid, opts) do
    with {:ok, parameters} <- SecNodes.parameters_of_node(sec_node_uuid, opts),
         ids when ids != [] <- Enum.map(parameters, & &1.id),
         {:ok, %{rows: rows}} <- Repo.query(@stats_sql, [ids]),
         stats = Map.new(rows, fn [id, cnt, bytes] -> {id, {cnt, bytes}} end),
         {counts, sizes} =
           ids |> Enum.map(&Map.get(stats, &1, {0, 0})) |> Enum.unzip(),
         {:ok, _} <- Repo.query(@update_sql, [ids, counts, sizes]) do
      Logger.debug(
        "Recalculated parameter storage for sec node #{sec_node_uuid}: #{length(ids)} parameters updated"
      )
    else
      [] ->
        :ok

      {:error, reason} ->
        Logger.warning(
          "Failed to recalculate parameter storage for sec node #{sec_node_uuid}: #{inspect(reason)}"
        )
    end
  end
end
