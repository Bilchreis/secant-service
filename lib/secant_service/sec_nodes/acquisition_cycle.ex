defmodule SecantService.SecNodes.AcquisitionCycle do
  @moduledoc """
  One acquisition of an AcquisitionController in a session: from its status
  entering BUSY to leaving it for anything but BUSY or Prepared (see
  `SecantService.AcquisitionRecorder`). The full data of its channels, as
  their `get_data` returned it at the end, is in
  `SecantService.SecNodes.AcquisitionChannelData`.

  `state` is `:open` while the acquisition runs, `:pending` once it ended
  and until its data is fetched, and `:done` after that, whatever the
  fetch's outcome: `complete` says whether every recordable channel was
  stored, `truncated` whether a channel's buffer was full (the node may have
  dropped its oldest samples), `catch_up` whether the data was fetched after
  a reconnect or restart rather than right at the end.

  Times are the node's, from its status readings, like the readings'.
  `acquisition` is the node's own id of the acquisition, its start time in
  unix seconds, when the channels report one (`_get_data_since`).

  While a cycle whose channels support `_get_data_since` runs, its data
  arrives in `SecantService.SecNodes.AcquisitionChannelChunk`s and
  `sample_count` grows; `SecantService.AcquisitionRecorder.Finaliser` joins
  them into channel data once polling finishes (or when an orphaned session
  is swept).

  The recorder generates the id, and every change is an upsert of the
  whole row by id (`:record`). A `:done` cycle is never changed again, except
  its counts when the finaliser stores samples left behind (`:recount`). A
  session has at most one open cycle per controller.
  """
  use Ash.Resource,
    domain: SecantService.SecNodes,
    data_layer: AshPostgres.DataLayer

  @states [:open, :pending, :done]

  postgres do
    table "acquisition_cycles"
    repo SecantService.Repo

    references do
      reference :sec_node do
        on_delete :delete
      end
    end

    custom_indexes do
      index [:sec_node_id, :started_at]
      index [:sec_node_id, :controller, :started_at]

      index [:sec_node_id, :controller] do
        name "acquisition_cycles_one_open_per_controller_index"
        unique true
        where "state = 'open'"
      end
    end
  end

  actions do
    defaults [:read, :destroy]

    create :record do
      description "Writes a cycle whole, by id. A done cycle is left as it is."

      accept [
        :id,
        :sec_node_id,
        :controller,
        :started_at,
        :ended_at,
        :end_status_code,
        :end_status_text,
        :state,
        :complete,
        :truncated,
        :catch_up,
        :sample_count,
        :data_bytes,
        :acquisition
      ]

      upsert? true

      upsert_fields [
        :ended_at,
        :end_status_code,
        :end_status_text,
        :state,
        :complete,
        :truncated,
        :catch_up,
        :sample_count,
        :data_bytes,
        :acquisition
      ]

      upsert_condition expr(state != :done)
      return_skipped_upsert? true
    end

    update :recount do
      description "Corrects what a done cycle says about its stored channels."
      accept [:truncated, :sample_count, :data_bytes]
    end

    read :for_session do
      description "The cycles of a session, newest first, with their stored channels' roles."
      argument :sec_node_id, :uuid, allow_nil?: false
      filter expr(sec_node_id == ^arg(:sec_node_id))
      prepare build(sort: [started_at: :desc, id: :desc], load: [:channel_roles])
      pagination keyset?: true, default_limit: 50, required?: false
    end

    read :unfinished_for_session do
      description "The open and pending cycles of a session, oldest first (equal starts by when they were recorded)."
      argument :sec_node_id, :uuid, allow_nil?: false
      filter expr(sec_node_id == ^arg(:sec_node_id) and state != :done)
      prepare build(sort: [started_at: :asc, inserted_at: :asc])
    end

    read :unfinished_for_controller do
      description "The open and pending cycles of one controller in a session, oldest first."
      argument :sec_node_id, :uuid, allow_nil?: false
      argument :controller, :string, allow_nil?: false

      filter expr(
               sec_node_id == ^arg(:sec_node_id) and controller == ^arg(:controller) and
                 state != :done
             )

      prepare build(sort: [started_at: :asc, inserted_at: :asc])
    end

    read :by_acquisition do
      description "Cycles of one controller in a session matching a node acquisition id."
      argument :sec_node_id, :uuid, allow_nil?: false
      argument :controller, :string, allow_nil?: false
      argument :acquisition, :float, allow_nil?: false

      filter expr(
               sec_node_id == ^arg(:sec_node_id) and controller == ^arg(:controller) and
                 acquisition == ^arg(:acquisition)
             )
    end

    read :in_window_for_controller do
      description "Cycles of one controller in a session overlapping [from, to], oldest first."
      argument :sec_node_id, :uuid, allow_nil?: false
      argument :controller, :string, allow_nil?: false
      argument :from, :utc_datetime_usec, allow_nil?: true
      argument :to, :utc_datetime_usec, allow_nil?: true

      filter expr(
               sec_node_id == ^arg(:sec_node_id) and controller == ^arg(:controller) and
                 (is_nil(^arg(:to)) or started_at <= ^arg(:to)) and
                 (is_nil(^arg(:from)) or is_nil(ended_at) or ended_at >= ^arg(:from))
             )

      prepare build(sort: [started_at: :asc, inserted_at: :asc])
    end
  end

  attributes do
    attribute :id, :uuid do
      primary_key? true
      allow_nil? false
      writable? true
      public? true
    end

    attribute :controller, :string do
      allow_nil? false
      public? true
    end

    attribute :started_at, :utc_datetime_usec do
      allow_nil? false
      public? true
    end

    attribute :ended_at, :utc_datetime_usec do
      public? true
    end

    attribute :end_status_code, :integer do
      public? true
    end

    attribute :end_status_text, :string do
      public? true
    end

    attribute :state, :atom do
      constraints one_of: @states
      allow_nil? false
      default :open
      public? true
    end

    attribute :complete, :boolean do
      allow_nil? false
      default false
      public? true
    end

    attribute :truncated, :boolean do
      allow_nil? false
      default false
      public? true
    end

    attribute :catch_up, :boolean do
      allow_nil? false
      default false
      public? true
    end

    attribute :sample_count, :integer do
      description "The most samples any channel of the cycle has (channels may have different numbers)."
      public? true
    end

    attribute :acquisition, :float do
      description "The node's id of the acquisition (its start, unix seconds), for channels fetched with `_get_data_since`."
      public? true
    end

    attribute :data_bytes, :integer do
      description "Bytes of channel data stored, full and thinned."
      allow_nil? false
      default 0
      public? true
    end

    timestamps public?: true
  end

  relationships do
    belongs_to :sec_node, SecantService.SecNodes.SecNode do
      destination_attribute :uuid
      attribute_type :uuid
      allow_nil? false
      public? true
    end

    has_many :channel_data, SecantService.SecNodes.AcquisitionChannelData do
      destination_attribute :cycle_id
      public? true
    end
  end

  aggregates do
    list :channel_roles, :channel_data, :role do
      sort role: :asc
      public? true
    end
  end
end
