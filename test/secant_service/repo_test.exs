defmodule SecantService.RepoTest do
  @moduledoc """
  Reads of the readings are planned for their values (an unnamed statement),
  whatever way the query names them; other statements keep their plan.
  """
  use ExUnit.Case, async: true

  import Ecto.Query

  alias SecantService.Repo
  alias SecantService.SecNodes
  alias SecantService.SecNodes.Reading

  defp prepare(operation \\ :all, query, opts \\ []) do
    {^query, opts} = Repo.prepare_query(operation, query, opts)
    opts[:prepare]
  end

  test "reads of the readings" do
    assert prepare(from r in "readings", select: r.id) == :unnamed
    assert prepare(from r in Reading) == :unnamed
    assert prepare(from r in subquery(from(r in Reading)), select: count()) == :unnamed
    assert prepare(from p in "parameters", join: r in Reading, on: true, select: p.id) == :unnamed
    assert prepare(SecNodes.latest_readings_query([1])) == :unnamed
    assert prepare(:all, from(r in Reading), prepare: :named) == :named
  end

  test "other statements" do
    assert prepare(from p in "parameters", select: p.id) == nil
    assert prepare(:delete_all, from(r in Reading)) == nil
  end
end
