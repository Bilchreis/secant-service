defmodule SecantService.DBErrorsTest do
  use ExUnit.Case, async: true

  alias SecantService.DBErrors

  test "recognizes connection and unavailability errors as transient" do
    assert DBErrors.transient?(%DBConnection.ConnectionError{message: "tcp closed"})
    assert DBErrors.transient?(%Ash.Error.Invalid.Unavailable{resource: nil})
    assert DBErrors.transient?("wrapped DBConnection.ConnectionError: disconnected")
  end

  test "recognizes transient Postgrex SQLSTATE classes and lock timeout" do
    for code <- ["08006", "40001", "53100", "57P01", "58030", "25006", "55P03"] do
      assert DBErrors.transient?(%Postgrex.Error{postgres: %{pg_code: code}}),
             "expected #{code} to be transient"
    end

    for code <- ["23505", "22P02", "42P01", "55000", "25001", "XX000"] do
      refute DBErrors.transient?(%Postgrex.Error{postgres: %{pg_code: code}}),
             "expected #{code} not to be transient"
    end
  end

  test "reads the SQLSTATE of a Postgrex error that is kept as text" do
    # the severity is in the server's language
    assert DBErrors.transient?("** (Postgrex.Error) FEHLER 53100 (disk_full) konnte nicht ...")
    assert DBErrors.transient?("** (Postgrex.Error) ERROR 53100 (disk_full) no space\n\nquery")

    # a message may quote what a node sent
    refute DBErrors.transient?(
             "** (Postgrex.Error) ERROR 23514 (check_violation) new row violates ...\n\n" <>
               "Failing row contains (DBConnection.ConnectionError, " <>
               "** (Postgrex.Error) ERROR 53100 (disk_full))"
           )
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
