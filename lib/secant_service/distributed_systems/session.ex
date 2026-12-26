defmodule SecantService.DistributedSystems.Session do
  @moduledoc """
  A session that contributed to a distributed system, and since when. Only
  added to; it goes with the session or the system.
  """
  use Ash.Resource,
    otp_app: :secant_service,
    domain: SecantService.DistributedSystems,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "distributed_system_sessions"
    repo SecantService.Repo

    references do
      reference :distributed_system, on_delete: :delete
      reference :sec_node, on_delete: :delete
    end

    custom_indexes do
      # for the purge of a session
      index [:sec_node_id]
    end
  end

  actions do
    defaults [:read, :destroy]

    create :remember do
      description "Stores that the session contributed. The first time counts."
      accept [:distributed_system_id, :sec_node_id, :contributed_at]
      upsert? true
      upsert_fields []
    end
  end

  attributes do
    attribute :contributed_at, :utc_datetime_usec, allow_nil?: false, public?: true
  end

  relationships do
    belongs_to :distributed_system, SecantService.DistributedSystems.System do
      primary_key? true
      allow_nil? false
      public? true
    end

    belongs_to :sec_node, SecantService.SecNodes.SecNode do
      destination_attribute :uuid
      attribute_type :uuid
      primary_key? true
      allow_nil? false
      public? true
    end
  end
end
