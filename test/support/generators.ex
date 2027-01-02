defmodule SecantService.Generators do
  @moduledoc """
  Test data for the SecNodes resources, built with `Ash.Generator` through their create
  actions.

  `uuid` and `equipment_id` are unique, so tests can run concurrently. A module or parameter without a parent
  gets a new one; pass `sec_node_id:` / `module_id:` for your own. Omitted attributes are their default or nil:
  `Ash.Generator` alone would fill them with random values, which change what a test sees.
  """
  use Ash.Generator

  alias Ash.Resource.Info
  alias SecantService.SecNodes
  alias SecantService.SecNodes.{Module, Parameter, SecNode}
  alias SecantService.SecNodes.Reading.Storage

  def sec_node(opts \\ []) do
    changeset_generator(SecNode, :upsert,
      defaults:
        nil_defaults(SecNode, :upsert,
          uuid: StreamData.repeatedly(&Ecto.UUID.generate/0),
          equipment_id:
            StreamData.repeatedly(fn -> "node_#{System.unique_integer([:positive])}" end),
          host: "localhost",
          port: 10_800
        ),
      overrides: opts
    )
  end

  def sec_module(opts \\ []) do
    opts = Keyword.put_new_lazy(opts, :sec_node_id, fn -> generate(sec_node()).uuid end)

    changeset_generator(Module, :create,
      defaults: nil_defaults(Module, name: "m"),
      overrides: opts
    )
  end

  def parameter(opts \\ []) do
    opts = Keyword.put_new_lazy(opts, :module_id, fn -> generate(sec_module()).id end)

    changeset_generator(Parameter, :create,
      defaults: nil_defaults(Parameter, name: "value", datainfo: %{"type" => "double"}),
      overrides: opts
    )
  end

  @doc """
  A node with one module and parameter, as `{node, parameter}`. `node:` holds the options of the node, the rest
  go to the parameter.
  """
  def node_with_parameter(parameter_opts \\ []) do
    {node_opts, parameter_opts} = Keyword.pop(parameter_opts, :node, [])
    node = generate(sec_node(node_opts))
    module = generate(sec_module(sec_node_id: node.uuid))
    {node, generate(parameter(Keyword.put(parameter_opts, :module_id, module.id)))}
  end

  @doc "Bulk-inserts `{value, at}` or `{value, at, qualifiers}` readings via `Storage.to_row/4`."
  def insert_readings!(parameter, readings) do
    rows =
      Enum.map(readings, fn
        {value, at} -> Storage.to_row(value, parameter, at, %{})
        {value, at, qualifiers} -> Storage.to_row(value, parameter, at, qualifiers)
      end)

    %Ash.BulkResult{status: :success} = SecNodes.insert_readings(rows)
    :ok
  end

  @doc """
  Records a `RecordingSpan`, open without `ended_at`. Options: `:alive_until` (default: the end, or the start)
  and `:end_reason` (default of an ended span: `:stopped`).
  """
  def record_span!(node_or_uuid, %DateTime{} = started_at, ended_at \\ nil, opts \\ []) do
    sec_node_id = if is_map(node_or_uuid), do: node_or_uuid.uuid, else: node_or_uuid
    alive_until = Keyword.get(opts, :alive_until, ended_at || started_at)
    default_reason = if ended_at, do: :stopped

    SecNodes.record_span!(%{
      id: Ecto.UUID.generate(),
      sec_node_id: sec_node_id,
      started_at: started_at,
      alive_until: alive_until,
      ended_at: ended_at,
      end_reason: Keyword.get(opts, :end_reason, default_reason)
    })
  end

  @doc "Runs `fun` and returns `{result, query_count}`."
  def count_queries(fun) when is_function(fun, 0) do
    ref = make_ref()
    counter = :counters.new(1, [])

    :telemetry.attach(
      {__MODULE__, ref},
      [:secant_service, :repo, :query],
      fn _event, _measurements, _metadata, _ -> :counters.add(counter, 1, 1) end,
      nil
    )

    try do
      result = fun.()
      {result, :counters.get(counter, 1)}
    after
      :telemetry.detach({__MODULE__, ref})
    end
  end

  @doc "Sets `:secant_service` env `key` for this test and restores it in `on_exit`."
  def put_env(key, value) do
    previous = Application.fetch_env(:secant_service, key)
    Application.put_env(:secant_service, key, value)

    ExUnit.Callbacks.on_exit(fn ->
      case previous do
        {:ok, old} -> Application.put_env(:secant_service, key, old)
        :error -> Application.delete_env(:secant_service, key)
      end
    end)
  end

  # `defaults`, plus every other attribute `action` accepts at its own
  # default, or nil
  defp nil_defaults(resource, action \\ :create, defaults) do
    resource
    |> Info.action(action)
    |> Map.fetch!(:accept)
    |> Enum.reject(&Keyword.has_key?(defaults, &1))
    |> Enum.map(&{&1, static_default(Info.attribute(resource, &1))})
    |> Keyword.merge(defaults)
  end

  defp static_default(%{default: default}) when is_function(default), do: nil
  defp static_default(%{default: default}), do: default
end
