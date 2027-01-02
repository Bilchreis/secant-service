defmodule SecantService.ClientNode do
  @moduledoc """
  What `secant_client` knows about a node, for the processes that record one
  session of it.

  They get a node's values by its address. When its description changes, the
  client reports a new uuid and the values of the new description come at once,
  while the services of the old session still run. Those values are not theirs
  (`other_session?/2`).
  """

  @get_state_timeout 5_000

  @doc """
  The state machine of a node and its current `state`, `active` and `uuid`, or
  `:error` when there is none or it doesn't answer (it is in a handshake, and
  reports how that ended) in `timeout` ms.
  """
  def snapshot(node_id, timeout \\ @get_state_timeout) do
    with [{pid, _}] <- Registry.lookup(SecantClient.Registry.NodeStatem, node_id),
         {:ok, node_state} <- get_state(pid, timeout) do
      {:ok, pid, from_state(node_state)}
    else
      _ -> :error
    end
  end

  @doc """
  The whole state of the state machine `pid`, as `{:ok, node_state}`. `:gone`
  when it has exited: the Registry can still list it for a moment.
  `{:error, reason}` when it does not answer in `timeout` ms, or crashes.
  """
  def get_state(pid, timeout) do
    :gen_statem.call(pid, :get_state, timeout)
  catch
    :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] -> :gone
    :exit, reason -> {:error, reason}
  end

  @doc """
  The last state the client has published for a node, for pages: `{:ok, state}`
  at once, also while the node is in a handshake, or `:error` when the client
  does not have it. What records asks the state machine (`snapshot/1`): its
  answer comes after everything it has received before.
  """
  def last_state(node_id), do: SecantClient.NodeStatem.fetch_state(node_id)

  @doc """
  The last report the client has of a parameter: what the node sent, with the
  errors as `{:error_report, report}`, or `nil`.
  """
  def last_report(node_id, module, parameter) do
    # the client has made the atoms when it parsed the description
    key = {:data_report, String.to_existing_atom(module), String.to_existing_atom(parameter)}

    case SecantClient.NodeTable.lookup(node_id, key) do
      {:ok, report} -> report
      {:error, _reason} -> nil
    end
  end

  @doc "The part of the client's state for a node that a recording depends on."
  def from_state(node_state), do: Map.take(node_state, [:state, :active, :uuid])

  @doc "Whether the client has given the node a uuid other than this session's."
  def other_session?(%{uuid: current}, uuid), do: current not in [nil, uuid]
  def other_session?(_unknown, _uuid), do: false
end
