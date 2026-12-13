defmodule SecantServiceWeb.SessionInterval do
  @moduledoc """
  The interval of a recorded session that the history view and a historical
  system view look at: a start and an end inside the session's range, kept in
  the address as `from` and `to` (ISO 8601).

  An interval is `{from, to}` in Unix ms with `from < to`, or `nil` for the
  whole session. A range is `%{start:, end:, gaps:}` as
  `SecantServiceWeb.SystemView.History.range/3` builds it. The session bar
  that picks it is `SecantServiceWeb.SessionInterval.Bar`.
  """

  @type interval :: {integer, integer} | nil
  @type range :: %{start: integer, end: integer, gaps: [[integer]]}

  @doc """
  The interval in `params` (`"from"`, `"to"`), each end clamped into `range`.
  `nil` (the whole session) when either is missing or unreadable, when `from`
  is not before `to` after clamping, or when the result covers the whole range.
  """
  @spec parse(map, range) :: interval
  def parse(params, range) when is_map(params) do
    with from when is_integer(from) <- to_ms(params["from"]),
         to when is_integer(to) <- to_ms(params["to"]) do
      clamp({from, to}, range)
    else
      _ -> nil
    end
  end

  @doc """
  `{from, to}` kept inside `range`: each end clamped into it, `nil` when
  nothing is left or the whole range is.
  """
  @spec clamp({integer, integer} | nil, range) :: interval
  def clamp(nil, _range), do: nil

  def clamp({from, to}, %{start: start, end: stop}) do
    from = from |> max(start) |> min(stop)
    to = to |> max(start) |> min(stop)

    cond do
      from >= to -> nil
      from == start and to == stop -> nil
      true -> {from, to}
    end
  end

  @doc "The address parameters of an interval: `[from: iso, to: iso]`, or `[]`."
  @spec query(interval) :: keyword
  def query(nil), do: []
  def query({from, to}), do: [from: iso(from), to: iso(to)]

  @doc "`{start, end}` of the interval, or of the whole range when `nil`."
  @spec bounds(interval, range) :: {integer, integer}
  def bounds(nil, %{start: start, end: stop}), do: {start, stop}
  def bounds({from, to}, _range), do: {from, to}

  @doc """
  The range over the interval only: its start and end, and the gaps cut to
  it. The whole range when `nil`.
  """
  @spec clip(range, interval) :: range
  def clip(range, nil), do: range

  def clip(%{gaps: gaps}, {from, to}) do
    gaps =
      for [g0, g1] <- gaps,
          g0 = max(g0, from),
          g1 = min(g1, to),
          g1 > g0,
          do: [g0, g1]

    %{start: from, end: to, gaps: gaps}
  end

  @doc "Whether `t` lies inside the interval (or anywhere, for `nil`)."
  @spec member?(interval, integer) :: boolean
  def member?(nil, _t), do: true
  def member?({from, to}, t), do: from <= t and t <= to

  defp iso(ms), do: ms |> DateTime.from_unix!(:millisecond) |> DateTime.to_iso8601()

  defp to_ms(t) when is_binary(t) do
    case DateTime.from_iso8601(t) do
      {:ok, datetime, _offset} -> DateTime.to_unix(datetime, :millisecond)
      _ -> nil
    end
  end

  defp to_ms(_t), do: nil
end
