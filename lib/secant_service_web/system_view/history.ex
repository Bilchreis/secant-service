defmodule SecantServiceWeb.SystemView.History do
  @moduledoc """
  The timeline of a recorded session in a historical system view: its range
  and recording gaps, the chosen time, playback through recorded time, and
  stored readings turned into the view's value map.

  Times are Unix milliseconds. Gaps are half-open pairs `[g0, g1]`: a time
  `t` is in a gap when `g0 <= t < g1`.
  """

  alias SecantService.NodeValues
  alias SecantService.SecNodes.Reading.Storage

  @type range :: %{start: integer, end: integer, gaps: [[integer]]}

  @doc """
  The timeline of a session from its recorded time and gaps
  (`SecantService.PlotDB.Gaps.from_spans/2`) and the time stamps of the
  first and last readings of the view's parameters (nil without readings).

  It starts at the first span (at the first reading without spans) and ends
  at the later of the recorded time's end and the last reading, so a node
  clock ahead of the server's stays reachable; that stretch after the
  recorded time is a gap. `:nothing` when there is neither.
  """
  def range({nil, _gaps}, nil, nil), do: :nothing
  def range({nil, _gaps}, first, last), do: %{start: first || last, end: last || first, gaps: []}

  def range({{start, covered_end}, gaps}, _first, last) do
    stop = max(covered_end, last || covered_end)
    trailing = if stop > covered_end, do: [[covered_end, stop]], else: []
    %{start: start, end: stop, gaps: gaps ++ trailing}
  end

  @doc "Whether `t` lies in one of `gaps`."
  def in_gap?(gaps, t), do: Enum.any?(gaps, fn [g0, g1] -> g0 <= t and t < g1 end)

  @doc """
  The time `amount` ms of recorded time after `at0`: the amount is spent
  outside gaps only, so every gap on the way is skipped, however many one
  step crosses. Starting inside a gap starts at its end. Never earlier than
  `at0`; the caller stops at the timeline's end.
  """
  def advance(at0, amount, gaps) do
    gaps = gaps |> Enum.sort() |> Enum.filter(fn [_g0, g1] -> g1 > at0 end)

    {t, rest} =
      Enum.reduce_while(gaps, {at0, max(amount, 0)}, fn [g0, g1], {t, rest} ->
        cond do
          # inside this gap: continue at its end
          t >= g0 -> {:cont, {max(t, g1), rest}}
          t + rest < g0 -> {:halt, {t + rest, 0}}
          true -> {:cont, {g1, rest - (g0 - t)}}
        end
      end)

    t + rest
  end

  @doc """
  The chosen time for a requested one: an ISO 8601 time, a `DateTime` or
  Unix ms, quantised to milliseconds and kept within the range. Nothing or
  something unreadable is the end of the range.
  """
  def clamp(requested, %{start: start, end: stop}) do
    case to_ms(requested) do
      nil -> stop
      t -> t |> max(start) |> min(stop)
    end
  end

  defp to_ms(t) when is_integer(t), do: t
  defp to_ms(%DateTime{} = t), do: DateTime.to_unix(t, :millisecond)

  defp to_ms(t) when is_binary(t) do
    case DateTime.from_iso8601(t) do
      {:ok, datetime, _offset} -> to_ms(datetime)
      _ -> nil
    end
  end

  defp to_ms(_t), do: nil

  @doc "The `DateTime` that ends the millisecond `ms`, the bound of a state read."
  def end_of_ms(ms),
    do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.add(999, :microsecond)

  @doc "The ISO 8601 text of `ms` for the address."
  def iso(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  @doc "The text of `ms` on the page, to the millisecond and marked as UTC."
  def label(ms),
    do: ms |> DateTime.from_unix!(:millisecond) |> Calendar.strftime("%Y-%m-%d %H:%M:%S.%f UTC")

  @doc """
  The view's value map from stored readings (`%{parameter_id => reading}`):
  `slots` are `{role_path, %Parameter{}}`, each read into
  `{role_path, name}` in the shape live values have. A reading that cannot be
  read back (e.g. a malformed status) gives an error entry instead of
  raising.
  """
  def values(readings, slots) do
    for {role, parameter} <- slots,
        reading = Map.get(readings, parameter.id),
        reading != nil,
        into: %{},
        do: {{role, parameter.name}, processed(reading, parameter)}
  end

  @doc "A stored reading of `parameter` as a processed report, never raising."
  def processed(reading, parameter) do
    t = DateTime.to_unix(reading.timestamp, :microsecond) / 1_000_000
    report = [Storage.raw_value(reading), %{t: t}]

    NodeValues.process_data_report(parameter.name, report, parameter.datainfo)
    |> Map.put(:datainfo, parameter.datainfo)
  rescue
    _error ->
      %{
        error_report: ["InternalError", "unreadable recorded value", %{}],
        datainfo: parameter.datainfo
      }
  end
end
