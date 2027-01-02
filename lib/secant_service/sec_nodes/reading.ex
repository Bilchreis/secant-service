defmodule SecantService.SecNodes.Reading do
  @moduledoc """
  One value a SEC node reported for a parameter, as it was sent.

  Each row sets exactly one `value_*` column, chosen from the parameter's datainfo by
  `SecantService.SecNodes.Reading.Storage`. Compressed, the null columns cost almost nothing.
  Numeric arrays have typed columns: they decode several times faster than JSON, and spectra take
  a third less space.

  All readings are in one TimescaleDB hypertable. Plots of long times read its summaries, see
  `SecantService.SecNodes.Reading.AggregateViews`.

  Changing `segmentby` or `orderby` needs a hand-edited migration: the generator would run the old
  `down` first, and compression can't be turned off while compressed chunks exist. The policy
  statement regenerates cleanly.
  """
  use Ash.Resource,
    domain: SecantService.SecNodes,
    data_layer: AshPostgres.DataLayer

  alias SecantService.SecNodes.Reading.AggregateViews

  @ash_pagify_options %{default_limit: 10}
  def ash_pagify_options, do: @ash_pagify_options

  @value_columns [
    :value_float,
    :value_int,
    :value_bool,
    :value_text,
    :value_float_array,
    :value_int_array,
    :value_bool_array,
    :value_text_array,
    :value_json
  ]

  @doc "The `value_*` columns; each reading sets one of them."
  def value_columns, do: @value_columns

  postgres do
    table "readings"
    repo SecantService.Repo

    references do
      reference :parameter do
        on_delete :delete
      end
    end

    custom_statements do
      # dropping the table drops the hypertable, so there is nothing to undo
      statement :readings_hypertable do
        up """
        SELECT create_hypertable(
          'readings',
          by_range('timestamp', INTERVAL '1 day'),
          create_default_indexes => false
        )
        """

        down "SELECT 1"
      end

      # Segmented by what plots filter on. To check uniqueness in compressed data, TimescaleDB
      # needs the other columns of the primary key in the ordering.
      statement :readings_columnstore do
        up """
        ALTER TABLE readings SET (
          timescaledb.enable_columnstore = true,
          timescaledb.segmentby = 'parameter_id',
          timescaledb.orderby = 'timestamp DESC, id DESC'
        )
        """

        down "ALTER TABLE readings SET (timescaledb.enable_columnstore = false)"
      end

      # Recording fills gigabytes a day uncompressed. Later readings go into the compressed chunk.
      statement :readings_columnstore_policy do
        up """
        CALL add_columnstore_policy(
          'readings',
          after => INTERVAL '2 hours',
          schedule_interval => INTERVAL '1 hour'
        )
        """

        down "CALL remove_columnstore_policy('readings')"
      end

      # A JSON number as float8; null for anything else, and for a number float8
      # can't hold (a node may send any). `strict`, as lax would unwrap arrays.
      # One expression that names `v` once, so Postgres inlines it.
      statement :json_float8 do
        up """
        CREATE FUNCTION json_float8(v jsonb) RETURNS float8
        LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $fn$
          SELECT JSON_VALUE(v, 'strict $ ? (@.type() == "number")' RETURNING float8 NULL ON ERROR)
        $fn$
        """

        down "DROP FUNCTION json_float8(jsonb)"
      end

      # The continuous aggregates, in creation order (see AggregateViews).
      for aggregate <- AggregateViews.statements() do
        statement aggregate.name do
          up aggregate.up
          down aggregate.down
          code? Map.get(aggregate, :code?, false)
        end
      end
    end
  end

  # only because AshPagify calls `Reading.for_parameter(args, opts)`
  code_interface do
    define :for_parameter, action: :for_parameter
  end

  actions do
    defaults [:read, :destroy]

    create :create do
      primary? true
      accept [:parameter_id, :timestamp, :qualifiers | @value_columns]
    end

    read :for_parameter do
      pagination offset?: true,
                 default_limit: @ash_pagify_options.default_limit,
                 countable: true,
                 required?: false

      argument :parameter_id, :integer, allow_nil?: false
      argument :start_timestamp, :utc_datetime_usec
      argument :end_timestamp, :utc_datetime_usec

      argument :order, :atom do
        default :asc
        constraints one_of: [:asc, :desc]
      end

      filter expr(parameter_id == ^arg(:parameter_id))

      prepare build(filter: expr(timestamp >= ^arg(:start_timestamp))) do
        where present(:start_timestamp)
      end

      prepare build(filter: expr(timestamp <= ^arg(:end_timestamp))) do
        where present(:end_timestamp)
      end

      # by id as well: readings with the same timestamp keep the order they were stored in, and
      # offset pagination is stable
      prepare build(sort: [{:timestamp, arg(:order)}, {:id, arg(:order)}])
    end

    # The limit is part of the action, as a `get?` interface adds none: without it the read would
    # decompress the parameter's whole history.
    read :latest_for_parameter do
      argument :parameter_id, :integer, allow_nil?: false
      argument :end_timestamp, :utc_datetime_usec

      filter expr(parameter_id == ^arg(:parameter_id))

      prepare build(filter: expr(timestamp <= ^arg(:end_timestamp))) do
        where present(:end_timestamp)
      end

      prepare build(sort: [timestamp: :desc, id: :desc], limit: 1)
    end
  end

  attributes do
    # The primary key, in the order of these attributes, is the only index: it starts with what
    # every query filters on, which is also the segment column, so the uniqueness check for late
    # readings is cheap. TimescaleDB needs the time column in it. (parameter_id, timestamp) is not
    # unique: a node may send two different values with the same timestamp, and both are kept.
    attribute :parameter_id, :integer do
      primary_key? true
      allow_nil? false
      public? true
    end

    attribute :timestamp, :utc_datetime_usec do
      primary_key? true
      allow_nil? false
      public? true
    end

    attribute :id, :integer do
      primary_key? true
      allow_nil? false
      generated? true
      public? true
    end

    attribute :value_float, :float, public?: true
    attribute :value_int, :integer, public?: true
    attribute :value_bool, :boolean, public?: true
    # strings exactly as sent
    attribute :value_text, :string, public?: true, constraints: [allow_empty?: true, trim?: false]
    attribute :value_float_array, {:array, :float}, public?: true
    attribute :value_int_array, {:array, :integer}, public?: true
    attribute :value_bool_array, {:array, :boolean}, public?: true

    attribute :value_text_array, {:array, :string},
      public?: true,
      constraints: [items: [allow_empty?: true, trim?: false]]

    attribute :value_json, :map, public?: true

    # as sent, except "t" (that is `timestamp`), nil when there were none; read with
    # `Storage.qualifiers/1`
    attribute :qualifiers, :map, public?: true
  end

  relationships do
    belongs_to :parameter, SecantService.SecNodes.Parameter do
      define_attribute? false
      allow_nil? false
      public? true
    end
  end
end
