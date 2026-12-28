defmodule SecantService.Generators do
  @moduledoc """
  Test data for the SecNodes resources, built with `Ash.Generator` through
  the resources' `:create` actions. Imported by `SecantService.DataCase` and
  `SecantServiceWeb.ConnCase`:

      node = generate(sec_node(host: "192.0.2.1"))
      parameter = generate(parameter(datainfo: %{"type" => "double"}))
      {node, parameter} = node_with_parameter(datainfo: %{"type" => "double"})

  Identity values (`uuid`, `equipment_id`) are unique per record, so tests
  can run concurrently without colliding. A module or parameter without a
  parent gets a new one; pass `sec_node_id:` / `module_id:` to use your own.

  Every other accepted attribute is its default (or nil) unless given. `Ash.Generator` would
  otherwise fill optional attributes with random values (it is built for
  property tests), and a random `describe_message_raw` or `description`
  changes what a test sees.
  """
  use Ash.Generator

  alias Ash.Resource.Info
  alias SecantService.SecNodes
  alias SecantService.SecNodes.{Module, Parameter, SecNode}
  alias SecantService.SecNodes.Reading.Storage

  def sec_node(opts \\ []) do
    changeset_generator(SecNode, :create,
      defaults:
        nil_defaults(SecNode,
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
  A node with one module holding one parameter, as `{node, parameter}`.
  `parameter_opts` go to the parameter, `node:` to the node.
  """
  def node_with_parameter(parameter_opts \\ []) do
    {node_opts, parameter_opts} = Keyword.pop(parameter_opts, :node, [])
    node = generate(sec_node(node_opts))
    module = generate(sec_module(sec_node_id: node.uuid))
    {node, generate(parameter(Keyword.put(parameter_opts, :module_id, module.id)))}
  end

  @doc """
  Bulk-inserts `{value, %DateTime{}}` or `{value, %DateTime{}, qualifiers}`
  readings for `parameter` through `Storage.to_row/4`.
  """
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
  Records a `RecordingSpan` for `node_or_uuid` starting at `started_at` and
  optionally ending at `ended_at`. Accepts `:alive_until` and `:reason` opts.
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

  @doc """
  Runs `fun` and returns `{result, query_count}` where `query_count` is the
  number of Ecto repo queries executed during `fun`, by any process. With
  `own: true` only those of the calling process count, as async tests need.
  """
  def count_queries(fun, opts \\ []) when is_function(fun, 0) do
    only = if opts[:own], do: self()
    ref = make_ref()
    counter = :counters.new(1, [])

    :telemetry.attach(
      {__MODULE__, ref},
      [:secant_service, :repo, :query],
      fn _event, _measurements, _metadata, _ ->
        if only in [nil, self()], do: :counters.add(counter, 1, 1)
      end,
      nil
    )

    try do
      result = fun.()
      {result, :counters.get(counter, 1)}
    after
      :telemetry.detach({__MODULE__, ref})
    end
  end

  @doc """
  Sets `:secant_service` application env `key` to `value` for the duration of
  the current test and restores its previous state in `on_exit`.
  """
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

  # `defaults`, plus every other attribute `:create` accepts at its own
  # default, or nil
  defp nil_defaults(resource, defaults) do
    resource
    |> Info.action(:create)
    |> Map.fetch!(:accept)
    |> Enum.reject(&Keyword.has_key?(defaults, &1))
    |> Enum.map(&{&1, static_default(Info.attribute(resource, &1))})
    |> Keyword.merge(defaults)
  end

  defp static_default(%{default: default}) when is_function(default), do: nil
  defp static_default(%{default: default}), do: default
end
