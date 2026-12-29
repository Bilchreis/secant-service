defmodule SecantService.Repo.Migrations.EncodeAcquisitionData do
  @moduledoc """
  Says how each channel's samples are compressed. Existing rows are raw.

  Earlier versions can read neither compressed samples nor a channel at
  stride 1 without its thinned copy, so going back is refused once either is
  stored.
  """

  use Ecto.Migration

  def up do
    alter table(:acquisition_channel_data) do
      add :encoding, :text, null: false, default: "raw"
    end
  end

  def down do
    execute("""
    DO $$
    BEGIN
      IF EXISTS (
        SELECT 1 FROM acquisition_channel_data
        WHERE encoding <> 'raw' OR (thin_stride = 1 AND thin IS NULL)
      ) THEN
        RAISE EXCEPTION 'acquisition_channel_data holds samples that earlier versions cannot read';
      END IF;
    END
    $$
    """)

    alter table(:acquisition_channel_data) do
      remove :encoding
    end
  end
end
