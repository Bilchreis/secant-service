defmodule SecantService.FakeNodeValues do
  @moduledoc """
  Stands in for `SecantService.NodeValues` in `Registry.NodeValues`: answers `get_values/1` with the values
  given at start (`%{module => %{param => %{data_report: ...}}}`).
  """
  use GenServer

  def start_link({node_id, values}) do
    GenServer.start_link(__MODULE__, values,
      name: {:via, Registry, {Registry.NodeValues, node_id}}
    )
  end

  def child_spec({node_id, _values} = arg),
    do: %{id: {__MODULE__, node_id}, start: {__MODULE__, :start_link, [arg]}}

  @impl true
  def init(values), do: {:ok, values}

  @impl true
  def handle_call(:get_values, _from, values), do: {:reply, values, values}
end
