defmodule SecantService.DistributedSystems do
  @moduledoc """
  What the service remembers of systems spread over several nodes (draft
  RFC-110): which nodes belong to each, and which sessions contributed.

  This is only the copy in the database. `SecantServiceWeb.DistributedSystems`
  decides what is remembered, and is the only one to change it. The history of
  a system reads its `recordings/1`.
  """
  use Ash.Domain, otp_app: :secant_service

  import Ecto.Query, only: [from: 2]
  require Ash.Query

  alias SecantService.DistributedSystems.{Node, Session, System}
  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.Systems.Distributed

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
    |> Repo.all()
    |> Enum.reduce(%{}, fn {equipment_id, host, port, at}, acc ->
      at = DateTime.from_naive!(at, "Etc/UTC")

      Map.update(
        acc,
        node_name(equipment_id, "#{host}:#{port}"),
        at,
        &Enum.max([&1, at], DateTime)
      )
    end)
  end

  defp node_name(equipment_id, address) when equipment_id in [nil, ""], do: address
  defp node_name(equipment_id, _address), do: equipment_id

  @typedoc """
  A stretch in which a session of a system was recorded: `name` and `address`
  are those of its node, and `contributed_at` when the session became part of
  the system. The rest as in `SecantService.SecNodes.RecordingSpan`.
  """
  @type recording :: %{
          uuid: Ecto.UUID.t(),
          name: String.t(),
          address: String.t(),
          contributed_at: DateTime.t(),
          started_at: DateTime.t(),
          alive_until: DateTime.t(),
          ended_at: DateTime.t() | nil
        }

  @doc """
  When the sessions of `root` were recorded, oldest first, without those in
  the trash, and the number of nodes that belong to it. `:unknown` when the
  system is not remembered.
  """
  @spec recordings(String.t()) ::
          {:ok, [recording()], nodes :: non_neg_integer()} | {:error, :unknown | term()}
  def recordings(root) do
    query =
      from s in System,
        left_join: n in assoc(s, :nodes),
        where: s.root == ^root,
        group_by: s.id,
        select: {s.id, count(n.name)}

    case Repo.one(query) do
      nil -> {:error, :unknown}
      {id, nodes} -> {:ok, recordings_of(id), nodes}
    end
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, error}
  end

  defp recordings_of(system_id) do
    from(s in Session,
      join: n in SecNodes.SecNode,
      on: n.uuid == s.sec_node_id,
      join: r in SecNodes.RecordingSpan,
      on: r.sec_node_id == n.uuid,
      where: s.distributed_system_id == ^system_id and n.state != :trashed,
      order_by: [r.started_at, r.id],
      select: %{
        uuid: n.uuid,
        equipment_id: n.equipment_id,
        host: n.host,
        port: n.port,
        contributed_at: s.contributed_at,
        started_at: r.started_at,
        alive_until: r.alive_until,
        ended_at: r.ended_at
      }
    )
    |> Repo.all()
    |> Enum.map(fn %{host: host, port: port} = span ->
      address = "#{host}:#{port}"

      span
      |> Map.drop([:host, :port, :equipment_id])
      |> Map.merge(%{address: address, name: node_name(span.equipment_id, address)})
    end)
  end

  @doc """
  The names of the systems that the session `uuid` contributed to, each with
  the number of nodes that belong to it.
  """
  @spec roots_of_session(Ecto.UUID.t()) :: [{String.t(), non_neg_integer()}]
  def roots_of_session(uuid) do
    Repo.all(
      from s in Session,
        join: d in System,
        on: d.id == s.distributed_system_id,
        left_join: n in assoc(d, :nodes),
        where: s.sec_node_id == ^uuid,
        group_by: d.root,
        order_by: d.root,
        select: {d.root, count(n.name)}
    )
  end

  @doc """
  Makes the record of `root` what is `known` of it: other nodes no longer
  belong to it, and its sessions are added to those recorded.

  A system that had no record also gets the sessions stored earlier that
  declare it, but none that began after the first of `known.sessions` became
  part of it: those may be of nodes that were kept out, also when the record
  could only be stored some time after.
  """
  @spec remember(String.t(), known()) :: :ok | {:error, term()}
  def remember(root, known) do
    attrs = known |> Map.take([:system, :version, :description]) |> Map.put(:root, root)
    names = Map.keys(known.nodes)

    transaction(fn ->
      new? = not Ash.exists?(Ash.Query.filter(System, root == ^root))
      system = System |> Ash.Changeset.for_create(:remember, attrs) |> Ash.create!()
      # first, as the first time that a session contributed counts
      if new?, do: insert_all!(Session, earlier_sessions(root, known.sessions), system.id)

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
        SecNodes.SecNode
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

  # The stored sessions with a top-level system `root`, from their beginning on
  defp earlier_sessions(root, sessions) do
    declaring =
      from(n in SecNodes.SecNode,
        where: fragment("jsonb_exists(? -> 'systems', ?)", n.custom_properties, ^root)
      )
      |> begun_by(sessions |> Map.values() |> Enum.min(DateTime, fn -> nil end))
      |> declarations()

    for node <- declaring,
        root in Distributed.roots(node),
        do: %{sec_node_id: node.uuid, contributed_at: node.inserted_at}
  end

  defp begun_by(query, nil), do: query
  defp begun_by(query, at), do: from(n in query, where: n.inserted_at <= ^at)

  @doc """
  The role paths of `root` that each of the sessions `uuids` provides, without
  those that are gone.
  """
  @spec roles(String.t(), [Ecto.UUID.t()]) :: %{Ecto.UUID.t() => [String.t()]}
  def roles(root, uuids) do
    from(n in SecNodes.SecNode, where: n.uuid in ^uuids)
    |> declarations()
    |> Map.new(&{&1.uuid, Distributed.roles(&1, root)})
  end

  # of a session only what says which systems it declares
  defp declarations(query) do
    fields = [:uuid, :equipment_id, :host, :port, :inserted_at, :custom_properties]
    nodes = Repo.all(from n in query, select: map(n, ^fields))
    uuids = Enum.map(nodes, & &1.uuid)

    modules =
      from(m in SecNodes.Module,
        where: m.sec_node_id in ^uuids,
        select: {m.sec_node_id, map(m, [:name])}
      )
      |> Repo.all()
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))

    Enum.map(nodes, &Map.put(&1, :modules, modules[&1.uuid] || []))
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
    case Repo.transaction(fun) do
      {:ok, :ok} -> :ok
      {:error, reason} -> {:error, reason}
    end
  rescue
    error -> {:error, error}
  end
end
