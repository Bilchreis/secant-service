defmodule SecantServiceWeb.SessionInterval do
  @moduledoc """
  The part of a recorded session, or of a run, that a page looks at: a start
  and an end, kept in the address as `from` and `to` (ISO 8601).

  An interval is `{from, to}` in Unix ms with `from < to`, or nil for the whole
  range (`t:SecantServiceWeb.SystemView.History.range/0`).
  """

  alias SecantServiceWeb.SystemView.History

  @type interval :: {integer, integer} | nil
  @type range :: %{start: integer, end: integer, gaps: [[integer]]}

  @doc """
  The interval in `params` (`"from"`, `"to"`), clamped into `range`; nil when an
  end is missing or unreadable, or as for `clamp/2`.
  """
  @spec parse(map, range) :: interval
  def parse(params, range) when is_map(params) do
    with from when is_integer(from) <- History.to_ms(params["from"]),
         to when is_integer(to) <- History.to_ms(params["to"]) do
      clamp({from, to}, range)
    else
      _ -> nil
    end
  end

  @doc "An interval clamped into `range`; nil when nothing is left, or all of the range."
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

  @spec query(interval) :: keyword
  def query(nil), do: []
  def query({from, to}), do: [from: History.iso(from), to: History.iso(to)]

  @spec bounds(interval, range) :: {integer, integer}
  def bounds(nil, %{start: start, end: stop}), do: {start, stop}
  def bounds({from, to}, _range), do: {from, to}

  @doc "The range cut to the interval, with its gaps."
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

  @spec member?(interval, integer) :: boolean
  def member?(nil, _t), do: true
  def member?({from, to}, t), do: from <= t and t <= to
end
