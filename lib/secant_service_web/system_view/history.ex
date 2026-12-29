defmodule SecantServiceWeb.SystemView.History do
  @moduledoc """
  The timeline of a recorded session in a historical system view: its range
  and recording gaps, the chosen time, playback through recorded time, and
  stored readings turned into the view's value map.

  Times are Unix milliseconds. Gaps are half-open pairs `[g0, g1]`: a time
  `t` is in a gap when `g0 <= t < g1`.
  """

  alias SecantService.NodeValues
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.SessionInterval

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

  @doc "Such a time in Unix ms, or nil."
  def to_ms(t) when is_integer(t), do: t
  def to_ms(%DateTime{} = t), do: DateTime.to_unix(t, :millisecond)

  def to_ms(t) when is_binary(t) do
    case DateTime.from_iso8601(t) do
      {:ok, datetime, _offset} -> to_ms(datetime)
      _ -> nil
    end
  end

  def to_ms(_t), do: nil

  @doc """
  The time that the `params` of an address name, for finding the run it
  belongs to: `at`, or without one the end of the interval. nil without
  either. What cannot be read counts as not there, as in `choice/2`.
  """
  def time(params), do: to_ms(params["at"]) || interval_end(params)

  defp interval_end(params) do
    {from, to} = {to_ms(params["from"]), to_ms(params["to"])}
    if from != nil and to != nil and from < to, do: to
  end

  @doc """
  The interval and the chosen time in the `params` of an address: without a
  time an interval puts the cursor at its end, and nil is no choice.
  """
  def choice(params, range) do
    interval = SessionInterval.parse(params, range)

    case {params["at"], interval} do
      {nil, nil} -> {nil, nil}
      {nil, {_from, to}} -> {interval, to}
      {at, _} -> {interval, clamp(at, bounds(interval, range))}
    end
  end

  @doc "The part of `range` that is on screen: the interval, or all of it."
  def bounds(interval, range) do
    {start, stop} = SessionInterval.bounds(interval, range)
    %{start: start, end: stop}
  end

  @doc """
  Reads the last reading of each parameter in `ids` at or before a time:
  a function of `(ids, ms)`. `known` is `{ms, readings}`, the result for the
  same ids at another time, if there is one. Tests replace it
  (`:system_view_history_reader`, which gets the end of that millisecond).
  """
  def reader(known \\ nil) do
    known = with {t, readings} <- known, do: {end_of_ms(t), readings}

    reader =
      Application.get_env(:secant_service, :system_view_history_reader, fn ids, at ->
        SecNodes.latest_readings(ids, at: at, known: known)
      end)

    fn ids, t -> reader.(ids, end_of_ms(t)) end
  end

  @doc "The parameters that a view match reads, as `{role_path, parameter}`."
  def slots(match) do
    for {role, params} <- match.reads,
        module = Map.fetch!(match.modules, role),
        name <- params,
        parameter = Enum.find(module.parameters, &(&1.name == name)),
        parameter != nil,
        do: {role, parameter}
  end

  @doc "The ids of the parameters in `slots`."
  def ids(slots), do: slots |> Enum.map(fn {_role, p} -> p.id end) |> Enum.uniq()

  @doc "The `DateTime` that ends the millisecond `ms`, the bound of a state read."
  def end_of_ms(ms),
    do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.add(999, :microsecond)

  @doc "The ISO 8601 text of `ms` for the address."
  def iso(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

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
    report = [Storage.raw_value(reading), Map.put(Storage.qualifiers(reading), :t, t)]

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
