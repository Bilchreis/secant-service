defmodule SecantService.DistributedSystems.Member do
  @moduledoc """
  A member of a distributed system: a node that belongs to it, whether it is there or not,
  with the paths of the module roles it provided last.
  """
  use Ash.Resource,
    otp_app: :secant_service,
    domain: SecantService.DistributedSystems,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "distributed_system_nodes"
    repo SecantService.Repo

    references do
      reference :distributed_system, on_delete: :delete
    end
  end

  actions do
    defaults [:read, :destroy]

    create :remember do
      description "Stores the member, by system and name."
      accept [:distributed_system_id, :name, :address, :roles]
      upsert? true
      upsert_identity :name_in_system
      upsert_fields [:address, :roles]
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :name, :string do
      description "The equipment id, or the address of a node without one"
      allow_nil? false
      public? true
      constraints trim?: false
    end

    attribute :address, :string, allow_nil?: false, public?: true

    attribute :roles, {:array, :string} do
      allow_nil? false
      default []
      public? true
      constraints items: [trim?: false]
    end
  end

  relationships do
    belongs_to :distributed_system, SecantService.DistributedSystems.System do
      allow_nil? false
      public? true
    end
  end

  identities do
    identity :name_in_system, [:distributed_system_id, :name]
  end
end
