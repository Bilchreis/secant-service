defmodule SecantService.DBErrorsTest do
  use ExUnit.Case, async: true

  alias SecantService.DBErrors

  test "recognizes connection and unavailability errors as transient" do
    assert DBErrors.transient?(%DBConnection.ConnectionError{message: "tcp closed"})
    assert DBErrors.transient?(%Ash.Error.Invalid.Unavailable{resource: nil})
    assert DBErrors.transient?("wrapped DBConnection.ConnectionError: disconnected")
  end

  test "recognizes a repo that is not there, e.g. while it is restarted" do
    error = catch_error(Ecto.Repo.Registry.lookup(SecantService.NoRepo))
    assert DBErrors.transient?(error)
    assert DBErrors.transient?(Ash.Error.to_error_class(error))
    refute DBErrors.transient?(%RuntimeError{message: "another"})
  end

  test "recognizes transient Postgrex SQLSTATE classes and lock timeout" do
    for code <- ["08006", "40001", "53300", "57P01", "55P03"] do
      assert DBErrors.transient?(%Postgrex.Error{postgres: %{pg_code: code}}),
             "expected #{code} to be transient"
    end

    for code <- ["23505", "22P02", "42P01", "55000"] do
      refute DBErrors.transient?(%Postgrex.Error{postgres: %{pg_code: code}}),
             "expected #{code} not to be transient"
    end
  end

  test "inspects nested lists, maps, and Ash error structs" do
    transient = %Postgrex.Error{postgres: %{pg_code: "57P01"}}
    permanent = %Postgrex.Error{postgres: %{pg_code: "23505"}}

    assert DBErrors.transient?([permanent, transient])
    assert DBErrors.transient?(%{errors: [%{error: transient}]})
    assert DBErrors.transient?(%Ash.Error.Unknown{errors: [transient]})

    refute DBErrors.transient?([permanent])
    refute DBErrors.transient?(%{errors: [permanent]})
    refute DBErrors.transient?("unrelated error text")
    refute DBErrors.transient?(:timeout)
  end
end
