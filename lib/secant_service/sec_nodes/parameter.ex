defmodule SecantService.SecNodes.Parameter do
  @moduledoc """
  A parameter of a SECoP module, as its node described it. Its readings are in
  `SecantService.SecNodes.Reading`.
  """

  use Ash.Resource,
    domain: SecantService.SecNodes,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "parameters"
    repo SecantService.Repo

    references do
      reference :module do
        on_delete :delete
      end
    end

    identity_index_names module_id_name: "parameters_module_id_name_index"
  end

  actions do
    defaults [:read, :destroy]

    create :create do
      primary? true

      accept [
        :name,
        :datainfo,
        :readonly,
        :description,
        :group,
        :visibility,
        :meaning,
        :checkable,
        :custom_properties,
        :module_id
      ]

      upsert? true
      upsert_identity :module_id_name

      upsert_fields [
        :datainfo,
        :readonly,
        :description,
        :group,
        :visibility,
        :meaning,
        :checkable,
        :custom_properties
      ]
    end

    read :by_node_uuid do
      argument :node_uuid, :uuid do
        allow_nil? false
      end

      prepare build(load: [:module])

      filter expr(module.sec_node_id == ^arg(:node_uuid))
    end
  end

  attributes do
    attribute :id, :integer do
      primary_key? true
      allow_nil? false
      generated? true
      public? true
    end

    attribute :name, :string do
      allow_nil? false
      public? true
    end

    attribute :datainfo, :map do
      public? true
    end

    attribute :readonly, :boolean do
      generated? true
      public? true
    end

    attribute :description, :string do
      public? true
    end

    attribute :group, :string do
      public? true
    end

    attribute :visibility, :string do
      public? true
    end

    attribute :meaning, :map do
      public? true
    end

    attribute :checkable, :boolean do
      public? true
    end

    attribute :custom_properties, :map do
      public? true
    end

    attribute :datapoint_count, :integer do
      default 0
      allow_nil? false
      public? true
    end

    attribute :disk_size_bytes, :integer do
      default 0
      allow_nil? false
      public? true
    end

    timestamps()
  end

  relationships do
    belongs_to :module, SecantService.SecNodes.Module do
      allow_nil? false
      attribute_type :integer
      public? true
    end

    has_many :readings, SecantService.SecNodes.Reading do
      public? true
    end
  end

  calculations do
    # when the node's session began, where its historical plots start; one
    # joined query instead of loading the module and the node
    calculate :session_started_at, :utc_datetime_usec, expr(module.sec_node.inserted_at)
  end

  identities do
    identity :module_id_name, [:module_id, :name]
  end
end
