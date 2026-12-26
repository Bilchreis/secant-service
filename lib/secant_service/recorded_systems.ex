defmodule SecantService.RecordedSystems do
  @moduledoc """
  What the list of recorded systems (`SecantServiceWeb.RecordedSystems`) is
  made of: which systems the stored sessions declare, when these were recorded,
  and what the service remembers of the distributed ones. Only reads, always
  with the same number of queries, and nothing from the trash.
  """
  import Ecto.Query

  alias SecantService.DistributedSystems.{Session, System}
  alias SecantService.Repo
  alias SecantService.SecNodes.{Command, Module, Parameter, RecordingSpan, SecNode}

  @typedoc """
  A session with when its first recording span began and its whole last one,
  nil without any. The rest as in `SecantService.SecNodes.RecordingSpan`.
  """
  @type session :: %{
          uuid: Ecto.UUID.t(),
          inserted_at: DateTime.t(),
          began_at: DateTime.t() | nil,
          started_at: DateTime.t() | nil,
          alive_until: DateTime.t() | nil,
          ended_at: DateTime.t() | nil
        }

  @typedoc """
  The sessions of the node `name` (its equipment id, or its address without
  one) that have the same `systems` property.
  """
  @type declaration :: %{name: String.t(), systems: map(), sessions: [session()]}

  @typedoc """
  A span of a session that contributed to the distributed system `root`, as
  `t:SecantService.DistributedSystems.recording/0`. A session without spans
  has one entry, whose times are nil.
  """
  @type contribution :: %{required(:root) => String.t(), optional(atom()) => term()}

  @type remembered :: %{
          root: String.t(),
          system: String.t(),
          version: non_neg_integer(),
          nodes: [String.t()]
        }

  @type stored :: %{
          declarations: [declaration()],
          remembered: [remembered()],
          contributions: [contribution()]
        }

  @doc "Everything the list needs."
  @spec read() :: {:ok, stored()} | {:error, term()}
  def read do
    safely(fn ->
      %{declarations: declarations(), remembered: remembered(), contributions: contributions()}
    end)
  end

  defp declarations do
    last_spans =
      from r in RecordingSpan,
        distinct: r.sec_node_id,
        order_by: [asc: r.sec_node_id, desc: r.started_at, desc: r.id],
        select: %{
          sec_node_id: r.sec_node_id,
          began_at: over(min(r.started_at), partition_by: r.sec_node_id),
          started_at: r.started_at,
          alive_until: r.alive_until,
          ended_at: r.ended_at
        }

    sessions =
      from n in SecNode,
        left_join: r in subquery(last_spans),
        on: r.sec_node_id == n.uuid,
        where: n.state != :trashed,
        where: fragment("jsonb_typeof(?->'systems') = 'object'", n.custom_properties),
        select: %{
          name:
            fragment(
              "COALESCE(NULLIF(?, ''), ? || ':' || ?)",
              n.equipment_id,
              n.host,
              n.port
            ),
          systems: fragment("?->'systems'", n.custom_properties),
          uuid: n.uuid,
          inserted_at: n.inserted_at,
          began_at: r.began_at,
          started_at: r.started_at,
          alive_until: r.alive_until,
          ended_at: r.ended_at
        }

    # sent once per property, which hundreds of sessions can share
    from(s in subquery(sessions),
      group_by: [s.name, s.systems],
      select: %{
        name: s.name,
        systems: type(s.systems, :map),
        uuid: type(fragment("array_agg(?)", s.uuid), {:array, Ecto.UUID}),
        inserted_at: type(fragment("array_agg(?)", s.inserted_at), {:array, :utc_datetime_usec}),
        began_at: type(fragment("array_agg(?)", s.began_at), {:array, :utc_datetime_usec}),
        started_at: type(fragment("array_agg(?)", s.started_at), {:array, :utc_datetime_usec}),
        alive_until: type(fragment("array_agg(?)", s.alive_until), {:array, :utc_datetime_usec}),
        ended_at: type(fragment("array_agg(?)", s.ended_at), {:array, :utc_datetime_usec})
      }
    )
    |> Repo.all()
    |> Enum.map(fn group ->
      fields = [:uuid, :inserted_at, :began_at, :started_at, :alive_until, :ended_at]

      sessions =
        fields
        |> Enum.map(&Map.fetch!(group, &1))
        |> Enum.zip_with(fn values -> fields |> Enum.zip(values) |> Map.new() end)

      group |> Map.take([:name, :systems]) |> Map.put(:sessions, sessions)
    end)
  end

  defp remembered do
    Repo.all(
      from s in System,
        left_join: n in assoc(s, :nodes),
        group_by: s.id,
        select: %{
          root: s.root,
          system: s.system,
          version: s.version,
          nodes:
            type(
              fragment(
                "array_agg(? ORDER BY ?) FILTER (WHERE ? IS NOT NULL)",
                n.name,
                n.name,
                n.name
              ),
              {:array, :string}
            )
        }
    )
    |> Enum.map(&%{&1 | nodes: &1.nodes || []})
  end

  defp contributions do
    from(s in Session,
      join: d in System,
      on: d.id == s.distributed_system_id,
      join: n in SecNode,
      on: n.uuid == s.sec_node_id,
      left_join: r in RecordingSpan,
      on: r.sec_node_id == n.uuid,
      where: n.state != :trashed,
      select: %{
        root: d.root,
        uuid: n.uuid,
        equipment_id: n.equipment_id,
        address: fragment("? || ':' || ?", n.host, n.port),
        contributed_at: s.contributed_at,
        started_at: r.started_at,
        alive_until: r.alive_until,
        ended_at: r.ended_at
      }
    )
    |> Repo.all()
    |> Enum.map(fn span ->
      name = if span.equipment_id in [nil, ""], do: span.address, else: span.equipment_id
      span |> Map.delete(:equipment_id) |> Map.put(:name, name)
    end)
  end

  @doc """
  The sessions `uuids` by uuid, with what it takes to match their systems to
  views (`SecantServiceWeb.Systems.views/1`): the custom properties and the
  names of the modules, of their parameters and of their commands. One that is
  gone is left out.
  """
  @spec descriptions([Ecto.UUID.t()]) :: {:ok, %{Ecto.UUID.t() => map()}} | {:error, term()}
  def descriptions([]), do: {:ok, %{}}

  def descriptions(uuids) do
    safely(fn ->
      nodes =
        Repo.all(
          from n in SecNode,
            where: n.uuid in ^uuids,
            select: map(n, [:uuid, :equipment_id, :custom_properties])
        )

      modules =
        Repo.all(
          from m in Module,
            where: m.sec_node_id in ^uuids,
            select: map(m, [:id, :name, :sec_node_id])
        )

      parameters = names(Parameter, uuids)
      commands = names(Command, uuids)

      modules =
        modules
        |> Enum.map(
          &Map.merge(&1, %{
            parameters: Map.get(parameters, &1.id, []),
            commands: Map.get(commands, &1.id, [])
          })
        )
        |> Enum.group_by(& &1.sec_node_id)

      Map.new(nodes, &{&1.uuid, Map.put(&1, :modules, Map.get(modules, &1.uuid, []))})
    end)
  end

  # `[%{name:}]` of the parameters or commands, by the id of their module
  defp names(resource, uuids) do
    from(p in resource,
      join: m in Module,
      on: m.id == p.module_id,
      where: m.sec_node_id in ^uuids,
      select: {p.module_id, map(p, [:name])}
    )
    |> Repo.all()
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
  end

  defp safely(fun) do
    {:ok, fun.()}
  rescue
    error in [DBConnection.ConnectionError, Postgrex.Error] -> {:error, error}
  end
end
