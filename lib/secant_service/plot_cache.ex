defmodule SecantService.PlotCache do
  @moduledoc """
  Collects the live values of one node while a page shows its plots, and publishes them in
  one batch every 3 s, so that a chart is not redrawn for every reading. The messages are
  described in `SecantService.Topics.plot_data/1`.

  What was collected is published before a start or end of recording, so a plot has the
  readings from before a stop when it is told of it.
  """
  use GenServer

  alias SecantService.ClientEvents
  alias SecantService.Topics

  @service_pubsub SecantService.PubSub
  @publish_interval 3000

  def start_link(node_db) do
    GenServer.start_link(__MODULE__, node_db,
      name: {:via, Registry, {Registry.PlotCache, node_db.node_id}}
    )
  end

  @doc "The `{module, parameter}` pairs this cache collects."
  def parameters(node_id), do: call(node_id, :parameters)

  @doc "Publishes the buffered readings now."
  def flush(node_id), do: call(node_id, :flush)

  @doc """
  Publishes that recording of the session stopped (for `reason`) or resumed at `ms` (Unix
  milliseconds), after the readings collected so far. Without a running cache it is
  published at once.
  """
  @spec recording(Topics.session(), :stopped | :resumed, integer(), atom()) ::
          :ok | {:error, term()}
  def recording({node_id, _uuid} = session, kind, ms, reason \\ nil)
      when kind in [:stopped, :resumed] do
    message = {:recording, session, {kind, ms, reason}}

    case Registry.lookup(Registry.PlotCache, node_id) do
      [{pid, _}] -> GenServer.cast(pid, message)
      [] -> broadcast(session, message)
    end
  end

  defp call(node_id, msg) do
    case Registry.lookup(Registry.PlotCache, node_id) do
      [{pid, _}] -> GenServer.call(pid, msg)
      [] -> {:error, :not_found}
    end
  end

  @impl true
  def init(node_db) do
    ClientEvents.subscribe([{:value_update, node_db.node_id}])
    Process.send_after(self(), :publish, @publish_interval)

    known =
      for module <- node_db.modules, parameter <- module.parameters, into: MapSet.new() do
        {module.name, parameter.name}
      end

    {:ok, %{session: {node_db.node_id, node_db.uuid}, known: known, buffer: %{}}}
  end

  @impl true
  def handle_info({:value_update, module, parameter, data_report}, state) do
    key = {module, parameter}

    if MapSet.member?(state.known, key) and has_subscribers?(state.session) do
      {:noreply,
       %{state | buffer: Map.update(state.buffer, key, [data_report], &[data_report | &1])}}
    else
      {:noreply, state}
    end
  end

  def handle_info(:publish, state) do
    Process.send_after(self(), :publish, @publish_interval)
    {:noreply, publish(state)}
  end

  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def handle_cast({:recording, session, _event} = message, state) do
    state = publish(state)
    broadcast(session, message)
    {:noreply, state}
  end

  @impl true
  def handle_call(:parameters, _from, state), do: {:reply, state.known, state}
  def handle_call(:flush, _from, state), do: {:reply, :ok, publish(state)}

  defp publish(%{buffer: buffer} = state) when map_size(buffer) == 0, do: state

  defp publish(state) do
    if has_subscribers?(state.session) do
      batch =
        for {{module, parameter}, reports} <- state.buffer do
          {module, parameter, Enum.reverse(reports)}
        end

      broadcast(state.session, {:plot_data, state.session, batch})
    end

    %{state | buffer: %{}}
  end

  defp broadcast({node_id, _uuid}, message),
    do: Phoenix.PubSub.broadcast(@service_pubsub, Topics.plot_data(node_id), message)

  defp has_subscribers?({node_id, _uuid}) do
    Registry.count_match(@service_pubsub, Topics.plot_data(node_id), :_) > 0
  rescue
    ArgumentError -> true
  end
end
