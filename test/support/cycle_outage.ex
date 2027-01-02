defmodule SecantService.CycleOutage do
  @moduledoc "Lets writes of acquisition cycles fail as without a connection, in this test."

  alias SecantService.Repo

  @doc "The next `count` writes fail."
  def fail_writes(count) do
    for sql <- [
          # a sequence also counts what is rolled back
          "CREATE SEQUENCE cycle_writes",
          "CREATE FUNCTION fail_cycle_write() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN " <>
            "IF nextval('cycle_writes') <= #{count} THEN " <>
            "RAISE EXCEPTION 'DBConnection.ConnectionError'; END IF; RETURN NEW; END $$",
          "CREATE TRIGGER fail_cycle_write BEFORE INSERT ON acquisition_cycles " <>
            "FOR EACH ROW EXECUTE FUNCTION fail_cycle_write()"
        ],
        do: Repo.query!(sql)

    :ok
  end

  @doc "How many writes there were since."
  def writes, do: Repo.query!("SELECT last_value FROM cycle_writes").rows |> hd() |> hd()
end
