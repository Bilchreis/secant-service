defmodule SecantService.FakeNodeStatem do
  @moduledoc """
  Stands in for a `SecantClient.NodeStatem` in tests.

  It registers under the node_id in `SecantClient.Registry.NodeStatem`, exactly like
  the real state machine, answers `:get_state`, and stores its state for
  `SecantClient.NodeStatem.fetch_state/1`. That is all the service side uses, so
  tests control what the client "knows" about a node without any TCP connection.

  It also answers the requests `SecantClient.NodeStatem.read/3`, `change/4`
  and `execute_command/4` send. Each request is recorded (`requests/1`) and,
  with the option `notify: pid`, sent to that pid as `{:fake_request,
  node_id, request}`. Replies default to a successful one (a `change` echoes
  the decoded value) and can be set per kind (`set_reply/3`, a term or a
  1-arity function of the request), or held until `release/2`.

  `SecantClient.NodeServices.stop/1` stops it like a real node.
  """
  use GenServer

  def start_link({node_id, state, opts}) do
    GenServer.start_link(__MODULE__, {node_id, state, opts},
      name: {:via, Registry, {SecantClient.Registry.NodeStatem, node_id}}
    )
  end

  def child_spec({node_id, _state, _opts} = arg) do
    %{id: {__MODULE__, node_id}, start: {__MODULE__, :start_link, [arg]}, restart: :temporary}
  end

  def put_state(node_id, state), do: GenServer.call(via(node_id), {:put_state, state})

  @doc """
  The node was connected again, and does not answer yet: the state machine waits
  for it, and answers nobody until `release(node_id, :get_state)`.
  """
  def handshake(node_id) do
    {:ok, state} = GenServer.call(via(node_id), :get_state)
    put_state(node_id, %{state | state: :connected})
    hold(node_id, :get_state)
  end

  @doc "Make `:get_state` block for `ms`, like a state machine stuck in a handshake."
  def set_delay(node_id, ms), do: GenServer.call(via(node_id), {:set_delay, ms})

  @doc "The read, change and do requests received so far, oldest first."
  def requests(node_id), do: GenServer.call(via(node_id), :requests)

  @doc "Reply to requests of `kind` (`:read`, `:change`, `:do`) with `reply` (or `reply.(request)`)."
  def set_reply(node_id, kind, reply), do: GenServer.call(via(node_id), {:set_reply, kind, reply})

  @doc "Hold the replies to requests of `kind` (`:get_state` too) until `release/2`."
  def hold(node_id, kind), do: GenServer.call(via(node_id), {:hold, kind})

  @doc "Answer the held requests of `kind` and stop holding."
  def release(node_id, kind),
    do: GenServer.call(via(node_id), {:release, kind, fn _ -> true end, true})

  @doc "Answer the held requests of `kind` for which `match?.(request)` holds; keep holding."
  def release(node_id, kind, match?),
    do: GenServer.call(via(node_id), {:release, kind, match?, false})

  defp via(node_id), do: {:via, Registry, {SecantClient.Registry.NodeStatem, node_id}}

  @impl true
  def init({node_id, state, opts}) do
    # so `SecantClient.NodeServices.stop/1` stops this process
    Registry.register(SecantClient.Registry.NodeServices, node_id, nil)
    publish(node_id, state)

    {:ok,
     %{
       node_id: node_id,
       node_state: state,
       delay: Keyword.get(opts, :delay, 0),
       notify: Keyword.get(opts, :notify),
       requests: [],
       replies: %{},
       held: %{},
       holding: MapSet.new()
     }}
  end

  @impl true
  def handle_call(:get_state, from, %{delay: delay} = s) do
    if delay > 0, do: Process.sleep(delay)
    reply_or_hold(s, :get_state, :get_state, from)
  end

  def handle_call({:put_state, state}, _from, s) do
    publish(s.node_id, state)
    {:reply, :ok, %{s | node_state: state}}
  end

  def handle_call({:set_delay, ms}, _from, s), do: {:reply, :ok, %{s | delay: ms}}
  def handle_call(:requests, _from, s), do: {:reply, Enum.reverse(s.requests), s}

  def handle_call({:set_reply, kind, reply}, _from, s),
    do: {:reply, :ok, %{s | replies: Map.put(s.replies, kind, reply)}}

  def handle_call({:hold, kind}, _from, s),
    do: {:reply, :ok, %{s | holding: MapSet.put(s.holding, kind)}}

  def handle_call({:release, kind, match?, stop_holding?}, _from, s) do
    {released, kept} = s.held |> Map.get(kind, []) |> Enum.split_with(fn {_, r} -> match?.(r) end)

    for {from, request} <- Enum.reverse(released), do: GenServer.reply(from, reply(s, request))

    holding = if stop_holding?, do: MapSet.delete(s.holding, kind), else: s.holding
    {:reply, :ok, %{s | held: Map.put(s.held, kind, kept), holding: holding}}
  end

  def handle_call(request, from, s)
      when is_tuple(request) and elem(request, 0) in [:read, :change, :do] do
    kind = elem(request, 0)
    if s.notify, do: send(s.notify, {:fake_request, s.node_state.node_id, request})
    reply_or_hold(%{s | requests: [request | s.requests]}, kind, request, from)
  end

  # as `SecantClient.NodeStatem` does with each change
  defp publish(node_id, state) do
    {:ok, _table} = SecantClient.NodeTable.start(node_id)
    published = {self(), Map.put_new(state, :node_id, node_id)}
    SecantClient.NodeTable.insert(node_id, :statem_state, published)
  end

  defp reply_or_hold(s, kind, request, from) do
    if MapSet.member?(s.holding, kind),
      do:
        {:noreply,
         %{s | held: Map.update(s.held, kind, [{from, request}], &[{from, request} | &1])}},
      else: {:reply, reply(s, request), s}
  end

  defp reply(s, :get_state), do: {:ok, s.node_state}

  defp reply(s, request) do
    case Map.get(s.replies, elem(request, 0)) do
      nil -> default_reply(request)
      fun when is_function(fun, 1) -> fun.(request)
      reply -> reply
    end
  end

  defp default_reply({:read, module, param}), do: {:reply, module, param, [1.0, %{t: 1.0}]}

  defp default_reply({:change, module, param, value}),
    do: {:changed, module, param, [Jason.decode!(value), %{t: 1.0}]}

  defp default_reply({:do, module, command, _value}), do: {:done, module, command, [nil, %{}]}
end
