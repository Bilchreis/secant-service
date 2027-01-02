defmodule SecantService.Repo.Migrations.AddSecNodeRetentionStartedAt do
  @moduledoc """
  Gives every session the start of its retention period. Until now that was
  `updated_at`, so no stored session is trashed or purged earlier.
  """

  use Ecto.Migration

  def up do
    alter table(:sec_nodes) do
      add :retention_started_at, :utc_datetime_usec,
        null: false,
        default: fragment("(now() AT TIME ZONE 'utc')")
    end

    execute("UPDATE sec_nodes SET retention_started_at = updated_at")
  end

  def down do
    alter table(:sec_nodes) do
      remove :retention_started_at
    end
  end
end
