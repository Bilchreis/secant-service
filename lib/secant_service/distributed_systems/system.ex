defmodule SecantService.DistributedSystems.System do
  @moduledoc """
  A system spread over several nodes, as the service remembers it: its root
  name, by which its nodes' parts belong together, and what they last said
  about it.
  """
  use Ash.Resource,
    otp_app: :secant_service,
    domain: SecantService.DistributedSystems,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "distributed_systems"
    repo SecantService.Repo
  end

  actions do
    defaults [:read, :destroy]

    create :remember do
      description "Stores the system, by root name."
      accept [:root, :system, :version, :description]
      upsert? true
      upsert_identity :root
      upsert_fields [:system, :version, :description]
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :root, :string do
      allow_nil? false
      public? true
      # exactly as the nodes declare it
      constraints trim?: false, allow_empty?: true
    end

    attribute :system, :string, allow_nil?: false, public?: true
    attribute :version, :integer, allow_nil?: false, public?: true
    attribute :description, :string, public?: true
    create_timestamp :inserted_at
  end

  relationships do
    has_many :nodes, SecantService.DistributedSystems.Node do
      destination_attribute :distributed_system_id
      public? true
    end

    many_to_many :sessions, SecantService.SecNodes.SecNode do
      through SecantService.DistributedSystems.Session
      source_attribute_on_join_resource :distributed_system_id
      destination_attribute :uuid
      destination_attribute_on_join_resource :sec_node_id
      public? true
    end
  end

  identities do
    identity :root, [:root]
  end
end
