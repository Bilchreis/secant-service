defmodule SecantService.DBErrors do
  @moduledoc """
  Telling a database failure that may pass from one that won't, for the
  processes that keep writing through outages (`SecantService.NodeDBWriter`,
  `SecantService.RecordingTracker`).
  """

  # SQLSTATE classes: connection, rollback, resources (full disk, memory),
  # operator intervention, system error (I/O)
  @transient_classes ["08", "40", "53", "57", "58"]
  # read-only transaction (e.g. a standby), lock not available
  @transient_codes ["25006", "55P03"]

  # where Ash errors keep the input
  @input_fields [:changeset, :query, :action_input, :value, :vars]

  # How `Exception.format_banner/2` gives a `Postgrex.Error` of the server. The
  # severity is in the server's language. Anchored: the rest of the message can
  # quote a value a node sent.
  @postgres_error ~r/\A\*\* \(Postgrex\.Error\) \S+ ([0-9A-Z]{5}) \(/

  @doc """
  Positive evidence that the failure may pass: no connection, or Postgres
  saying so (SQLSTATE classes #{Enum.join(@transient_classes, ", ")}, and
  #{Enum.join(@transient_codes, ", ")}). Looks into Ash errors, lists and maps
  of them, also where Ash keeps the error of Postgres only as text, but not into
  what was to be written: a node may send any text.

  An internal error (class XX) does not count: Postgres and TimescaleDB also
  raise it for a row they can never store, which would hold up everything
  behind it.
  """
  def transient?(%DBConnection.ConnectionError{}), do: true
  def transient?(%Ash.Error.Invalid.Unavailable{}), do: true
  def transient?(%Postgrex.Error{postgres: %{pg_code: code}}), do: transient_code?(code)
  def transient?(list) when is_list(list), do: Enum.any?(list, &transient?/1)

  def transient?(%{} = map),
    do: map |> Map.drop([:__struct__ | @input_fields]) |> Map.values() |> transient?()

  def transient?(text) when is_binary(text) do
    case Regex.run(@postgres_error, text) do
      [_, code] -> transient_code?(code)
      nil -> String.contains?(text, "DBConnection.ConnectionError")
    end
  end

  def transient?(_other), do: false

  defp transient_code?(<<class::binary-size(2), _::binary>> = code),
    do: class in @transient_classes or code in @transient_codes
end
