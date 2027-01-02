defmodule SecantService.PlotDB.Gaps do
  @moduledoc """
  Recording gaps of a session, from its recording spans
  (`SecantService.SecNodes.RecordingSpan`), as intervals `[g0, g1]` or
  `[g0, g1, reason]` (Unix milliseconds; `g1` nil when no span follows).

    * A gap is time after the session's first span that no span covers, also the time after
      its last one.
    * An open span that is no longer alive (`RecordingSpan.alive?/2`) ends at its
      `alive_until`, one that is alive ends now.
    * The reason is the `end_reason` of the span before the gap, as a string, and
      `"interrupted"` for an open one that is not alive. Without one the gap has two elements.
    * Sessions without any span (recorded before spans existed) get `:no_spans`. Their number
      plots break the `value` lines by the spacing of the readings instead
      (`pollinterval_ms/1`); array plots don't.

  A plot is sent all its gaps, however short: the browser decides which to draw at the
  current zoom, and a short one may close a gap it knew as open.
  """

  import Ecto.Query
  import SecantService.Util, only: [to_ms: 1]

  alias SecantService.PlotDB.DTypes.Scalar
  alias SecantService.Repo
  alias SecantService.SecNodes.RecordingSpan

  @type gap :: [integer | nil | String.t()]

  @doc """
  The gaps of the session of parameter `param_id` that overlap
  `from_ms..to_ms` (nil: unbounded).
  """
  @spec for_param(integer, integer | nil, integer | nil) :: {:spans, [gap]} | :no_spans
  def for_param(param_id, from_ms, to_ms) do
    from(s in "recording_spans",
      join: m in "modules",
      on: m.sec_node_id == s.sec_node_id,
      join: p in "parameters",
      on: p.module_id == m.id,
      where: p.id == ^param_id,
      order_by: s.started_at,
      select: {s.started_at, s.alive_until, s.ended_at, s.end_reason}
    )
    |> Repo.all()
    |> gaps(now_ms(), from_ms, to_ms)
  end

  @doc """
  The recorded time of a session and the gaps between its `spans`
  (`RecordingSpan` records or `{started_at, alive_until, ended_at, end_reason}`,
  oldest first): `{{first_start_ms, last_end_ms}, [[g0, g1]]}`, or `{nil, []}`
  without spans. An open span ends at `now` (Unix ms), or where it is stale. The
  time after the last span is left to the caller.
  """
  def from_spans(spans, now) do
    tuples =
      Enum.map(spans, fn
        %{started_at: s, alive_until: a, ended_at: e, end_reason: r} -> {s, a, e, r}
        {_, _, _, _} = tuple -> tuple
      end)

    case gaps(tuples, now, nil, nil) do
      :no_spans ->
        {nil, []}

      {:spans, gaps} ->
        {started, _alive, _ended, _reason} = hd(tuples)

        covered_end =
          tuples
          |> Enum.map(fn {_s, alive, ended, reason} ->
            elem(span_end(ms(alive), ms(ended), now, reason), 0)
          end)
          |> Enum.max()

        {{ms(started), covered_end}, for([g0, g1 | _] <- gaps, g1 != nil, do: [g0, g1])}
    end
  end

  @doc """
  When `span` (a map) was recorded, `{from_ms, to_ms}`; an open one ends as in
  `from_spans/2`.
  """
  @spec interval(map, integer) :: {integer, integer}
  def interval(%{started_at: s, alive_until: a, ended_at: e}, now),
    do: {ms(s), elem(span_end(ms(a), ms(e), now, nil), 0)}

  @doc false
  # `spans` as tuples, see `from_spans/2`
  def gaps([], _now, _from, _to), do: :no_spans

  def gaps(spans, now, from_ms, to_ms) do
    intervals =
      Enum.map(spans, fn {started, alive, ended, reason} ->
        {stop, reason} = span_end(ms(alive), ms(ended), now, reason)
        {ms(started), stop, reason}
      end)

    # the reason is that of the span that ends the covered time so far
    {gaps, last_end, last_reason} =
      Enum.reduce(intervals, {[], nil, nil}, fn {start, stop, reason},
                                                {gaps, prev_end, prev_reason} ->
        gaps =
          if prev_end && start > prev_end,
            do: [gap(prev_end, start, prev_reason) | gaps],
            else: gaps

        if is_nil(prev_end) or stop > prev_end,
          do: {gaps, stop, reason},
          else: {gaps, prev_end, prev_reason}
      end)

    # after the last span, unless it is still open and alive
    gaps = if last_end < now, do: [gap(last_end, nil, last_reason) | gaps], else: gaps

    {:spans, gaps |> Enum.reverse() |> Enum.filter(&overlaps?(&1, from_ms, to_ms))}
  end

  defp span_end(_alive, ended, _now, reason) when is_integer(ended),
    do: {ended, reason_text(reason)}

  defp span_end(alive, nil, now, _reason),
    do: if(RecordingSpan.alive?(alive, now), do: {now, nil}, else: {alive, "interrupted"})

  defp reason_text(nil), do: nil
  defp reason_text(reason) when is_atom(reason), do: Atom.to_string(reason)
  defp reason_text(reason) when is_binary(reason), do: reason

  defp gap(g0, g1, nil), do: [g0, g1]
  defp gap(g0, g1, reason), do: [g0, g1, reason]

  defp overlaps?([g0, g1 | _], from_ms, to_ms),
    do: (is_nil(to_ms) or g0 <= to_ms) and (is_nil(from_ms) or is_nil(g1) or g1 >= from_ms)

  @doc """
  The poll interval (ms) of the module of parameter `param_id`: the last stored
  reading of its `pollinterval`, which SECoP gives in seconds. nil without one.
  """
  def pollinterval_ms(param_id) do
    from(r in "readings",
      join: poll in "parameters",
      on: poll.id == r.parameter_id,
      join: p in "parameters",
      on: p.module_id == poll.module_id,
      where: p.id == ^param_id and poll.name == "pollinterval",
      order_by: [desc: r.timestamp],
      limit: 1,
      select: fragment("coalesce(?, ?::float8)", r.value_float, r.value_int)
    )
    |> Repo.one()
    |> case do
      seconds when is_number(seconds) and seconds > 0 -> round(seconds * 1000)
      _ -> nil
    end
  end

  @doc """
  Puts the gaps of a plot's first load on its option, as
  `_gaps: %{gaps: [gap], fallback: %{series index => pollinterval_ms}}`.
  `fallback` has the `value` lines of a historical plot of a session without
  spans. `window` is `{mode, from_ms, to_ms}` of the load.
  """
  def put(%{option: option, lines: _} = plot, plot_lines, {mode, from_ms, to_ms}) do
    [%{param: first} | _] = plot_lines

    payload =
      case for_param(first.id, from_ms, to_ms) do
        {:spans, gaps} ->
          %{gaps: gaps, fallback: %{}}

        :no_spans ->
          %{
            gaps: [],
            fallback: if(mode == :historical, do: fallback(option, plot_lines), else: %{})
          }
      end

    %{plot | option: Map.put(option, :_gaps, payload)}
  end

  def put(plot, _plot_lines, _window), do: plot

  @doc """
  The gaps for a reply to a plot that has them: `%{gaps: [gap]}`, with
  `fallback` as in `put/3` when asked (`fallback?: true`). Empty for other plots.
  """
  def reply(plot, plot_lines, window, opts \\ [])

  def reply(%{option: %{_gaps: _} = option}, plot_lines, {from_ms, to_ms}, opts) do
    [%{param: first} | _] = plot_lines

    case for_param(first.id, from_ms, to_ms) do
      {:spans, gaps} ->
        %{gaps: gaps}

      :no_spans ->
        if Keyword.get(opts, :fallback?, false),
          do: %{gaps: [], fallback: fallback(option, plot_lines)},
          else: %{gaps: []}
    end
  end

  def reply(_plot, _plot_lines, _window, _opts), do: %{}

  # by the parameter's name: the series of a parameter plotted on its own is
  # always "value"
  defp fallback(option, plot_lines) do
    for %{param: %{name: "value"} = param, series: series} <- plot_lines,
        Scalar.supported_type?(param.datainfo),
        index = Enum.find_index(option.series, &(Map.get(&1, :name) == series)),
        index != nil,
        poll = pollinterval_ms(param.id),
        poll != nil,
        into: %{},
        do: {index, poll}
  end

  defp ms(nil), do: nil
  defp ms(at), do: to_ms(at)

  defp now_ms, do: System.os_time(:millisecond)
end
