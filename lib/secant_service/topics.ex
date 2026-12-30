defmodule SecantService.Topics do
  @moduledoc """
  PubSub topic names, built in one place so publishers and subscribers agree.

  A node is identified by `{host, port}`, with the host as a charlist (as
  SecantClient reports it) or a string.

  On `:secant_client_pubsub` (published by SecantClient):
    * `value_update/1`: raw value updates of a node
    * `error_update/1`: error reports of a node

  On `SecantService.PubSub`:
    * `processed_values/1`: values that changed, from `SecantService.NodeValues`
    * `plot_data/1`: batched plot points, `{:plot_data, batch}`, and the
      starts and ends of recording, `{:recording, :stopped | :resumed, ms, reason}`,
      from `SecantService.PlotCache`
    * `node_plot_data/1`: the same messages as `{:node_plots, node_id, message}`,
      for a page that follows several nodes
    * `node_services/0`: services started and stopped, and nodes that are gone,
      from `SecantService.NodeManager`
    * `secop_checks/0`: `{:secop_check, uuid, check_result}` when the SECoP
      check of a stored node is done, from `SecantService.SecNodes.Changes.RunSecopCheck`
    * `schemata/0`: `{:schemata, uuid, schemata}` when where the systems of a
      stored node are defined is resolved and stored (`SecantService.Schemata.dump/1`),
      from `SecantService.SecNodes.Changes.ResolveSchemata`
    * `system_definitions/0`: `{:system_definitions, generation}` after each
      successful load of the definitions directory, from
      `SecantServiceWeb.Systems.Load`
    * `system_nav/0`: `{:system_nav_updated, node_id, config_key, {uuid, entries}}`,
      `{:system_nav_removed, node_id}` and `:system_nav_reset` when the cached
      system-view tabs of a node change, from `SecantServiceWeb.SystemNav.Cache`
    * `distributed_systems/0`: `:distributed_systems` when the systems spread
      over several nodes change, from `SecantServiceWeb.DistributedSystems`
    * `recording_status/0`: `:recording_status` when `SecantService.RecordingLock.status/0`
      changes: whether this copy of the service may record
    * `acquisition_cycles/1`: `{:acquisition_cycle, uuid, cycle_id}` after a
      change of a session's acquisition cycle is stored, from
      `SecantService.AcquisitionRecorder`
  """

  @type node_id :: {charlist() | String.t(), :inet.port_number()}

  @spec value_update(node_id) :: String.t()
  def value_update(node_id), do: "value_update:" <> address(node_id)

  @spec error_update(node_id) :: String.t()
  def error_update(node_id), do: "error_update:" <> address(node_id)

  @spec processed_values(node_id) :: String.t()
  def processed_values(node_id), do: "value_update:processed:" <> address(node_id)

  @spec plot_data(node_id) :: String.t()
  def plot_data(node_id), do: "plot_data:" <> address(node_id)

  @spec node_plot_data(node_id) :: String.t()
  def node_plot_data(node_id), do: "node_plot_data:" <> address(node_id)

  @spec node_services() :: String.t()
  def node_services, do: "node_services"

  @spec secop_checks() :: String.t()
  def secop_checks, do: "secop_checks"

  @spec schemata() :: String.t()
  def schemata, do: "schemata"

  @spec system_definitions() :: String.t()
  def system_definitions, do: "system_definitions"

  @spec system_nav() :: String.t()
  def system_nav, do: "system_nav"

  @spec distributed_systems() :: String.t()
  def distributed_systems, do: "distributed_systems"

  @spec recording_status() :: String.t()
  def recording_status, do: "recording_status"

  @spec acquisition_cycles(String.t()) :: String.t()
  def acquisition_cycles(uuid), do: "acquisition_cycles:" <> uuid

  @doc """
  `"host:port"`: how secant_client names a node in its broadcasts (the
  `pubsub_topic` of `state_change` and `conn_state` reports).
  """
  @spec node_address(node_id) :: String.t()
  def node_address({host, port}), do: "#{host}:#{port}"

  @valid_host ~r/\A[A-Za-z0-9._:\[\]-]{1,253}\z/

  @doc """
  Parses a `"host:port"` address back into a node id `{host_charlist, port}`,
  the port after the last colon so IPv6 hosts work too: `{:ok, node_id}` or
  `:error`.
  """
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
