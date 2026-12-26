defmodule SecantService.Repo do
  use AshPostgres.Repo,
    otp_app: :secant_service

  alias Ecto.Query.FromExpr
  alias Ecto.Query.JoinExpr
  alias Ecto.SubQuery

  # Readings are stored in one chunk per day. The plan that Postgres keeps of a
  # named statement after a few runs is for any time, so it covers every chunk
  # and can run 100 times longer than one for the time asked for. An unnamed
  # statement is planned for its values each time. Only for reads of the
  # readings: planning anew more than doubles the time of a large insert.
  @impl true
  def prepare_query(:all, query, opts) do
    if reads_readings?(query),
      do: {query, Keyword.put_new(opts, :prepare, :unnamed)},
      else: {query, opts}
  end

  def prepare_query(_operation, query, opts), do: {query, opts}

  defp reads_readings?(%Ecto.Query{from: from, joins: joins}),
    do: Enum.any?([from | joins], &readings_source?/1)

  defp reads_readings?(_query), do: false

  defp readings_source?(%FromExpr{source: source}), do: readings?(source)
  defp readings_source?(%JoinExpr{source: source}), do: readings?(source)
  defp readings_source?(_none), do: false

  defp readings?({"readings", _schema}), do: true
  defp readings?({nil, schema}), do: schema.__schema__(:source) == "readings"
  defp readings?(%SubQuery{query: query}), do: reads_readings?(query)
  defp readings?(%Ecto.Query{} = query), do: reads_readings?(query)
  defp readings?(_source), do: false

  @impl true
  def installed_extensions do
    # Add extensions here, and the migration generator will install them.
    ["ash-functions", "citext", "timescaledb"]
  end

  # Don't open unnecessary transactions
  # will default to `false` in 4.0
  @impl true
  def prefer_transaction? do
    false
  end

  @impl true
  def min_pg_version do
    %Version{major: 16, minor: 0, patch: 0}
  end
end
