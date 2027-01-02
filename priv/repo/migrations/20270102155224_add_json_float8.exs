defmodule SecantService.Repo.Migrations.AddJsonFloat8 do
  @moduledoc """
  Adds `json_float8`, which reads a JSON number for the plots' queries.
  """

  use Ecto.Migration

  def up do
    execute("""
    CREATE FUNCTION json_float8(v jsonb) RETURNS float8
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $fn$
      SELECT JSON_VALUE(v, 'strict $ ? (@.type() == "number")' RETURNING float8 NULL ON ERROR)
    $fn$
    """)
  end

  def down do
    execute("""
    DROP FUNCTION json_float8(jsonb)
    """)
  end
end
