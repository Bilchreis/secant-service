defmodule SecantService.DistributedSystems do
  @moduledoc """
  What the service remembers of systems spread over several nodes (draft
  RFC-110): which nodes belong to each, and which sessions contributed.

  This is only the copy in the database. `SecantServiceWeb.DistributedSystems`
  decides what is remembered, and is the only caller.
  """
  use Ash.Domain, otp_app: :secant_service

  import Ecto.Query, only: [from: 2]
  require Ash.Query

  alias SecantService.DistributedSystems.{Node, Session, System}

  @typedoc "`nodes` by name, `sessions` with the time they began to contribute."
  @type known :: %{
          system: String.t(),
          version: non_neg_integer(),
          description: String.t() | nil,
          nodes: %{String.t() => %{address: String.t(), roles: [String.t()]}},
          sessions: %{Ecto.UUID.t() => DateTime.t()}
        }

  resources do
    resource System
    resource Node
    resource Session
  end

  @doc """
  Every remembered system by root name (without its sessions), and when each
  of its nodes was last recorded, by node name, as far as its sessions are
  still there.
  """
  @spec load() ::
          {:ok, %{String.t() => known()}, %{String.t() => DateTime.t()}} | {:error, term()}
  def load do
    with {:ok, systems} <- System |> Ash.Query.load(:nodes) |> Ash.read() do
      known =
        Map.new(systems, fn system ->
          nodes = Map.new(system.nodes, &{&1.name, Map.take(&1, [:address, :roles])})

          {system.root,
           system
           |> Map.take([:system, :version, :description])
           |> Map.merge(%{nodes: nodes, sessions: %{}})}
        end)

      {:ok, known, last_recorded()}
    end
  end

  defp last_recorded do
    from(s in "distributed_system_sessions",
      join: n in "sec_nodes",
      on: n.uuid == s.sec_node_id,
      join: r in "recording_spans",
      on: r.sec_node_id == n.uuid,
      group_by: [n.equipment_id, n.host, n.port],
      select: {n.equipment_id, n.host, n.port, max(r.alive_until)}
    )
    |> SecantService.Repo.all()
    |> Enum.reduce(%{}, fn {equipment_id, host, port, at}, acc ->
      at = DateTime.from_naive!(at, "Etc/UTC")
      Map.update(acc, equipment_id || "#{host}:#{port}", at, &Enum.max([&1, at], DateTime))
    end)
  end

  @doc """
  Makes the record of `root` what is `known` of it: other nodes no longer
  belong to it, and its sessions are added to those recorded.
  """
  @spec remember(String.t(), known()) :: :ok | {:error, term()}
  def remember(root, known) do
    attrs = known |> Map.take([:system, :version, :description]) |> Map.put(:root, root)
    names = Map.keys(known.nodes)

    transaction(fn ->
      system = System |> Ash.Changeset.for_create(:remember, attrs) |> Ash.create!()

      Node
      |> Ash.Query.filter(distributed_system_id == ^system.id and name not in ^names)
      |> delete_all!()

      insert_all!(
        Node,
        for({name, node} <- known.nodes, do: Map.put(node, :name, name)),
        system.id
      )

      # one that was deleted meanwhile cannot be recorded, and would keep
      # the rest from being
      uuids = Map.keys(known.sessions)

      existing =
        SecantService.SecNodes.SecNode
        |> Ash.Query.filter(uuid in ^uuids)
        |> Ash.Query.select([:uuid])
        |> Ash.read!()

      insert_all!(
        Session,
        for(
          %{uuid: id} <- existing,
          do: %{sec_node_id: id, contributed_at: known.sessions[id]}
        ),
        system.id
      )

      :ok
    end)
  end

  @doc "The node `name` no longer belongs to `root`."
  @spec forget_node(String.t(), String.t()) :: :ok | {:error, term()}
  def forget_node(root, name) do
    transaction(fn ->
      Node
      |> Ash.Query.filter(distributed_system.root == ^root and name == ^name)
      |> delete_all!()
    end)
  end

  @doc "Forgets `root` with its nodes. The sessions themselves stay."
  @spec forget(String.t()) :: :ok | {:error, term()}
  def forget(root),
    do: transaction(fn -> System |> Ash.Query.filter(root == ^root) |> delete_all!() end)

  defp insert_all!(resource, inputs, system_id) do
    inputs
    |> Enum.map(&Map.put(&1, :distributed_system_id, system_id))
    |> Ash.bulk_create!(resource, :remember, return_errors?: true, stop_on_error?: true)
  end

  defp delete_all!(query) do
    Ash.bulk_destroy!(query, :destroy, %{}, strategy: [:atomic, :stream], return_errors?: true)
    :ok
  end

  defp transaction(fun) do
    case SecantService.Repo.transaction(fun) do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  rescue
    error -> {:error, error}
  end
end
