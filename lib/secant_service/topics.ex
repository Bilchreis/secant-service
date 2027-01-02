defmodule SecantService.Topics do
  @moduledoc """
  The topics on `SecantService.PubSub` and their messages. What SecantClient publishes is
  in `SecantService.ClientEvents`.

  A node is identified by `{host, port}`, with the host as a charlist (as SecantClient
  reports it) or a string. The topics of a node stay the same when its session changes, so
  a page matches the session of each message and drops the others.
  """

  @type node_id :: {charlist() | String.t(), :inet.port_number()}
  @type session :: {node_id, uuid :: String.t()}

  @doc "`{:value_updates, session, %{{module, parameter} => processed}}`: what changed."
  @spec processed_values(node_id) :: String.t()
  def processed_values(node_id), do: "value_update:processed:" <> address(node_id)

  @doc """
  What live plots need:

    * `{:plot_data, session, [{module, parameter, reports}]}`, the reports oldest first
    * `{:recording, session, {:stopped | :resumed, ms, reason}}`, `reason` being the
      `end_reason` of the recording span, nil on a resume
  """
  @spec plot_data(node_id) :: String.t()
  def plot_data(node_id), do: "plot_data:" <> address(node_id)

  @doc """
  The services of the nodes: `{:node_services_ready, node_id, uuid}`,
  `{:node_services_stopped, node_id}`, and `{:node_closed, node_id}` for a node that is gone.
  """
  @spec node_services() :: String.t()
  def node_services, do: "node_services"

  @doc "`{:secop_check, uuid, check_result}` when the SECoP check of a stored node is done."
  @spec secop_checks() :: String.t()
  def secop_checks, do: "secop_checks"

  @doc """
  `{:schemata, uuid, schemata}` when it is stored where the systems of a node are defined
  (`SecantService.Schemata.dump/1`).
  """
  @spec schemata() :: String.t()
  def schemata, do: "schemata"

  @doc "`{:system_definitions, generation}` after the definitions directory was loaded."
  @spec system_definitions() :: String.t()
  def system_definitions, do: "system_definitions"

  @doc """
  The system-view tabs of the nodes: `{:system_nav_updated, node_id, config_key, {uuid,
  entries}}`, `{:system_nav_removed, node_id}`, and `:system_nav_reset` when all have to
  be read again.
  """
  @spec system_nav() :: String.t()
  def system_nav, do: "system_nav"

  @doc "`:distributed_systems` when the distributed systems change."
  @spec distributed_systems() :: String.t()
  def distributed_systems, do: "distributed_systems"

  @doc "`{:acquisition_cycle, uuid, cycle_id}` after a change of a cycle of the session is stored."
  @spec acquisition_cycles(String.t()) :: String.t()
  def acquisition_cycles(uuid), do: "acquisition_cycles:" <> uuid

  @doc "`\"host:port\"`: how `secant_client` names a node in its broadcasts."
  @spec node_address(node_id) :: String.t()
  def node_address({host, port}), do: "#{host}:#{port}"

  @valid_host ~r/\A[A-Za-z0-9._:\[\]-]{1,253}\z/

  @doc "The node id of a `\"host:port\"` address, `{:ok, node_id}` or `:error`. IPv6 hosts work too."
  @spec parse_node_address(String.t()) :: {:ok, node_id} | :error
  def parse_node_address(address) when is_binary(address) do
    with [_, host, port] <- Regex.run(~r/^(.+):(\d{1,5})$/, address),
         true <- Regex.match?(@valid_host, host),
         port = String.to_integer(port),
         true <- port in 1..65_535 do
      {:ok, {String.to_charlist(host), port}}
    else
      _ -> :error
    end
  end

  def parse_node_address(_address), do: :error

  defp address(node_id), do: node_address(node_id)
end
