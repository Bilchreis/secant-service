defmodule SecantServiceWeb.SystemView.History do
  @moduledoc """
  The timeline of a historical system view: its range and gaps, the chosen time,
  playback through recorded time, and stored readings as the view's values.

  Times are Unix milliseconds. Gaps are half-open pairs: `t` is in `[g0, g1]` when
  `g0 <= t < g1`.
  """

  alias SecantService.NodeValues
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading.Storage
  alias SecantServiceWeb.SessionInterval

  @type range :: %{start: integer, end: integer, gaps: [[integer]]}

  @doc """
  The timeline of a session from its recorded time and gaps
  (`SecantService.PlotDB.Gaps.from_spans/2`), and the time stamps of the first
  and last readings, which count without recording spans. `:nothing` when there
  is neither.

  When the node's clock is ahead of the server's, the last reading is after the
  recorded time. The range then goes on to it, with that stretch as a gap.
  """
  def range({nil, _gaps}, nil, nil), do: :nothing
  def range({nil, _gaps}, first, last), do: %{start: first || last, end: last || first, gaps: []}

  def range({{start, covered_end}, gaps}, _first, last) do
    stop = max(covered_end, last || covered_end)
    trailing = if stop > covered_end, do: [[covered_end, stop]], else: []
    %{start: start, end: stop, gaps: gaps ++ trailing}
  end

  def in_gap?(gaps, t), do: Enum.any?(gaps, fn [g0, g1] -> g0 <= t and t < g1 end)

  @doc """
  The time `amount` ms of recorded time after `at0`, with every gap on the way
  skipped. It can be past the end of the timeline.
  """
  def advance(at0, amount, gaps) do
    gaps = gaps |> Enum.sort() |> Enum.filter(fn [_g0, g1] -> g1 > at0 end)

    {t, rest} =
      Enum.reduce_while(gaps, {at0, max(amount, 0)}, fn [g0, g1], {t, rest} ->
        cond do
          t >= g0 -> {:cont, {max(t, g1), rest}}
          t + rest < g0 -> {:halt, {t + rest, 0}}
          true -> {:cont, {g1, rest - (g0 - t)}}
        end
      end)

    t + rest
  end

  @doc """
  The chosen time for a requested one (as for `to_ms/1`), kept within the range;
  the end of the range for one that is missing or unreadable.
  """
  def clamp(requested, %{start: start, end: stop}) do
    case to_ms(requested) do
      nil -> stop
      t -> t |> max(start) |> min(stop)
    end
  end

  @doc "An ISO 8601 text, a `DateTime` or Unix ms in Unix ms, else nil."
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
  The time in the `params` of an address, before the range is known: `at`, else
  the end of the interval, else nil. Whatever cannot be read counts as missing.
  """
  def time(params), do: to_ms(params["at"]) || interval_end(params)

  defp interval_end(params) do
    {from, to} = {to_ms(params["from"]), to_ms(params["to"])}
    if from != nil and to != nil and from < to, do: to
  end

  @doc """
  `{interval, time}` in the `params` of an address. Without `at`, an interval puts
  the cursor at its end; nil is no choice.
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
  The function of `(ids, ms)` that reads the last reading of each parameter at or
  before a time. `known`, if there is one, is `{ms, readings}`: the result for the
  same ids at another time. Tests replace it (`:system_view_history_reader`).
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

  def ids(slots), do: slots |> Enum.map(fn {_role, p} -> p.id end) |> Enum.uniq()

  @doc "The end of the millisecond `ms`: readings have microseconds."
  def end_of_ms(ms),
    do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.add(999, :microsecond)

  def iso(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  @doc "The view's values from stored readings (`%{parameter_id => reading}`)."
  def values(readings, slots) do
    for {role, parameter} <- slots,
        reading = Map.get(readings, parameter.id),
        reading != nil,
        into: %{},
        do: {{role, parameter.name}, processed(reading, parameter)}
  end

  @doc "A stored reading as a processed report; an error report if it cannot be read back."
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
