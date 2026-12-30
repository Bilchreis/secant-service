defmodule SecantService.DBProxy do
  @moduledoc """
  A TCP proxy in front of the test database, for failures of its connections.
  Started with `start_supervised!/1`; `set/2` changes what it does:

    * `:open`: it passes everything on
    * `:away`: connections are closed on both sides, and new ones refused
    * `:silent`: connections stay, but nothing is passed on
    * `:cut_off`: the next message of a client is passed on, then as `:silent`
    * `:lost`: the present connections are closed on the side of the client
      only, so the database still counts them as open; new ones are passed on
  """
  use GenServer

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  def child_spec(opts),
    do: %{id: make_ref(), start: {__MODULE__, :start_link, [opts]}, restart: :temporary}

  def port(proxy), do: GenServer.call(proxy, :port)
  def set(proxy, mode), do: GenServer.call(proxy, {:set, mode})

  @impl true
  def init(_opts) do
    config = SecantService.Repo.config()
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}, backlog: 16])
    {:ok, port} = :inet.port(listen)
    proxy = self()
    spawn_link(fn -> accept(listen, proxy) end)

    state = %{
      listen: listen,
      port: port,
      to: {String.to_charlist(config[:hostname]), config[:port]},
      mode: :open,
      # socket => the other side
      peers: %{},
      clients: MapSet.new(),
      held: []
    }

    {:ok, state}
  end

  defp accept(listen, proxy) do
    with {:ok, client} <- :gen_tcp.accept(listen) do
      :ok = :gen_tcp.controlling_process(client, proxy)
      send(proxy, {:accepted, client})
      accept(listen, proxy)
    end
  end

  @impl true
  def handle_call(:port, _from, state), do: {:reply, state.port, state}
  def handle_call({:set, mode}, _from, state), do: {:reply, :ok, change(%{state | mode: mode})}

  defp change(%{mode: :open} = state) do
    for {to, data} <- Enum.reverse(state.held), do: :gen_tcp.send(to, data)
    %{state | held: []}
  end

  defp change(%{mode: :away} = state) do
    for {socket, _peer} <- state.peers, do: :gen_tcp.close(socket)
    %{state | peers: %{}, clients: MapSet.new(), held: []}
  end

  defp change(%{mode: mode} = state) when mode in [:silent, :cut_off], do: state

  defp change(%{mode: :lost} = state) do
    for client <- state.clients, do: :gen_tcp.close(client)
    %{state | peers: %{}, clients: MapSet.new(), held: [], mode: :open}
  end

  @impl true
  def handle_info({:accepted, client}, %{mode: :away} = state) do
    :gen_tcp.close(client)
    {:noreply, state}
  end

  def handle_info({:accepted, client}, %{to: {host, port}} = state) do
    {:ok, server} = :gen_tcp.connect(host, port, [:binary, active: true])
    :inet.setopts(client, active: true)
    peers = Map.merge(state.peers, %{client => server, server => client})
    {:noreply, %{state | peers: peers, clients: MapSet.put(state.clients, client)}}
  end

  def handle_info({:tcp, socket, data}, state) do
    case state do
      %{peers: %{^socket => to}, mode: :silent} ->
        {:noreply, %{state | held: [{to, data} | state.held]}}

      %{peers: %{^socket => to}} ->
        :gen_tcp.send(to, data)
        last? = state.mode == :cut_off and MapSet.member?(state.clients, socket)
        {:noreply, if(last?, do: %{state | mode: :silent}, else: state)}

      _closed ->
        {:noreply, state}
    end
  end

  def handle_info({:tcp_closed, socket}, state) do
    {peer, peers} = Map.pop(state.peers, socket)
    # nothing gets through, so the other side does not hear of it either
    if peer && state.mode != :silent, do: :gen_tcp.close(peer)
    {:noreply, %{state | peers: peers, clients: MapSet.delete(state.clients, socket)}}
  end

  def handle_info({:tcp_error, socket, _reason}, state),
    do: handle_info({:tcp_closed, socket}, state)
end
