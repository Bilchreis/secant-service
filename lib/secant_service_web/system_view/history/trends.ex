defmodule SecantServiceWeb.SystemView.History.Trends do
  @moduledoc """
  The trends (`SecantServiceWeb.Components.Sparkline`) of a historical system
  view, loaded together.

  A trend shows the ten minutes before the chosen time. The page loads a
  longer stretch around that time, for all trends in one query, and the
  browser moves along it. A trend whose stretch does not hold the chosen time
  asks the page for another (`{:sv_trend, id, params}`), which collects what
  the trends of one render ask for. One load runs at a time.
  """

  alias SecantService.PlotDB.Trends
  alias SecantServiceWeb.Components.Sparkline

  # what is loaded on either side of the ten minutes shown
  @margin_ms 5 * 60 * 1000
  @bucket_ms 5_000

  # `wants`: `%{component id => params}` for the next load; `loading`: those of
  # the one running, or nil
  defstruct wants: %{}, loading: nil

  @doc "Notes what a trend asks for. Sends the page `:load_trends` for the first."
  def want(%__MODULE__{wants: wants} = trends, id, params) do
    if wants == %{} and trends.loading == nil, do: send(self(), :load_trends)
    %{trends | wants: Map.put(wants, id, params)}
  end

  @doc "The function that loads what was asked for around the time `at`, or nil."
  def start(%__MODULE__{loading: loading, wants: wants} = trends, _at)
      when loading != nil or wants == %{},
      do: {trends, nil}

  def start(%__MODULE__{wants: wants}, at) do
    from = at - Sparkline.window_ms() - @margin_ms
    to = at + @margin_ms
    params = wants |> Map.values() |> List.flatten() |> Enum.uniq()
    ids = params |> Enum.map(& &1.id) |> Enum.uniq()
    held = for(%{id: id, held: true} <- params, do: id)

    {%__MODULE__{loading: wants},
     fn -> %{from: from, to: to, points: Trends.load(ids, held, from, to, @bucket_ms)} end}
  end

  @doc "Gives the trends of a finished load their stretch (nil: it failed)."
  def loaded(%__MODULE__{loading: wants} = trends, result) do
    for {id, _params} <- wants || %{},
        do: Phoenix.LiveView.send_update(Sparkline, id: id, stretch: result)

    if trends.wants != %{}, do: send(self(), :load_trends)
    %{trends | loading: nil}
  end
end
