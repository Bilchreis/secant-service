defmodule SecantService.SecNodes.AcquisitionChannelChunk do
  @moduledoc """
  A part of one channel's data in a running `SecantService.SecNodes.AcquisitionCycle`,
  as one `_get_data_since` reply returned it: the samples from index `start`
  on, `count` of them, of the node's acquisition `acquisition`, in `elementtype` with `len` per dimension (the sample
  count last, see `SecantService.AcquisitionData.Decode`).

  The recorder appends a chunk per channel and poll while the acquisition
  runs, so the data is kept in the database as it arrives. When the cycle
  ends, the chunks of each channel are joined into its
  `SecantService.SecNodes.AcquisitionChannelData` and deleted. Chunks may
  overlap (a poll cut short repeats a range); joining takes each index once.

  `data` is not selected unless asked for.
  """
  use Ash.Resource,
    domain: SecantService.SecNodes,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "acquisition_channel_chunks"
    repo SecantService.Repo

    references do
      reference :cycle do
        on_delete :delete
      end
    end
  end

  actions do
    defaults [:read]

    create :store do
      description "Stores a chunk; one with the same cycle, role and start replaces it."
      accept [:cycle_id, :role, :acquisition, :start, :count, :elementtype, :len, :data]
      upsert? true
      upsert_identity :cycle_role_start
      upsert_fields [:acquisition, :count, :elementtype, :len, :data]
    end

    read :for_cycle do
      description "A cycle's chunks, by role and start."
      argument :cycle_id, :uuid, allow_nil?: false
      filter expr(cycle_id == ^arg(:cycle_id))
      prepare build(sort: [role: :asc, start: :asc, count: :desc])
    end

    destroy :destroy do
      primary? true
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :role, :string do
      allow_nil? false
      public? true
    end

    attribute :acquisition, :float do
      description "The node's id of the acquisition the samples belong to."
      allow_nil? false
      public? true
    end

    attribute :start, :integer do
      description "Index of the first sample, counted from the start of the acquisition."
      allow_nil? false
      public? true
    end

    attribute :count, :integer do
      description "Number of samples, the last entry of len."
      allow_nil? false
      public? true
    end

    attribute :elementtype, :string do
      allow_nil? false
      public? true
    end

    attribute :len, {:array, :integer} do
      allow_nil? false
      public? true
    end

    attribute :data, :binary do
      allow_nil? false
      select_by_default? false
      public? true
    end

    create_timestamp :inserted_at, public?: true
  end

  relationships do
    belongs_to :cycle, SecantService.SecNodes.AcquisitionCycle do
      attribute_type :uuid
      allow_nil? false
      public? true
    end
  end

  identities do
    identity :cycle_role_start, [:cycle_id, :role, :start]
  end
end
