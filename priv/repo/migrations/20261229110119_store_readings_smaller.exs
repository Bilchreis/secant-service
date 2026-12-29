defmodule SecantService.Repo.Migrations.StoreReadingsSmaller do
  @moduledoc """
  Replaces the two indexes of `readings` by one, the primary key
  `(parameter_id, timestamp, id)`, and compresses each day's chunk 2 hours
  after it ends.

  Reordered by hand to drop the old indexes first. The disk still holds them
  until the migration commits, so it needs room for the new index (about as
  large as one of the old ones). Compressed chunks stay as they are.
  """

  use Ecto.Migration

  def up do
    drop constraint("readings", "readings_pkey")

    drop index(:readings, [:parameter_id, :timestamp],
           name: "readings_parameter_id_timestamp_index"
         )

    execute("ALTER TABLE readings ADD PRIMARY KEY (parameter_id, timestamp, id)")

    execute("CALL remove_columnstore_policy('readings')")

    execute("""
    CALL add_columnstore_policy(
      'readings',
      after => INTERVAL '2 hours',
      schedule_interval => INTERVAL '1 hour'
    )
    """)
  end

  def down do
    execute("CALL remove_columnstore_policy('readings')")
    execute("CALL add_columnstore_policy('readings', after => INTERVAL '1 day')")

    drop constraint("readings", "readings_pkey")
    execute("ALTER TABLE readings ADD PRIMARY KEY (id, timestamp)")

    create index(:readings, [:parameter_id, :timestamp],
             name: "readings_parameter_id_timestamp_index"
           )
  end
end
