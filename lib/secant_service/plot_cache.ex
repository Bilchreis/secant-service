defmodule SecantService.PlotCache do
  @moduledoc """
  Collects the live values of one node for the dashboard plots and publishes
  them in one batch every 3 s, so a chart is updated a few times per
  minute instead of on every reading.

  Recording does not depend on it: when it crashes, it is started again by
  itself (see `SecantService.NodeServices`), and open plots miss what it had
  collected until they are loaded again.

  One process per node: it subscribes to the node's value topic itself and
  keeps the readings of all parameters of the description in one buffer.
  The batch is broadcast as
  `{:plot_data, {node_id, uuid}, [{module, parameter, reports}]}` on
  `SecantService.Topics.plot_data/1`, reports oldest first.

  When recording of the node stops or resumes (`SecantService.RecordingTracker`
  calls `recording/4`), the buffered batch is published first and then
  `{:recording, {node_id, uuid}, {:stopped | :resumed, ms, reason}}` on the same
  topic, so a plot gets the readings from before a stop before the stop itself.
  `reason` is why recording stopped (a span's `end_reason`), nil on a resume.

  `SecantServiceWeb.DashboardLive.Index` and `SecantServiceWeb.SystemsLive.Show`
  consume it: they pass the reports of plotted parameters to their
  `SecantServiceWeb.Components.HistoryDB` plots (and the sparklines and x–y
  plots), the status reports of an acquisition controller to the plots of
  its channels (their activity strip), and recording events to every plot.
  """
  use GenServer

  alias SecantService.Topics

  @client_pubsub :secant_client_pubsub
  @service_pubsub SecantService.PubSub
  @publish_interval 3000

  def start_link(node_db) do
    GenServer.start_link(__MODULE__, node_db,
      name: {:via, Registry, {Registry.PlotCache, node_db.node_id}}
    )
  end

  @doc "The `{module, parameter}` pairs this cache collects. For tests and debugging."
  def parameters(node_id), do: call(node_id, :parameters)

  @doc "Publish the buffered readings now instead of at the next interval."
  def flush(node_id), do: call(node_id, :flush)

  @doc """
  Recording of the session stopped or resumed at `ms` (Unix milliseconds), for
  `reason` (why it stopped; nil on a resume). Published after the readings
  buffered so far. Without a running cache (it
  is the process that crashed), published at once: its buffer is gone anyway.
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
    Phoenix.PubSub.subscribe(@client_pubsub, Topics.value_update(node_db.node_id))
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

  # Only value updates are expected on the topic; ignore anything else.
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
