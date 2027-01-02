defmodule SecantService.SecNodes.AcquisitionChannelData do
  @moduledoc """
  The full data of one channel in one `SecantService.SecNodes.AcquisitionCycle`: the samples in
  `data`, in `elementtype` with `len` per dimension (`SecantService.AcquisitionData.Decode`).

  One-dimensional channels also keep a thinned copy for plots, `thin`: every `thin_stride`-th
  sample from 0, at most 20 000, as `"<f8"`. At stride 1 it is nil, and plots read `data`.

  `data` and `thin` are not selected unless asked for (`Ash.Query.load/2`).
  """
  use Ash.Resource,
    domain: SecantService.SecNodes,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "acquisition_channel_data"
    repo SecantService.Repo

    references do
      reference :cycle do
        on_delete :delete
      end
    end

    # `data` is compressed already, see `encoding`
    custom_statements do
      statement :data_storage_external do
        up "ALTER TABLE acquisition_channel_data ALTER COLUMN data SET STORAGE EXTERNAL"
        down "ALTER TABLE acquisition_channel_data ALTER COLUMN data SET STORAGE EXTENDED"
      end
    end
  end

  actions do
    defaults [:read, :destroy]

    create :store do
      description "Stores a channel's data in a cycle; storing it again replaces it."

      accept [
        :cycle_id,
        :role,
        :channel,
        :datainfo,
        :elementtype,
        :len,
        :unit,
        :encoding,
        :data,
        :thin,
        :thin_stride,
        :byte_size
      ]

      upsert? true
      upsert_identity :cycle_role

      upsert_fields [
        :channel,
        :datainfo,
        :elementtype,
        :len,
        :unit,
        :encoding,
        :data,
        :thin,
        :thin_stride,
        :byte_size
      ]
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :role, :string do
      allow_nil? false
      public? true
    end

    attribute :channel, :string do
      description "The channel module's name."
      allow_nil? false
      public? true
    end

    attribute :datainfo, :map do
      description "The get_data result datainfo, as described."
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

    attribute :unit, :string do
      public? true
    end

    attribute :encoding, :atom do
      description "How `data` is compressed. Rows of earlier versions are `:raw`."
      constraints one_of: [:raw, :shuffle_zstd]
      allow_nil? false
      default :raw
      public? true
    end

    attribute :data, :binary do
      allow_nil? false
      select_by_default? false
      public? true
    end

    attribute :thin, :binary do
      select_by_default? false
      public? true
    end

    attribute :thin_stride, :integer do
      public? true
    end

    attribute :byte_size, :integer do
      description "Bytes of data and thin, as stored."
      allow_nil? false
      default 0
      public? true
    end

    timestamps public?: true
  end

  relationships do
    belongs_to :cycle, SecantService.SecNodes.AcquisitionCycle do
      attribute_type :uuid
      allow_nil? false
      public? true
    end
  end

  identities do
    identity :cycle_role, [:cycle_id, :role]
  end
end
